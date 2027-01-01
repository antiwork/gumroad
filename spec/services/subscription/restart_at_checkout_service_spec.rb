# frozen_string_literal: true

describe Subscription::RestartAtCheckoutService do
  let(:seller) { create(:user) }
  let(:product) { create(:membership_product, user: seller) }
  let(:buyer) { create(:user) }
  let(:email) { buyer.email }
  let(:browser_guid) { SecureRandom.uuid }

  let(:base_params) do
    {
      purchase: {
        email: email,
        perceived_price_cents: product.price_cents,
        browser_guid: browser_guid
      },
      price_id: product.prices.alive.first.external_id,
      remote_ip: "127.0.0.1"
    }
  end

  def create_subscription_for_product(product:, purchaser:, email:, **subscription_attrs)
    subscription = create(:subscription, link: product, user: purchaser)
    create(:purchase,
           link: product,
           purchaser: purchaser,
           email: email,
           subscription: subscription,
           is_original_subscription_purchase: true,
           price_cents: product.price_cents,
           variant_attributes: product.tiers.to_a
    )
    subscription.update!(subscription_attrs) if subscription_attrs.present?
    subscription
  end

  describe "#perform" do
    describe "delegation to UpdaterService" do
      let!(:subscription) do
        create_subscription_for_product(
          product: product,
          purchaser: buyer,
          email: email,
          cancelled_at: 1.day.ago,
          cancelled_by_buyer: true,
          deactivated_at: 1.day.ago
        )
      end

      it "delegates to Subscription::UpdaterService with transformed params" do
        updater_service = instance_double(Subscription::UpdaterService)
        expect(Subscription::UpdaterService).to receive(:new).with(
          subscription: subscription,
          params: hash_including(
            :variants,
            :price_id,
            :perceived_price_cents,
            :perceived_upgrade_price_cents,
            :use_existing_card
          ),
          logged_in_user: buyer,
          gumroad_guid: browser_guid,
          remote_ip: "127.0.0.1",
          manage_cookie_verified: false
        ).and_return(updater_service)

        expect(updater_service).to receive(:perform).and_return({ success: true, success_message: "Membership restarted" })

        described_class.new(
          subscription: subscription,
          product: product,
          params: base_params,
          buyer: buyer
        ).perform
      end

      it "passes the buyer's current country only when checkout applied a purchasing power parity discount" do
        passed = []
        allow(Subscription::UpdaterService).to receive(:new) do |params:, **|
          passed << params[:purchasing_power_parity_country]
          instance_double(Subscription::UpdaterService, perform: { success: true })
        end

        [true, false].each do |discounted|
          purchase = base_params[:purchase].merge(ip_country: "Indonesia", is_purchasing_power_parity_discounted: discounted)
          described_class.new(subscription:, product:, params: base_params.merge(purchase:), buyer:).perform
        end

        expect(passed).to eq(["Indonesia", nil])
      end

      it "passes the manage cookie check to UpdaterService" do
        updater_service = instance_double(Subscription::UpdaterService, perform: { success: true })
        expect(Subscription::UpdaterService).to receive(:new)
          .with(hash_including(subscription:, manage_cookie_verified: true))
          .and_return(updater_service)

        described_class.new(subscription:, product:, params: base_params, manage_cookie_verified: true).perform
      end

      it "transforms checkout params to UpdaterService format" do
        submitted_price = product.price_cents + 2_00
        offer_code = create(:offer_code, user: seller, products: [product])
        allocation = { offer_code_id: offer_code.id, amount_cents: 5_00 }
        checkout_params = base_params.merge(
          submitted_pre_discount_price_cents: submitted_price,
          once_per_cart_discount_allocation: allocation
        )
        service = described_class.new(
          subscription: subscription,
          product: product,
          params: checkout_params,
          buyer: buyer
        )

        # Use send to test private method
        transformed_params = service.send(:updater_service_params)

        expect(transformed_params[:perceived_price_cents]).to eq(product.price_cents)
        expect(transformed_params[:perceived_upgrade_price_cents]).to eq(product.price_cents)
        expect(transformed_params[:price_range]).to eq(product.price_cents)
        expect(transformed_params[:price_id]).to eq(product.prices.alive.first.external_id)
        expect(transformed_params[:use_existing_card]).to be true
        expect(transformed_params[:submitted_pre_discount_price_cents]).to eq(submitted_price)
        expect(transformed_params[:once_per_cart_discount_allocation].to_h.symbolize_keys).to eq(allocation)
        expect(transformed_params[:offer_code]).to eq(offer_code)
      end

      it "passes checkout contact information to the updater" do
        checkout_params = base_params.deep_merge(
          purchase: {
            full_name: "Buyer Name",
            street_address: "123 Main St",
            country: "US",
            state: "CA",
            zip_code: "94107",
            city: "San Francisco",
          }
        )

        transformed_params = described_class.new(
          subscription:,
          product:,
          params: checkout_params,
          buyer:
        ).send(:updater_service_params)

        expect(transformed_params[:contact_info]).to eq(
          email:,
          full_name: "Buyer Name",
          street_address: "123 Main St",
          country: "US",
          state: "CA",
          zip_code: "94107",
          city: "San Francisco"
        )
      end

      it "charges in the currency checkout showed" do
        shown = [{}, { buyer_currency_quote: "token" }, { direct_listed_currency_rate: BigDecimal("0.85") }].map do |checkout|
          described_class.new(subscription:, product:, params: base_params.merge(checkout), buyer:)
            .send(:updater_service_params)[:charge_shown_in]
        end

        expect(shown).to eq([nil, :quoted_currency, :listed_currency])
      end

      it "does not save the tax country election" do
        checkout_params = base_params.deep_merge(purchase: { perceived_price_cents: 500, sales_tax_country_code_election: "FR" })

        transformed_params = described_class.new(subscription:, product:, params: checkout_params, buyer:).send(:updater_service_params)

        expect(transformed_params[:contact_info]).to eq(email:)
      end

      it "keeps the election's ZIP when the election matches the saved country" do
        subscription.original_purchase.update!(country: "United States", zip_code: "94107")
        checkout_params = base_params.deep_merge(purchase: { perceived_price_cents: 500, sales_tax_country_code_election: "US", zip_code: "10001" })

        transformed_params = described_class.new(subscription:, product:, params: checkout_params, buyer:).send(:updater_service_params)

        expect(transformed_params[:contact_info]).to eq(email:, zip_code: "10001")
      end

      it "keeps the election's ZIP when it matches the IP country of a purchase with no saved country" do
        subscription.original_purchase.update!(country: nil, ip_country: "United States", zip_code: "94107")
        checkout_params = base_params.deep_merge(purchase: { perceived_price_cents: 500, sales_tax_country_code_election: "US", zip_code: "10001" })

        transformed_params = described_class.new(subscription:, product:, params: checkout_params, buyer:).send(:updater_service_params)

        expect(transformed_params[:contact_info]).to eq(email:, zip_code: "10001")
      end

      it "drops the election's ZIP and state when the election differs from the saved country" do
        subscription.original_purchase.update!(country: "Germany", zip_code: "10115")
        checkout_params = base_params.deep_merge(purchase: { perceived_price_cents: 500, sales_tax_country_code_election: "US", zip_code: "10001", state: "NY" })

        transformed_params = described_class.new(subscription:, product:, params: checkout_params, buyer:).send(:updater_service_params)

        expect(transformed_params[:contact_info]).to eq(email:)
      end

      it "passes blank shipping fields so a new shipping address clears the old ones" do
        checkout_params = base_params.deep_merge(purchase: { country: "GB", state: "", zip_code: "SW1A 1AA" })

        transformed_params = described_class.new(subscription:, product:, params: checkout_params, buyer:).send(:updater_service_params)

        expect(transformed_params[:contact_info]).to eq(email:, country: "GB", state: "", zip_code: "SW1A 1AA")
      end

      it "leaves blank checkout fields out of the contact information" do
        checkout_params = base_params.deep_merge(purchase: { country: "", sales_tax_country_code_election: "", state: "", zip_code: "" })

        transformed_params = described_class.new(subscription:, product:, params: checkout_params, buyer:).send(:updater_service_params)

        expect(transformed_params[:contact_info]).to eq(email:)
      end

      it "uses the buyer identity when defaulting the perceived restart price" do
        params_without_perceived_price = base_params.deep_dup
        params_without_perceived_price[:purchase].delete(:perceived_price_cents)

        expect(subscription).to receive(:current_subscription_price_cents).with(authenticated_offer_code_buyer: nil).and_return(10_00)
        guest_params = described_class.new(
          subscription: subscription,
          product: product,
          params: params_without_perceived_price,
          buyer: nil
        ).send(:updater_service_params)
        expect(subscription).to receive(:current_subscription_price_cents).with(authenticated_offer_code_buyer: buyer).and_return(9_00)
        buyer_params = described_class.new(
          subscription: subscription,
          product: product,
          params: params_without_perceived_price,
          buyer: buyer
        ).send(:updater_service_params)

        expect(guest_params[:perceived_price_cents]).to eq(10_00)
        expect(buyer_params[:perceived_price_cents]).to eq(9_00)
      end

      it "treats submitted checkout payment data as a new card" do
        params_with_stripe = ActionController::Parameters.new(
          base_params.deep_stringify_keys.merge(
            "stripe_payment_method_id" => "pm_123",
            "stripe_customer_id" => "cus_123",
            "stripe_setup_intent_id" => "seti_123"
          )
        )
        params_with_stripe.permit!

        service = described_class.new(
          subscription: subscription,
          product: product,
          params: params_with_stripe,
          buyer: buyer
        )

        transformed_params = service.send(:updater_service_params)

        expect(transformed_params[:stripe_customer_id]).to eq("cus_123")
        expect(transformed_params[:stripe_setup_intent_id]).to eq("seti_123")
        expect(transformed_params[:stripe_payment_method_id]).to eq("pm_123")
        expect(transformed_params[:use_existing_card]).to be false
      end

      [
        { billing_agreement_id: "B-123", visual: "buyer@example.com", card_country: "US" },
        { braintree_transient_customer_store_key: "store-key", braintree_device_data: "{}" },
        { braintree_transient_customer_store_key: "" },
        { stripe_error: { "type" => "card_error", "code" => "card_declined" } },
      ].each do |payment_params|
        it "does not charge a saved card when checkout sends #{payment_params.inspect}" do
          params = base_params.merge(payment_params)

          expect(described_class.new(subscription:, product:, params:, buyer:).send(:updater_service_params))
            .to include(use_existing_card: false, **payment_params)
        end
      end

      it "uses default variants when not provided in params" do
        params_without_variants = base_params.except(:variants)

        service = described_class.new(
          subscription: subscription,
          product: product,
          params: params_without_variants,
          buyer: buyer
        )

        transformed_params = service.send(:updater_service_params)
        expected_variant_ids = subscription.original_purchase.variant_attributes.map(&:external_id)

        expect(transformed_params[:variants]).to eq(expected_variant_ids)
      end
    end

    describe "result adaptation" do
      let!(:subscription) do
        create_subscription_for_product(
          product: product,
          purchaser: buyer,
          email: email,
          cancelled_at: 1.day.ago,
          cancelled_by_buyer: true,
          deactivated_at: 1.day.ago
        )
      end

      it "adapts successful result with restarted_subscription flag" do
        updater_service = instance_double(Subscription::UpdaterService)
        allow(Subscription::UpdaterService).to receive(:new).and_return(updater_service)
        allow(updater_service).to receive(:perform).and_return({
                                                                 success: true,
                                                                 success_message: "Membership restarted"
                                                               })

        result = described_class.new(
          subscription: subscription,
          product: product,
          params: base_params,
          buyer: buyer
        ).perform

        expect(result[:success]).to be true
        expect(result[:restarted_subscription]).to be true
        expect(result[:subscription]).to eq(subscription)
        expect(result[:message]).to eq("Membership restarted")
      end

      it "adapts error result" do
        updater_service = instance_double(Subscription::UpdaterService)
        allow(Subscription::UpdaterService).to receive(:new).and_return(updater_service)
        allow(updater_service).to receive(:perform).and_return({
                                                                 success: false,
                                                                 error_message: "Something went wrong"
                                                               })

        result = described_class.new(
          subscription: subscription,
          product: product,
          params: base_params,
          buyer: buyer
        ).perform

        expect(result[:success]).to be false
        expect(result[:error_message]).to eq("Something went wrong")
      end

      it "includes requires_card_action when present" do
        updater_service = instance_double(Subscription::UpdaterService)
        allow(Subscription::UpdaterService).to receive(:new).and_return(updater_service)
        allow(updater_service).to receive(:perform).and_return({
                                                                 success: true,
                                                                 requires_card_action: true,
                                                                 client_secret: "secret_123"
                                                               })

        result = described_class.new(
          subscription: subscription,
          product: product,
          params: base_params,
          buyer: buyer
        ).perform

        expect(result[:requires_card_action]).to be true
        expect(result[:client_secret]).to eq("secret_123")
      end
    end

    describe "recurrence change (issue #117)" do
      let!(:subscription) do
        create_subscription_for_product(
          product: product,
          purchaser: buyer,
          email: email,
          cancelled_at: 1.day.ago,
          cancelled_by_buyer: true,
          deactivated_at: 1.day.ago
        )
      end

      let(:yearly_price) { create(:price, link: product, recurrence: "yearly", price_cents: 100_00) }

      it "passes the new price_id to UpdaterService when changing recurrence" do
        params_with_yearly = base_params.merge(price_id: yearly_price.external_id)

        updater_service = instance_double(Subscription::UpdaterService)
        expect(Subscription::UpdaterService).to receive(:new).with(
          subscription: subscription,
          params: hash_including(price_id: yearly_price.external_id),
          logged_in_user: buyer,
          gumroad_guid: browser_guid,
          remote_ip: "127.0.0.1",
          manage_cookie_verified: false
        ).and_return(updater_service)

        expect(updater_service).to receive(:perform).and_return({ success: true })

        described_class.new(
          subscription: subscription,
          product: product,
          params: params_with_yearly,
          buyer: buyer
        ).perform
      end
    end

    describe "quantity passthrough" do
      let(:expensive_product) { create(:membership_product, user: seller, price_cents: 10_00) }
      let!(:subscription) do
        create_subscription_for_product(
          product: expensive_product,
          purchaser: buyer,
          email: email,
          cancelled_at: 1.day.ago,
          cancelled_by_buyer: true,
          deactivated_at: 1.day.ago
        )
      end

      it "prefers a top-level quantity over the one inside params[:purchase]" do
        subscription.original_purchase.update!(quantity: 3)

        service = described_class.new(
          subscription: subscription,
          product: expensive_product,
          params: base_params.deep_merge(price_id: expensive_product.prices.alive.first.external_id, quantity: "5", purchase: { quantity: "1" }),
          buyer: buyer
        )

        transformed_params = service.send(:updater_service_params)

        expect(transformed_params[:quantity]).to eq(5)
      end

      it "falls back to original purchase quantity when params[:quantity] is not provided" do
        subscription.original_purchase.update!(quantity: 3)

        service = described_class.new(
          subscription: subscription,
          product: expensive_product,
          params: base_params.merge(price_id: expensive_product.prices.alive.first.external_id),
          buyer: buyer
        )

        transformed_params = service.send(:updater_service_params)

        expect(transformed_params[:quantity]).to eq(3)
      end

      it "passes quantity of 1 for single-quantity subscriptions" do
        service = described_class.new(
          subscription: subscription,
          product: expensive_product,
          params: base_params.merge(price_id: expensive_product.prices.alive.first.external_id),
          buyer: buyer
        )

        transformed_params = service.send(:updater_service_params)

        expect(transformed_params[:quantity]).to eq(1)
      end

      it "uses the quantity checkout sends inside params[:purchase]" do
        subscription.original_purchase.update!(quantity: 2)
        checkout_params = base_params.deep_merge(price_id: expensive_product.prices.alive.first.external_id, purchase: { quantity: "1" })

        transformed_params = described_class.new(subscription:, product: expensive_product, params: checkout_params, buyer:).send(:updater_service_params)

        expect(transformed_params[:quantity]).to eq(1)
      end

      it "falls back to the original purchase quantity when the submitted quantity is not a positive integer" do
        subscription.original_purchase.update!(quantity: 3)
        checkout_params = base_params.deep_merge(price_id: expensive_product.prices.alive.first.external_id, quantity: "0", purchase: { quantity: "1" })

        transformed_params = described_class.new(subscription:, product: expensive_product, params: checkout_params, buyer:).send(:updater_service_params)

        expect(transformed_params[:quantity]).to eq(3)
      end
    end

    describe "lapsed multi-seat yearly member restarting on one monthly seat" do
      it "restarts on the monthly plan at the one-seat price the buyer saw" do
        prices = { monthly: { enabled: true, price_cents: 3_00 }, yearly: { enabled: true, price_cents: 10_00 } }
        membership = create(:membership_product_with_preset_tiered_pricing, is_multiseat_license: true, recurrence_price_values: [prices, prices])
        tier = membership.default_tier
        monthly_price = membership.prices.alive.find_by!(recurrence: BasePrice::Recurrence::MONTHLY)
        yearly_price = membership.prices.alive.find_by!(recurrence: BasePrice::Recurrence::YEARLY)
        subscription = create(:subscription, user: buyer, link: membership, price: yearly_price, created_at: 13.months.ago)
        create(:purchase, subscription:, link: membership, purchaser: buyer, email:, variant_attributes: [tier],
                          is_original_subscription_purchase: true, quantity: 2, price_cents: 20_00, created_at: 13.months.ago)
        subscription.update!(deactivated_at: 1.month.ago, failed_at: 1.month.ago)

        checkout_params = {
          purchase: { email:, quantity: 1, perceived_price_cents: 3_00, browser_guid: },
          price_id: monthly_price.external_id,
          variants: [tier.external_id],
          remote_ip: "127.0.0.1",
        }

        service = described_class.new(subscription:, product: membership, params: checkout_params, buyer:)
        updater_params = service.send(:updater_service_params)
        expect(updater_params).to include(quantity: 1, perceived_price_cents: 3_00)

        new_purchase = subscription.update_current_plan!(
          new_variants: [tier],
          new_price: monthly_price,
          new_quantity: updater_params[:quantity],
          perceived_price_cents: updater_params[:perceived_price_cents],
          skip_preparing_for_charge: true
        )

        expect(new_purchase.errors).to be_empty
        expect(new_purchase.quantity).to eq(1)
        expect(new_purchase.displayed_price_cents).to eq(3_00)
        expect(subscription.reload.price).to eq(monthly_price)
      end
    end

    describe "offer code resolution" do
      let(:expensive_product) { create(:membership_product, user: seller, price_cents: 10_00) }

      let!(:subscription) do
        create_subscription_for_product(
          product: expensive_product,
          purchaser: buyer,
          email: email,
          cancelled_at: 1.day.ago,
          cancelled_by_buyer: true,
          deactivated_at: 1.day.ago
        )
      end

      let(:offer_code_params) do
        {
          purchase: {
            email: email,
            perceived_price_cents: expensive_product.price_cents,
            browser_guid: browser_guid
          },
          price_id: expensive_product.prices.alive.first.external_id,
          remote_ip: "127.0.0.1"
        }
      end

      context "when no discount code is entered" do
        it "does not include offer_code in params" do
          service = described_class.new(
            subscription: subscription,
            product: expensive_product,
            params: offer_code_params,
            buyer: buyer
          )

          transformed_params = service.send(:updater_service_params)

          expect(transformed_params).not_to have_key(:offer_code)
        end

        it "sets clear_discount to true when the original purchase has a discount" do
          offer_code = create(:offer_code, amount_cents: nil, amount_percentage: 25, products: [expensive_product], user: seller)
          original_purchase = subscription.original_purchase
          original_purchase.update!(offer_code: offer_code)
          original_purchase.create_purchase_offer_code_discount!(
            offer_code: offer_code,
            offer_code_amount: 25,
            offer_code_is_percent: true,
            pre_discount_minimum_price_cents: original_purchase.minimum_paid_price_cents_per_unit_before_discount
          )

          service = described_class.new(
            subscription: subscription,
            product: expensive_product,
            params: offer_code_params,
            buyer: buyer
          )

          transformed_params = service.send(:updater_service_params)

          expect(transformed_params[:clear_discount]).to eq(true)
        end

        it "sets clear_discount to false when the original purchase has no discount" do
          service = described_class.new(
            subscription: subscription,
            product: expensive_product,
            params: offer_code_params,
            buyer: buyer
          )

          transformed_params = service.send(:updater_service_params)

          expect(transformed_params[:clear_discount]).to eq(false)
        end
      end

      context "when a valid discount code is entered" do
        let(:offer_code) { create(:offer_code, amount_cents: nil, amount_percentage: 40, products: [expensive_product], user: seller) }

        it "passes the offer code to UpdaterService" do
          params_with_discount = offer_code_params.deep_merge(
            purchase: { discount_code: offer_code.code }
          )

          service = described_class.new(
            subscription: subscription,
            product: expensive_product,
            params: params_with_discount,
            buyer: buyer
          )

          transformed_params = service.send(:updater_service_params)

          expect(transformed_params[:offer_code]).to eq(offer_code)
        end

        it "sets clear_discount to false when an offer code is entered" do
          params_with_discount = offer_code_params.deep_merge(
            purchase: { discount_code: offer_code.code }
          )

          service = described_class.new(
            subscription: subscription,
            product: expensive_product,
            params: params_with_discount,
            buyer: buyer
          )

          transformed_params = service.send(:updater_service_params)

          expect(transformed_params[:clear_discount]).to eq(false)
        end
      end

      context "when an invalid discount code is entered" do
        it "does not include offer_code in params" do
          params_with_discount = offer_code_params.deep_merge(
            purchase: { discount_code: "NONEXISTENT" }
          )

          service = described_class.new(
            subscription: subscription,
            product: expensive_product,
            params: params_with_discount,
            buyer: buyer
          )

          transformed_params = service.send(:updater_service_params)

          expect(transformed_params).not_to have_key(:offer_code)
        end
      end
    end

    describe "PWYW subscription restart with discount change" do
      let(:pwyw_product) { create(:membership_product, user: seller, price_cents: 0, customizable_price: true) }
      let(:original_offer_code) { create(:offer_code, code: "original85", amount_cents: nil, amount_percentage: 85, products: [pwyw_product], user: seller) }
      let(:new_offer_code) { create(:offer_code, code: "new80", amount_cents: nil, amount_percentage: 80, products: [pwyw_product], user: seller) }

      let!(:subscription) do
        sub = create(:subscription, link: pwyw_product, user: buyer)
        purchase = create(:purchase,
                          link: pwyw_product,
                          purchaser: buyer,
                          email: email,
                          subscription: sub,
                          is_original_subscription_purchase: true,
                          price_cents: 500_00,
                          displayed_price_cents: 500_00,
                          perceived_price_cents: 500_00,
                          offer_code: original_offer_code,
                          variant_attributes: pwyw_product.tiers.to_a)
        purchase.create_purchase_offer_code_discount!(
          offer_code: original_offer_code,
          offer_code_amount: 85,
          offer_code_is_percent: true,
          pre_discount_minimum_price_cents: purchase.minimum_paid_price_cents_per_unit_before_discount
        )
        sub.update!(cancelled_at: 1.day.ago, cancelled_by_buyer: true, deactivated_at: 1.day.ago)
        sub
      end

      it "passes price_range so PWYW price is preserved when discount changes" do
        perceived_price = 500_00
        params = {
          purchase: {
            email: email,
            perceived_price_cents: perceived_price,
            browser_guid: browser_guid,
            discount_code: new_offer_code.code
          },
          price_id: pwyw_product.prices.alive.first.external_id,
          remote_ip: "127.0.0.1"
        }

        service = described_class.new(
          subscription: subscription,
          product: pwyw_product,
          params: params,
          buyer: buyer
        )

        transformed_params = service.send(:updater_service_params)

        expect(transformed_params[:price_range]).to eq(perceived_price)
        expect(transformed_params[:perceived_price_cents]).to eq(perceived_price)
        expect(transformed_params[:offer_code]).to eq(new_offer_code)
      end
    end

    # Integration tests - verify error handling works correctly
    # Success cases are covered by UpdaterService specs; we just verify delegation
    describe "integration behavior" do
      def restart_charge
        charge = nil
        allow(subscription).to receive(:process_purchase!) do |purchase|
          purchase.skip_preparing_for_charge = true
          purchase.prepare_for_charge!
          allow(purchase).to receive(:successful?).and_return(true)
          charge = purchase
        end
        expect(yield).to include(success: true)
        charge
      end

      context "when subscription is cancelled by seller" do
        let!(:subscription) do
          create_subscription_for_product(
            product: product,
            purchaser: buyer,
            email: email,
            cancelled_at: 1.day.ago,
            cancelled_by_buyer: false,
            cancelled_by_admin: true,
            deactivated_at: 1.day.ago
          )
        end

        it "returns a seller-cancelled error when no new payment method is being attached" do
          result = described_class.new(
            subscription: subscription,
            product: product,
            params: base_params,
            buyer: buyer
          ).perform

          expect(result[:success]).to be false
          expect(result[:error_message]).to eq("This membership was cancelled by the creator. To continue, please subscribe again from the product page.")
        end
      end

      context "when product is deleted" do
        let!(:subscription) do
          create_subscription_for_product(
            product: product,
            purchaser: buyer,
            email: email,
            cancelled_at: 1.day.ago,
            cancelled_by_buyer: true,
            deactivated_at: 1.day.ago
          )
        end

        before do
          product.update!(deleted_at: 1.hour.ago)
        end

        it "returns a product-unavailable error" do
          result = described_class.new(
            subscription: subscription,
            product: product,
            params: base_params,
            buyer: buyer
          ).perform

          expect(result[:success]).to be false
          expect(result[:error_message]).to eq("This product is no longer available, so this membership can't be restarted.")
        end
      end

      context "when a digital membership restarts at checkout" do
        let(:product) { create(:membership_product, user: seller, price_cents: 500) }
        let!(:subscription) do
          create(:subscription, link: product, user: buyer).tap do |subscription|
            create(:purchase, link: product, purchaser: buyer, email:, subscription:, is_original_subscription_purchase: true,
                              price_cents: 500, variant_attributes: product.tiers.to_a, country: "Germany", zip_code: "10115")
            subscription.update!(cancelled_at: 1.day.ago, cancelled_by_buyer: true, deactivated_at: 1.day.ago)
          end
        end

        before do
          allow_any_instance_of(Subscription::UpdaterService).to receive(:charge_user!).and_return(success: true)
        end

        it "keeps the saved country on the restarted membership" do
          checkout_params = base_params.deep_merge(purchase: { perceived_price_cents: 500, country: "", sales_tax_country_code_election: "", state: "" })

          result = described_class.new(subscription:, product:, params: checkout_params, buyer:).perform

          expect(result).to include(success: true)
          expect(subscription.original_purchase.reload).to have_attributes(country: "Germany", zip_code: "10115")
        end

        it "keeps the saved country when the buyer elects another country for tax" do
          checkout_params = base_params.deep_merge(purchase: { perceived_price_cents: 500, sales_tax_country_code_election: "FR" })

          result = described_class.new(subscription:, product:, params: checkout_params, buyer:).perform

          expect(result).to include(success: true)
          expect(subscription.original_purchase.reload).to have_attributes(country: "Germany", zip_code: "10115")
        end
      end

      shared_context "with the membership card selected at checkout" do
        before { buyer.update!(credit_card:) }
        let(:base_params) do
          super().merge(payment_details_source: PurchasePaymentFlow::SAVED_PAYMENT_METHOD, saved_card_id: ObfuscateIds.encrypt(credit_card.id))
        end
      end

      context "when the restart charge runs" do
        include_context "with the membership card selected at checkout"

        let(:product) { create(:membership_product, user: seller, price_cents: 500) }
        let(:credit_card) { create(:credit_card, user: buyer) }
        let!(:subscription) do
          travel_to(3.months.ago) do
            create(:subscription, link: product, user: buyer, credit_card:).tap do |subscription|
              create(:purchase, link: product, purchaser: buyer, email:, subscription:, is_original_subscription_purchase: true, credit_card:,
                                price_cents: 500, variant_attributes: product.tiers.to_a, country: "Germany", ip_country: "Germany")
            end
          end.tap { _1.update!(cancelled_at: 1.month.ago, cancelled_by_buyer: true, deactivated_at: 1.month.ago) }
        end

        before do
          create(:zip_tax_rate, country: "DE", zip_code: nil, state: nil, combined_rate: 0.19, is_seller_responsible: false)
        end

        it "charges VAT for the saved country when the buyer elects another country for tax", :vcr do
          checkout_params = base_params.deep_merge(purchase: { perceived_price_cents: 500, sales_tax_country_code_election: "FR" })

          result = described_class.new(subscription:, product:, params: checkout_params, buyer:).perform

          expect(result).to include(success: true)
          restart_purchase = subscription.reload.purchases.successful.where.not(id: subscription.original_purchase.id).last
          expect(restart_purchase).to have_attributes(country: "Germany", gumroad_tax_cents: 95)
          expect(subscription.original_purchase.country).to eq("Germany")
        end
      end

      context "when the membership was sold under another tax rule" do
        include_context "with the membership card selected at checkout"

        let(:product) { create(:membership_product, user: seller, price_cents: 1_000) }
        let(:country) { "Germany" }
        let(:sold_tax_inclusive) { false }
        let(:credit_card) { create(:indian_stripe_credit_card, card_country: "US") }
        let!(:subscription) do
          travel_to(3.months.ago) do
            create(:subscription, link: product, user: buyer, credit_card:).tap do |subscription|
              create(:purchase, link: product, purchaser: buyer, email:, subscription:, is_original_subscription_purchase: true, credit_card:,
                                price_cents: 1_000, variant_attributes: product.tiers.to_a, country:, ip_country: country,
                                was_priced_tax_inclusive: sold_tax_inclusive)
            end
          end.tap { _1.update!(cancelled_at: 1.month.ago, cancelled_by_buyer: true, deactivated_at: 1.month.ago) }
        end

        before do
          create(:zip_tax_rate, country: "DE", zip_code: nil, state: nil, combined_rate: 0.2, is_seller_responsible: false)
        end

        def restart_at_checkout
          params = base_params.deep_merge(purchase: { perceived_price_cents: 1_000 })
          described_class.new(subscription:, product:, params:, buyer:).perform
        end

        context "when the feature is on" do
          before { Feature.activate_user(TaxInclusivePricing::FEATURE, seller) }
          after { Feature.deactivate_user(TaxInclusivePricing::FEATURE, seller) }

          it "charges the listed price with the tax inside it, now and on later renewals" do
            expect(restart_charge { restart_at_checkout })
              .to have_attributes(price_cents: 833, gumroad_tax_cents: 167, total_transaction_cents: 1_000)

            expect(subscription.reload.original_purchase).to have_attributes(was_priced_tax_inclusive: true, displayed_price_cents: 1_000)
          end

          it "keeps adding the tax when the buyer restarts on the Manage page" do
            params = { variants: [product.tiers.first.external_id], price_id: subscription.price.external_id, quantity: 1,
                       use_existing_card: true, perceived_price_cents: 1_000, perceived_upgrade_price_cents: 1_000 }

            charge = restart_charge do
              Subscription::UpdaterService.new(subscription:, params:, logged_in_user: buyer, gumroad_guid: browser_guid, remote_ip: "127.0.0.1").perform
            end

            expect(charge).to have_attributes(gumroad_tax_cents: 200, total_transaction_cents: 1_200)
            expect(subscription.reload.original_purchase).not_to be_was_priced_tax_inclusive
          end

          it "sends a fixed-length membership to the Manage page, because its terms cannot change" do
            subscription.update!(charge_occurrence_count: 12)
            expect(subscription).not_to receive(:process_purchase!)

            expect(restart_at_checkout).to include(success: false, error_message: /open an earlier receipt for it and select Manage membership/)
            expect(subscription.reload).not_to be_alive
          end

          context "when no tax is due in the buyer's country" do
            let(:country) { "Brazil" }

            it "restarts a fixed-length membership at the listed price" do
              subscription.update!(charge_occurrence_count: 12)

              expect(restart_charge { restart_at_checkout })
                .to have_attributes(price_cents: 1_000, gumroad_tax_cents: 0, total_transaction_cents: 1_000)
            end
          end

          context "when the buyer is in the United States" do
            let(:country) { "United States" }

            it "changes nothing about the membership" do
              original_purchase = subscription.original_purchase

              restart_charge { restart_at_checkout }

              expect(subscription.reload.original_purchase).to eq(original_purchase)
              expect(original_purchase).not_to be_was_priced_tax_inclusive
            end
          end
        end

        context "when the seller has the setting off again" do
          let(:sold_tax_inclusive) { true }

          before do
            Feature.activate_user(TaxInclusivePricing::FEATURE, seller)
            seller.update!(tax_inclusive_pricing_enabled: false)
          end

          it "adds the tax on top, as checkout shows it" do
            expect(restart_charge { restart_at_checkout }).to have_attributes(gumroad_tax_cents: 200, total_transaction_cents: 1_200)

            expect(subscription.reload.original_purchase).not_to be_was_priced_tax_inclusive
          end
        end
      end

      context "when the buyer's account has another card than the membership" do
        let(:product) { create(:membership_product, user: seller, price_cents: 1_000) }
        let(:membership_card) { create(:indian_stripe_credit_card, card_country: "US", stripe_fingerprint: "membership_card") }
        let(:account_card) { create(:indian_stripe_credit_card, card_country: "US", stripe_fingerprint: "account_card") }
        let!(:subscription) do
          travel_to(3.months.ago) do
            create(:subscription, link: product, user: buyer, credit_card: membership_card).tap do |subscription|
              create(:purchase, link: product, purchaser: buyer, email:, subscription:, is_original_subscription_purchase: true,
                                credit_card: membership_card, price_cents: 1_000, variant_attributes: product.tiers.to_a)
            end
          end.tap { _1.update!(cancelled_at: 1.month.ago, cancelled_by_buyer: true, deactivated_at: 1.month.ago) }
        end

        before { buyer.update!(credit_card: account_card) }

        let(:saved_card_params) do
          { payment_details_source: PurchasePaymentFlow::SAVED_PAYMENT_METHOD, saved_card_id: ObfuscateIds.encrypt(account_card.id) }
        end

        def restart_at_checkout(payment_params = saved_card_params)
          params = base_params.deep_merge(purchase: { perceived_price_cents: 1_000 }).merge(payment_params)
          described_class.new(subscription:, product:, params:, buyer:).perform
        end

        it "charges the account's card, which checkout shows, and keeps it for renewals" do
          charge = restart_charge { restart_at_checkout }

          expect(charge.credit_card).to eq(account_card)
          expect(subscription.reload.credit_card).to eq(account_card)
        end

        it "keeps the membership's card when the payment fails" do
          allow(subscription).to receive(:process_purchase!) { |purchase| purchase.tap { _1.errors.add(:base, "Your card was declined.") } }

          expect(restart_at_checkout).to include(success: false, error_message: "Your card was declined.")
          expect(subscription.reload).to have_attributes(credit_card: membership_card, alive?: false)
        end

        it "uses the selected payment method when the same card was saved again" do
          account_card.update!(stripe_fingerprint: membership_card.stripe_fingerprint, processor_payment_method_id: "pm_replacement")

          charge = restart_charge { restart_at_checkout }

          expect(charge.credit_card).to eq(account_card)
          expect(subscription.reload.credit_card).to eq(account_card)
        end

        it "keeps the mandate when checkout shows the membership's own payment method" do
          subscription.update!(credit_card: account_card, stripe_mandate_id: "mandate_saved")

          expect(restart_charge { restart_at_checkout }.credit_card).to eq(account_card)
          expect(subscription.reload.stripe_mandate_id).to eq("mandate_saved")
        end

        it "pins the selected method for renewals when the membership had no card" do
          subscription.update!(credit_card: nil)
          expect(restart_charge { restart_at_checkout }.credit_card).to eq(account_card)

          buyer.update!(credit_card: membership_card)
          expect(subscription.reload.charge!.credit_card).to eq(account_card)
        end

        it "asks for a refresh if an older checkout did not identify the selected card" do
          expect(subscription).not_to receive(:process_purchase!)

          expect(restart_at_checkout(saved_card_params.except(:saved_card_id))).to include(success: false, error_message: /refresh/i)
          expect(subscription.reload).to have_attributes(credit_card: membership_card, alive?: false)
        end

        it "does not charge the membership card when checkout omits the payment details" do
          expect(subscription).not_to receive(:process_purchase!)

          expect(restart_at_checkout({})).to include(success: false, error_message: /refresh/i)
          expect(subscription.reload).to have_attributes(credit_card: membership_card, alive?: false)
        end

        it "does not charge the membership card when a new card has no credentials" do
          expect(subscription).not_to receive(:process_purchase!)

          expect(restart_at_checkout(payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT)).to include(success: false, error_message: /refresh/i)
          expect(subscription.reload).to have_attributes(credit_card: membership_card, alive?: false)
        end

        it "refuses a restart if the buyer removes the selected card" do
          buyer.update!(credit_card: nil)
          expect(subscription).not_to receive(:process_purchase!)

          expect(restart_at_checkout).to include(success: false, error_message: /refresh/i)
          expect(subscription.reload).to have_attributes(credit_card: membership_card, alive?: false)
        end

        it "does not use the previous mandate for a new payment method on the same card" do
          Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller)
          account_card.update!(stripe_fingerprint: membership_card.stripe_fingerprint, processor_payment_method_id: "pm_replacement", card_country: "IN")
          subscription.update!(stripe_mandate_id: "mandate_previous")
          expect(subscription).not_to receive(:process_purchase!)

          expect(restart_at_checkout).to include(success: false, error_message: /verify this card/)
          expect(subscription.reload).to have_attributes(credit_card: membership_card, stripe_mandate_id: "mandate_previous", alive?: false)
        end

        it "restarts without a card when a discount makes every payment free" do
          create(:percentage_offer_code, user: seller, products: [product], code: "alwaysfree", amount_percentage: 100)
          params = base_params.deep_merge(purchase: { perceived_price_cents: 0, discount_code: "alwaysfree" })
          expect(subscription).not_to receive(:charge!)

          expect(described_class.new(subscription:, product:, params:, buyer:).perform).to include(success: true)
          expect(subscription.reload).to be_alive
          expect(subscription.future_subscription_charge?).to be_falsey
        end

        it "does not authorize a paid renewal when checkout shows no card" do
          params = base_params.deep_merge(purchase: { perceived_price_cents: 0 })
          expect(subscription).not_to receive(:charge!)

          result = described_class.new(subscription:, product:, params:, buyer:).perform

          expect(result).to include(success: false)
          expect(subscription.reload).to have_attributes(credit_card: membership_card, alive?: false)
        end

        it "charges no saved card when the card that the buyer typed is refused in the browser" do
          expect(subscription).not_to receive(:process_purchase!)

          result = restart_at_checkout(
            payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
            stripe_error: { type: "card_error", message: "Your card number is incorrect.", code: "incorrect_number" }
          )

          expect(result).to include(success: false)
          expect(subscription.reload).to have_attributes(credit_card: membership_card, alive?: false)
        end
      end

      context "when the buyer enters a code limited to one billing cycle", :vcr do
        include_context "with the membership card selected at checkout"

        let(:product) { create(:membership_product, user: seller, price_cents: 600) }
        let(:credit_card) { create(:credit_card, user: buyer) }
        let!(:subscription) do
          travel_to(6.months.ago) do
            create(:subscription, link: product, user: buyer, credit_card:).tap do |subscription|
              create(:purchase, link: product, purchaser: buyer, email:, subscription:, is_original_subscription_purchase: true, credit_card:,
                                price_cents: 600, variant_attributes: product.tiers.to_a)
              create(:purchase, link: product, purchaser: buyer, email:, subscription:, credit_card:,
                                price_cents: 600, variant_attributes: product.tiers.to_a)
            end
          end.tap { _1.update!(cancelled_at: 1.month.ago, cancelled_by_buyer: true, deactivated_at: 1.month.ago) }
        end

        before do
          create(:percentage_offer_code, user: seller, products: [product], code: "once50", amount_percentage: 50, duration_in_billing_cycles: 1)
        end

        it "charges the discounted price at restart and the full price on the next renewal" do
          checkout_params = base_params.deep_merge(purchase: { perceived_price_cents: 300, discount_code: "once50" })

          result = described_class.new(subscription:, product:, params: checkout_params, buyer:).perform

          expect(result).to include(success: true, restarted_subscription: true)
          subscription.reload
          expect(subscription).to be_alive
          expect(subscription.purchases.successful.last).to have_attributes(price_cents: 300, is_original_subscription_purchase: false)
          expect(subscription.discount_applies_to_next_charge?).to be(false)
          expect(subscription.current_subscription_price_cents).to eq(600)
        end
      end
    end
  end
end
