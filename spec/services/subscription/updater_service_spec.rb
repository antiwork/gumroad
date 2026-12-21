# frozen_string_literal: true

require "spec_helper"

describe Subscription::UpdaterService, :vcr do
  include ManageSubscriptionHelpers
  include CurrencyHelper

  describe "#perform" do
    context "tiered membership subscription" do
      let(:gift) { nil }
      before :each do
        setup_subscription(free_trial:, gift:)

        @remote_ip = "11.22.33.44"
        @gumroad_guid = "abc123"

        allow_any_instance_of(Purchase).to receive(:mandate_options_for_stripe).and_return({
                                                                                             payment_method_options: {
                                                                                               card: {
                                                                                                 mandate_options: {
                                                                                                   reference: StripeChargeProcessor::MANDATE_PREFIX + SecureRandom.hex,
                                                                                                   amount_type: "maximum",
                                                                                                   amount: 100_00,
                                                                                                   start_date: Time.current.to_i,
                                                                                                   interval: "sporadic",
                                                                                                   supported_types: ["india"]
                                                                                                 }
                                                                                               }
                                                                                             }
                                                                                           })

        travel_to(@originally_subscribed_at + 1.month)
      end

      let(:free_trial) { false }
      let(:same_plan_params) do
        {
          price_id: @quarterly_product_price.external_id,
          variants: [@original_tier.external_id],
          quantity: 1,
          use_existing_card: true,
          perceived_price_cents: @original_tier_quarterly_price.price_cents,
          perceived_upgrade_price_cents: 0,
        }
      end

      let(:update_card_params) do
        params = same_plan_params.except(:use_existing_card)
        params.merge(CardParamsSpecHelper.success.to_stripejs_params)
      end

      let(:email) { generate(:email) }
      let(:update_contact_info_params) do
        same_plan_params.merge({
                                 contact_info: {
                                   full_name: "Jane Gumroad",
                                   email:,
                                   street_address: "100 Main St",
                                   city: "San Francisco",
                                   state: "CA",
                                   zip_code: "12345",
                                   country: "US",
                                 },
                               })
      end

      let(:upgrade_tier_params) do
        {
          price_id: @quarterly_product_price.external_id,
          variants: [@new_tier.external_id],
          quantity: 1,
          use_existing_card: true,
          perceived_price_cents: @new_tier_quarterly_price.price_cents,
          perceived_upgrade_price_cents: @new_tier_quarterly_upgrade_cost_after_one_month,
        }
      end

      let(:upgrade_recurrence_params) do
        {
          price_id: @yearly_product_price.external_id,
          variants: [@original_tier.external_id],
          quantity: 1,
          use_existing_card: true,
          perceived_price_cents: @original_tier_yearly_price.price_cents,
          perceived_upgrade_price_cents: @original_tier_yearly_upgrade_cost_after_one_month,
        }
      end

      let(:downgrade_tier_params) do
        {
          price_id: @quarterly_product_price.external_id,
          variants: [@lower_tier.external_id],
          quantity: 1,
          use_existing_card: true,
          perceived_price_cents: @lower_tier_quarterly_price.price_cents,
          perceived_upgrade_price_cents: 0,
        }
      end

      let(:downgrade_recurrence_params) do
        {
          price_id: @monthly_product_price.external_id,
          variants: [@original_tier.external_id],
          quantity: 1,
          use_existing_card: true,
          perceived_price_cents: 3_00,
          perceived_upgrade_price_cents: 0,
        }
      end

      let(:every_two_years_params) do
        {
          price_id: @every_two_years_product_price.external_id,
          variants: [@original_tier.external_id],
          quantity: 1,
          use_existing_card: true,
          perceived_price_cents: @original_tier_every_two_years_price.price_cents,
          perceived_upgrade_price_cents: @original_tier_every_two_years_upgrade_cost_after_one_month,
        }
      end

      describe "updating the credit card" do
        it "updates the subscription but not the user's card" do
          service = Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: update_card_params,
            logged_in_user: @user,
            remote_ip: @remote_ip,
          )

          expect do
            service.perform
          end.to_not have_enqueued_mail(CustomerLowPriorityMailer, :subscription_giftee_added_card)

          @subscription.reload
          @user.reload
          expect(@subscription.credit_card).to be
          expect(@subscription.credit_card).not_to eq @credit_card
          expect(@user.credit_card).to be
          expect(@user.credit_card).to eq @credit_card
        end

        context "when the new card requires e-mandate" do
          it "updates the subscription but not the user's card" do
            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: update_card_params.merge(StripePaymentMethodHelper.success_indian_card_mandate.to_stripejs_params),
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(@subscription.reload.credit_card).not_to eq @credit_card
            expect(@user.reload.credit_card).to eq @credit_card
          end
        end

        it "replaces a saved UPI payment method with a card" do
          upi_card = CreditCard.create!(
            charge_processor_id: StripeChargeProcessor.charge_processor_id,
            payment_method_type: "upi",
            stripe_customer_id: "cus_upi",
            processor_payment_method_id: "pm_upi",
            stripe_fingerprint: "pm_upi",
            visual: "UPI",
            card_type: CardType::UPI,
            card_country: Compliance::Countries::IND.alpha2,
            recurring_authorization_verified_at: Time.current,
            recurring_authorization_currency: Currency::INR,
            recurring_authorization_max_amount_cents: 100_000
          )
          @subscription.update!(credit_card: upi_card)
          @original_purchase.update!(credit_card: upi_card)

          result = Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: update_card_params,
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          expect(result[:success]).to be(true)
          expect(@subscription.reload.credit_card).not_to be_recurring_upi
          expect(@subscription.credit_card).not_to eq(upi_card)
        end
      end

      describe "an out-of-range submitted price" do
        it "rejects it instead of raising ActiveModel::RangeError on the new purchase" do
          over_limit = BasePrice::Shared::MAX_PRICE_CENTS + 1

          result = Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: same_plan_params.merge(
              price_range: over_limit,
              perceived_price_cents: over_limit,
              perceived_upgrade_price_cents: over_limit
            ),
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          expect(result).to eq(success: false, error_message: "Sorry, the price entered is too large.")
        end
      end

      describe "restarting a membership" do
        before :each do
          travel_to(@originally_subscribed_at + 4.months)

          @subscription.update!(cancelled_at: 1.day.ago, cancelled_by_buyer: true)
        end

        let(:existing_card_params) do
          {
            price_id: @quarterly_product_price.external_id,
            variants: [@original_tier.external_id],
            quantity: 1,
            use_existing_card: true,
            perceived_price_cents: @original_tier_quarterly_price.price_cents,
            perceived_upgrade_price_cents: @original_tier_quarterly_price.price_cents,
          }
        end

        it "rejects a limited discount on a plan change deferred until renewal",
           vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/restarting_a_membership/using_the_existing_card/reactivates_the_subscription" } do
          travel_to(@originally_subscribed_at + 1.month)
          @subscription.update!(cancelled_at: 1.day.ago, deactivated_at: 1.day.ago)
          full_price = @new_tier_quarterly_price.price_cents
          code = create(:offer_code, amount_cents: nil, amount_percentage: 50, duration_in_billing_cycles: 1, products: [@product], user: @product.user)
          params = upgrade_tier_params.merge(offer_code: code, perceived_price_cents: full_price / 2, perceived_upgrade_price_cents: 0, submitted_pre_discount_price_cents: full_price)
          service = described_class.new(subscription: @subscription, gumroad_guid: @gumroad_guid, params:, logged_in_user: @user, remote_ip: @remote_ip)

          expect(service.perform).to include(success: false, error_message: "This discount can't apply to a plan change at renewal. Choose your original plan or remove the discount.")
          expect(@subscription.reload).not_to be_alive
          expect(@subscription.subscription_plan_changes.alive).to be_empty
        end

        it "rejects replacing a limited discount on a restart deferred until renewal",
           vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/restarting_a_membership/using_the_existing_card/reactivates_the_subscription" } do
          travel_to(@originally_subscribed_at + 1.month)
          @subscription.update!(cancelled_at: 1.day.ago, deactivated_at: 1.day.ago)
          original = create(:percentage_offer_code, user: @product.user, products: [@product], amount_percentage: 25, duration_in_billing_cycles: 2)
          @original_purchase.update!(offer_code: original)
          @original_purchase.create_purchase_offer_code_discount!(offer_code: original, offer_code_amount: 25, offer_code_is_percent: true,
                                                                  pre_discount_minimum_price_cents: 800, duration_in_billing_cycles: 2)
          replacement = create(:percentage_offer_code, code: "replace", user: @product.user, products: [@product], amount_percentage: 50)
          full_price = @lower_tier_quarterly_price.price_cents
          params = downgrade_tier_params.merge(verify_restart_price: true, offer_code: replacement, perceived_price_cents: full_price / 2, submitted_pre_discount_price_cents: full_price)
          service = described_class.new(subscription: @subscription, gumroad_guid: @gumroad_guid, params:, logged_in_user: @user, remote_ip: @remote_ip)

          expect(service.perform).to include(success: false, error_message: /This discount can't apply to a plan change at renewal/)
          expect(@subscription.reload).not_to be_alive
          expect(@subscription.subscription_plan_changes.alive).to be_empty
        end

        it "restarts a fixed membership without a trial when checkout has no restart quote",
           vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/restarting_a_membership/using_the_existing_card/reactivates_the_subscription" } do
          travel_to(@originally_subscribed_at + 1.month)
          @subscription.update!(cancelled_at: 1.day.ago, deactivated_at: 1.day.ago, charge_occurrence_count: 4)
          expect(@product.free_trial_enabled?).to be(false)
          params = {
            purchase: { email: @user.email, quantity: 1, perceived_price_cents: @original_tier_quarterly_price.price_cents, browser_guid: @gumroad_guid },
            price_id: @quarterly_product_price.external_id, variants: [@original_tier.external_id], remote_ip: @remote_ip,
          }
          service = Subscription::RestartAtCheckoutService.new(subscription: @subscription, product: @product, buyer: @user, params:)
          charges = @subscription.purchases.successful.count
          expect(service.perform).to include(success: true)
          expect(@subscription.purchases.successful.count).to eq(charges)
          expect(@subscription.reload).to be_alive
        end

        it "keeps a fixed plan's regional price on a covered checkout restart",
           vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/restarting_a_membership/using_the_existing_card/reactivates_the_subscription" } do
          travel_to(@originally_subscribed_at + 1.month)
          @subscription.update!(cancelled_at: 1.day.ago, deactivated_at: 1.day.ago, charge_occurrence_count: 4)
          kept_price = @subscription.current_subscription_price_cents
          @original_tier_quarterly_price.update!(price_cents: kept_price * 2)
          params = same_plan_params.merge(verify_restart_price: true, perceived_price_cents: kept_price, perceived_upgrade_price_cents: 0)
          service = described_class.new(subscription: @subscription, gumroad_guid: @gumroad_guid, params:, logged_in_user: @user, remote_ip: @remote_ip)
          expect(service.perform).to include(success: true)
          expect(@subscription.reload.current_subscription_price_cents).to eq(kept_price)
        end

        it "rejects a covered checkout restart if the discount no longer applies",
           vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/restarting_a_membership/using_the_existing_card/reactivates_the_subscription" } do
          travel_to(@originally_subscribed_at + 1.month)
          @subscription.update!(cancelled_at: 1.day.ago, deactivated_at: 1.day.ago)
          params = same_plan_params.merge(verify_restart_price: true, perceived_price_cents: @original_tier_quarterly_price.price_cents / 2, perceived_upgrade_price_cents: 0)
          service = described_class.new(subscription: @subscription, gumroad_guid: @gumroad_guid, params:, logged_in_user: @user, remote_ip: @remote_ip)
          expect(service.perform).to include(success: false, error_message: "The price just changed! Refresh the page for the updated price.")
          expect(@subscription.reload).not_to be_alive
        end

        it "keeps the renewal price on a custom tier after a discount ends without charging for an upgrade",
           vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/restarting_a_membership/using_the_existing_card/reactivates_the_subscription" } do
          travel_to(@originally_subscribed_at + 1.month)
          @original_tier.update!(customizable_price: true)
          code = create(:offer_code, amount_cents: nil, amount_percentage: 50, duration_in_billing_cycles: 1, products: [@product], user: @product.user)
          full_price = @original_purchase.displayed_price_cents * 2
          @original_tier_quarterly_price.update!(price_cents: full_price)
          @original_purchase.update!(offer_code: code)
          @original_purchase.create_purchase_offer_code_discount!(offer_code: code, offer_code_amount: 50, offer_code_is_percent: true,
                                                                  pre_discount_minimum_price_cents: full_price, duration_in_billing_cycles: 1)
          @subscription.update!(cancelled_at: 1.day.ago, deactivated_at: 1.day.ago)
          expect(@subscription.reload.current_subscription_price_cents).to eq(full_price)
          params = {
            purchase: { email: @user.email, quantity: 1, perceived_price_cents: full_price, browser_guid: @gumroad_guid },
            price_id: @quarterly_product_price.external_id, variants: [@original_tier.external_id], remote_ip: @remote_ip, restart_without_charge: true,
          }
          service = Subscription::RestartAtCheckoutService.new(subscription: @subscription, product: @product, buyer: @user, params:)
          charges = @subscription.purchases.successful.count
          expect(service.perform).to include(success: true)
          expect(@subscription.purchases.successful.count).to eq(charges)
          expect(@subscription.reload.next_charge_price_cents).to eq(full_price)
        end

        it "applies a one-cycle code at the next renewal on a covered restart",
           vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/restarting_a_membership/using_the_existing_card/reactivates_the_subscription" } do
          travel_to(@originally_subscribed_at + 1.month)
          @subscription.update!(cancelled_at: 1.day.ago, deactivated_at: 1.day.ago)
          code = create(:offer_code, amount_cents: nil, amount_percentage: 50, duration_in_billing_cycles: 1, products: [@product], user: @product.user)
          full_price = @original_tier_quarterly_price.price_cents
          params = same_plan_params.merge(offer_code: code, perceived_price_cents: full_price / 2, submitted_pre_discount_price_cents: full_price)
          service = described_class.new(subscription: @subscription, gumroad_guid: @gumroad_guid, params:, logged_in_user: @user, remote_ip: @remote_ip)

          charges = @subscription.purchases.successful.count
          expect(service.perform).to include(success: true)
          expect(@subscription.reload.purchases.successful.count).to eq(charges)
          expect(@subscription.next_charge_price_cents).to eq(full_price / 2)
        end

        context "using the existing card" do
          it "reactivates the subscription" do
            expect(@subscription).to receive(:send_restart_notifications!)
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: existing_card_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq true

            @subscription.reload
            expect(@subscription).to be_alive
            expect(@subscription.cancelled_at).to be_nil
          end

          it "charges the existing card" do
            expect(@subscription).to receive(:send_restart_notifications!)
            old_card = @original_purchase.credit_card

            expect do
              Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params: existing_card_params,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform
            end.to change { @subscription.reload.purchases.successful.not_is_original_subscription_purchase.count }.by(1)

            last_purchase = @subscription.last_successful_charge

            expect(last_purchase.id).not_to eq @original_purchase.id
            expect(last_purchase.displayed_price_cents).to eq @original_tier_quarterly_price.price_cents
            expect(last_purchase.credit_card).to eq old_card
            expect(last_purchase.is_upgrade_purchase).to eq false
          end

          it "does not update the user's credit card" do
            expect(@subscription).to receive(:send_restart_notifications!)

            expect do
              expect do
                Subscription::UpdaterService.new(
                  subscription: @subscription,
                  gumroad_guid: @gumroad_guid,
                  params: existing_card_params,
                  logged_in_user: @user,
                  remote_ip: @remote_ip,
                ).perform
              end.not_to change { @subscription.reload.credit_card }
            end.not_to change { @user.reload.credit_card }
          end

          it "raises error if both subscription and user payment methods are not supported by the creator" do
            paypal_credit_card = create(:credit_card, chargeable: build(:native_paypal_chargeable), user: @user)
            @subscription.update!(credit_card: paypal_credit_card)
            @user.update!(credit_card: paypal_credit_card)

            expect(@subscription).not_to receive(:send_restart_notifications!)
            expect(@subscription).not_to receive(:resubscribe!)

            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: existing_card_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq false
            expect(result[:error_message]).to eq "There is a problem with creator's PayPal account, please try again later (your card was not charged)."
            expect(@subscription.reload).not_to be_alive
          end

          it "raises error when the subscription's stored card is unsupported even though the user's default card is supported" do
            # Future recurring charges use `Subscription#credit_card_to_charge`, which
            # prefers the subscription's own card — so a supported default card on the
            # user must not let an unsupported subscription card through the gate.
            paypal_credit_card = create(:credit_card, chargeable: build(:native_paypal_chargeable), user: @user)
            @subscription.update!(credit_card: paypal_credit_card)

            expect(@subscription).not_to receive(:send_restart_notifications!)
            expect(@subscription).not_to receive(:resubscribe!)

            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: existing_card_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq false
            expect(result[:error_message]).to eq "There is a problem with creator's PayPal account, please try again later (your card was not charged)."
            expect(@subscription.reload).not_to be_alive
          end

          it "does not raise error when neither the subscription nor the user has a stored card" do
            @subscription.update!(credit_card: nil)
            @user.update!(credit_card: nil)

            expect(@subscription).to receive(:send_restart_notifications!)

            service = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: existing_card_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            )
            allow(service).to receive(:charge_user!).and_return({ success: true })

            result = service.perform

            expect(result[:success]).to eq true
            expect(@subscription.reload).to be_alive
          end

          it "raises a non-PayPal error message when an unsupported stored card is not a PayPal card" do
            # Simulate the creator no longer supporting the stored (Stripe) card.
            allow_any_instance_of(User).to receive(:supports_card?).and_return(false)

            expect(@subscription).not_to receive(:send_restart_notifications!)
            expect(@subscription).not_to receive(:resubscribe!)

            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: existing_card_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq false
            expect(result[:error_message]).to eq "The payment method saved on this membership is no longer supported by the creator. Please use a different payment method (your card was not charged)."
            expect(@subscription.reload).not_to be_alive
          end

          it "does not send email when charge user fails" do
            travel_to(@originally_subscribed_at + 3.months)
            @subscription.update!(cancelled_at: 1.day.ago, cancelled_by_buyer: true)

            expect(@subscription).not_to receive(:send_restart_notifications!)

            service = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: existing_card_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            )

            mock_error_msg = "error message"
            expect(service).to receive(:charge_user!).and_raise(Subscription::UpdateFailed, mock_error_msg)

            result = service.perform

            expect(result[:success]).to eq false
            expect(result[:error_message]).to eq mock_error_msg
            expect(@subscription.reload).not_to be_alive
          end

          it "does not raise error if the user payment method is not supported by the creator but subscription one is" do
            expect(@subscription).to receive(:send_restart_notifications!)
            paypal_credit_card = create(:credit_card, chargeable: build(:native_paypal_chargeable), user: @user)
            @user.update!(credit_card: paypal_credit_card)

            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: existing_card_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq true
            expect(@subscription.reload).to be_alive
          end
        end

        context "using a new card" do
          let(:params) do
            {
              price_id: @quarterly_product_price.external_id,
              variants: [@original_tier.external_id],
              quantity: 1,
              perceived_price_cents: @original_tier_quarterly_price.price_cents,
              perceived_upgrade_price_cents: @original_tier_quarterly_price.price_cents,
            }.merge(StripePaymentMethodHelper.success.to_stripejs_params(prepare_future_payments: true))
          end

          it "reactivates the subscription" do
            expect(@subscription).to receive(:send_restart_notifications!)
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq true

            @subscription.reload
            expect(@subscription).to be_alive
            expect(@subscription.cancelled_at).to be_nil
          end

          it "charges the new card" do
            expect(@subscription).to receive(:send_restart_notifications!)
            old_card = @original_purchase.credit_card

            expect do
              Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform
            end.to change { @subscription.reload.purchases.successful.not_is_original_subscription_purchase.count }.by(1)

            last_purchase = @subscription.last_successful_charge

            expect(last_purchase.id).not_to eq @original_purchase.id
            expect(last_purchase.displayed_price_cents).to eq @original_tier_quarterly_price.price_cents
            expect(last_purchase.credit_card).not_to eq old_card
            expect(last_purchase.is_upgrade_purchase).to eq false
          end

          it "updates the subscription's card" do
            expect(@subscription).to receive(:send_restart_notifications!)
            old_subscription_card = @subscription.credit_card
            old_user_card = @user.credit_card

            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(@subscription.reload.credit_card).to be
            expect(@subscription.credit_card).not_to eq old_subscription_card
            expect(@user.reload.credit_card).to be
            expect(@user.credit_card).to eq old_user_card
          end

          context "when the new card requires e-mandate" do
            let(:params) do
              {
                price_id: @quarterly_product_price.external_id,
                variants: [@original_tier.external_id],
                quantity: 1,
                perceived_price_cents: @original_tier_quarterly_price.price_cents,
                perceived_upgrade_price_cents: @original_tier_quarterly_price.price_cents,
              }.merge(StripePaymentMethodHelper.success_indian_card_mandate.to_stripejs_params(prepare_future_payments: true))
            end

            it "charges the new card and returns proper SCA response" do
              expect(@subscription).not_to receive(:send_restart_notifications!)
              old_card = @original_purchase.credit_card
              PostToPingEndpointsWorker.jobs.clear

              response = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              expect(@subscription.reload.purchases.in_progress.not_is_original_subscription_purchase.count).to eq(1)
              expect(@subscription.alive?).to be true
              expect(@subscription.is_resubscription_pending_confirmation?).to be true
              expect(@subscription.credit_card.last_four_digits).to eq("0123")

              last_purchase = @subscription.purchases.last
              expect(last_purchase.id).not_to eq @original_purchase.id
              expect(last_purchase.displayed_price_cents).to eq @original_tier_quarterly_price.price_cents
              expect(last_purchase.credit_card).not_to eq old_card
              expect(last_purchase.in_progress?).to be true
              expect(last_purchase.is_upgrade_purchase).to eq false

              expect(response[:success]).to be true
              expect(response[:requires_card_action]).to be true
              expect(response[:client_secret]).to be_present
              expect(Purchase.find_by_secure_external_id(response[:purchase][:id], scope: "confirm")).to eq(last_purchase)
              expect(PostToPingEndpointsWorker.jobs.size).to eq(0)
            end
          end
        end

        context "when the price has changed" do
          it "charges the current price" do
            old_price_cents = @original_tier_quarterly_price.price_cents
            new_price_cents = old_price_cents + 500
            @original_tier_quarterly_price.update!(price_cents: new_price_cents)

            params = {
              price_id: @quarterly_product_price.external_id,
              variants: [@original_tier.external_id],
              quantity: 1,
              use_existing_card: true,
              perceived_price_cents: new_price_cents,
              perceived_upgrade_price_cents: new_price_cents,
            }

            expect do
              Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform
            end.to change { @subscription.reload.purchases.successful.not_is_original_subscription_purchase.count }.by(1)

            last_purchase = @subscription.last_successful_charge

            expect(last_purchase.id).not_to eq @original_purchase.id
            expect(last_purchase.displayed_price_cents).to eq new_price_cents
          end
        end

        context "when an earlier plan change left another original purchase unarchived" do
          let(:lowered_price_cents) { 2_99 }
          let(:stale_price_cents) { 6_49 }
          let(:lowered_price_params) do
            existing_card_params.merge(perceived_price_cents: lowered_price_cents, perceived_upgrade_price_cents: lowered_price_cents)
          end

          # The stale original has its own price so the specs show which original sets the honored rate.
          before do
            @original_tier_quarterly_price.update!(price_cents: stale_price_cents)
            @stale_original = @subscription.update_current_plan!(new_variants: [@original_tier], new_price: @quarterly_product_price)
            @original_purchase.update_flag!(:is_archived_original_subscription_purchase, false, true)
            @original_tier_quarterly_price.update!(price_cents: lowered_price_cents)
            # update_current_plan! cached the original it archived; load the subscription fresh, as a request would.
            @subscription.reload
          end

          def unarchived_originals
            @subscription.reload.purchases.is_original_subscription_purchase.not_is_archived_original_subscription_purchase.order(:id).to_a
          end

          it "restarts at the lowered price and leaves only the restarted plan unarchived",
             vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/restarting_a_membership/changing_plans/allows_upgrading_to_biyearly_recurrence_immediately" } do
            expect(unarchived_originals).to eq [@original_purchase, @stale_original]
            expect(@stale_original.displayed_price_cents).to eq stale_price_cents
            expect(@subscription.current_subscription_price_cents).to eq @original_purchase.displayed_price_cents

            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: lowered_price_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq true
            expect(@subscription.reload).to be_alive
            expect(@subscription.last_successful_charge.displayed_price_cents).to eq lowered_price_cents
            expect(unarchived_originals).to eq [@subscription.original_purchase]
            expect(@subscription.original_purchase.id).not_to be_in([@original_purchase.id, @stale_original.id])
            expect(@subscription.current_subscription_price_cents).to eq lowered_price_cents
          end

          it "keeps both earlier originals unarchived when the restart charge fails",
             vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/restarting_a_membership/using_the_existing_card/does_not_send_email_when_charge_user_fails" } do
            service = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: lowered_price_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            )
            allow(service).to receive(:charge_user!).and_raise(Subscription::UpdateFailed, "Your card was declined.")

            expect do
              expect(service.perform).to eq(success: false, error_message: "Your card was declined.")
            end.not_to change { @subscription.reload.purchases.count }

            expect(unarchived_originals).to eq [@original_purchase, @stale_original]
            expect(@subscription.current_subscription_price_cents).to eq @original_purchase.displayed_price_cents
            expect(@subscription).not_to be_alive
          end

          it "restores both earlier originals when a restart within the paid period defers the price change",
             vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/restarting_a_membership/using_the_existing_card/does_not_send_email_when_charge_user_fails" } do
            travel_to(@originally_subscribed_at + 1.month)
            @subscription.update!(cancelled_at: Time.current, deactivated_at: Time.current, cancelled_by_buyer: true)

            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: lowered_price_params.merge(perceived_upgrade_price_cents: 0),
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq true
            expect(@subscription.reload).to be_alive
            expect(unarchived_originals).to eq [@original_purchase, @stale_original]
            expect(@subscription.current_subscription_price_cents).to eq @original_purchase.displayed_price_cents
          end

          it "reindexes the other archived originals so search no longer lists them as current",
             vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/restarting_a_membership/changing_plans/allows_upgrading_to_biyearly_recurrence_immediately" } do
            index_model_records(Purchase)
            ElasticsearchIndexerWorker.jobs.clear

            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: lowered_price_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform
            expect(result[:success]).to eq true

            stale_jobs = ElasticsearchIndexerWorker.jobs.select { _1["args"].second["record_id"] == @stale_original.id }
            expect(stale_jobs.map { _1["args"] }).to include(["update", { "record_id" => @stale_original.id, "class_name" => "Purchase", "fields" => Purchase::ATTRIBUTE_TO_SEARCH_FIELDS["flags"] }])
            stale_jobs.each { ElasticsearchIndexerWorker.new.perform(*_1["args"]) }

            document = EsClient.get(index: Purchase.index_name, id: @stale_original.id).fetch("_source")
            expect(document["not_subscription_or_original_subscription_purchase"]).to eq false
            expect(document["selected_flags"]).to include("is_archived_original_subscription_purchase")
          end

          it "keeps renewing an active membership at the honored price",
             vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/restarting_a_membership/changing_plans/allows_upgrading_to_biyearly_recurrence_immediately" } do
            @subscription.update!(cancelled_at: nil, cancelled_by_buyer: false)

            renewal = @subscription.charge!

            expect(renewal.displayed_price_cents).to eq @original_purchase.displayed_price_cents
            expect(renewal.displayed_price_cents).not_to eq stale_price_cents
            expect(renewal.displayed_price_cents).not_to eq lowered_price_cents
            expect(unarchived_originals).to eq [@original_purchase, @stale_original]
          end
        end

        context "changing plans" do
          it "allows downgrading recurrence immediately" do
            expect do
              params = downgrade_recurrence_params.merge(perceived_upgrade_price_cents: downgrade_recurrence_params[:perceived_price_cents])
              result = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              expect(result[:success]).to eq true
              expect(result[:success_message]).to eq "Membership restarted"

              updated_purchase = @subscription.reload.original_purchase
              expect(updated_purchase.id).not_to eq @original_purchase.id
              expect(updated_purchase.price_cents).to eq @original_tier_monthly_price.price_cents
            end.not_to change { SubscriptionPlanChange.count }
          end

          it "allows upgrading recurrence immediately" do
            params = upgrade_recurrence_params.merge(perceived_upgrade_price_cents: upgrade_recurrence_params[:perceived_price_cents])
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq true
            expect(result[:success_message]).to eq "Membership restarted"

            updated_purchase = @subscription.reload.original_purchase
            expect(updated_purchase.id).not_to eq @original_purchase.id
            expect(updated_purchase.price_cents).to eq @original_tier_yearly_price.price_cents
          end

          it "allows downgrading tier immediately" do
            expect do
              params = downgrade_tier_params.merge(perceived_upgrade_price_cents: downgrade_tier_params[:perceived_price_cents])
              result = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              expect(result[:success]).to eq true
              expect(result[:success_message]).to eq "Membership restarted"

              updated_purchase = @subscription.reload.original_purchase
              expect(updated_purchase.id).not_to eq @original_purchase.id
              expect(updated_purchase.variant_attributes).to eq [@lower_tier]
              expect(updated_purchase.price_cents).to eq @lower_tier_quarterly_price.price_cents
            end.not_to change { SubscriptionPlanChange.count }
          end

          it "allows upgrading tier immediately" do
            params = upgrade_tier_params.merge(perceived_upgrade_price_cents: upgrade_tier_params[:perceived_price_cents])
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq true
            expect(result[:success_message]).to eq "Membership restarted"

            updated_purchase = @subscription.reload.original_purchase
            expect(updated_purchase.id).not_to eq @original_purchase.id
            expect(updated_purchase.variant_attributes).to eq [@new_tier]
            expect(updated_purchase.price_cents).to eq @new_tier_quarterly_price.price_cents
          end

          it "allows upgrading tier immediately when card on record requires an e-mandate" do
            indian_cc = create(:credit_card, user: @user, chargeable: create(:chargeable, card: StripePaymentMethodHelper.success_indian_card_mandate))
            @subscription.credit_card = indian_cc
            @subscription.save!

            params = upgrade_tier_params.merge(perceived_upgrade_price_cents: upgrade_tier_params[:perceived_price_cents])
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq true
            expect(result[:requires_card_action]).to be true

            updated_purchase = @subscription.reload.original_purchase
            expect(updated_purchase.id).not_to eq @original_purchase.id
            expect(updated_purchase.variant_attributes).to eq [@new_tier]
            expect(updated_purchase.price_cents).to eq @new_tier_quarterly_price.price_cents
          end
        end

        describe "changing quantity" do
          before do
            setup_subscription(quantity: 2)
          end

          context "when increasing quantity" do
            it "immediately updates the purchase and charges the user" do
              travel_to(@originally_subscribed_at + 1.day)
              result = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params: same_plan_params.merge({ quantity: 3, perceived_price_cents: 1797, perceived_upgrade_price_cents: 625 }),
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform
              expect(result[:success]).to eq(true)

              last_purchase = @subscription.last_successful_charge
              expect(last_purchase.id).not_to eq @original_purchase.id
              expect(last_purchase.displayed_price_cents).to eq 625
              original_purchase = @subscription.original_purchase
              expect(original_purchase.displayed_price_cents).to eq 1797
              expect(original_purchase.quantity).to eq 3
            end
          end

          context "when decreasing quantity" do
            it "creates a plan change and does not charge the user" do
              travel_to(@originally_subscribed_at + 1.day)
              result = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params: same_plan_params.merge({ quantity: 1, perceived_price_cents: 599, perceived_upgrade_price_cents: 0 }),
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform
              expect(result[:success]).to eq(true)

              plan_change = @subscription.subscription_plan_changes.first
              expect(plan_change.quantity).to eq(1)
              expect(plan_change.perceived_price_cents).to eq 599
            end
          end
        end

        context "when the membership was cancelled by the creator" do
          it "blocks restarting with the existing card and surfaces the product checkout URL alongside a plain text message" do
            @subscription.update!(cancelled_by_buyer: false)

            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: existing_card_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq false
            expect(result[:error_message]).to eq "This membership was cancelled by the creator. To continue, please subscribe again from the product page."
            expect(result[:error_message]).not_to include("<")
            expect(result[:restart_at_checkout_url]).to eq @product.long_url
            expect(@subscription.reload).not_to be_alive
          end

          it "allows restart-at-checkout to proceed past the seller-cancelled guard when a new payment method is being attached" do
            @subscription.update!(cancelled_by_buyer: false)
            allow(CardParamsHelper).to receive(:build_chargeable).and_return(nil)

            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: existing_card_params.merge(use_existing_card: false, paypal_order_id: "PAYID-TEST"),
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq false
            expect(result[:error_message]).not_to include("This membership was cancelled by the creator.")
            expect(result[:error_message]).to include("couldn't charge")
          end
        end

        context "when the product is deleted" do
          it "does not allow restarting the membership" do
            @product.mark_deleted!

            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: existing_card_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq false
            expect(result[:error_message]).to eq "This product is no longer available, so this membership can't be restarted."
            expect(@subscription.reload).not_to be_alive
          end

          it "blocks restart even when a new payment method is being attached" do
            @product.mark_deleted!

            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: existing_card_params.merge(use_existing_card: false, paypal_order_id: "PAYID-TEST"),
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq false
            expect(result[:error_message]).to eq "This product is no longer available, so this membership can't be restarted."
          end
        end
      end

      describe "updating card after charge failure but before cancellation" do
        before do
          travel_to(@originally_subscribed_at + @subscription.period + 1.minute)
        end

        it "updates the card and charges the user" do
          old_card = @original_purchase.credit_card
          old_subscription_card = @subscription.credit_card
          old_user_card = @user.credit_card

          params = {
            price_id: @quarterly_product_price.external_id,
            variants: [@original_tier.external_id],
            quantity: 1,
            perceived_price_cents: @original_tier_quarterly_price.price_cents,
            perceived_upgrade_price_cents: @original_tier_quarterly_price.price_cents,
          }.merge(StripePaymentMethodHelper.success.to_stripejs_params(prepare_future_payments: true))

          expect do
            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform
          end.to change { @subscription.reload.purchases.successful.not_is_original_subscription_purchase.count }.by(1)

          last_purchase = @subscription.last_successful_charge
          expect(last_purchase.id).not_to eq @original_purchase.id
          expect(last_purchase.displayed_price_cents).to eq @original_tier_quarterly_price.price_cents
          expect(last_purchase.credit_card).not_to eq old_card
          expect(last_purchase.is_upgrade_purchase).to eq false

          expect(@subscription.reload.credit_card).to be
          expect(@subscription.credit_card).not_to eq old_subscription_card
          expect(@user.reload.credit_card).to be
          expect(@user.credit_card).to eq old_user_card
        end

        it "applies any plan changes immediately" do
          expect do
            params = downgrade_recurrence_params.merge(perceived_upgrade_price_cents: downgrade_recurrence_params[:perceived_price_cents]).merge(StripePaymentMethodHelper.success.to_stripejs_params(prepare_future_payments: true))
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq true
            expect(result[:success_message]).to eq "Your membership has been updated."

            updated_purchase = @subscription.reload.original_purchase
            expect(updated_purchase.id).not_to eq @original_purchase.id
            expect(updated_purchase.price_cents).to eq @original_tier_monthly_price.price_cents
          end.not_to change { SubscriptionPlanChange.count }
        end

        it "updates the card and charges the user correctly if seller has a connected Stripe account" do
          old_card = @original_purchase.credit_card
          old_subscription_card = @subscription.credit_card
          old_user_card = @user.credit_card

          stripe_connect_account = create(:merchant_account_stripe_connect, user: @subscription.link.user)
          @subscription.link.user.update_attribute(:check_merchant_account_is_linked, true)

          params = {
            price_id: @quarterly_product_price.external_id,
            variants: [@original_tier.external_id],
            quantity: 1,
            perceived_price_cents: @original_tier_quarterly_price.price_cents,
            perceived_upgrade_price_cents: @original_tier_quarterly_price.price_cents,
          }.merge(StripePaymentMethodHelper.success.to_stripejs_params(prepare_future_payments: true))

          expect do
            expect do
              Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
                ).perform
            end.to change { @subscription.reload.purchases.successful.not_is_original_subscription_purchase.count }.by(1)
          end.to change { CreditCard.count }.by(1)

          last_purchase = @subscription.last_successful_charge
          expect(last_purchase.id).not_to eq @original_purchase.id
          expect(last_purchase.displayed_price_cents).to eq @original_tier_quarterly_price.price_cents
          expect(last_purchase.credit_card).not_to eq old_card
          expect(last_purchase.merchant_account).to eq stripe_connect_account
          expect(last_purchase.is_upgrade_purchase).to eq false

          expect(@subscription.reload.credit_card).to be
          expect(@subscription.credit_card).not_to eq old_subscription_card
          expect(@user.reload.credit_card).to be
          expect(@user.credit_card).to eq old_user_card
        end

        context "when the new card requires e-mandate" do
          let(:params) do
            {
              price_id: @quarterly_product_price.external_id,
              variants: [@original_tier.external_id],
              quantity: 1,
              perceived_price_cents: @original_tier_quarterly_price.price_cents,
              perceived_upgrade_price_cents: @original_tier_quarterly_price.price_cents,
            }.merge(StripePaymentMethodHelper.success_indian_card_mandate.to_stripejs_params(prepare_future_payments: true))
          end

          it "updates and charges the new card and returns proper SCA response" do
            old_card = @original_purchase.credit_card
            PostToPingEndpointsWorker.jobs.clear

            response = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(@subscription.reload.purchases.in_progress.not_is_original_subscription_purchase.count).to eq(1)
            expect(@subscription.credit_card.last_four_digits).to eq("0123")

            last_purchase = @subscription.purchases.last
            expect(last_purchase.id).not_to eq @original_purchase.id
            expect(last_purchase.displayed_price_cents).to eq @original_tier_quarterly_price.price_cents
            expect(last_purchase.credit_card).not_to eq old_card
            expect(last_purchase.credit_card.last_four_digits).to eq("0123")
            expect(last_purchase.in_progress?).to be true
            expect(last_purchase.is_upgrade_purchase?).to eq false

            expect(response[:success]).to be true
            expect(response[:requires_card_action]).to be true
            expect(response[:client_secret]).to be_present
            expect(Purchase.find_by_secure_external_id(response[:purchase][:id], scope: "confirm")).to eq(last_purchase)
            expect(PostToPingEndpointsWorker.jobs.size).to eq(0)
          end
        end
      end

      context "changing the price on a PWYW tier" do
        before :each do
          travel_back
          setup_subscription(pwyw: true) # @original_purchase price is now $6.99
          travel_to(@originally_subscribed_at + 1.month)

          @params = {
            price_id: @quarterly_product_price.external_id,
            variants: [@original_tier.external_id],
            use_existing_card: true,
          }
        end

        context "to a price that is higher" do
          it "charges the user the difference and creates a new 'original' purchase with the new price" do
            params = @params.merge(
              price_range: 7_99,
              perceived_price_cents: 7_99,
              perceived_upgrade_price_cents: 3_38,
            )

            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq true

            updated_purchase = @subscription.reload.original_purchase
            expect(updated_purchase.id).not_to eq @original_purchase.id
            expect(updated_purchase.displayed_price_cents).to eq 7_99
            expect(updated_purchase.purchase_state).to eq "not_charged"
            expect(@original_purchase.reload.is_archived_original_subscription_purchase).to eq true

            upgrade_purchase = @subscription.purchases.last
            expect(upgrade_purchase.id).not_to eq @original_purchase.id
            expect(upgrade_purchase.is_upgrade_purchase).to eq true
            expect(upgrade_purchase.total_transaction_cents).to eq 3_38
            expect(upgrade_purchase.displayed_price_cents).to eq 3_38
            expect(upgrade_purchase.price_cents).to eq 3_38
            expect(upgrade_purchase.total_transaction_cents).to eq 3_38
            expect(upgrade_purchase.fee_cents).to eq 124
          end

          context "when the card requires e-mandate" do
            before do
              indian_cc = create(:credit_card, user: @user, chargeable: create(:chargeable, card: StripePaymentMethodHelper.success_indian_card_mandate))
              @subscription.credit_card = indian_cc
              @subscription.save!
            end

            it "charges the difference and returns proper SCA response" do
              params = @params.merge(
                price_range: 7_99,
                perceived_price_cents: 7_99,
                perceived_upgrade_price_cents: 3_38,
              )
              PostToPingEndpointsWorker.jobs.clear

              response = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              expect(@subscription.reload.purchases.in_progress.not_is_original_subscription_purchase.count).to eq(1)
              expect(@subscription.credit_card.last_four_digits).to eq("0123")

              updated_purchase = @subscription.reload.original_purchase
              expect(updated_purchase.id).not_to eq @original_purchase.id
              expect(updated_purchase.displayed_price_cents).to eq 7_99
              expect(updated_purchase.purchase_state).to eq "not_charged"
              expect(@original_purchase.reload.is_archived_original_subscription_purchase).to eq true

              upgrade_purchase = @subscription.purchases.last
              expect(upgrade_purchase.id).not_to eq @original_purchase.id
              expect(upgrade_purchase.is_upgrade_purchase).to eq true
              expect(upgrade_purchase.total_transaction_cents).to eq 3_38
              expect(upgrade_purchase.displayed_price_cents).to eq 3_38
              expect(upgrade_purchase.price_cents).to eq 3_38
              expect(upgrade_purchase.total_transaction_cents).to eq 3_38
              expect(upgrade_purchase.fee_cents).to eq 124

              expect(response[:success]).to be true
              expect(response[:requires_card_action]).to be true
              expect(response[:client_secret]).to be_present
              expect(Purchase.find_by_secure_external_id(response[:purchase][:id], scope: "confirm")).to eq(@subscription.purchases.in_progress.last)
              expect(PostToPingEndpointsWorker.jobs.size).to eq(0)
            end

            it "pauses renewal while a paid plan change waits for card confirmation",
               vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/changing_the_price_on_a_PWYW_tier/to_a_price_that_is_higher/when_the_card_requires_e-mandate/charges_the_difference_and_returns_proper_SCA_response" } do
              Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
              mandate = Stripe::Mandate.construct_from(
                id: "mandate_old_terms",
                status: "active",
                payment_method: @subscription.credit_card.processor_payment_method_id
              )
              @subscription.update!(stripe_mandate_id: mandate.id)
              allow(ChargeProcessor).to receive(:get_mandate).and_return(mandate)
              params = @params.merge(
                price_range: 7_99,
                perceived_price_cents: 7_99,
                perceived_upgrade_price_cents: 3_38,
              )
              expect(CustomerLowPriorityMailer).not_to receive(:subscription_indian_card_mandate_invalid)

              response = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              expect(response).to include(success: true, requires_card_action: true)
              expect(@subscription.reload.original_purchase).not_to eq(@original_purchase)
              expect(@subscription).to be_renewal_disabled_due_to_indian_card_mandate
              expect(@subscription).to be_indian_card_mandate_requires_reauthorization
              expect(@subscription.purchases.is_upgrade_purchase.in_progress).to exist
            ensure
              Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
            end

            it "pauses renewal after a changed-terms charge succeeds without card action",
               vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/changing_the_price_on_a_PWYW_tier/to_a_price_that_is_higher/when_the_card_requires_e-mandate/charges_the_difference_and_returns_proper_SCA_response" } do
              Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
              @subscription.update!(stripe_mandate_id: "mandate_old_terms")
              params = @params.merge(
                price_range: 7_99,
                perceived_price_cents: 7_99,
                perceived_upgrade_price_cents: 3_38,
              )
              service = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              )
              allow(service).to receive(:charge_user!).and_return(success: true)
              expect(CustomerLowPriorityMailer).not_to receive(:subscription_indian_card_mandate_invalid)

              response = service.perform

              expect(response).to eq(success: true)
              expect(@subscription.reload).to be_renewal_disabled_due_to_indian_card_mandate
              expect(@subscription).to be_indian_card_mandate_requires_reauthorization
              expect(@subscription.stripe_mandate_id).to eq("mandate_old_terms")
            ensure
              Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
            end
          end
        end

        context "to a price that is lower" do
          it "records that the plan should be changed and does not charge the user" do
            params = @params.merge(
              price_range: 5_99,
              perceived_price_cents: 5_99,
              perceived_upgrade_price_cents: 0,
            )

            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq true
            expect(@original_purchase.errors.full_messages).to be_empty

            plan_change = @subscription.subscription_plan_changes.first
            expect(plan_change.tier).to eq @original_tier
            expect(plan_change.recurrence).to eq "quarterly"
            expect(plan_change.deleted_at).to be_nil
            expect(plan_change.perceived_price_cents).to eq 5_99

            updated_purchase = @subscription.reload.original_purchase
            expect(updated_purchase.id).to eq @original_purchase.id
            expect(@original_purchase.reload.is_archived_original_subscription_purchase).to eq false
            expect(@original_purchase.variant_attributes).to eq [@original_tier]
            expect(@original_purchase.displayed_price_cents).to eq 6_99
            expect(@subscription.last_payment_option.price).to eq @quarterly_product_price

            expect(@subscription.reload.purchases.count).to eq 1
          end
        end
      end

      describe "switching to a PWYW tier" do
        before :each do
          @new_tier.update!(customizable_price: true)
        end

        context "when the price is above the suggested price" do
          let(:params) do
            {
              price_id: @yearly_product_price.external_id,
              variants: [@new_tier.external_id],
              price_range: 20_01,
              use_existing_card: true,
              perceived_price_cents: 20_01,
              perceived_upgrade_price_cents: 16_06,
            }
          end

          it "creates a new 'original' purchase with the new variant and price, including perceived_price_cents" do
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq true
            expect(result[:success_message]).to eq "Your membership has been updated."

            updated_purchase = @subscription.reload.original_purchase
            expect(updated_purchase.id).not_to eq @original_purchase.id
            expect(updated_purchase.variant_attributes).to eq [@new_tier]
            expect(updated_purchase.displayed_price_cents).to eq 20_01
            expect(updated_purchase.perceived_price_cents).to eq 20_01
            expect(updated_purchase.purchase_state).to eq "not_charged"
            expect(@subscription.last_payment_option.price).to eq @yearly_product_price
            expect(@original_purchase.reload.is_archived_original_subscription_purchase).to eq true
          end

          it "charges the pro-rated rate for the new variant for the remainder of the period" do
            expect do
              Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform
            end.to change { @subscription.reload.purchases.successful.not_is_original_subscription_purchase.count }.by(1)

            upgrade_purchase = @subscription.purchases.last

            # The original purchase was 1 month ago, for a quarterly membership.
            # Expected cost should be quarterly price for new tier - 2/3 of
            # quarterly price for old tier:
            # $20.01 - ($5.99 * 0.67) = $20.01 - $3.94 = $16.06
            expect(upgrade_purchase.is_upgrade_purchase).to eq true
            expect(upgrade_purchase.total_transaction_cents).to eq 16_06
            expect(upgrade_purchase.displayed_price_cents).to eq 16_06
            expect(upgrade_purchase.price_cents).to eq 16_06
            expect(upgrade_purchase.total_transaction_cents).to eq 16_06
            expect(upgrade_purchase.fee_cents).to eq 287
          end
        end

        context "when the price is below the suggested price" do
          let(:params) do
            {
              price_id: @monthly_product_price.external_id,
              variants: [@new_tier.external_id],
              price_range: 5_01,
              use_existing_card: true,
              perceived_price_cents: 5_01,
              perceived_upgrade_price_cents: 0,
            }
          end

          it "does not change the variant or price immediately" do
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq true
            expect(@original_purchase.errors.full_messages).to be_empty

            updated_purchase = @subscription.reload.original_purchase
            expect(updated_purchase.id).to eq @original_purchase.id

            @original_purchase.reload
            expect(@original_purchase.variant_attributes).to eq [@original_tier]
            expect(@original_purchase.displayed_price_cents).to eq @original_tier_quarterly_price.price_cents
            expect(@subscription.last_payment_option.price).to eq @quarterly_product_price
          end

          it "does not charge the user" do
            expect do
              Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform
            end.not_to change { @subscription.reload.purchases.not_is_original_subscription_purchase.count }
          end

          it "records that the plan should be changed at the end of the next billing period" do
            expect do
              Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform
            end.to change { @subscription.reload.subscription_plan_changes.count }.by(1)

            plan_change = @subscription.subscription_plan_changes.first
            expect(plan_change.tier).to eq @new_tier
            expect(plan_change.recurrence).to eq "monthly"
            expect(plan_change.deleted_at).to be_nil
            expect(plan_change.perceived_price_cents).to eq 5_01
          end
        end
      end

      describe "updating during a free trial" do
        let(:free_trial) { true }

        before do
          # don't enqueue sale notification for the upgrade purchase to facilitate testing
          allow_any_instance_of(Purchase).to receive(:send_notification_webhook)

          travel_to(@subscription.free_trial_ends_at - 1.day)
        end

        context "upgrading" do
          it "upgrades the user immediately and does not charge them" do
            expect(ChargeProcessor).not_to receive(:create_payment_intent_or_charge!)

            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: upgrade_tier_params.merge(perceived_upgrade_price_cents: 0),
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            updated_purchase = @subscription.reload.original_purchase
            expect(updated_purchase.id).not_to eq @original_purchase.id
            expect(updated_purchase.is_free_trial_purchase).to eq true
            expect(updated_purchase.purchase_state).to eq "not_charged"
            expect(updated_purchase.variant_attributes).to eq [@new_tier]
            expect(updated_purchase.displayed_price_cents).to eq 10_50
          end

          it "sends a subscription_updated notification" do
            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: upgrade_tier_params.merge(perceived_upgrade_price_cents: 0),
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            new_original_purchase = @subscription.reload.original_purchase
            params = {
              type: "upgrade",
              effective_as_of: new_original_purchase.created_at.as_json,
              old_plan: {
                tier: { id: @original_tier.external_id, name: @original_tier.reload.name },
                recurrence: "quarterly",
                price_cents: @original_purchase.displayed_price_cents,
                quantity: 1,
              },
              new_plan: {
                tier: { id: @new_tier.external_id, name: @new_tier.name },
                recurrence: "quarterly",
                price_cents: @new_tier_quarterly_price.price_cents,
                quantity: 1,
              },
            }

            expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(nil, nil, ResourceSubscription::SUBSCRIPTION_UPDATED_RESOURCE_NAME, @subscription.id, params)
          end

          it "requires a new Indian card mandate when the free-trial plan changes its terms",
             vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/updating_during_a_free_trial/upgrading/upgrades_the_user_immediately_and_does_not_charge_them" } do
            @credit_card.update!(card_country: Compliance::Countries::IND.alpha2)
            allow(@subscription).to receive(:india_card_mandate_reliability_enabled?).and_return(true)
            allow(@subscription).to receive(:indian_card_mandate_terms).and_return(
              { amount: 6_00, currency: Currency::USD, interval: "month", interval_count: 3 },
              { amount: 10_50, currency: Currency::USD, interval: "month", interval_count: 3 }
            )

            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: upgrade_tier_params.merge(perceived_upgrade_price_cents: 0),
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to be(true)
            expect(@subscription.reload).to be_renewal_disabled_due_to_indian_card_mandate
            expect(@subscription).to be_indian_card_mandate_requires_reauthorization
          end
        end

        context "downgrade" do
          it "downgrades the user immediately and does not charge them" do
            expect do
              Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params: downgrade_tier_params.merge(perceived_upgrade_price_cents: 0),
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              updated_purchase = @subscription.reload.original_purchase
              expect(updated_purchase.id).not_to eq @original_purchase.id
              expect(updated_purchase.is_free_trial_purchase).to eq true
              expect(updated_purchase.purchase_state).to eq "not_charged"
              expect(updated_purchase.variant_attributes).to eq [@lower_tier]
              expect(updated_purchase.displayed_price_cents).to eq 4_00
            end.not_to change { SubscriptionPlanChange.count }
          end

          it "sends a subscription_udpated notification with the correct effective time" do
            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: downgrade_tier_params.merge(perceived_upgrade_price_cents: 0),
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            new_original_purchase = @subscription.reload.original_purchase
            params = {
              type: "downgrade",
              effective_as_of: new_original_purchase.created_at.as_json, # different from downgrading when not in free trial
              old_plan: {
                tier: { id: @original_tier.external_id, name: @original_tier.reload.name },
                recurrence: "quarterly",
                price_cents: @original_purchase.displayed_price_cents,
                quantity: 1,
              },
              new_plan: {
                tier: { id: @lower_tier.external_id, name: @lower_tier.name },
                recurrence: "quarterly",
                price_cents: @lower_tier_quarterly_price.price_cents,
                quantity: 1,
              },
            }

            expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(nil, nil, ResourceSubscription::SUBSCRIPTION_UPDATED_RESOURCE_NAME, @subscription.id, params)
          end
        end
      end

      describe "setting contact info" do
        it "sets the contact info on the original purchase" do
          result = Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: update_contact_info_params,
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          expect(result[:success]).to eq true

          @original_purchase.reload
          expect(@original_purchase.email).to eq email
          expect(@original_purchase.full_name).to eq "Jane Gumroad"
          expect(@original_purchase.street_address).to eq "100 Main St"
          expect(@original_purchase.city).to eq "San Francisco"
          expect(@original_purchase.state).to eq "CA"
          expect(@original_purchase.zip_code).to eq "12345"
          expect(@original_purchase.country).to eq "United States"
        end

        it "keeps the saved country when contact info has no country" do
          @original_purchase.update!(country: "Germany")

          result = Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: same_plan_params.merge(contact_info: { email: }),
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          expect(result[:success]).to eq true
          @original_purchase.reload
          expect(@original_purchase.email).to eq email
          expect(@original_purchase.country).to eq "Germany"
        end

        it "compares saved-card mandate terms from the stored billing address",
           vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/setting_contact_info/sets_the_contact_info_on_the_original_purchase" } do
          @credit_card.update!(card_country: Compliance::Countries::IND.alpha2)
          @original_purchase.update!(country: "United States", state: "CA", zip_code: "94107")
          Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
          previous_terms = { amount: 10_00, currency: Currency::USD, interval: "month", interval_count: 3 }
          updated_terms = previous_terms.merge(amount: 10_75)
          expect(@subscription).to receive(:indian_card_mandate_terms).with(
            billing_info: hash_including("country" => "United States", "state" => "CA", "zip_code" => "94107"),
            authenticated_offer_code_buyer: @user
          ).ordered.and_return(previous_terms)
          expect(@subscription).to receive(:indian_card_mandate_terms).with(
            billing_info: hash_including(country: "United States", state: "NY", zip_code: "10001"),
            authenticated_offer_code_buyer: @user
          ).ordered.and_return(updated_terms)
          params = update_contact_info_params.deep_merge(
            contact_info: { state: "NY", zip_code: "10001" }
          )

          result = described_class.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params:,
            logged_in_user: @user,
            remote_ip: @remote_ip
          ).perform

          expect(result[:success]).to be(true)
          expect(@subscription.reload).to be_renewal_disabled_due_to_indian_card_mandate
        ensure
          Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
        end

        context "also updating plan" do
          it "sets the contact info on the new 'original' purchase as well" do
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: update_contact_info_params.merge(
                price_id: @yearly_product_price.external_id,
                perceived_price_cents: @original_tier_yearly_price.price_cents,
                perceived_upgrade_price_cents: @original_tier_yearly_upgrade_cost_after_one_month,
              ),
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq true

            updated_purchase = @subscription.reload.original_purchase
            expect(updated_purchase.email).to eq email
            expect(updated_purchase.full_name).to eq "Jane Gumroad"
            expect(updated_purchase.street_address).to eq "100 Main St"
            expect(updated_purchase.city).to eq "San Francisco"
            expect(updated_purchase.state).to eq "CA"
            expect(updated_purchase.zip_code).to eq "12345"
            expect(updated_purchase.country).to eq "United States"
          end
        end
      end

      describe "updating pending plan changes" do
        let!(:plan_change) do
          create(:subscription_plan_change, subscription: @subscription)
        end

        context "when the plan has not changed" do
          it "does not delete pending plan changes" do
            params = {
              price_id: @quarterly_product_price.external_id,
              variants: [@original_tier.external_id],
              use_existing_card: true,
              perceived_price_cents: @original_tier_quarterly_price.price_cents,
              perceived_upgrade_price_cents: 0,
            }

            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(plan_change.reload).not_to be_deleted
          end
        end

        context "when upgrading" do
          it "deletes pending plan changes" do
            create(:subscription_plan_change, subscription: @subscription)

            params = {
              price_id: @yearly_product_price.external_id,
              variants: [@original_tier.external_id],
              use_existing_card: true,
              perceived_price_cents: @original_tier_yearly_price.price_cents,
              perceived_upgrade_price_cents: @original_tier_yearly_upgrade_cost_after_one_month,
            }

            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(plan_change.reload).to be_deleted
          end
        end

        context "when downgrading" do
          let(:params) do
            {
              price_id: @monthly_product_price.external_id,
              variants: [@new_tier.external_id],
              use_existing_card: true,
              perceived_price_cents: 5_00,
              perceived_upgrade_price_cents: 0,
            }
          end

          it "creates a new plan change" do
            expect do
              Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              new_plan_change = @subscription.reload.subscription_plan_changes.alive.first
              expect(new_plan_change.tier).to eq @new_tier
              expect(new_plan_change.recurrence).to eq "monthly"
              expect(new_plan_change.perceived_price_cents).to eq 5_00
            end.to change { @subscription.reload.subscription_plan_changes.count }.by(1)
          end

          it "deletes existing plan changes" do
            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(plan_change.reload).to be_deleted
          end
        end
      end

      describe "purchase with a license" do
        let!(:license) { create(:license, purchase: @original_purchase) }

        context "when upgrading" do
          it "associates the license with the new subscription if updating succeeds" do
            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: upgrade_tier_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            updated_purchase = @subscription.reload.original_purchase
            expect(license.reload.purchase_id).to eq updated_purchase.id
          end
        end

        context "when downgrading" do
          it "does not modify the license" do
            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: downgrade_recurrence_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(license.reload.purchase_id).to eq @original_purchase.id
          end
        end

        context "when not changing plan" do
          it "does not modify the license" do
            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: same_plan_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(license.reload.purchase_id).to eq @original_purchase.id
          end
        end
      end

      describe "purchase with sent emails" do
        before do
          installment = create(:installment, link: @product, seller: @product.user, published_at: Time.current)
          @email_info = create(:creator_contacting_customers_email_info, installment:, purchase: @original_purchase)
        end

        context "when upgrading" do
          it "associates the email infos with the new subscription if updating succeeds" do
            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: upgrade_tier_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            updated_purchase = @subscription.reload.original_purchase
            expect(@email_info.reload.purchase_id).to eq updated_purchase.id
          end
        end

        context "when downgrading" do
          it "does not modify the email infos" do
            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: downgrade_recurrence_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(@email_info.reload.purchase_id).to eq @original_purchase.id
          end

          it "restores the comments with the original_purchase" do
            comment1 = create(:comment, purchase: @original_purchase)
            comment2 = create(:comment)
            comment3 = create(:comment, purchase: @original_purchase)

            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: downgrade_recurrence_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(comment1.reload.purchase_id).to eq(@original_purchase.id)
            expect(comment2.reload.purchase_id).to be_nil
            expect(comment3.reload.purchase_id).to eq(@original_purchase.id)
          end
        end

        context "when not changing plan" do
          it "does not modify the email infos" do
            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: same_plan_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(@email_info.reload.purchase_id).to eq @original_purchase.id
          end
        end
      end

      describe "membership has files" do
        it "creates a URL redirect for the new original purchase if upgrading" do
          travel_back
          setup_subscription(with_product_files: true)
          travel_to(@originally_subscribed_at + 1.month)

          Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: upgrade_tier_params,
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          updated_purchase = @subscription.reload.original_purchase
          expect(updated_purchase.url_redirect).not_to be_nil
        end
      end

      describe "updating when price has increased since subscribing" do
        before :each do
          @original_price = @original_tier_quarterly_price.price_cents
          @original_tier_quarterly_price.update!(price_cents: @original_price + 500)
        end

        context "not changing plan" do
          it "does not charge the user" do
            expect do
              result = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params: same_plan_params,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              expect(result[:success]).to eq true

              updated_purchase = @subscription.reload.original_purchase
              expect(updated_purchase.id).to eq @original_purchase.id
              expect(updated_purchase.displayed_price_cents).to eq @original_price
            end.not_to change { Purchase.count }
          end
        end

        context "upgrading" do
          it "uses the preexisting subscription price to determine amount owed" do
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: upgrade_tier_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq true

            upgrade_purchase = @subscription.reload.purchases.is_upgrade_purchase.last

            expect(upgrade_purchase.displayed_price_cents).to eq @new_tier_quarterly_upgrade_cost_after_one_month
          end
        end

        context "and subscription has no tier associated" do
          before :each do
            @original_purchase.variant_attributes = []
          end

          context "not changing plan" do
            it "does not charge the user" do
              expect do
                result = Subscription::UpdaterService.new(
                  subscription: @subscription,
                  gumroad_guid: @gumroad_guid,
                  params: same_plan_params,
                  logged_in_user: @user,
                  remote_ip: @remote_ip,
                ).perform

                expect(result[:success]).to eq true

                updated_purchase = @subscription.reload.original_purchase
                expect(updated_purchase.id).to eq @original_purchase.id
                expect(updated_purchase.displayed_price_cents).to eq @original_price
              end.not_to change { Purchase.count }
            end
          end

          context "upgrading" do
            it "uses the preexisting subscription price to determine amount owed" do
              result = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params: upgrade_tier_params,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              expect(result[:success]).to eq true

              upgrade_purchase = @subscription.reload.purchases.is_upgrade_purchase.last

              expect(upgrade_purchase.displayed_price_cents).to eq @new_tier_quarterly_upgrade_cost_after_one_month
            end
          end
        end
      end

      describe "updating when price has decreased since subscribing" do
        before :each do
          @original_price = @original_tier_quarterly_price.price_cents
          @original_tier_quarterly_price.update!(price_cents: @original_price - 200)
        end

        context "not changing plan" do
          it "does not charge the user or record a plan change" do
            expect do
              result = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params: same_plan_params,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              expect(result[:success]).to eq true

              updated_purchase = @subscription.reload.original_purchase
              expect(updated_purchase.id).to eq @original_purchase.id
              expect(updated_purchase.displayed_price_cents).to eq @original_price
              expect(@subscription.subscription_plan_changes.count).to eq 0
            end.not_to change { Purchase.count }
          end
        end

        context "upgrading" do
          it "uses the preexisting subscription price to determine amount owed" do
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: upgrade_tier_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq true

            upgrade_purchase = @subscription.reload.purchases.is_upgrade_purchase.last

            expect(upgrade_purchase.displayed_price_cents).to eq @new_tier_quarterly_upgrade_cost_after_one_month
          end
        end

        context "and subscription has no tier associated" do
          before :each do
            @original_purchase.variant_attributes = []
          end

          context "not changing plan" do
            it "does not charge the user or record a plan change" do
              expect do
                result = Subscription::UpdaterService.new(
                  subscription: @subscription,
                  gumroad_guid: @gumroad_guid,
                  params: same_plan_params,
                  logged_in_user: @user,
                  remote_ip: @remote_ip,
                ).perform

                expect(result[:success]).to eq true

                updated_purchase = @subscription.reload.original_purchase
                expect(updated_purchase.id).to eq @original_purchase.id
                expect(updated_purchase.displayed_price_cents).to eq @original_price
                expect(@subscription.subscription_plan_changes.count).to eq 0
              end.not_to change { Purchase.count }
            end
          end

          context "upgrading" do
            it "uses the preexisting subscription price to determine amount owed" do
              result = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params: upgrade_tier_params,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              expect(result[:success]).to eq true

              upgrade_purchase = @subscription.reload.purchases.is_upgrade_purchase.last

              expect(upgrade_purchase.displayed_price_cents).to eq @new_tier_quarterly_upgrade_cost_after_one_month
            end
          end
        end
      end

      describe "updating a test subscription" do
        context "upgrading" do
          it "marks both the upgrade purchase and new original purchase as 'test_successful'" do
            @product.update!(user: @user)
            @subscription.update!(is_test_subscription: true)
            @original_purchase.update!(purchase_state: "test_successful", seller: @user)

            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: upgrade_tier_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            updated_purchase = @subscription.reload.original_purchase
            upgrade_purchase = @subscription.purchases.last

            expect(updated_purchase.id).not_to eq @original_purchase.id
            expect(updated_purchase.purchase_state).to eq "test_successful"
            expect(upgrade_purchase.purchase_state).to eq "test_successful"
          end
        end
      end

      describe "updating a subscription with fixed duration" do
        before do
          @subscription.update!(charge_occurrence_count: 4)
        end

        it "allows updating credit card" do
          result = Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: update_card_params,
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          expect(result[:success]).to eq true
          @subscription.reload
          @user.reload
          expect(@subscription.credit_card).to be
          expect(@subscription.credit_card).not_to eq @credit_card
          expect(@user.credit_card).to be
          expect(@user.credit_card).to eq @credit_card
        end

        it "allows updating contact info" do
          result = Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: update_contact_info_params,
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          expect(result[:success]).to eq true

          @original_purchase.reload
          expect(@original_purchase.email).to eq email
          expect(@original_purchase.full_name).to eq "Jane Gumroad"
          expect(@original_purchase.street_address).to eq "100 Main St"
          expect(@original_purchase.city).to eq "San Francisco"
          expect(@original_purchase.state).to eq "CA"
          expect(@original_purchase.zip_code).to eq "12345"
          expect(@original_purchase.country).to eq "United States"
        end

        it "does not allow changing recurrence" do
          expect do
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: upgrade_recurrence_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq false
            expect(result[:error_message]).to eq "Changing plans for fixed-length subscriptions is not currently supported."
          end.not_to change { @subscription.reload.purchases.count }
        end

        it "does not allow changing tier" do
          expect do
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: upgrade_tier_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq false
            expect(result[:error_message]).to eq "Changing plans for fixed-length subscriptions is not currently supported."
          end.not_to change { @subscription.reload.purchases.count }
        end
      end

      describe "workflows" do
        before do
          # upgrade tier workflow
          upgrade_workflow = create(:variant_workflow, seller: @product.user, link: @product, base_variant: @new_tier)
          @upgrade_installment = create(:installment, link: @product, base_variant: @new_tier, workflow: upgrade_workflow, published_at: 1.day.ago)
          create(:installment_rule, installment: @upgrade_installment, delayed_delivery_time: 1.day)

          # downgrade tier workflow
          downgrade_workflow = create(:variant_workflow, seller: @product.user, link: @product, base_variant: @lower_tier)
          downgrade_installment = create(:installment, link: @product, base_variant: @lower_tier, workflow: downgrade_workflow, published_at: 1.day.ago)
          create(:installment_rule, installment: downgrade_installment, delayed_delivery_time: 1.day)
        end

        context "when upgrading tiers" do
          it "schedules workflow(s) associated with the new tier" do
            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: upgrade_tier_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            purchase_id = @subscription.reload.original_purchase.id

            expect(SendWorkflowInstallmentWorker).to have_enqueued_sidekiq_job(@upgrade_installment.id, 1, purchase_id, nil, nil)
          end
        end

        context "when downgrading tiers" do
          it "does not schedule workflow(s) associated with the new tier" do
            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: downgrade_tier_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(SendWorkflowInstallmentWorker.jobs.size).to eq(0)
          end
        end

        context "when not changing tiers" do
          it "does not schedule any workflows" do
            Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: same_plan_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(SendWorkflowInstallmentWorker.jobs.size).to eq(0)
          end
        end
      end

      describe "error cases" do
        it "returns an error if missing or invalid variant" do
          invalid_params = [
            {
              price_id: @quarterly_product_price.external_id,
              variants: [],
              use_existing_card: true,
              perceived_price_cents: @original_tier_quarterly_price.price_cents,
              perceived_upgrade_price_cents: 0,
            },
            {
              price_id: @quarterly_product_price.external_id,
              use_existing_card: true,
              perceived_price_cents: @original_tier_quarterly_price.price_cents,
              perceived_upgrade_price_cents: 0,
            },
            {
              price_id: @quarterly_product_price.external_id,
              variants: nil,
              use_existing_card: true,
              perceived_price_cents: @original_tier_quarterly_price.price_cents,
              perceived_upgrade_price_cents: 0,
            },
            {
              price_id: @quarterly_product_price.external_id,
              variants: [create(:variant).external_id],
              use_existing_card: true,
              perceived_price_cents: @original_tier_quarterly_price.price_cents,
              perceived_upgrade_price_cents: 0,
            },
          ]

          invalid_params.each do |params|
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq false
            expect(result[:error_message]).to eq "Please select a valid tier and payment option."
            expect(@subscription.reload.original_purchase.variant_attributes).to eq [@original_tier]
          end
        end

        it "returns an error if missing or invalid price_id" do
          invalid_params = [
            {
              price_id: nil,
              variants: [@original_tier.external_id],
              use_existing_card: true,
            },
            {
              price_id: "",
              variants: [@original_tier.external_id],
              use_existing_card: true,
            },
            {
              variants: [@original_tier.external_id],
              use_existing_card: true,
            },
            {
              price_id: create(:price, recurrence: "monthly").external_id,
              variants: [@original_tier.external_id],
              use_existing_card: true,
            },
          ]

          invalid_params.each do |params|
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq false
            expect(result[:error_message]).to eq "Please select a valid tier and payment option."
            expect(@subscription.reload.price).to eq @quarterly_product_price
          end
        end

        it "returns an error if missing or invalid perceived_price_cents if user is changing plan" do
          invalid_params = [
            {
              price_id: @monthly_product_price.external_id,
              variants: [@original_tier.external_id],
              use_existing_card: true,
              perceived_price_cents: nil,
              perceived_upgrade_price_cents: 0,
            },
            {
              price_id: @monthly_product_price.external_id,
              variants: [@original_tier.external_id],
              use_existing_card: true,
              perceived_upgrade_price_cents: 0,
            },
            {
              price_id: @monthly_product_price.external_id,
              variants: [@original_tier.external_id],
              use_existing_card: true,
              perceived_price_cents: "invalid",
              perceived_upgrade_price_cents: 0,
            },
          ]

          invalid_params.each do |params|
            @subscription.reload
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq false
            expect(result[:error_message]).to eq "The price just changed! Refresh the page for the updated price."
            expect(@subscription.reload.price).to eq @quarterly_product_price
          end
        end

        it "returns an error if missing or invalid perceived_upgrade_price_cents if user is changing plan" do
          invalid_params = [
            {
              price_id: @monthly_product_price.external_id,
              variants: [@original_tier.external_id],
              use_existing_card: true,
              perceived_price_cents: @original_tier_quarterly_price.price_cents,
              perceived_upgrade_price_cents: nil,
            },
            {
              price_id: @monthly_product_price.external_id,
              variants: [@original_tier.external_id],
              use_existing_card: true,
              perceived_price_cents: @original_tier_quarterly_price.price_cents,
            },
            {
              price_id: @monthly_product_price.external_id,
              variants: [@original_tier.external_id],
              use_existing_card: true,
              perceived_price_cents: @original_tier_quarterly_price.price_cents,
              perceived_upgrade_price_cents: "invalid",
            },
          ]

          invalid_params.each do |params|
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq false
            expect(result[:error_message]).to eq "The price just changed! Refresh the page for the updated price."
            expect(@subscription.reload.price).to eq @quarterly_product_price
          end
        end

        describe "credit card errors" do
          context "when the user should be charged" do
            it "returns an error when using existing card that is invalid" do
              invalid_credit_card = create(:credit_card, chargeable: build(:chargeable, card: StripePaymentMethodHelper.success_charge_decline), user: @user)
              @subscription.update!(credit_card: invalid_credit_card)
              @user.update!(credit_card: invalid_credit_card)
              @original_purchase.update!(credit_card: invalid_credit_card)

              params = {
                price_id: @yearly_product_price.external_id,
                variants: [@new_tier.external_id],
                use_existing_card: true,
                perceived_price_cents: @new_tier_yearly_price.price_cents,
                perceived_upgrade_price_cents: @new_tier_yearly_upgrade_cost_after_one_month,
              }

              expect do
                result = Subscription::UpdaterService.new(
                  subscription: @subscription,
                  gumroad_guid: @gumroad_guid,
                  params:,
                  logged_in_user: @user,
                  remote_ip: @remote_ip,
                ).perform

                expect(result[:success]).to eq false
                expect(result[:error_message]).to eq("Your card was declined.")
                expect(@subscription.reload.original_purchase.variant_attributes).to eq [@original_tier]
                expect(@subscription.price).to eq @quarterly_product_price
              end.not_to change { @subscription.reload.purchases.successful.not_is_original_subscription_purchase.count }
            end

            it "returns an error when using a new card with invalid parameters" do
              params = {
                price_id: @yearly_product_price.external_id,
                variants: [@new_tier.external_id],
                perceived_price_cents: @new_tier_yearly_price.price_cents,
                perceived_upgrade_price_cents: @new_tier_yearly_upgrade_cost_after_one_month,
              }.merge(StripePaymentMethodHelper.decline.to_stripejs_params)

              expect do
                result = Subscription::UpdaterService.new(
                  subscription: @subscription,
                  gumroad_guid: @gumroad_guid,
                  params:,
                  logged_in_user: @user,
                  remote_ip: @remote_ip,
                ).perform

                expect(result[:success]).to eq false
                expect(result[:error_message]).to eq("Your card was declined.")
                expect(@subscription.reload.original_purchase.variant_attributes).to eq [@original_tier]
                expect(@subscription.price).to eq @quarterly_product_price
                expect(@subscription.credit_card).to eq @credit_card
              end.not_to change { @subscription.reload.purchases.successful.not_is_original_subscription_purchase.count }
            end

            context "coming from a card declined email" do
              it "does not enqueue declined card tasks" do
                allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!).and_raise ChargeProcessorCardError, "unknown error"

                params = {
                  price_id: @yearly_product_price.external_id,
                  variants: [@original_tier.external_id],
                  use_existing_card: true,
                  declined: true,
                  perceived_price_cents: @original_tier_yearly_price.price_cents,
                  perceived_upgrade_price_cents: @original_tier_yearly_upgrade_cost_after_one_month,
                }

                expect(CustomerLowPriorityMailer).to_not receive(:subscription_card_declined)

                Subscription::UpdaterService.new(
                  subscription: @subscription,
                  gumroad_guid: @gumroad_guid,
                  params:,
                  logged_in_user: @user,
                  remote_ip: @remote_ip,
                ).perform
              end
            end
          end
        end

        describe "errors saving records" do
          before :each do
            allow_any_instance_of(PaymentOption).to receive(:save!).and_raise(ActiveRecord::RecordInvalid)
          end
          let(:params) do
            {
              price_id: @yearly_product_price.external_id,
              variants: [@new_tier.external_id],
              use_existing_card: true,
              perceived_price_cents: @new_tier_yearly_price.price_cents,
              perceived_upgrade_price_cents: @new_tier_yearly_upgrade_cost_after_one_month,
            }
          end

          it "rolls back the transaction" do
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq false

            updated_purchase = @subscription.reload.original_purchase
            expect(updated_purchase.id).to eq @original_purchase.id
            expect(@original_purchase.reload.variant_attributes).to eq [@original_tier]
            expect(@original_purchase.displayed_price_cents).to eq @original_tier_quarterly_price.price_cents
            expect(@subscription.reload.price).to eq @quarterly_product_price
          end

          context "when old plan price has changed" do
            it "does not apply the new price, but fully rolls back the transaction" do
              @original_tier_quarterly_price.update!(price_cents: 10_00)

              result = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              expect(result[:success]).to eq false

              updated_purchase = @subscription.reload.original_purchase
              expect(updated_purchase.id).to eq @original_purchase.id
              expect(@original_purchase.reload.variant_attributes).to eq [@original_tier]
              expect(@original_purchase.displayed_price_cents).to eq 5_99
            end
          end
        end

        describe "PWYW errors" do
          it "returns an error if price is too low" do
            @new_tier.update!(customizable_price: true)

            params = {
              price_id: @yearly_product_price.external_id,
              variants: [@new_tier.external_id],
              price_range: 19_99,
              use_existing_card: true,
              perceived_price_cents: 19_99,
              perceived_upgrade_price_cents: 16_03,
            }

            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result[:success]).to eq false
            expect(result[:error_message]).to eq "Please enter an amount greater than or equal to the minimum."
          end
        end

        describe "contact info errors" do
          it "returns an error if email is missing" do
            [nil, ""].each do |email|
              params = {
                price_id: @quarterly_product_price.external_id,
                variants: [@original_tier.external_id],
                use_existing_card: true,
                contact_info: {
                  email:,
                },
              }
              result = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              expect(result[:success]).to eq false
              expect(result[:error_message]).to eq "Validation failed: valid email required"
            end
          end
        end

        describe "perceived prices don't match" do
          context "when new subscription price doesn't match" do
            context "when upgrading" do
              it "returns an error" do
                params = {
                  price_id: @yearly_product_price.external_id,
                  variants: [@new_tier.external_id],
                  use_existing_card: true,
                  perceived_price_cents: 19_99,
                  perceived_upgrade_price_cents: @new_tier_yearly_upgrade_cost_after_one_month,
                }

                result = Subscription::UpdaterService.new(
                  subscription: @subscription,
                  gumroad_guid: @gumroad_guid,
                  params:,
                  logged_in_user: @user,
                  remote_ip: @remote_ip,
                ).perform

                expect(result[:success]).to eq false
                expect(result[:error_message]).to eq "The price just changed! Refresh the page for the updated price."
              end
            end

            context "when downgrading" do
              it "returns an error" do
                params = {
                  price_id: @monthly_product_price.external_id,
                  variants: [@original_tier.external_id],
                  use_existing_card: true,
                  perceived_price_cents: 2_99,
                  perceived_upgrade_price_cents: 0,
                }

                result = Subscription::UpdaterService.new(
                  subscription: @subscription,
                  gumroad_guid: @gumroad_guid,
                  params:,
                  logged_in_user: @user,
                  remote_ip: @remote_ip,
                ).perform

                expect(result[:success]).to eq false
                expect(result[:error_message]).to eq "The price just changed! Refresh the page for the updated price."
              end
            end
          end

          context "when upgrade purchase price doesn't match" do
            context "when upgrading" do
              it "returns an error" do
                params = {
                  price_id: @yearly_product_price.external_id,
                  variants: [@new_tier.external_id],
                  use_existing_card: true,
                  perceived_price_cents: @new_tier_yearly_price.price_cents,
                  perceived_upgrade_price_cents: 16_03,
                }

                result = Subscription::UpdaterService.new(
                  subscription: @subscription,
                  gumroad_guid: @gumroad_guid,
                  params:,
                  logged_in_user: @user,
                  remote_ip: @remote_ip,
                ).perform

                expect(result[:success]).to eq false
                expect(result[:error_message]).to eq "The price just changed! Refresh the page for the updated price."
              end
            end

            context "when downgrading" do
              it "returns an error" do
                params = {
                  price_id: @monthly_product_price.external_id,
                  variants: [@original_tier.external_id],
                  use_existing_card: true,
                  perceived_price_cents: 3_00,
                  perceived_upgrade_price_cents: 1,
                }

                result = Subscription::UpdaterService.new(
                  subscription: @subscription,
                  gumroad_guid: @gumroad_guid,
                  params:,
                  logged_in_user: @user,
                  remote_ip: @remote_ip,
                ).perform

                expect(result[:success]).to eq false
                expect(result[:error_message]).to eq "The price just changed! Refresh the page for the updated price."
              end
            end
          end
        end
      end

      describe "notifying buyer and creator on upgrade" do
        let(:params) do
          {
            price_id: @yearly_product_price.external_id,
            variants: [@new_tier.external_id],
            use_existing_card: true,
            perceived_price_cents: @new_tier_yearly_price.price_cents,
            perceived_upgrade_price_cents: @new_tier_yearly_upgrade_cost_after_one_month,
          }
        end

        it "emails an upgrade receipt to the buyer" do
          Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params:,
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          upgrade_purchase = @subscription.purchases.is_upgrade_purchase.first

          expect(SendPurchaseReceiptJob).to have_enqueued_sidekiq_job(upgrade_purchase.id).on("critical")
        end

        it "notifies the creator" do
          mail_double = double
          allow(mail_double).to receive(:deliver_later)
          allow(ContactingCreatorMailer).to receive(:notify).and_return(mail_double)

          Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params:,
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          upgrade_purchase = @subscription.purchases.is_upgrade_purchase.first

          expect(ContactingCreatorMailer).to have_received(:notify).with(upgrade_purchase.id)
        end
      end

      describe "notifying creator on downgrade" do
        it "notifies the creator" do
          mail_double = double
          allow(mail_double).to receive(:deliver_later)
          allow(ContactingCreatorMailer).to receive(:subscription_downgraded).and_return(mail_double)

          Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: downgrade_tier_params,
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          expect(ContactingCreatorMailer).to have_received(:subscription_downgraded).with(@subscription.id, @subscription.subscription_plan_changes.first.id)
        end
      end

      describe "API notification" do
        before do
          # don't enqueue sale notification for the upgrade purchase to facilitate testing
          allow_any_instance_of(Purchase).to receive(:send_notification_webhook)
        end

        it "sends a subscription_updated notification when upgrading" do
          Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: upgrade_tier_params,
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          new_original_purchase = @subscription.reload.original_purchase
          params = {
            type: "upgrade",
            effective_as_of: new_original_purchase.created_at.as_json,
            old_plan: {
              tier: { id: @original_tier.external_id, name: @original_tier.reload.name },
              recurrence: "quarterly",
              price_cents: @original_purchase.displayed_price_cents,
              quantity: 1,
            },
            new_plan: {
              tier: { id: @new_tier.external_id, name: @new_tier.name },
              recurrence: "quarterly",
              price_cents: @new_tier_quarterly_price.price_cents,
              quantity: 1,
            },
          }

          expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(nil, nil, ResourceSubscription::SUBSCRIPTION_UPDATED_RESOURCE_NAME, @subscription.id, params)
        end

        it "sends a subscription_updated notification when downgrading" do
          Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: downgrade_tier_params,
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          params = {
            type: "downgrade",
            effective_as_of: @subscription.reload.end_time_of_last_paid_period.as_json,
            old_plan: {
              tier: { id: @original_tier.external_id, name: @original_tier.reload.name },
              recurrence: "quarterly",
              price_cents: @original_purchase.displayed_price_cents,
              quantity: 1,
            },
            new_plan: {
              tier: { id: @lower_tier.external_id, name: @lower_tier.name },
              recurrence: "quarterly",
              price_cents: @lower_tier_quarterly_price.price_cents,
              quantity: 1,
            },
          }

          expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(nil, nil, ResourceSubscription::SUBSCRIPTION_UPDATED_RESOURCE_NAME, @subscription.id, params)
        end

        it "sends a subscription_updated notification when changing PWYW price" do
          travel_back
          setup_subscription(pwyw: true) # @original_purchase price is now $6.99
          travel_to(@originally_subscribed_at + 1.month)

          upgrade_pwyw_price_params = {
            price_id: @quarterly_product_price.external_id,
            variants: [@original_tier.external_id],
            use_existing_card: true,
            price_range: 7_99,
            perceived_price_cents: 7_99,
            perceived_upgrade_price_cents: 3_38,
          }

          Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: upgrade_pwyw_price_params,
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          new_original_purchase = @subscription.reload.original_purchase
          params = {
            type: "upgrade",
            effective_as_of: new_original_purchase.created_at.as_json,
            old_plan: {
              tier: { id: @original_tier.external_id, name: @original_tier.reload.name },
              recurrence: "quarterly",
              price_cents: @original_purchase.displayed_price_cents,
              quantity: 1,
            },
            new_plan: {
              tier: { id: @original_tier.external_id, name: @original_tier.reload.name },
              recurrence: "quarterly",
              price_cents: 799,
              quantity: 1,
            },
          }

          expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(nil, nil, ResourceSubscription::SUBSCRIPTION_UPDATED_RESOURCE_NAME, @subscription.id, params)
        end

        it "sends a subscription_updated notification when downgrading to a free plan" do
          @original_purchase.update!(offer_code: create(:offer_code, user: @product.user, products: [@product], amount_percentage: 100))

          Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: downgrade_tier_params.merge(perceived_price_cents: 0),
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          params = {
            type: "downgrade",
            effective_as_of: @subscription.reload.original_purchase.created_at.as_json,
            old_plan: {
              tier: { id: @original_tier.external_id, name: @original_tier.reload.name },
              recurrence: "quarterly",
              price_cents: @original_purchase.displayed_price_cents,
              quantity: 1,
            },
            new_plan: {
              tier: { id: @lower_tier.external_id, name: @lower_tier.name },
              recurrence: "quarterly",
              price_cents: 0,
              quantity: 1,
            },
          }

          expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(nil, nil, ResourceSubscription::SUBSCRIPTION_UPDATED_RESOURCE_NAME, @subscription.id, params)
        end

        it "does not send a subscription_updated notification when not changing plan" do
          Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: same_plan_params.merge(CardParamsSpecHelper.success.to_stripejs_params),
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          expect(PostToPingEndpointsWorker).not_to have_enqueued_sidekiq_job(nil, nil, ResourceSubscription::SUBSCRIPTION_UPDATED_RESOURCE_NAME, @subscription.id)
        end
      end

      describe "enqueueing update integrations worker" do
        it "enqueues worker if new tier is different" do
          result = Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: upgrade_tier_params,
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          expect(result[:success]).to eq true
          expect(UpdateIntegrationsOnTierChangeWorker).to have_enqueued_sidekiq_job(@subscription.id)
        end

        it "does not enqueue worker if tier did not change" do
          result = Subscription::UpdaterService.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: upgrade_recurrence_params,
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform

          expect(result[:success]).to eq true
          expect(UpdateIntegrationsOnTierChangeWorker.jobs.size).to eq(0)
        end
      end

      context "gifted subscription" do
        let(:gift) { create(:gift, giftee_email: "giftee@gumroad.com") }

        before do
          @subscription.update!(credit_card: create(:credit_card, user: @user))
        end

        context "when upgrading" do
          it "create new original purchase while keeping as a gift" do
            service = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: upgrade_tier_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            )

            expect do
              result = service.perform
              expect(result[:success]).to eq true
            end.to_not have_enqueued_mail(CustomerLowPriorityMailer, :subscription_giftee_added_card)


            @subscription.reload
            expect(@subscription.gift?).to eq true
            expect(@subscription.original_purchase).to_not eq @original_purchase

            upgrade_purchase = @subscription.purchases.is_upgrade_purchase.last
            expect(upgrade_purchase.id).not_to eq @original_purchase.id
            expect(upgrade_purchase.is_upgrade_purchase).to eq true
          end
        end

        context "when giftee is adding a payment method" do
          before do
            @subscription.update!(credit_card: nil)
          end

          it "add payment method to the subscription and send a email notification" do
            service = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params: update_card_params,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            )

            expect do
              result = service.perform
              expect(result[:success]).to eq true
            end.to have_enqueued_mail(CustomerLowPriorityMailer, :subscription_giftee_added_card).with(@subscription.id)

            @subscription.reload
            expect(@subscription.gift?).to eq true
            expect(@subscription.credit_card).to be_present
            expect(@user.credit_card).to eq @credit_card
          end
        end
      end

      it "requires new mandate terms when a restart applies a seller price change",
         vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/restarting_a_membership/when_the_price_has_changed/charges_the_current_price" } do
        Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
        @credit_card.update!(card_country: Compliance::Countries::IND.alpha2)
        @subscription.update!(
          cancelled_at: @originally_subscribed_at + 3.months,
          cancelled_by_buyer: true,
          stripe_mandate_id: "mandate_old_price"
        )
        travel_to(@originally_subscribed_at + 4.months)
        mandate = Stripe::Mandate.construct_from(
          id: "mandate_old_price",
          status: "active",
          payment_method: @credit_card.processor_payment_method_id
        )
        allow(ChargeProcessor).to receive(:get_mandate).and_return(mandate)
        allow(@subscription).to receive(:send_restart_notifications!)
        new_price_cents = @original_tier_quarterly_price.price_cents + 1_00
        @original_tier_quarterly_price.update!(price_cents: new_price_cents)
        params = {
          price_id: @quarterly_product_price.external_id,
          variants: [@original_tier.external_id],
          quantity: 1,
          use_existing_card: true,
          perceived_price_cents: new_price_cents,
          perceived_upgrade_price_cents: new_price_cents,
        }

        service = described_class.new(
          subscription: @subscription,
          gumroad_guid: @gumroad_guid,
          params:,
          logged_in_user: @user,
          remote_ip: @remote_ip,
        )
        service.original_purchase = @subscription.original_purchase
        expect(service.send(:price_changed?)).to be(true)
        allow(service).to receive(:charge_user!).and_return(success: true)

        expect do
          result = service.perform

          expect(result[:success]).to be(true)
        end.not_to change { @subscription.reload.purchases.not_is_original_subscription_purchase.count }
        expect(@subscription.reload).to be_renewal_disabled_due_to_indian_card_mandate
        expect(@subscription).to be_indian_card_mandate_requires_reauthorization
        expect(@subscription.stripe_mandate_id).to eq("mandate_old_price")
      ensure
        Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
      end

      # Same setup requests as the restart examples, so their cassette replays here.
      describe "restarting with an Indian card whose mandate is still pending",
               vcr: { cassette_name: "Subscription_UpdaterService/_perform/tiered_membership_subscription/restarting_a_membership/using_the_existing_card/does_not_send_email_when_charge_user_fails" } do
        let(:merchant_account) do
          create(:merchant_account, user: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id, charge_processor_merchant_id: nil)
        end
        let(:replacement_card) do
          create(
            :indian_stripe_credit_card,
            stripe_customer_id: "cus_replacement",
            processor_payment_method_id: "pm_replacement",
            stripe_fingerprint: "fingerprint_replacement",
            stripe_setup_intent_id: "seti_replacement"
          )
        end
        let(:stripe_chargeable) do
          StripeChargeablePaymentMethod.new("pm_replacement", zip_code: "12345", product_permalink: @product.unique_permalink)
        end
        let(:restart_params) do
          same_plan_params.merge(perceived_upgrade_price_cents: @original_tier_quarterly_price.price_cents)
        end
        let(:pending_message) { Subscription::UpdaterService::MANDATE_PENDING_RESTART_MESSAGE }
        let(:rejected_message) { "We could not verify this card for recurring payments. Please try the card again or use a different payment method." }

        # Terms are read when Stripe is asked, so they match whatever plan the updater has applied by then.
        def stub_stripe_mandate
          allow(ChargeProcessor).to receive(:get_setup_intent) do
            terms = @subscription.reload.indian_card_mandate_terms
            instance_double(
              StripeSetupIntent,
              succeeded?: true,
              mandate: "mandate_pending",
              payment_method_id: "pm_replacement",
              customer_id: "cus_replacement",
              usage: "off_session",
              metadata: { gumroad_subscription_id: @subscription.external_id },
              card_mandate_options: Stripe::StripeObject.construct_from(
                amount_type: "maximum",
                amount: terms[:amount],
                currency: terms[:currency],
                reference: StripeChargeProcessor.indian_card_mandate_reference(@subscription.external_id),
                interval: terms[:interval],
                interval_count: terms[:interval_count],
                supported_types: ["india"]
              )
            )
          end
          allow(ChargeProcessor).to receive(:get_mandate) do
            Stripe::Mandate.construct_from(id: "mandate_pending", status: @mandate_status, payment_method: "pm_replacement")
          end
        end

        def restart_with_replacement_card(params = restart_params, logged_in_user: @user, manage_cookie_verified: false)
          service = described_class.new(
            subscription: @subscription,
            gumroad_guid: @gumroad_guid,
            params: params.except(:use_existing_card),
            logged_in_user:,
            remote_ip: @remote_ip,
            manage_cookie_verified:,
          )
          allow(service).to receive(:get_chargeable) do
            service.chargeable = instance_double(Chargeable, get_chargeable_for: stripe_chargeable)
            nil
          end
          allow(CreditCard).to receive(:create) { replacement_card }
          service.perform
        end

        def restart_with_saved_card(params = restart_params)
          described_class.new(
            subscription: @subscription.reload,
            gumroad_guid: @gumroad_guid,
            params:,
            logged_in_user: @user,
            remote_ip: @remote_ip,
          ).perform
        end

        before do
          allow(MerchantAccount).to receive(:gumroad).with(StripeChargeProcessor.charge_processor_id).and_return(merchant_account)
          Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
          Feature.activate_user(Subscription::INDIA_CARD_MANDATE_PENDING_RESTART_FEATURE, @product.user)
          @subscription.update!(cancelled_at: @originally_subscribed_at + 3.months, cancelled_by_buyer: true)
          travel_to(@originally_subscribed_at + 4.months)
          @purchase_count_before = @subscription.purchases.count
          @mandate_status = "pending"
          stub_stripe_mandate
          allow_any_instance_of(Subscription).to receive(:send_restart_notifications!)
          allow(Rails.logger).to receive(:info).and_call_original
        end

        after do
          Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
          Feature.deactivate_user(Subscription::INDIA_CARD_MANDATE_PENDING_RESTART_FEATURE, @product.user)
        end

        it "keeps the card with renewal stopped, and neither restarts nor charges" do
          expect_any_instance_of(described_class).not_to receive(:charge_user!)
          # A fixing here would change the terms a checkout retry's reuse check expects.
          expect(@subscription).not_to receive(:record_indian_card_mandate_presentment!)
          plan_change = create(:subscription_plan_change, subscription: @subscription)

          result = restart_with_replacement_card

          expect(result).to eq(success: false, error_message: pending_message)
          @subscription.reload
          expect(@subscription).not_to be_alive(include_pending_cancellation: false)
          expect(@subscription.credit_card).to eq(replacement_card)
          expect(@subscription.stripe_mandate_id).to eq("mandate_pending")
          expect(@subscription).to be_renewal_disabled_due_to_indian_card_mandate
          expect(@subscription).not_to be_indian_card_mandate_hold_pending
          expect(@subscription.purchases.count).to eq(@purchase_count_before)
          expect(plan_change.reload).to be_alive
          expect(Rails.logger).to have_received(:info).with("indian_card_mandate.pending_restart.held subscription_id=#{@subscription.id} mandate_id=mandate_pending path=restart card=new")
        end

        context "when the restart comes from someone other than the member" do
          let(:guest_contact_info) do
            { full_name: "Someone Else", email: "someone.else@example.com", street_address: "1 Other St", city: "Elsewhere", state: "CA", zip_code: "94107", country: "US" }
          end
          let(:guest_params) { restart_params.merge(contact_info: guest_contact_info) }

          before do
            allow_any_instance_of(Subscription).to receive(:indian_card_setup_intent_terms_match?).and_return(true)
            @original_full_name = @subscription.original_purchase.full_name
            @original_street_address = @subscription.original_purchase.street_address
          end

          it "saves nothing for a guest restart by email" do
            result = restart_with_replacement_card(guest_params, logged_in_user: nil)

            expect(result).to eq(success: false, error_message: rejected_message)
            @subscription.reload
            expect(@subscription).not_to be_alive(include_pending_cancellation: false)
            expect(@subscription.credit_card).to eq(@credit_card)
            expect(@subscription.stripe_mandate_id).to be_nil
            expect(@subscription).not_to be_renewal_disabled_due_to_indian_card_mandate
            expect(CreditCard.where(stripe_fingerprint: "fingerprint_replacement")).not_to exist
            expect(@subscription.original_purchase.full_name).to eq(@original_full_name)
            expect(@subscription.original_purchase.street_address).to eq(@original_street_address)
            expect(Rails.logger).not_to have_received(:info).with(a_string_including("indian_card_mandate.pending_restart.held"))
          end

          it "saves nothing for a signed-in user who does not own the membership" do
            result = restart_with_replacement_card(guest_params, logged_in_user: create(:user))

            expect(result).to eq(success: false, error_message: rejected_message)
            expect(@subscription.reload.credit_card).to eq(@credit_card)
            expect(@subscription.stripe_mandate_id).to be_nil
            expect(@subscription.original_purchase.full_name).to eq(@original_full_name)
          end

          it "holds the restart for a guest who holds the manage cookie" do
            result = restart_with_replacement_card(guest_params, logged_in_user: nil, manage_cookie_verified: true)

            expect(result).to eq(success: false, error_message: pending_message)
            @subscription.reload
            expect(@subscription).not_to be_alive(include_pending_cancellation: false)
            expect(@subscription.credit_card).to eq(replacement_card)
            expect(@subscription.stripe_mandate_id).to eq("mandate_pending")
            expect(@subscription).to be_renewal_disabled_due_to_indian_card_mandate
            expect(@subscription.original_purchase.full_name).to eq("Someone Else")
          end
        end

        it "asks the buyer to wait when they retry on the saved card before the bank confirms" do
          restart_with_replacement_card
          expect_any_instance_of(described_class).not_to receive(:charge_user!)

          result = restart_with_saved_card

          expect(result).to eq(success: false, error_message: pending_message)
          expect(@subscription.reload).not_to be_alive(include_pending_cancellation: false)
          expect(@subscription).to be_renewal_disabled_due_to_indian_card_mandate
          expect(Rails.logger).to have_received(:info).with("indian_card_mandate.pending_restart.held subscription_id=#{@subscription.id} mandate_id=mandate_pending path=restart card=saved")
        end

        it "restarts on the saved card once the bank confirms the mandate" do
          restart_with_replacement_card
          @mandate_status = "active"
          allow_any_instance_of(described_class).to receive(:charge_user!).and_return(success: true)
          # The hold skipped the fixing, and an INR renewal fails without one.
          expect(@subscription).to receive(:record_indian_card_mandate_presentment!).and_call_original

          result = restart_with_saved_card

          expect(result[:success]).to be(true)
          @subscription.reload
          expect(@subscription).to be_alive(include_pending_cancellation: false)
          expect(@subscription).not_to be_renewal_disabled_due_to_indian_card_mandate
          expect(@subscription.credit_card).to eq(replacement_card)
          expect(Rails.logger).to have_received(:info).with("indian_card_mandate.pending_restart.restarted subscription_id=#{@subscription.id} mandate_id=mandate_pending")
        end

        it "does not log the restart while the charge still needs card approval" do
          restart_with_replacement_card
          @mandate_status = "active"
          allow_any_instance_of(described_class).to receive(:charge_user!).and_return(success: true, requires_card_action: true)

          restart_with_saved_card

          expect(Rails.logger).not_to have_received(:info).with(a_string_including("indian_card_mandate.pending_restart.restarted"))
        end

        it "still rejects a pending mandate when the restart also changes the plan" do
          params = upgrade_tier_params.merge(perceived_upgrade_price_cents: @new_tier_quarterly_price.price_cents)

          result = restart_with_replacement_card(params)

          expect(result).to eq(success: false, error_message: rejected_message)
          expect(@subscription.reload.credit_card).to eq(@credit_card)
          expect(@subscription.stripe_mandate_id).to be_nil
        end

        it "still rejects a pending mandate when the feature is off" do
          Feature.deactivate_user(Subscription::INDIA_CARD_MANDATE_PENDING_RESTART_FEATURE, @product.user)

          result = restart_with_replacement_card

          expect(result).to eq(success: false, error_message: rejected_message)
          expect(@subscription.reload.credit_card).to eq(@credit_card)
        end

        it "reports which hold condition failed when it rejects a pending mandate" do
          allow(ErrorNotifier).to receive(:notify)

          restart_with_replacement_card(logged_in_user: create(:user))

          expect(ErrorNotifier).to have_received(:notify).with(
            "Indian card update rejected without an active e-mandate",
            subscription: @subscription.external_id,
            mandate_status: "pending",
            is_resubscribing: true,
            renewal_paused_for_mandate: false,
            new_purchase_present: false,
            member_verified: false,
            customer_matches: true,
            binding_matches: true,
            terms_match: true,
            hold_resumable: true
          )
        end

        context "when the membership is live with renewals paused for the mandate" do
          let(:live_pending_message) { Subscription::UpdaterService::MANDATE_PENDING_RENEWAL_MESSAGE }

          before do
            @subscription.update!(cancelled_at: nil, cancelled_by_buyer: false, renewal_disabled_due_to_indian_card_mandate: true)
            expect(@subscription.reload).to be_alive(include_pending_cancellation: false)
          end

          it "keeps the card with renewal still paused, and does not charge" do
            expect_any_instance_of(described_class).not_to receive(:charge_user!)
            # A fixing here would change the terms a retry's reuse check expects.
            expect(@subscription).not_to receive(:record_indian_card_mandate_presentment!)

            result = restart_with_replacement_card

            expect(result).to eq(success: false, error_message: live_pending_message)
            @subscription.reload
            expect(@subscription).to be_alive(include_pending_cancellation: false)
            expect(@subscription.credit_card).to eq(replacement_card)
            expect(@subscription.stripe_mandate_id).to eq("mandate_pending")
            expect(@subscription).to be_renewal_disabled_due_to_indian_card_mandate
            expect(@subscription).to be_indian_card_mandate_held
            expect(@subscription.purchases.count).to eq(@purchase_count_before)
            expect(Rails.logger).to have_received(:info).with("indian_card_mandate.pending_restart.held subscription_id=#{@subscription.id} mandate_id=mandate_pending path=live card=new")
          end

          it "lets the reuse check hand the held card back" do
            restart_with_replacement_card
            allow(ChargeProcessor).to receive(:get_setup_intent).and_return(
              instance_double(StripeSetupIntent, succeeded?: true, mandate: "mandate_pending", customer_id: "cus_replacement", payment_method_id: "pm_replacement")
            )
            allow_any_instance_of(Subscription).to receive(:indian_card_setup_intent_terms_match?).and_return(true)

            expect(@subscription.reload.reusable_pending_indian_card).to eq(replacement_card)
          end

          it "saves nothing for someone other than the member" do
            result = restart_with_replacement_card(logged_in_user: nil)

            expect(result).to eq(success: false, error_message: rejected_message)
            @subscription.reload
            expect(@subscription.credit_card).to eq(@credit_card)
            expect(@subscription.stripe_mandate_id).to be_nil
            expect(Rails.logger).not_to have_received(:info).with(a_string_including("indian_card_mandate.pending_restart.held"))
          end

          it "still rejects a pending mandate when the update also changes the plan" do
            params = upgrade_tier_params.merge(perceived_upgrade_price_cents: @new_tier_quarterly_price.price_cents)

            result = restart_with_replacement_card(params)

            expect(result).to eq(success: false, error_message: rejected_message)
            expect(@subscription.reload.credit_card).to eq(@credit_card)
            expect(@subscription.stripe_mandate_id).to be_nil
          end

          it "asks the buyer to wait without claiming to save anything when they retry on the saved card" do
            restart_with_replacement_card
            original_name = @subscription.reload.original_purchase.full_name
            expect_any_instance_of(described_class).not_to receive(:charge_user!)

            result = restart_with_saved_card(restart_params.merge(contact_info: { full_name: "Changed Name" }))

            expect(result).to eq(success: false, error_message: Subscription::UpdaterService::MANDATE_PENDING_SAVED_CARD_MESSAGE)
            expect(@subscription.reload).to be_indian_card_mandate_held
            expect(@subscription.credit_card).to eq(replacement_card)
            expect(@subscription.original_purchase.full_name).to eq(original_name)
            expect(Rails.logger).to have_received(:info).with("indian_card_mandate.pending_restart.held subscription_id=#{@subscription.id} mandate_id=mandate_pending path=live card=saved")
          end

          it "asks the buyer to come back once the bank confirms when the saved card is not held" do
            restart_with_replacement_card
            @subscription.reload.update!(indian_card_mandate_hold_pending: false)
            expect_any_instance_of(described_class).not_to receive(:charge_user!)

            result = restart_with_saved_card

            expect(result).to eq(success: false, error_message: Subscription::UpdaterService::MANDATE_PENDING_SAVED_CARD_RETRY_MESSAGE)
            expect(@subscription.reload).to be_renewal_disabled_due_to_indian_card_mandate
            expect(@subscription).not_to be_indian_card_mandate_held
          end

          it "ends the hold and asks once for another card, without charging, when the saved card's mandate was approved in another currency" do
            restart_with_replacement_card
            @mandate_status = "active"
            mail = instance_double(ActionMailer::MessageDelivery, deliver_later: true)
            allow(CustomerLowPriorityMailer).to receive(:subscription_indian_card_mandate_invalid).and_return(mail)
            allow(ChargeProcessor).to receive(:get_setup_intent).and_return(
              instance_double(
                StripeSetupIntent,
                mandate: "mandate_pending",
                metadata: { gumroad_subscription_id: @subscription.external_id },
                card_mandate_options: Stripe::StripeObject.construct_from(currency: Currency::INR)
              )
            )
            allow(ErrorNotifier).to receive(:notify)
            expect_any_instance_of(described_class).not_to receive(:charge_user!)

            result = restart_with_saved_card

            expect(result).to eq(success: false, error_message: Subscription::UpdaterService::HELD_MANDATE_ENDED_MESSAGE)
            @subscription.reload
            expect(@subscription).to be_indian_card_mandate_requires_reauthorization
            expect(@subscription.stripe_mandate_id).to be_nil
            expect(@subscription).not_to be_indian_card_mandate_held
            expect(@subscription.purchases.count).to eq(@purchase_count_before)
            expect(CustomerLowPriorityMailer).to have_received(:subscription_indian_card_mandate_invalid).with(@subscription.id).once
            expect(mail).to have_received(:deliver_later).with(queue: "low").once
          end

          it "says the plan has not changed when a plan change meets the pending saved card" do
            restart_with_replacement_card
            original_variants = @subscription.reload.original_purchase.variant_attributes.to_a
            expect_any_instance_of(described_class).not_to receive(:charge_user!)

            result = described_class.new(
              subscription: @subscription.reload,
              gumroad_guid: @gumroad_guid,
              params: upgrade_tier_params.merge(perceived_upgrade_price_cents: @new_tier_quarterly_price.price_cents),
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform

            expect(result).to eq(success: false, error_message: Subscription::UpdaterService::MANDATE_PENDING_PLAN_CHANGE_MESSAGE)
            expect(@subscription.reload.original_purchase.variant_attributes.to_a).to eq(original_variants)
            expect(@subscription).to be_renewal_disabled_due_to_indian_card_mandate
          end

          it "saves nothing when an INR listing's mandate was approved in USD while INR is unavailable" do
            @product.update_column(:price_currency_type, Currency::INR)
            @subscription.original_purchase.update_columns(displayed_price_currency_type: Currency::INR, rate_converted_to_usd: nil)
            Redis::Namespace.new(:currencies, redis: $redis).set("INR", "80")
            allow_any_instance_of(Subscription).to receive(:indian_card_recovery_presentment_currency).and_return(nil)
            expect(@subscription.reload.indian_card_mandate_terms[:currency]).to eq(Currency::USD)
            allow(ErrorNotifier).to receive(:notify)

            result = restart_with_replacement_card

            expect(result).to eq(success: false, error_message: rejected_message)
            @subscription.reload
            expect(@subscription.credit_card).to eq(@credit_card)
            expect(@subscription.stripe_mandate_id).to be_nil
            expect(@subscription).not_to be_indian_card_mandate_held
            expect(ErrorNotifier).to have_received(:notify).with(
              "Indian card update rejected without an active e-mandate",
              hash_including(subscription: @subscription.external_id, terms_match: true, hold_resumable: false)
            )
          end

          it "saves nothing when an outdated price fixing would be left for the hold to resume on" do
            @product.update_column(:price_currency_type, Currency::INR)
            @subscription.original_purchase.update_columns(displayed_price_currency_type: Currency::INR, rate_converted_to_usd: nil)
            Redis::Namespace.new(:currencies, redis: $redis).set("INR", "80")
            fixing = @subscription.later_charge_presentments.create!(
              processor: StripeChargeProcessor.charge_processor_id,
              presentment_currency: Currency::INR,
              presentment_price_cents: @subscription.current_subscription_price_cents + 1_000,
              canonical_price_cents: LaterChargePresentment.canonical_price_cents_for(@subscription.original_purchase),
              signup_currency_units_per_usd: BigDecimal("80"),
              effective_from: 1.day.ago
            )
            expect(@subscription.reload.indian_card_presentment_in_force?(fixing)).to be(false)
            expect(@subscription.indian_card_mandate_terms[:currency]).to eq(Currency::INR)
            allow(ErrorNotifier).to receive(:notify)

            result = restart_with_replacement_card

            expect(result).to eq(success: false, error_message: rejected_message)
            @subscription.reload
            expect(@subscription.credit_card).to eq(@credit_card)
            expect(@subscription.stripe_mandate_id).to be_nil
            expect(@subscription).not_to be_indian_card_mandate_held
            expect(@subscription).not_to be_indian_card_mandate_hold_pending
            expect(@subscription.later_charge_presentments.to_a).to eq([fixing])
            expect(ErrorNotifier).to have_received(:notify).with(
              "Indian card update rejected without an active e-mandate",
              hash_including(subscription: @subscription.external_id, terms_match: true, hold_resumable: false)
            )
          end

          it "holds a USD listing's card whose mandate was approved in its INR fixing" do
            canonical_price_cents = LaterChargePresentment.canonical_price_cents_for(@subscription.original_purchase)
            @subscription.later_charge_presentments.create!(
              processor: StripeChargeProcessor.charge_processor_id,
              presentment_currency: Currency::INR,
              presentment_price_cents: canonical_price_cents * 80,
              canonical_price_cents:,
              signup_currency_units_per_usd: BigDecimal("80"),
              effective_from: 1.day.ago
            )
            expect(@subscription.reload.indian_card_mandate_terms[:currency]).to eq(Currency::INR)
            expect(@subscription.indian_card_mandate_listing_currency).to eq(Currency::USD)

            result = restart_with_replacement_card

            expect(result).to eq(success: false, error_message: live_pending_message)
            @subscription.reload
            expect(@subscription.credit_card).to eq(replacement_card)
            expect(@subscription.stripe_mandate_id).to eq("mandate_pending")
            expect(@subscription).to be_indian_card_mandate_held
          end

          it "saves nothing when the mandate was approved in USD while its in-force INR fixing is briefly unavailable" do
            canonical_price_cents = LaterChargePresentment.canonical_price_cents_for(@subscription.original_purchase)
            fixing = @subscription.later_charge_presentments.create!(
              processor: StripeChargeProcessor.charge_processor_id,
              presentment_currency: Currency::INR,
              presentment_price_cents: canonical_price_cents * 80,
              canonical_price_cents:,
              signup_currency_units_per_usd: BigDecimal("80"),
              effective_from: 1.day.ago
            )
            expect(@subscription.reload.indian_card_presentment_in_force?(fixing)).to be(true)
            allow_any_instance_of(MerchantAccount).to receive(:settlement_currency_mismatch_active?).and_return(true)
            expect(@subscription.indian_card_mandate_terms[:currency]).to eq(Currency::USD)
            allow(ErrorNotifier).to receive(:notify)

            result = restart_with_replacement_card

            expect(result).to eq(success: false, error_message: rejected_message)
            @subscription.reload
            expect(@subscription.credit_card).to eq(@credit_card)
            expect(@subscription.stripe_mandate_id).to be_nil
            expect(@subscription).not_to be_indian_card_mandate_held
            expect(@subscription).not_to be_indian_card_mandate_hold_pending
            expect(@subscription.later_charge_presentments.to_a).to eq([fixing])
            expect(ErrorNotifier).to have_received(:notify).with(
              "Indian card update rejected without an active e-mandate",
              hash_including(subscription: @subscription.external_id, terms_match: true, hold_resumable: false)
            )
          end

          context "with an INR listing" do
            before do
              @product.update_column(:price_currency_type, Currency::INR)
              @subscription.original_purchase.update_columns(displayed_price_currency_type: Currency::INR, rate_converted_to_usd: nil)
              Redis::Namespace.new(:currencies, redis: $redis).set("INR", "80")
              restart_with_replacement_card
              expect(@subscription.reload).to be_indian_card_mandate_held
              @mandate_status = "active"
            end

            it "records the fixing the hold skipped before resuming renewals on the saved card" do
              fixing_at_charge = nil
              allow_any_instance_of(described_class).to receive(:charge_user!) do
                fixing_at_charge = @subscription.later_charge_presentments.sole
                { success: true }
              end

              result = restart_with_saved_card

              expect(result[:success]).to be(true)
              expect(fixing_at_charge).to have_attributes(
                presentment_currency: Currency::INR,
                presentment_price_cents: @subscription.reload.current_subscription_price_cents
              )
              expect(@subscription).not_to be_renewal_disabled_due_to_indian_card_mandate
              expect(@subscription).not_to be_indian_card_mandate_hold_pending
              expect(@subscription.credit_card).to eq(replacement_card)
            end

            it "ends the hold and asks once for another card, without charging, when an outdated price fixing appeared during the hold" do
              fixing = @subscription.later_charge_presentments.create!(
                processor: StripeChargeProcessor.charge_processor_id,
                presentment_currency: Currency::INR,
                presentment_price_cents: @subscription.current_subscription_price_cents + 1_000,
                canonical_price_cents: LaterChargePresentment.canonical_price_cents_for(@subscription.original_purchase),
                signup_currency_units_per_usd: BigDecimal("80"),
                effective_from: 1.day.ago
              )
              expect(@subscription.reload.indian_card_presentment_in_force?(fixing)).to be(false)
              mail = instance_double(ActionMailer::MessageDelivery, deliver_later: true)
              allow(CustomerLowPriorityMailer).to receive(:subscription_indian_card_mandate_invalid).and_return(mail)
              allow(ErrorNotifier).to receive(:notify)
              expect_any_instance_of(described_class).not_to receive(:charge_user!)

              result = restart_with_saved_card

              expect(result).to eq(success: false, error_message: Subscription::UpdaterService::HELD_MANDATE_ENDED_MESSAGE)
              @subscription.reload
              expect(@subscription).to be_indian_card_mandate_requires_reauthorization
              expect(@subscription).not_to be_indian_card_mandate_held
              expect(@subscription.later_charge_presentments.to_a).to eq([fixing])
              expect(CustomerLowPriorityMailer).to have_received(:subscription_indian_card_mandate_invalid).with(@subscription.id).once
              expect(mail).to have_received(:deliver_later).with(queue: "low").once
            end

            it "resumes the hold on the unchanged plan before a plan change on the saved card" do
              fixing = @subscription.later_charge_presentments.create!(
                processor: StripeChargeProcessor.charge_processor_id,
                presentment_currency: Currency::INR,
                presentment_price_cents: @subscription.current_subscription_price_cents,
                canonical_price_cents: LaterChargePresentment.canonical_price_cents_for(@subscription.original_purchase),
                signup_currency_units_per_usd: BigDecimal("80"),
                effective_from: 1.day.ago
              )
              expect(@subscription.reload.indian_card_presentment_in_force?(fixing)).to be(true)
              original_variants = @subscription.original_purchase.variant_attributes.to_a
              allow(ErrorNotifier).to receive(:notify)
              allow_any_instance_of(described_class).to receive(:charge_user!).and_return(success: true)

              result = described_class.new(
                subscription: @subscription.reload,
                gumroad_guid: @gumroad_guid,
                params: upgrade_tier_params.merge(perceived_upgrade_price_cents: @new_tier_quarterly_price.price_cents),
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              # The plan change then follows the active-mandate path, which asks for a new mandate after charging.
              expect(result[:success]).to be(true)
              expect(ErrorNotifier).not_to have_received(:notify).with("Held Indian card mandate has an outdated price fixing", anything)
              @subscription.reload
              expect(@subscription).not_to be_indian_card_mandate_hold_pending
              expect(@subscription.original_purchase.variant_attributes.to_a).not_to eq(original_variants)
              expect(@subscription.later_charge_presentments.first).to eq(fixing)
            end

            context "with an in-force fixing and a plan change on the saved card" do
              let(:plan_change_params) { upgrade_tier_params.merge(perceived_upgrade_price_cents: @new_tier_quarterly_price.price_cents) }
              let(:plan_change) do
                described_class.new(
                  subscription: @subscription.reload,
                  gumroad_guid: @gumroad_guid,
                  params: plan_change_params,
                  logged_in_user: @user,
                  remote_ip: @remote_ip,
                )
              end

              before do
                @subscription.later_charge_presentments.create!(
                  processor: StripeChargeProcessor.charge_processor_id,
                  presentment_currency: Currency::INR,
                  presentment_price_cents: @subscription.current_subscription_price_cents,
                  canonical_price_cents: LaterChargePresentment.canonical_price_cents_for(@subscription.original_purchase),
                  signup_currency_units_per_usd: BigDecimal("80"),
                  effective_from: 1.day.ago
                )
                allow(ErrorNotifier).to receive(:notify)
              end

              it "keeps the buyer's contact edits after resuming the hold" do
                allow_any_instance_of(described_class).to receive(:charge_user!).and_return(success: true)
                plan_change_params[:contact_info] = { email: "edited@example.com", zip_code: "10001" }

                expect(plan_change.perform[:success]).to be(true)

                expect(@subscription.reload.original_purchase).to have_attributes(email: "edited@example.com", zip_code: "10001")
              end

              it "does not resume inside the plan change when resuming first did not finish" do
                calls = 0
                allow_any_instance_of(Subscription).to receive(:resume_held_indian_card_mandate!).and_wrap_original do |original, *args, **kwargs|
                  calls += 1
                  calls == 1 ? false : original.call(*args, **kwargs)
                end
                original_variants = @subscription.original_purchase.variant_attributes.to_a
                expect_any_instance_of(described_class).not_to receive(:charge_user!)

                result = plan_change.perform

                expect(result).to eq(success: false, error_message: "There is a temporary problem, please try again (your card was not charged).")
                expect(@subscription.reload).to be_indian_card_mandate_held
                expect(@subscription.original_purchase.variant_attributes.to_a).to eq(original_variants)
              end

              it "queues the charge for an overdue paid membership when the update fails after resuming the hold" do
                @subscription.reload
                expect(@subscription.last_successful_purchase).to be_present
                expect(@subscription).to be_overdue_for_charge
                allow_any_instance_of(described_class).to receive(:charge_user!).and_raise(Subscription::UpdateFailed, "declined")
                RecurringChargeWorker.jobs.clear

                expect(plan_change.perform).to eq(success: false, error_message: "declined")

                expect(@subscription.reload).not_to be_indian_card_mandate_held
                expect(RecurringChargeWorker).to have_enqueued_sidekiq_job(@subscription.id).immediately
              end
            end

            it "does not charge when the fixing cannot be recorded" do
              allow_any_instance_of(Subscription).to receive(:indian_card_recovery_presentment_attributes).and_return(nil)
              allow(ErrorNotifier).to receive(:notify)
              expect_any_instance_of(described_class).not_to receive(:charge_user!)

              result = restart_with_saved_card

              expect(result).to eq(success: false, error_message: "There is a temporary problem, please try again (your card was not charged).")
              expect(@subscription.reload).to be_indian_card_mandate_held
              expect(@subscription.later_charge_presentments).to be_empty
            end
          end
        end

        it "still rejects a pending mandate on a live membership whose renewals are not paused" do
          @subscription.update!(cancelled_at: nil, cancelled_by_buyer: false)

          result = restart_with_replacement_card

          expect(result).to eq(success: false, error_message: rejected_message)
          expect(@subscription.reload.credit_card).to eq(@credit_card)
          expect(@subscription.stripe_mandate_id).to be_nil
        end
      end
    end

    context "non-tiered membership subscription" do
      before :each do
        @credit_card = create(:credit_card)
        @user_credit_card = create(:credit_card)
        @user = create(:user, credit_card: @user_credit_card)

        @product = create(:subscription_product_with_versions)
        @price_cents = @product.default_price_cents
        @yearly_price = create(:price, link: @product, recurrence: BasePrice::Recurrence::YEARLY, price_cents: 10_00)
        @subscription = create(:subscription, link: @product, credit_card: @credit_card, user: @user)
        # confirm that it's a monthly subscription
        expect(@subscription.recurrence).to eq "monthly"

        @originally_subscribed_at = Time.utc(2020, 04, 01)
        travel_to(@originally_subscribed_at) do
          @original_purchase = create(:purchase,
                                      is_original_subscription_purchase: true,
                                      link: @product,
                                      subscription: @subscription,
                                      price_cents: @product.default_price_cents,
                                      credit_card: @credit_card,
                                      variant_attributes: [@product.variants.first])
        end
      end

      after :each do
        travel_back
      end

      context "updating payment method" do
        before :each do
          # update the card while the current billing period is active
          travel_to(@originally_subscribed_at + 1.week)

          @params = {
            id: @subscription.external_id,
            price_id: @subscription.price.external_id,
            perceived_price_cents: @original_purchase.price_cents,
            perceived_upgrade_price_cents: 0,
            quantity: @original_purchase.quantity,
            variants: [@original_purchase.variant_attributes.first.external_id],
          }
        end

        context "to another card" do
          it "updates the card on file" do
            params = StripePaymentMethodHelper.success.to_stripejs_params(prepare_future_payments: true).merge(@params)

            expect do
              result = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              expect(result[:success]).to eq true
              expect(result[:success_message]).to eq "Your membership has been updated."
              @subscription.reload
              @user.reload
              expect(@subscription.credit_card).to be
              expect(@subscription.credit_card).not_to eq @credit_card
              expect(@user.credit_card).to be
              expect(@user.credit_card).to eq @user_credit_card
              expect(@user.credit_card).not_to eq @credit_card
            end.not_to change { @subscription.reload.purchases.count }
          end
        end

        context "to a card that requires an e-mandate" do
          it "updates the card on file" do
            params = StripePaymentMethodHelper.success_indian_card_mandate.to_stripejs_params(prepare_future_payments: true).merge(@params)

            expect do
              result = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              expect(result[:success]).to eq true
              expect(@subscription.reload.credit_card).to be
              expect(@subscription.credit_card).not_to eq @credit_card
              expect(@user.reload.credit_card).to eq @user_credit_card
              expect(@user.credit_card).not_to eq @credit_card
            end.not_to change { @subscription.reload.purchases.count }
          end
        end

        context "to PayPal via Braintree" do
          it "updates the card on file" do
            # generate braintree data
            transient_customer_store_key = BraintreeChargeableTransientCustomer.tokenize_nonce_to_transient_customer(
              Braintree::Test::Nonce::PayPalFuturePayment,
              "transient-customer-token-key",
            ).try(:transient_customer_store_key)

            params = {
              braintree_transient_customer_store_key: transient_customer_store_key,
              braintree_device_data: { dummy_session_id: "dummy" }.to_json,
            }.merge(@params)

            expect do
              result = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              expect(result[:success]).to eq true
              expect(result[:success_message]).to eq "Your membership has been updated."

              @subscription.reload
              expect(@subscription.credit_card).to be
              expect(@subscription.credit_card).not_to eq @credit_card
              expect(@subscription.credit_card.card_type).to eq "paypal"
              expect(@user.reload.credit_card).not_to eq @subscription.credit_card
            end.not_to change { @subscription.reload.purchases.count }
          end
        end
      end

      context "restarting" do
        let(:params) do
          {
            id: @subscription.external_id,
            price_id: @subscription.price.external_id,
            perceived_price_cents: @original_purchase.price_cents,
            perceived_upgrade_price_cents: 0,
            quantity: @original_purchase.quantity,
            use_existing_card: true,
            variants: [@original_purchase.variant_attributes.first.external_id],
          }
        end

        context "when subscription is pending cancellation (within the last billed period)" do
          before :each do
            @subscription.update!(cancelled_at: @originally_subscribed_at + 2.weeks, cancelled_by_buyer: true)
            travel_to(@originally_subscribed_at + 3.weeks)
          end

          it "restarts the membership and does not charge the user" do
            expect do
              result = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              expect(result[:success]).to eq true
              expect(result[:success_message]).to eq "Membership restarted"
              expect(@subscription.reload.cancelled_at).to be_nil
            end.not_to change { @subscription.reload.purchases.not_is_original_subscription_purchase.count }
          end
        end

        context "when subscription has been cancelled" do
          before :each do
            @subscription.update!(cancelled_at: @originally_subscribed_at + 2.weeks, cancelled_by_buyer: true)
            travel_to(@originally_subscribed_at + 5.weeks)
          end

          it "restarts the membership and charges the user" do
            expect do
              result = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params: params.merge(perceived_upgrade_price_cents: @original_purchase.displayed_price_cents),
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform

              expect(result[:success]).to eq true
              expect(result[:success_message]).to eq "Membership restarted"
              expect(@subscription.reload.cancelled_at).to be_nil
            end.to change { @subscription.reload.purchases.successful.not_is_original_subscription_purchase.count }.by(1)
          end
        end
      end

      context "changing plans" do
        context "upgrading recurrence" do
          let(:params) do
            {
              id: @subscription.external_id,
              price_id: @yearly_price.external_id,
              perceived_price_cents: @yearly_price.price_cents,
              perceived_upgrade_price_cents: 10_00,
              quantity: @original_purchase.quantity,
              variants: @original_purchase.variant_attributes,
              use_existing_card: true
            }
          end

          before { travel_to(@subscription.end_time_of_subscription + 1.day) }

          it "makes the change and charges the user" do
            expect do
              result = Subscription::UpdaterService.new(
                subscription: @subscription,
                gumroad_guid: @gumroad_guid,
                params:,
                logged_in_user: @user,
                remote_ip: @remote_ip,
              ).perform
              expect(result[:success]).to eq true
            end.to change { @subscription.reload.purchases.successful.count }.by(1)
               .and change { @subscription.purchases.not_charged.count }.by(1)

            expect(@subscription.price).to eq @yearly_price
            new_template_purchase = @subscription.original_purchase
            expect(new_template_purchase.id).not_to eq @original_purchase.id
            expect(new_template_purchase.displayed_price_cents).to eq 10_00
            last_charge = @subscription.purchases.successful.last
            expect(last_charge.id).not_to eq @original_purchase.id
            expect(last_charge.displayed_price_cents).to eq 10_00
          end

          it "does not send a subscription_updated notification" do
            result = Subscription::UpdaterService.new(
              subscription: @subscription,
              gumroad_guid: @gumroad_guid,
              params:,
              logged_in_user: @user,
              remote_ip: @remote_ip,
            ).perform
            expect(result[:success]).to eq true

            expect(PostToPingEndpointsWorker).not_to have_enqueued_sidekiq_job(nil, nil, ResourceSubscription::SUBSCRIPTION_UPDATED_RESOURCE_NAME, @subscription.id, anything)
          end
        end
      end
    end

    context "buyer-aware fallback pricing" do
      let(:logged_in_user) { create(:user) }
      let(:subscription) { instance_double(Subscription) }
      let(:service) do
        described_class.new(
          subscription:,
          gumroad_guid: "abc123",
          params: {},
          logged_in_user:,
          remote_ip: "127.0.0.1",
        )
      end

      it "uses the logged in user when validating the unchanged plan price" do
        expect(subscription).to receive(:current_subscription_price_cents).with(authenticated_offer_code_buyer: logged_in_user).and_return(12_34)

        expect(service.send(:new_price_cents)).to eq(12_34)
      end

      it "uses the logged in user when checking whether the subscription price changed" do
        service.original_purchase = instance_double(Purchase, quantity: 2)
        allow(service).to receive(:pwyw?).and_return(false)
        allow(subscription).to receive(:send).with(:tier_price).and_return(instance_double(Price, price_cents: 6_17))
        expect(subscription).to receive(:current_subscription_price_cents).with(authenticated_offer_code_buyer: logged_in_user).and_return(12_34)

        expect(service.send(:price_changed?)).to eq(false)
      end

      it "passes the logged in user when charging an immediate update" do
        service.is_resubscribing = false
        upgrade_purchase = instance_double(Purchase,
                                           successful?: true,
                                           test_successful?: false,
                                           in_progress?: false,
                                           errors: double(full_messages: []),
                                           error_code: nil,
                                           external_id: "upgrade-purchase")
        allow(service).to receive(:amount_owed).and_return(12_34)
        allow(service).to receive(:prorated_discount_price_cents).and_return(0)
        allow(service).to receive(:upgrade?).and_return(true)
        allow(service).to receive(:use_existing_card?).and_return(true)
        allow(service).to receive(:send_subscription_updated_api_notification)
        allow(service).to receive(:same_variants?).and_return(true)
        allow(service).to receive(:success_message).and_return("Your membership has been updated.")
        allow(subscription).to receive(:credit_card_to_charge).and_return(nil)
        expect(subscription).to receive(:charge!).with(
          override_params: hash_including(perceived_price_cents: 12_34, is_upgrade_purchase: true),
          from_failed_charge_email: nil,
          off_session: true,
          authenticated_offer_code_buyer: logged_in_user,
        ).and_return(upgrade_purchase)

        expect(service.send(:charge_user!)[:success]).to eq(true)
      end

      it "keeps a buyer-present update on-session when the saved payment method is recurring UPI" do
        service.is_resubscribing = false
        upgrade_purchase = instance_double(Purchase,
                                           successful?: true,
                                           test_successful?: false,
                                           in_progress?: false,
                                           errors: double(full_messages: []),
                                           error_code: nil,
                                           external_id: "upgrade-purchase")
        saved_upi = instance_double(CreditCard, requires_mandate?: false, recurring_upi?: true)
        allow(service).to receive(:amount_owed).and_return(12_34)
        allow(service).to receive(:prorated_discount_price_cents).and_return(0)
        allow(service).to receive(:upgrade?).and_return(true)
        allow(service).to receive(:use_existing_card?).and_return(true)
        allow(service).to receive(:send_subscription_updated_api_notification)
        allow(service).to receive(:same_variants?).and_return(true)
        allow(service).to receive(:success_message).and_return("Your membership has been updated.")
        allow(subscription).to receive(:credit_card_to_charge).and_return(saved_upi)
        expect(subscription).to receive(:charge!).with(
          override_params: hash_including(perceived_price_cents: 12_34, is_upgrade_purchase: true),
          from_failed_charge_email: nil,
          off_session: false,
          authenticated_offer_code_buyer: logged_in_user,
        ).and_return(upgrade_purchase)

        expect(service.send(:charge_user!)[:success]).to eq(true)
      end
    end

    context "when the charge defers on missing Stripe settlement data" do
      let(:logged_in_user) { create(:user) }
      let(:subscription) { instance_double(Subscription) }
      let(:service) do
        described_class.new(
          subscription:,
          gumroad_guid: "abc123",
          params: {},
          logged_in_user:,
          remote_ip: "127.0.0.1",
        )
      end
      let(:pending_purchase) do
        instance_double(Purchase,
                        successful?: false,
                        test_successful?: false,
                        in_progress?: true,
                        pending_buyer_presentment_settlement?: true,
                        charge_intent: nil,
                        errors: double(full_messages: []),
                        error_code: nil)
      end

      before do
        allow(service).to receive(:amount_owed).and_return(12_34)
        allow(service).to receive(:prorated_discount_price_cents).and_return(0)
        allow(service).to receive(:upgrade?).and_return(true)
        allow(service).to receive(:use_existing_card?).and_return(true)
        allow(service).to receive(:send_subscription_updated_api_notification)
        allow(service).to receive(:same_variants?).and_return(true)
        allow(service).to receive(:success_message).and_return("Your membership has been updated.")
        allow(subscription).to receive(:credit_card_to_charge).and_return(nil)
        allow(subscription).to receive(:charge!).and_return(pending_purchase)
      end

      it "reports success without a content link when the charged purchase awaits settlement" do
        service.is_resubscribing = false

        result = service.send(:charge_user!)

        expect(result[:success]).to eq(true)
        expect(result).not_to have_key(:next)
      end

      it "does not unsubscribe a resubscription whose charge awaits settlement" do
        service.is_resubscribing = true
        expect(subscription).not_to receive(:unsubscribe_and_fail!)

        expect(service.send(:charge_user!)[:success]).to eq(true)
      end
    end

    context "when restarting with offer code changes" do
      let(:free_trial) { false }

      before :each do
        setup_subscription

        @offer_code = create(:offer_code, amount_cents: nil, amount_percentage: 25, products: [@product], user: @product.user)
        @original_purchase.update!(offer_code: @offer_code)
        @original_purchase.create_purchase_offer_code_discount!(
          offer_code: @offer_code,
          offer_code_amount: 25,
          offer_code_is_percent: true,
          pre_discount_minimum_price_cents: @original_purchase.minimum_paid_price_cents_per_unit_before_discount
        )

        @remote_ip = "11.22.33.44"
        @gumroad_guid = "abc123"

        allow_any_instance_of(Purchase).to receive(:mandate_options_for_stripe).and_return({
                                                                                             payment_method_options: {
                                                                                               card: {
                                                                                                 mandate_options: {
                                                                                                   reference: StripeChargeProcessor::MANDATE_PREFIX + SecureRandom.hex,
                                                                                                   amount_type: "maximum",
                                                                                                   amount: 100_00,
                                                                                                   start_date: Time.current.to_i,
                                                                                                   interval: "sporadic",
                                                                                                   supported_types: ["india"]
                                                                                                 }
                                                                                               }
                                                                                             }
                                                                                           })

        travel_to(@originally_subscribed_at + 4.months)
        @subscription.update!(cancelled_at: 1.day.ago, cancelled_by_buyer: true)
      end

      let(:restart_params) do
        {
          price_id: @quarterly_product_price.external_id,
          variants: [@original_tier.external_id],
          quantity: 1,
          use_existing_card: true,
          perceived_price_cents: @original_tier_quarterly_price.price_cents,
          perceived_upgrade_price_cents: @original_tier_quarterly_price.price_cents,
        }
      end

      it "removes a discount at renewal when a covered restart quotes the full price",
         vcr: { cassette_name: "Subscription_UpdaterService/_perform/when_restarting_with_offer_code_changes/clears_the_discount_when_restarting_without_an_offer_code" } do
        travel_to(@originally_subscribed_at + 1.month)
        @subscription.update!(cancelled_at: 1.day.ago, deactivated_at: 1.day.ago)
        full_price = @product.price_cents + @original_tier_quarterly_price.price_cents
        params = restart_params.merge(clear_discount: true, perceived_price_cents: full_price, perceived_upgrade_price_cents: 0)
        service = described_class.new(subscription: @subscription, gumroad_guid: @gumroad_guid, params:, logged_in_user: @user, remote_ip: @remote_ip)

        charges = @subscription.purchases.successful.count
        expect(service.perform).to include(success: true)
        expect(@subscription.reload.purchases.successful.count).to eq(charges)
        expect(@subscription.original_purchase.offer_code).to be_nil
        expect(@subscription.next_charge_price_cents).to eq(full_price)
      end

      it "clears the discount when restarting without an offer code" do
        original_purchase = @subscription.original_purchase
        expect(original_purchase.purchase_offer_code_discount).to be_present

        full_price = @product.price_cents + @original_tier_quarterly_price.price_cents

        expect(@subscription).to receive(:send_restart_notifications!)
        result = described_class.new(
          subscription: @subscription,
          gumroad_guid: @gumroad_guid,
          params: restart_params.merge(
            clear_discount: true,
            perceived_price_cents: full_price,
            perceived_upgrade_price_cents: full_price,
          ),
          logged_in_user: @user,
          remote_ip: @remote_ip,
        ).perform

        expect(result[:success]).to eq true
        new_purchase = @subscription.reload.original_purchase
        expect(new_purchase.id).not_to eq(original_purchase.id)
        expect(new_purchase.offer_code).to be_nil
        expect(new_purchase.purchase_offer_code_discount).to be_nil
      end

      it "requires new mandate terms when a restart clears the discount",
         vcr: { cassette_name: "Subscription_UpdaterService/_perform/inventory_counter_cache/does_not_double-count_when_resubscribing_with_a_tier_change" } do
        Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
        @credit_card.update!(card_country: Compliance::Countries::IND.alpha2)
        @subscription.update!(stripe_mandate_id: "mandate_discounted_terms")
        mandate = Stripe::Mandate.construct_from(
          id: "mandate_discounted_terms",
          status: "active",
          payment_method: @credit_card.processor_payment_method_id
        )
        allow(ChargeProcessor).to receive(:get_mandate).and_return(mandate)
        allow(@subscription).to receive(:send_restart_notifications!)
        full_price = @product.price_cents + @original_tier_quarterly_price.price_cents
        allow(@subscription).to receive(:indian_card_mandate_terms).and_return(
          { amount: full_price * 75 / 100, currency: Currency::USD, interval: "month", interval_count: 3 },
          { amount: full_price, currency: Currency::USD, interval: "month", interval_count: 3 }
        )
        service = described_class.new(
          subscription: @subscription,
          gumroad_guid: @gumroad_guid,
          params: restart_params.merge(
            clear_discount: true,
            perceived_price_cents: full_price,
            perceived_upgrade_price_cents: full_price,
          ),
          logged_in_user: @user,
          remote_ip: @remote_ip,
        )
        allow(service).to receive(:should_charge_user?).and_return(false)

        expect(service.perform).to include(success: true)
        expect(@subscription.reload).to be_renewal_disabled_due_to_indian_card_mandate
        expect(@subscription).to be_indian_card_mandate_requires_reauthorization
        expect(@subscription.stripe_mandate_id).to eq("mandate_discounted_terms")
      ensure
        Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
      end

      it "updates the discount when the seller changed the offer code percentage" do
        original_discount = @subscription.original_purchase.purchase_offer_code_discount
        expect(original_discount.offer_code_amount).to eq(25)

        @offer_code.update!(amount_percentage: 50)
        new_perceived = @original_tier_quarterly_price.price_cents - @offer_code.amount_off(@original_tier_quarterly_price.price_cents)

        expect(@subscription).to receive(:send_restart_notifications!)
        result = described_class.new(
          subscription: @subscription,
          gumroad_guid: @gumroad_guid,
          params: restart_params.merge(
            offer_code: @offer_code,
            perceived_price_cents: new_perceived,
            perceived_upgrade_price_cents: new_perceived,
          ),
          logged_in_user: @user,
          remote_ip: @remote_ip,
        ).perform

        expect(result[:success]).to eq true
        new_purchase = @subscription.reload.original_purchase
        new_discount = new_purchase.purchase_offer_code_discount
        expect(new_discount).to be_present
        expect(new_discount.offer_code).to eq(@offer_code)
        expect(new_discount.offer_code_amount).to eq(50)
        expect(new_discount.offer_code_is_percent).to eq(true)
      end

      it "updates the discount snapshot when the seller changes its cart application mode",
         vcr: { cassette_name: "Subscription_UpdaterService/_perform/inventory_counter_cache/does_not_double-count_when_resubscribing_with_a_tier_change" } do
        original_purchase = @subscription.original_purchase
        original_discount = original_purchase.purchase_offer_code_discount
        @offer_code.update!(amount_cents: 100, amount_percentage: nil)
        original_discount.update!(offer_code_amount: 100, offer_code_is_percent: false, once_per_cart: false)
        @offer_code.update!(once_per_cart: true)
        new_perceived = @original_tier_quarterly_price.price_cents - @offer_code.amount_cents

        expect(@subscription).to receive(:send_restart_notifications!)
        result = described_class.new(
          subscription: @subscription,
          gumroad_guid: @gumroad_guid,
          params: restart_params.merge(
            offer_code: @offer_code,
            perceived_price_cents: new_perceived,
            perceived_upgrade_price_cents: new_perceived,
          ),
          logged_in_user: @user,
          remote_ip: @remote_ip,
        ).perform

        expect(result[:success]).to eq true
        new_purchase = @subscription.reload.original_purchase
        expect(new_purchase.id).not_to eq(original_purchase.id)
        expect(new_purchase.purchase_offer_code_discount.once_per_cart).to be(true)
      end

      it "retains the chosen PWYW price with an existing exact-zero once-per-cart discount",
         vcr: { cassette_name: "Subscription_UpdaterService/_perform/inventory_counter_cache/does_not_drift_link_or_variant_cache_on_a_non-immediate_downgrade" } do
        chosen_price = @original_tier_yearly_price.price_cents + 2_00
        @original_tier.update!(customizable_price: true)
        @offer_code.update!(amount_cents: chosen_price, amount_percentage: nil, once_per_cart: true)
        original_purchase = @subscription.original_purchase
        original_purchase.update!(
          displayed_price_cents: 0,
          price_cents: 0,
          total_transaction_cents: 0,
          stripe_transaction_id: nil,
          stripe_fingerprint: nil,
          charge_processor_id: nil,
          merchant_account: nil
        )
        original_purchase.purchase_offer_code_discount.update!(
          offer_code_amount: chosen_price,
          offer_code_is_percent: false,
          once_per_cart: true,
          pre_discount_displayed_price_cents: chosen_price
        )

        expect(@subscription).to receive(:send_restart_notifications!)
        result = described_class.new(
          subscription: @subscription,
          gumroad_guid: @gumroad_guid,
          params: restart_params.merge(
            price_id: @yearly_product_price.external_id,
            price_range: chosen_price,
            perceived_price_cents: 0,
            perceived_upgrade_price_cents: 0,
          ),
          logged_in_user: @user,
          remote_ip: @remote_ip,
        ).perform

        expect(result[:success]).to eq(true)
        new_purchase = @subscription.reload.original_purchase
        expect(new_purchase.id).not_to eq(original_purchase.id)
        expect(new_purchase.purchase_offer_code_discount.pre_discount_displayed_price_cents).to eq(chosen_price)
        expect(new_purchase.displayed_price_cents_before_offer_code).to eq(chosen_price)
      end

      it "applies a different offer code when provided" do
        new_offer_code = create(:offer_code, code: "newcode", amount_cents: nil, amount_percentage: 15, products: [@product], user: @product.user)
        new_perceived = @original_tier_quarterly_price.price_cents - new_offer_code.amount_off(@original_tier_quarterly_price.price_cents)

        expect(@subscription).to receive(:send_restart_notifications!)
        expect(@subscription).to receive(:update_current_plan!).with(hash_including(authenticated_offer_code_buyer: @user)).and_call_original
        result = described_class.new(
          subscription: @subscription,
          gumroad_guid: @gumroad_guid,
          params: restart_params.merge(
            offer_code: new_offer_code,
            perceived_price_cents: new_perceived,
            perceived_upgrade_price_cents: new_perceived,
          ),
          logged_in_user: @user,
          remote_ip: @remote_ip,
        ).perform

        expect(result[:success]).to eq true
        new_purchase = @subscription.reload.original_purchase
        expect(new_purchase.offer_code).to eq(new_offer_code)
        new_discount = new_purchase.purchase_offer_code_discount
        expect(new_discount).to be_present
        expect(new_discount.offer_code).to eq(new_offer_code)
        expect(new_discount.offer_code_amount).to eq(15)
        expect(new_discount.offer_code_is_percent).to eq(true)
      end

      it "does not update the plan when the same unchanged offer code is provided" do
        original_purchase_id = @subscription.original_purchase.id

        expect(@subscription).to receive(:send_restart_notifications!)

        result = described_class.new(
          subscription: @subscription,
          gumroad_guid: @gumroad_guid,
          params: restart_params.merge(offer_code: @offer_code),
          logged_in_user: @user,
          remote_ip: @remote_ip,
        ).perform

        expect(result[:success]).to eq true
        expect(@subscription.reload.original_purchase.id).to eq(original_purchase_id)
      end
    end

    context "when restarting a completed installment plan" do
      it "returns an error and does not restart the subscription" do
        purchase = create(:installment_plan_purchase)
        subscription = purchase.subscription
        product = subscription.link

        subscription.update_columns(
          charge_occurrence_count: product.installment_plan.number_of_installments,
          user_requested_cancellation_at: 1.day.ago,
          ended_at: 1.day.ago
        )

        (product.installment_plan.number_of_installments - 1).times do
          create(:purchase, link: product, subscription: subscription, purchaser: subscription.user)
        end

        result = described_class.new(
          subscription: subscription,
          params: { is_resubscribing: true },
          logged_in_user: subscription.user,
          remote_ip: "127.0.0.1",
          gumroad_guid: "abc123",
        ).perform

        expect(result[:success]).to eq(false)
        expect(result[:error_message]).to eq("This installment plan has already been completed and cannot be restarted.")
      end
    end

    context "inventory counter cache" do
      before :each do
        setup_subscription
        @gumroad_guid = "abc123"
        @remote_ip = "11.22.33.44"
        travel_to(@originally_subscribed_at + 1.month)
      end

      it "does not drift link or variant cache on a non-immediate downgrade" do
        product = @product.reload
        original_tier = @original_tier.reload
        lower_tier = @lower_tier.reload

        link_before = product.sales_count_for_inventory_cache.to_i
        original_tier_before = original_tier.sales_count_for_inventory_cache.to_i
        lower_tier_before = lower_tier.sales_count_for_inventory_cache.to_i

        params = {
          price_id: @quarterly_product_price.external_id,
          variants: [@lower_tier.external_id],
          quantity: 1,
          use_existing_card: true,
          perceived_price_cents: @lower_tier_quarterly_price.price_cents,
          perceived_upgrade_price_cents: 0,
        }

        result = Subscription::UpdaterService.new(
          subscription: @subscription,
          gumroad_guid: @gumroad_guid,
          params:,
          logged_in_user: @user,
          remote_ip: @remote_ip,
        ).perform
        expect(result[:success]).to eq(true)

        expect(product.reload.sales_count_for_inventory_cache.to_i).to eq(link_before)
        expect(original_tier.reload.sales_count_for_inventory_cache.to_i).to eq(original_tier_before)
        expect(lower_tier.reload.sales_count_for_inventory_cache.to_i).to eq(lower_tier_before)
      end

      it "credits the new variant on an immediate tier upgrade and decrements the previous tier" do
        product = @product.reload
        original_tier = @original_tier.reload
        new_tier = @new_tier.reload

        link_before = product.sales_count_for_inventory_cache.to_i
        original_tier_before = original_tier.sales_count_for_inventory_cache.to_i
        new_tier_before = new_tier.sales_count_for_inventory_cache.to_i

        params = {
          price_id: @quarterly_product_price.external_id,
          variants: [@new_tier.external_id],
          quantity: 1,
          use_existing_card: true,
          perceived_price_cents: @new_tier_quarterly_price.price_cents,
          perceived_upgrade_price_cents: @new_tier_quarterly_upgrade_cost_after_one_month,
        }

        result = Subscription::UpdaterService.new(
          subscription: @subscription,
          gumroad_guid: @gumroad_guid,
          params:,
          logged_in_user: @user,
          remote_ip: @remote_ip,
        ).perform
        expect(result[:success]).to eq(true)

        expect(product.reload.sales_count_for_inventory_cache.to_i).to eq(link_before)
        expect(original_tier.reload.sales_count_for_inventory_cache.to_i).to eq(original_tier_before - 1)
        expect(new_tier.reload.sales_count_for_inventory_cache.to_i).to eq(new_tier_before + 1)
      end

      it "does not double-count when resubscribing with a tier change" do
        travel_to(@originally_subscribed_at + 4.months)
        @subscription.update!(cancelled_at: 1.day.ago, cancelled_by_buyer: true)
        @subscription.deactivate!

        product = @product.reload
        original_tier = @original_tier.reload
        new_tier = @new_tier.reload

        link_after_deactivate = product.sales_count_for_inventory_cache.to_i
        original_tier_after_deactivate = original_tier.sales_count_for_inventory_cache.to_i
        new_tier_after_deactivate = new_tier.sales_count_for_inventory_cache.to_i

        params = {
          price_id: @quarterly_product_price.external_id,
          variants: [@new_tier.external_id],
          quantity: 1,
          use_existing_card: true,
          perceived_price_cents: @new_tier_quarterly_price.price_cents,
          perceived_upgrade_price_cents: @new_tier_quarterly_price.price_cents,
        }

        result = Subscription::UpdaterService.new(
          subscription: @subscription,
          gumroad_guid: @gumroad_guid,
          params:,
          logged_in_user: @user,
          remote_ip: @remote_ip,
        ).perform
        expect(result[:success]).to eq(true)

        expect(product.reload.sales_count_for_inventory_cache.to_i).to eq(link_after_deactivate + 1)
        expect(original_tier.reload.sales_count_for_inventory_cache.to_i).to eq(original_tier_after_deactivate)
        expect(new_tier.reload.sales_count_for_inventory_cache.to_i).to eq(new_tier_after_deactivate + 1)
      end
    end
  end

  describe "Indian card mandate validation" do
    let(:seller) { create(:user) }
    let(:product) { create(:subscription_product, user: seller) }
    let(:merchant_account) do
      create(
        :merchant_account,
        user: nil,
        charge_processor_id: StripeChargeProcessor.charge_processor_id,
        charge_processor_merchant_id: nil
      )
    end
    let(:subscription) { create(:subscription, link: product) }
    let!(:original_purchase) do
      create(
        :membership_purchase,
        link: product,
        subscription:,
        is_original_subscription_purchase: true,
        merchant_account:
      )
    end
    let(:replacement_card) do
      CreditCard.create!(
        charge_processor_id: StripeChargeProcessor.charge_processor_id,
        stripe_customer_id: "cus_replacement",
        processor_payment_method_id: "pm_replacement",
        stripe_fingerprint: "fingerprint_replacement",
        visual: "**** **** **** 4242",
        card_type: CardType::VISA,
        card_country: Compliance::Countries::IND.alpha2,
        expiry_month: 12,
        expiry_year: 2030,
        json_data: { stripe_setup_intent_id: "seti_replacement" }
      )
    end
    let(:stripe_chargeable) do
      StripeChargeablePaymentMethod.new(
        "pm_replacement",
        zip_code: "12345",
        product_permalink: product.unique_permalink
      )
    end
    let(:mandate_options) do
      terms = subscription.indian_card_mandate_terms
      Stripe::StripeObject.construct_from(
        amount_type: "maximum",
        amount: terms[:amount],
        currency: terms[:currency],
        reference: StripeChargeProcessor.indian_card_mandate_reference(subscription.external_id),
        interval: terms[:interval],
        interval_count: terms[:interval_count],
        supported_types: ["india"]
      )
    end
    let(:service) do
      described_class.new(
        subscription:,
        params: {},
        logged_in_user: nil,
        gumroad_guid: "guid",
        remote_ip: "127.0.0.1"
      ).tap do |instance|
        instance.original_purchase = original_purchase
        instance.chargeable = instance_double(Chargeable, get_chargeable_for: stripe_chargeable)
      end
    end

    before do
      allow(MerchantAccount).to receive(:gumroad)
        .with(StripeChargeProcessor.charge_processor_id)
        .and_return(merchant_account)
      Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller)
    end

    after do
      Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller)
    end

    it "accepts an active mandate and clears the renewal stop" do
      subscription.update_flag!(:renewal_disabled_due_to_indian_card_mandate, true, true)
      subscription.update_flag!(:indian_card_mandate_requires_reauthorization, true, true)
      subscription.reload
      setup_intent = instance_double(
        StripeSetupIntent,
        succeeded?: true,
        mandate: "mandate_active",
        payment_method_id: "pm_replacement",
        customer_id: "cus_replacement",
        usage: "off_session",
        metadata: { gumroad_subscription_id: subscription.external_id },
        card_mandate_options: mandate_options
      )
      mandate = Stripe::Mandate.construct_from(
        id: "mandate_active",
        status: "active",
        payment_method: "pm_replacement"
      )
      allow(ChargeProcessor).to receive(:get_setup_intent).and_return(setup_intent)
      allow(ChargeProcessor).to receive(:get_mandate).and_return(mandate)
      expect(subscription).to receive(:indian_card_mandate_terms).with(
        billing_info: nil,
        authenticated_offer_code_buyer: nil,
        fixed_rate: nil
      ).and_call_original

      mandate_validation = service.send(:validate_indian_card_mandate!, replacement_card)
      service.send(:update_subscription_credit_card!, replacement_card, **mandate_validation)

      expect(stripe_chargeable.validated_stripe_mandate_id).to eq("mandate_active")
      expect(subscription.reload.credit_card).to eq(replacement_card)
      expect(subscription).not_to be_renewal_disabled_due_to_indian_card_mandate
      expect(subscription).not_to be_indian_card_mandate_requires_reauthorization
      expect(subscription.stripe_mandate_id).to eq("mandate_active")
    end

    it "validates against the rate stamped on the setup intent after a cache refresh" do
      product.update_column(:price_currency_type, Currency::INR)
      original_purchase.update_columns(
        displayed_price_currency_type: Currency::INR,
        displayed_price_cents: 80_000,
        price_cents: 10_00,
        total_transaction_cents: 10_00,
        rate_converted_to_usd: "80"
      )
      currencies = Redis::Namespace.new(:currencies, redis: $redis)
      currencies.set("INR", "80")
      subscription.update_flag!(:renewal_disabled_due_to_indian_card_mandate, true, true)
      subscription.update_flag!(:indian_card_mandate_requires_reauthorization, true, true)
      subscription.reload

      terms, mandate_rate = subscription.indian_card_mandate_terms_with_rate
      expect(terms).to include(currency: Currency::INR)
      expect(mandate_rate).to eq("80.0")
      stamped_mandate_options = Stripe::StripeObject.construct_from(
        amount_type: "maximum",
        amount: terms[:amount],
        currency: terms[:currency],
        reference: StripeChargeProcessor.indian_card_mandate_reference(subscription.external_id),
        interval: terms[:interval],
        interval_count: terms[:interval_count],
        supported_types: ["india"]
      )
      setup_intent = instance_double(
        StripeSetupIntent,
        succeeded?: true,
        mandate: "mandate_inr_pinned",
        payment_method_id: "pm_replacement",
        customer_id: "cus_replacement",
        usage: "off_session",
        metadata: {
          gumroad_subscription_id: subscription.external_id,
          gumroad_mandate_rate: mandate_rate
        },
        card_mandate_options: stamped_mandate_options
      )
      mandate = Stripe::Mandate.construct_from(
        id: "mandate_inr_pinned",
        status: "active",
        payment_method: "pm_replacement"
      )
      allow(ChargeProcessor).to receive(:get_setup_intent).and_return(setup_intent)
      allow(ChargeProcessor).to receive(:get_mandate).and_return(mandate)

      currencies.set("INR", "85")

      mandate_validation = service.send(:validate_indian_card_mandate!, replacement_card)
      service.send(:update_subscription_credit_card!, replacement_card, **mandate_validation)

      subscription.reload
      expect(subscription.stripe_mandate_id).to eq("mandate_inr_pinned")
      expect(subscription).not_to be_indian_card_mandate_requires_reauthorization
    end

    it "restores the renewal fixing after a prorated upgrade re-fixes its own amount" do
      product.update_column(:price_currency_type, Currency::INR)
      original_purchase.update_columns(
        displayed_price_currency_type: Currency::INR,
        displayed_price_cents: 80_000,
        price_cents: 10_00,
        total_transaction_cents: 10_00,
        rate_converted_to_usd: "80"
      )
      Redis::Namespace.new(:currencies, redis: $redis).set("INR", "80")
      subscription.update_flag!(:renewal_disabled_due_to_indian_card_mandate, true, true)
      subscription.update_flag!(:indian_card_mandate_requires_reauthorization, true, true)
      subscription.reload
      terms = subscription.indian_card_mandate_terms
      stamped_mandate_options = Stripe::StripeObject.construct_from(
        amount_type: "maximum",
        amount: terms[:amount],
        currency: terms[:currency],
        reference: StripeChargeProcessor.indian_card_mandate_reference(subscription.external_id),
        interval: terms[:interval],
        interval_count: terms[:interval_count],
        supported_types: ["india"]
      )
      setup_intent = instance_double(
        StripeSetupIntent,
        succeeded?: true,
        mandate: "mandate_inr_upgrade",
        payment_method_id: "pm_replacement",
        customer_id: "cus_replacement",
        usage: "off_session",
        metadata: { gumroad_subscription_id: subscription.external_id },
        card_mandate_options: stamped_mandate_options
      )
      mandate = Stripe::Mandate.construct_from(
        id: "mandate_inr_upgrade",
        status: "active",
        payment_method: "pm_replacement"
      )
      allow(ChargeProcessor).to receive(:get_setup_intent).and_return(setup_intent)
      allow(ChargeProcessor).to receive(:get_mandate).and_return(mandate)

      mandate_validation = service.send(:validate_indian_card_mandate!, replacement_card)
      service.send(:update_subscription_credit_card!, replacement_card, **mandate_validation)

      # The fixing exists before the charge, so a required-INR upgrade can proceed.
      expect(subscription.reload.current_later_charge_presentment).to have_attributes(
        presentment_price_cents: 80_000
      )

      # The prorated upgrade re-fixed its own amount during the charge.
      subscription.later_charge_presentments.create!(
        processor: StripeChargeProcessor.charge_processor_id,
        presentment_currency: Currency::INR,
        presentment_price_cents: 30_000,
        canonical_price_cents: 3_75,
        signup_currency_units_per_usd: BigDecimal("80"),
        effective_from: Time.current
      )

      service.send(:record_mandate_presentment_after_charge!)

      expect(subscription.reload.current_later_charge_presentment).to have_attributes(
        presentment_currency: Currency::INR,
        presentment_price_cents: 80_000
      )
    end

    it "recovers a listed-INR membership with no stored fixing through an INR reauthorization" do
      product.update_column(:price_currency_type, Currency::INR)
      original_purchase.update_columns(
        displayed_price_currency_type: Currency::INR,
        displayed_price_cents: 80_000,
        price_cents: 10_00,
        total_transaction_cents: 10_00,
        rate_converted_to_usd: "80"
      )
      Redis::Namespace.new(:currencies, redis: $redis).set("INR", "80")
      subscription.update_flag!(:renewal_disabled_due_to_indian_card_mandate, true, true)
      subscription.update_flag!(:indian_card_mandate_requires_reauthorization, true, true)
      subscription.reload

      expect(subscription.indian_card_mandate_terms).to include(currency: Currency::INR)

      setup_intent = instance_double(
        StripeSetupIntent,
        succeeded?: true,
        mandate: "mandate_inr_recovery",
        payment_method_id: "pm_replacement",
        customer_id: "cus_replacement",
        usage: "off_session",
        metadata: { gumroad_subscription_id: subscription.external_id },
        card_mandate_options: mandate_options
      )
      mandate = Stripe::Mandate.construct_from(
        id: "mandate_inr_recovery",
        status: "active",
        payment_method: "pm_replacement"
      )
      allow(ChargeProcessor).to receive(:get_setup_intent).and_return(setup_intent)
      allow(ChargeProcessor).to receive(:get_mandate).and_return(mandate)

      mandate_validation = service.send(:validate_indian_card_mandate!, replacement_card)
      service.send(:update_subscription_credit_card!, replacement_card, **mandate_validation)

      subscription.reload
      expect(subscription).not_to be_renewal_disabled_due_to_indian_card_mandate
      expect(subscription).not_to be_indian_card_mandate_requires_reauthorization
      expect(subscription.stripe_mandate_id).to eq("mandate_inr_recovery")
      expect(subscription.current_later_charge_presentment).to have_attributes(
        presentment_currency: Currency::INR,
        presentment_price_cents: 80_000,
        canonical_price_cents: 10_00
      )
    end

    it "rejects a replacement card without an active mandate" do
      setup_intent = instance_double(
        StripeSetupIntent,
        succeeded?: true,
        mandate: nil,
        payment_method_id: "pm_replacement",
        customer_id: "cus_replacement",
        usage: "off_session",
        metadata: { gumroad_subscription_id: subscription.external_id },
        card_mandate_options: mandate_options
      )
      allow(ChargeProcessor).to receive(:get_setup_intent).and_return(setup_intent)

      expect do
        service.send(:validate_indian_card_mandate!, replacement_card)
      end.to raise_error(
        Subscription::UpdateFailed,
        "We could not verify this card for recurring payments. Please try the card again or use a different payment method."
      )
    end

    it "does not require a replacement mandate when no future charge exists" do
      allow(subscription).to receive(:renewal_pre_discount_total_cents).and_return(0)
      expect(ChargeProcessor).not_to receive(:get_setup_intent)

      expect(service.send(:validate_indian_card_mandate!, replacement_card)).to eq(
        clear_mandate_stop: true,
        stripe_mandate_id: nil
      )
    end

    it "requires a replacement mandate when a temporary discount makes the current price zero" do
      allow(subscription).to receive(:current_subscription_price_cents).and_return(0)
      allow(subscription).to receive(:renewal_pre_discount_total_cents).and_return(10_00)
      original_purchase.create_purchase_offer_code_discount!(
        offer_code: create(:offer_code, products: [product]),
        offer_code_amount: 100,
        offer_code_is_percent: true,
        pre_discount_minimum_price_cents: 10_00,
        duration_in_billing_cycles: 1
      )
      expect(ChargeProcessor).to receive(:get_setup_intent).and_return(nil)

      expect do
        service.send(:validate_indian_card_mandate!, replacement_card)
      end.to raise_error(Subscription::UpdateFailed)
    end

    it "does not require a replacement mandate when a permanent discount makes every renewal free" do
      allow(subscription).to receive(:current_subscription_price_cents).and_return(0)
      allow(subscription).to receive(:renewal_pre_discount_total_cents).and_return(10_00)
      original_purchase.create_purchase_offer_code_discount!(
        offer_code: create(:offer_code, products: [product]),
        offer_code_amount: 100,
        offer_code_is_percent: true,
        pre_discount_minimum_price_cents: 10_00,
        duration_in_billing_cycles: nil
      )
      expect(ChargeProcessor).not_to receive(:get_setup_intent)

      expect(service.send(:validate_indian_card_mandate!, replacement_card)).to eq(
        clear_mandate_stop: true,
        stripe_mandate_id: nil
      )
    end

    it "requires reauthorization for an immediate zero-charge plan update with a later paid renewal" do
      previous_terms = { amount: 10_00, currency: Currency::USD, interval: "month", interval_count: 1 }
      current_terms = previous_terms.merge(amount: 20_00)
      allow(service).to receive(:apply_plan_change_immediately?).and_return(true)
      allow(service).to receive(:should_charge_user?).and_return(false)
      allow(service).to receive(:future_subscription_charge?).and_return(true)
      allow(subscription).to receive(:indian_card_mandate_terms).and_return(current_terms)

      expect(
        service.send(
          :saved_card_update_requires_reauthorization?,
          previous_terms,
          plan_or_price_changed: true,
          mandate_billing_info_changed: false
        )
      ).to be(true)
    end

    it "requires reauthorization when a seller price change applies during restart", vcr: false do
      previous_terms = { amount: 10_00, currency: Currency::USD, interval: "month", interval_count: 1 }
      current_terms = previous_terms.merge(amount: 20_00)
      allow(service).to receive(:apply_plan_change_immediately?).and_return(false)
      allow(service).to receive(:future_subscription_charge?).and_return(true)
      allow(subscription).to receive(:indian_card_mandate_terms).and_return(current_terms)

      expect(
        service.send(
          :saved_card_update_requires_reauthorization?,
          previous_terms,
          plan_or_price_changed: true,
          mandate_billing_info_changed: false,
          seller_price_changed: true
        )
      ).to be(true)
    end

    it "does not log buyer contact data when prices do not match", vcr: false do
      service.params.merge!(
        contact_info: { email: "buyer@example.com", full_name: "Buyer Name" },
        perceived_price_cents: 20_00,
        perceived_upgrade_price_cents: 20_00
      )
      allow(service).to receive(:new_price_cents).and_return(10_00)
      allow(service).to receive(:amount_owed).and_return(10_00)
      test_logger = double
      allow(service).to receive(:logger).and_return(test_logger)
      expect(test_logger).to receive(:info).with(
        "SubscriptionUpdater: Error updating subscription - perceived prices do not match: id: #{subscription.external_id} ; new_price_cents: 1000 ; amount_owed: 1000"
      )

      expect do
        service.send(:validate_perceived_prices_match)
      end.to raise_error(Subscription::UpdateFailed, "The price just changed! Refresh the page for the updated price.")
    end

    it "does not treat unchanged billing data as new mandate terms", vcr: false do
      original_purchase.update!(country: "United States", state: "CA", zip_code: "94107")
      service.params[:contact_info] = { country: "US", state: "CA", zip_code: "94107" }

      expect(service.send(:mandate_billing_info_changed?)).to be(false)
    end

    it "detects changed billing data for new mandate terms", vcr: false do
      original_purchase.update!(country: "United States", state: "CA", zip_code: "94107")
      service.params[:contact_info] = { country: "US", state: "NY", zip_code: "10001" }

      expect(service.send(:mandate_billing_info_changed?)).to be(true)
    end

    it "requires reauthorization when saved-card billing details change the renewal terms" do
      previous_terms = { amount: 10_00, currency: Currency::USD, interval: "month", interval_count: 1 }
      current_terms = previous_terms.merge(amount: 10_75)
      service.params[:contact_info] = { country: "United States", state: "CA", zip_code: "94107" }
      allow(service).to receive(:future_subscription_charge?).and_return(true)
      allow(service).to receive(:should_charge_user?).and_return(false)
      expect(subscription).to receive(:indian_card_mandate_terms).with(
        billing_info: service.params[:contact_info],
        authenticated_offer_code_buyer: nil
      ).and_return(current_terms)

      expect(
        service.send(
          :saved_card_update_requires_reauthorization?,
          previous_terms,
          plan_or_price_changed: false,
          mandate_billing_info_changed: true
        )
      ).to be(true)
    end

    it "rejects a replacement mandate for a different payment method" do
      setup_intent = instance_double(
        StripeSetupIntent,
        succeeded?: true,
        mandate: "mandate_other_card",
        payment_method_id: "pm_other",
        customer_id: "cus_replacement",
        usage: "off_session",
        metadata: { gumroad_subscription_id: subscription.external_id },
        card_mandate_options: mandate_options
      )
      mandate = Stripe::Mandate.construct_from(
        id: "mandate_other_card",
        status: "active",
        payment_method: "pm_other"
      )
      allow(ChargeProcessor).to receive(:get_setup_intent).and_return(setup_intent)
      allow(ChargeProcessor).to receive(:get_mandate).and_return(mandate)

      expect do
        service.send(:validate_indian_card_mandate!, replacement_card)
      end.to raise_error(Subscription::UpdateFailed)
    end

    it "rejects a replacement SetupIntent for a different customer" do
      setup_intent = instance_double(
        StripeSetupIntent,
        succeeded?: true,
        mandate: "mandate_active",
        payment_method_id: "pm_replacement",
        customer_id: "cus_other",
        usage: "off_session",
        metadata: { gumroad_subscription_id: subscription.external_id },
        card_mandate_options: mandate_options
      )
      mandate = Stripe::Mandate.construct_from(
        id: "mandate_active",
        status: "active",
        payment_method: "pm_replacement"
      )
      allow(ChargeProcessor).to receive(:get_setup_intent).and_return(setup_intent)
      allow(ChargeProcessor).to receive(:get_mandate).and_return(mandate)

      expect do
        service.send(:validate_indian_card_mandate!, replacement_card)
      end.to raise_error(Subscription::UpdateFailed)
    end

    it "rejects mandate terms that do not match the subscription" do
      mismatched_options = Stripe::StripeObject.construct_from(mandate_options.to_h.merge(amount: mandate_options.amount + 1))
      setup_intent = instance_double(
        StripeSetupIntent,
        succeeded?: true,
        mandate: "mandate_active",
        payment_method_id: "pm_replacement",
        customer_id: "cus_replacement",
        usage: "off_session",
        metadata: { gumroad_subscription_id: subscription.external_id },
        card_mandate_options: mismatched_options
      )
      mandate = Stripe::Mandate.construct_from(
        id: "mandate_active",
        status: "active",
        payment_method: "pm_replacement"
      )
      allow(ChargeProcessor).to receive(:get_setup_intent).and_return(setup_intent)
      allow(ChargeProcessor).to receive(:get_mandate).and_return(mandate)

      expect do
        service.send(:validate_indian_card_mandate!, replacement_card)
      end.to raise_error(Subscription::UpdateFailed)
    end

    it "rejects a mandate reference for a different subscription" do
      mismatched_options = Stripe::StripeObject.construct_from(
        mandate_options.to_h.merge(
          reference: StripeChargeProcessor.indian_card_mandate_reference("different-subscription")
        )
      )
      setup_intent = instance_double(
        StripeSetupIntent,
        succeeded?: true,
        mandate: "mandate_active",
        payment_method_id: "pm_replacement",
        customer_id: "cus_replacement",
        usage: "off_session",
        metadata: { gumroad_subscription_id: subscription.external_id },
        card_mandate_options: mismatched_options
      )
      mandate = Stripe::Mandate.construct_from(
        id: "mandate_active",
        status: "active",
        payment_method: "pm_replacement"
      )
      allow(ChargeProcessor).to receive(:get_setup_intent).and_return(setup_intent)
      allow(ChargeProcessor).to receive(:get_mandate).and_return(mandate)

      expect do
        service.send(:validate_indian_card_mandate!, replacement_card)
      end.to raise_error(Subscription::UpdateFailed)
    end

    it "does not apply Stripe mandate checks to a non-Stripe card" do
      braintree_card = instance_double(CreditCard, stripe_charge_processor?: false)

      expect(service.send(:validate_indian_card_mandate!, braintree_card)).to eq(
        clear_mandate_stop: true,
        stripe_mandate_id: nil
      )
    end

    it "rejects a saved-card restart without an active mandate" do
      allow(subscription).to receive(:credit_card_to_charge).and_return(replacement_card)
      allow(subscription).to receive(:indian_card_mandate_for).with(replacement_card.id).and_return([nil, "missing", original_purchase])

      expect do
        service.send(:validate_saved_indian_card_mandate!)
      end.to raise_error(
        Subscription::UpdateFailed,
        "We could not verify this card for recurring payments. Please update the payment method before you restart this subscription."
      )
    end

    it "does not reuse the old mandate after a scheduled plan changes its terms" do
      subscription.update!(credit_card: replacement_card)
      subscription.update_flag!(:renewal_disabled_due_to_indian_card_mandate, true, true)
      subscription.update_flag!(:indian_card_mandate_requires_reauthorization, true, true)
      subscription.reload
      expect(ChargeProcessor).not_to receive(:get_mandate)

      expect do
        service.send(:validate_saved_indian_card_mandate!)
      end.to raise_error(
        Subscription::UpdateFailed,
        "We could not verify this card for recurring payments. Please update the payment method before you restart this subscription."
      )
    end

    it "validates the saved card when an active subscription has a mandate stop" do
      subscription.update_flag!(:renewal_disabled_due_to_indian_card_mandate, true, true)
      service = described_class.new(
        subscription:,
        params: { use_existing_card: true },
        logged_in_user: nil,
        gumroad_guid: "guid",
        remote_ip: "127.0.0.1"
      )
      allow(service).to receive(:validate_params)
      allow(service).to receive(:same_plan_and_price?).and_return(true)
      allow(service).to receive(:success_message).and_return("Your membership has been updated.")
      expect(service).to receive(:validate_saved_indian_card_mandate!).and_raise(
        Subscription::UpdateFailed,
        "We could not verify this card for recurring payments. Please update the payment method before you restart this subscription."
      )

      result = service.perform

      expect(result).to include(
        success: false,
        error_message: "We could not verify this card for recurring payments. Please update the payment method before you restart this subscription."
      )
    end

    it "rejects an unsupported replacement before it clears an existing mandate stop" do
      subscription.update_flag!(:renewal_disabled_due_to_indian_card_mandate, true, true)
      service.params[:use_existing_card] = false
      allow(service).to receive(:validate_params)
      allow(service).to receive(:get_chargeable)
      allow(CreditCard).to receive(:create).and_return(replacement_card)
      allow(service).to receive(:indian_card_mandate_validation_required?).and_return(false)
      allow(service).to receive(:validate_indian_card_mandate!).and_return(
        clear_mandate_stop: true,
        stripe_mandate_id: nil
      )
      allow(service).to receive(:same_plan_and_price?).and_return(true)
      allow(seller).to receive(:supports_card?).and_return(false)

      result = service.perform

      expect(result).to include(
        success: false,
        error_message: "The payment method saved on this membership is no longer supported by the creator. Please use a different payment method (your card was not charged)."
      )
      expect(subscription.reload).to be_renewal_disabled_due_to_indian_card_mandate
    end

    it "clears the stop for a saved-card restart with no future charge" do
      subscription.update_flag!(:renewal_disabled_due_to_indian_card_mandate, true, true)
      allow(subscription).to receive(:credit_card_to_charge).and_return(replacement_card)
      allow(subscription).to receive(:renewal_pre_discount_total_cents).and_return(0)
      allow(subscription).to receive(:current_subscription_price_cents).and_return(0)
      expect(subscription).to receive(:clear_indian_card_mandate_state!).with(expected_credit_card_id: replacement_card.id)
      expect(subscription).not_to receive(:indian_card_mandate_for)

      service.send(:validate_saved_indian_card_mandate!)
    end

    it "clears the stop when the effective saved card needs no India mandate" do
      replacement_card.update!(card_country: Compliance::Countries::USA.alpha2)
      subscription.update!(credit_card: replacement_card, stripe_mandate_id: "mandate_old_card")
      subscription.update_flag!(:renewal_disabled_due_to_indian_card_mandate, true, true)
      subscription.update_flag!(:indian_card_mandate_requires_reauthorization, true, true)

      service.send(:validate_saved_indian_card_mandate!)

      expect(subscription.reload.stripe_mandate_id).to be_nil
      expect(subscription).not_to be_renewal_disabled_due_to_indian_card_mandate
      expect(subscription).not_to be_indian_card_mandate_requires_reauthorization
    end

    it "clears the stop when a saved-card restart has an active mandate" do
      mandate = Stripe::Mandate.construct_from(id: "mandate_active", status: "active", payment_method: "pm_replacement")
      allow(subscription).to receive(:credit_card_to_charge).and_return(replacement_card)
      allow(subscription).to receive(:indian_card_mandate_for).with(replacement_card.id).and_return([mandate, "active", original_purchase])
      expect(subscription).to receive(:update_renewal_for_indian_card_mandate!).with(
        "active",
        expected_credit_card_id: replacement_card.id,
        mandate_id: "mandate_active"
      )

      service.send(:validate_saved_indian_card_mandate!)
    end

    it "returns an update error when Stripe cannot retrieve the mandate" do
      allow(ChargeProcessor).to receive(:get_setup_intent).and_raise(ChargeProcessorUnavailableError.new("Stripe unavailable"))
      expect(ErrorNotifier).to receive(:notify).with(instance_of(ChargeProcessorUnavailableError), subscription: subscription.external_id)

      expect do
        service.send(:validate_indian_card_mandate!, replacement_card)
      end.to raise_error(
        Subscription::UpdateFailed,
        "We could not verify this card for recurring payments. Please try the card again or use a different payment method."
      )
    end

    it "clears stale mandate state when validation is disabled" do
      subscription.update!(stripe_mandate_id: "mandate_old")
      subscription.update_flag!(:renewal_disabled_due_to_indian_card_mandate, true, true)
      subscription.reload
      Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller)

      mandate_validation = service.send(:validate_indian_card_mandate!, replacement_card)
      service.send(:update_subscription_credit_card!, replacement_card, **mandate_validation)

      expect(subscription.reload.credit_card).to eq(replacement_card)
      expect(subscription).not_to be_renewal_disabled_due_to_indian_card_mandate
      expect(subscription.stripe_mandate_id).to be_nil
    end
  end
end
