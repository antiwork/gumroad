# frozen_string_literal: true

require "spec_helper"
require "ostruct"
require "shared_examples/authorize_called"

describe "Balance Pages Scenario", js: true, type: :system do
  include CollabProductHelper
  include StripeMerchantAccountHelper

  let(:seller) { create(:named_seller) }
  let(:get_label_value) do
    -> (text) do
      find("h4", text:).find(:xpath, "..").find(":last-child").text
    end
  end

  include_context "with switching account to user as admin for seller"

  describe "index page", type: :system do
    it "shows empty notice if creator hasn't reached balance" do
      visit balance_path
      expect(page).to have_content "Let's get you paid."
    end

    describe "affiliate commission" do
      let(:seller) { create(:affiliate_user, username: "momoney", user_risk_state: "compliant") }
      before do
        @affiliate_user = create(:affiliate_user)
        @product = create :product, user: seller, price_cents: 100_00
        @direct_affiliate = create :direct_affiliate, affiliate_user: @affiliate_user, seller:, affiliate_basis_points: 3000, products: [@product]

        @affiliate_product = create :product, price_cents: 150_00
        @seller_affiliate = create :direct_affiliate, affiliate_user: seller, seller: @affiliate_product.user, affiliate_basis_points: 4000, products: [@affiliate_product]
      end

      it "displays credits and fees in separate rows" do
        @purchase = create(:purchase_in_progress, seller:, link: @product, affiliate: @direct_affiliate)
        @affiliate_purchase = create(:purchase_in_progress, link: @affiliate_product, affiliate: @seller_affiliate)
        [@purchase, @affiliate_purchase].each do |purchase|
          purchase.process!
          purchase.update_balance_and_mark_successful!
        end

        affiliate_commission_received = seller.affiliate_credits.sum("amount_cents")
        affiliate_commission_paid = seller.sales.sum("affiliate_credit_cents")
        index_model_records(Purchase)

        visit balance_path

        expect(get_label_value["Affiliate or collaborator fees received"]).to eq format_money(affiliate_commission_received)
        expect(get_label_value["Affiliate or collaborator fees paid"]).to eq format_money_negative(affiliate_commission_paid)
      end

      it "reflects refunds of affiliate and own sales separately" do
        3.times.map { create(:purchase_in_progress, seller:, link: @product, affiliate: @direct_affiliate) }.each do |purchase|
          purchase.process!
          purchase.update_balance_and_mark_successful!
        end
        2.times.map { create(:purchase_in_progress, link: @affiliate_product, affiliate: @seller_affiliate) }.each do |purchase|
          purchase.process!
          purchase.update_balance_and_mark_successful!
        end

        affiliate_commission_received = seller.affiliate_credits.sum("amount_cents")
        affiliate_commission_paid = seller.sales.sum("affiliate_credit_cents")

        visit balance_path

        expect(get_label_value["Affiliate or collaborator fees received"]).to eq format_money(affiliate_commission_received)
        expect(get_label_value["Affiliate or collaborator fees paid"]).to eq format_money_negative(affiliate_commission_paid)

        @purchase = seller.sales.last
        @affiliate_purchase = seller.affiliate_credits.last.purchase
        [@purchase, @affiliate_purchase].each do |purchase|
          purchase.refund_purchase!(FlowOfFunds.build_simple_flow_of_funds(Currency::USD, purchase.total_transaction_cents), seller.id)
        end

        visit balance_path

        commission_received_refund = @affiliate_purchase.affiliate_credit_cents
        commission_paid_refund = @purchase.affiliate_credit_cents

        expect(get_label_value["Affiliate or collaborator fees received"]).to eq format_money(affiliate_commission_received - commission_received_refund)
        expect(get_label_value["Affiliate or collaborator fees paid"]).to eq format_money_negative(affiliate_commission_paid - commission_paid_refund)
      end
    end

    describe "current payout" do
      let!(:now) { Time.current }
      let(:seller) { create :user, user_risk_state: "compliant" }

      it "show processing payment for current payout" do
        product = create :product, user: seller, name: "Petting Capybaras For Fun And Profit"

        purchase = create :purchase, price_cents: 1000, seller:, link: product, card_type: CardType::PAYPAL, purchase_state: "in_progress"
        purchase.update_balance_and_mark_successful!

        payment, _ = Payouts.create_payment(now, PayoutProcessorType::PAYPAL, seller)
        payment.update(correlation_id: "12345")
        payment.txn_id = 123

        data = {
          should_be_shown_currencies_always: true,
          displayable_payout_period_range: "Activity up to #{humanize_date(now)}",
          payout_date_formatted: humanize_date(now),
          payout_currency: "USD",
          payout_cents: 1000,
          payout_displayed_amount: "$10.00 USD",
          is_processing: true,
          arrival_date: 3.days.from_now.strftime("%B #{3.days.from_now.day.ordinalize}, %Y"),
          status: "processing",
          is_current_period: false,
          payment_external_id: "12345",
          sales_cents: 1000,
          refunds_cents: 0,
          chargebacks_cents: 0,
          credits_cents: 0,
          loan_repayment_cents: 0,
          fees_cents: 0,
          taxes_cents: 0,
          discover_fees_cents: 0,
          direct_fees_cents: 0,
          discover_sales_count: 0,
          direct_sales_count: 0,
          affiliate_credits_cents: 0,
          affiliate_fees_cents: 0,
          paypal_payout_cents: 0,
          stripe_connect_payout_cents: 0,
          payout_method_type: "none",
          payout_note: nil,
          type: Payouts::PAYOUT_TYPE_STANDARD,
          stripe_connect_routing_active: false
        }

        allow_any_instance_of(UserBalanceStatsService).to receive(:payout_period_data).and_return(data)

        visit balance_path

        within_section "Payout initiated on #{humanize_date now}", match: :first do
          expect(page).to have_content("Sales\n$10.00 USD")
        end
      end

      it "shows a returned loan repayment without a minus sign" do
        data = {
          should_be_shown_currencies_always: true,
          displayable_payout_period_range: "Activity up to #{humanize_date(now)}",
          payout_date_formatted: humanize_date(now),
          payout_currency: "USD",
          payout_cents: 6000,
          payout_displayed_amount: "$60.00 USD",
          is_processing: true,
          arrival_date: 3.days.from_now.strftime("%B #{3.days.from_now.day.ordinalize}, %Y"),
          status: "processing",
          is_current_period: false,
          payment_external_id: "12345",
          sales_cents: 1000,
          refunds_cents: 0,
          chargebacks_cents: 0,
          credits_cents: 0,
          loan_repayment_cents: 5000,
          fees_cents: 0,
          taxes_cents: 0,
          discover_fees_cents: 0,
          direct_fees_cents: 0,
          discover_sales_count: 0,
          direct_sales_count: 0,
          affiliate_credits_cents: 0,
          affiliate_fees_cents: 0,
          paypal_payout_cents: 0,
          stripe_connect_payout_cents: 0,
          payout_method_type: "none",
          payout_note: nil,
          type: Payouts::PAYOUT_TYPE_STANDARD,
          stripe_connect_routing_active: false
        }

        allow_any_instance_of(UserBalanceStatsService).to receive(:payout_period_data).and_return(data)

        visit balance_path

        within_section "Payout initiated on #{humanize_date now}", match: :first do
          expect(page).to have_content("Loan repayments\n$50.00 USD")
        end
      end

      it "shows processing payments for all bank account types" do
        UpdatePayoutMethod.bank_account_types.each do |bank_account_type, params|
          bank_account = create(bank_account_type.underscore, user: seller)

          data = {
            should_be_shown_currencies_always: true,
            displayable_payout_period_range: "Activity up to May 6th, 2022",
            payout_date_formatted: "May 14th, 2022",
            payout_currency: bank_account.currency,
            payout_cents: 3293600,
            payout_displayed_amount: "$90.70 USD",
            is_processing: true,
            arrival_date: 3.days.from_now.strftime("%B #{3.days.from_now.day.ordinalize}, %Y"),
            status: "processing",
            is_current_period: false,
            payment_external_id: "l5C1XQfr2TG3WXcGY7YrUg==",
            sales_cents: 10000,
            refunds_cents: 0,
            chargebacks_cents: 0,
            credits_cents: 0,
            loan_repayment_cents: 0,
            fees_cents: 930,
            taxes_cents: 0,
            discover_fees_cents: 0,
            direct_fees_cents: 0,
            discover_sales_count: 0,
            direct_sales_count: 0,
            affiliate_credits_cents: 0,
            affiliate_fees_cents: 0,
            paypal_payout_cents: 0,
            stripe_connect_payout_cents: 0,
            account_number: "1112121234",
            bank_account_type: bank_account.bank_account_type,
            bank_number: "9876",
            routing_number: "100",
            payout_method_type: "bank",
            payout_note: "Payout on November 7, 2024 was skipped because a bank account wasn't added at the time.",
            type: Payouts::PAYOUT_TYPE_STANDARD,
            stripe_connect_routing_active: false
          }.merge(params[:permitted_params].index_with { |_p| "000" })
          allow_any_instance_of(UserBalanceStatsService).to receive(:payout_period_data).and_return(data)
          create(:payment, user: seller)

          visit balance_path

          expect(page).to have_text("Account: 1112121234")
          expect(page).to have_text("Payout initiated on May 14th, 2022")
          expect(page).to have_text("Expected deposit on #{3.days.from_now.strftime("%B #{3.days.from_now.day.ordinalize}, %Y")}")
          expect(page).not_to have_text("Payout on November 7, 2024 was skipped because a bank account wasn't added at the time.")
        end
      end

      it "shows processing payments for creator-owned Stripe Connect payouts" do
        merchant_account = create(:merchant_account_stripe_connect, user: seller)
        create(:payment, user: seller)

        data = {
          should_be_shown_currencies_always: true,
          displayable_payout_period_range: "Activity up to May 6th, 2022",
          payout_date_formatted: "May 14th, 2022",
          payout_currency: "USD",
          payout_cents: 3293600,
          payout_displayed_amount: "$90.70 USD",
          is_processing: true,
          arrival_date: nil,
          status: "processing",
          is_current_period: false,
          payment_external_id: "l5C1XQfr2TG3WXcGY7YrUg==",
          sales_cents: 10000,
          refunds_cents: 0,
          chargebacks_cents: 0,
          credits_cents: 0,
          loan_repayment_cents: 0,
          fees_cents: 930,
          taxes_cents: 0,
          discover_fees_cents: 0,
          direct_fees_cents: 0,
          discover_sales_count: 0,
          direct_sales_count: 0,
          affiliate_credits_cents: 0,
          affiliate_fees_cents: 0,
          paypal_payout_cents: 0,
          stripe_connect_payout_cents: 0,
          stripe_connect_account_id: merchant_account.charge_processor_merchant_id,
          payout_method_type: "stripe_connect",
          payout_note: nil,
          type: Payouts::PAYOUT_TYPE_STANDARD,
          stripe_connect_routing_active: true
        }
        allow_any_instance_of(UserBalanceStatsService).to receive(:payout_period_data).and_return(data)

        visit balance_path
        expect(page).to have_text("Stripe account: #{merchant_account.charge_processor_merchant_id}")
        expect(page).not_to have_text("Expected deposit on")
      end

      it "shows completed payments for creator-owned Stripe Connect payouts" do
        merchant_account = create(:merchant_account_stripe_connect, user: seller)
        create(:payment_completed, user: seller)

        top_period_data = {
          status: "not_payable",
          is_current_period: true,
          should_be_shown_currencies_always: true,
          minimum_payout_amount_cents: 10_000,
        }

        data = {
          should_be_shown_currencies_always: true,
          displayable_payout_period_range: "Activity up to May 6th, 2022",
          payout_date_formatted: "May 14th, 2022",
          payout_currency: "USD",
          payout_cents: 3293600,
          payout_displayed_amount: "$90.70 USD",
          arrival_date: nil,
          status: "completed",
          is_current_period: false,
          is_processing: false,
          payment_external_id: "l5C1XQfr2TG3WXcGY7YrUg==",
          sales_cents: 10000,
          refunds_cents: 0,
          chargebacks_cents: 0,
          credits_cents: 0,
          loan_repayment_cents: 0,
          fees_cents: 930,
          taxes_cents: 0,
          discover_fees_cents: 0,
          direct_fees_cents: 0,
          discover_sales_count: 0,
          direct_sales_count: 0,
          affiliate_credits_cents: 0,
          affiliate_fees_cents: 0,
          paypal_payout_cents: 0,
          stripe_connect_payout_cents: 0,
          stripe_connect_account_id: merchant_account.charge_processor_merchant_id,
          payout_method_type: "stripe_connect",
          type: Payouts::PAYOUT_TYPE_STANDARD,
          stripe_connect_routing_active: true
        }
        allow_any_instance_of(UserBalanceStatsService).to receive(:payout_period_data).and_return(top_period_data)
        allow_any_instance_of(PayoutsPresenter).to receive(:payout_period_data).and_return(data)


        visit balance_path
        expect(page).to have_text("Stripe account: #{merchant_account.charge_processor_merchant_id}")
        expect(page).not_to have_text("Expected deposit on")
      end

      describe "instant payouts" do
        let(:seller) { create(:compliant_user, unpaid_balance_cents: 10_01) }
        let!(:merchant_account) { create(:merchant_account_stripe_connect, user: seller) }
        let(:stripe_connect_account_id) { merchant_account.charge_processor_merchant_id }

        before do
          create(:ach_account, user: seller, stripe_bank_account_id: stripe_connect_account_id)
          create(:user_compliance_info, user: seller)
        end

        context "when there is a processing instant payout" do
          let!(:instant_payout) do
            create(:payment, user: seller, processor: PayoutProcessorType::STRIPE, state: "processing", stripe_connect_account_id:, payout_period_end_date: 1.month.ago, json_data: { payout_type: Payouts::PAYOUT_TYPE_INSTANT })
          end

          it "only renders the instant payout" do
            visit balance_path

            expect(page).to have_text("Payout initiated on #{humanize_date(instant_payout.created_at)}\nInstant\nActivity")
            expect(page).to_not have_text("Next payout")
          end

          context "when there is also a processing standard payout" do
            let!(:standard_payout) do
              create(:payment, user: seller, processor: PayoutProcessorType::STRIPE, state: "processing", stripe_connect_account_id:)
            end

            it "renders both instant and standard payouts as processing, and no next payout" do
              visit balance_path

              expect(page).to have_text("Payout initiated on #{humanize_date(instant_payout.created_at)}\nInstant\nActivity")
              expect(page).to have_text("Payout initiated on #{humanize_date(standard_payout.created_at)}\nActivity")
              expect(page).not_to have_text("Next payout")
            end
          end
        end
      end

      context "when current payment is not processing" do
        let(:seller) { create(:user, user_risk_state: "compliant") }
        let(:product) { create(:product, user: seller, price_cents: 20_00) }
        let(:merchant_account) { create(:merchant_account_stripe_connect, user: seller) }

        before do
          (0..13).each do |days_count|
            travel_to(Date.parse("2013-08-14") - days_count.days) do
              create(:purchase_with_balance, link: product)
            end
          end
          seller.add_payout_note(content: "Payout on November 7, 2024 was skipped because a bank account wasn't added at the time.")
        end

        context "when payouts status is payable" do
          it "renders the date in heading" do
            travel_to(Date.parse("2013-08-14")) do
              visit balance_path

              expect(page).not_to have_content "Your payouts have been paused."
              expect(page).to have_text("Payout on November 7, 2024 was skipped because a bank account wasn't added at the time.")

              expect(page).to have_section("Next payout: August 16th, 2013")
            end
          end

          it "shows the creator-owned Stripe Connect account when it is the destination of the 'Next Payout'" do
            data = {
              should_be_shown_currencies_always: true,
              displayable_payout_period_range: "Activity up to May 6th, 2022",
              payout_date_formatted: "May 14th, 2022",
              payout_currency: "USD",
              payout_cents: 3293600,
              payout_displayed_amount: "$90.70 USD",
              arrival_date: nil,
              status: "payable",
              is_current_period: true,
              payment_external_id: "l5C1XQfr2TG3WXcGY7YrUg==",
              sales_cents: 10000,
              refunds_cents: 0,
              chargebacks_cents: 0,
              credits_cents: 0,
              loan_repayment_cents: 0,
              fees_cents: 930,
              taxes_cents: 0,
              discover_fees_cents: 0,
              direct_fees_cents: 0,
              discover_sales_count: 0,
              direct_sales_count: 0,
              affiliate_credits_cents: 0,
              affiliate_fees_cents: 0,
              paypal_payout_cents: 0,
              stripe_connect_payout_cents: 0,
              stripe_connect_account_id: merchant_account.charge_processor_merchant_id,
              payout_method_type: "stripe_connect",
              payout_note: nil,
              type: Payouts::PAYOUT_TYPE_STANDARD,
              stripe_connect_routing_active: true
            }
            allow_any_instance_of(UserBalanceStatsService).to receive(:payout_period_data).and_return(data)
            seller.update!(check_merchant_account_is_linked: true)

            visit balance_path
            expect(page).to have_content("For Stripe Connect users, all future payouts will be deposited directly to your Stripe account")
          end

          it "shows the next payout when a linked Stripe account is not receiving card sales" do
            create(:user_compliance_info_business, user: seller, country: "Chile")
            Feature.activate_user(:merchant_migration, seller)
            merchant_account
            expect(seller.has_stripe_account_connected?).to be false

            travel_to(Date.parse("2013-08-14")) do
              visit balance_path

              expect(page).to have_section("Next payout: August 16th, 2013")
              expect(page).not_to have_content("all future payouts will be deposited directly to your Stripe account")
            end
          end
        end

        context "when payouts have been manually paused by admin" do
          before do
            seller.update!(payouts_paused_internally: true)
          end

          it "renders notice and paused in the heading" do
            travel_to(Date.parse("2013-08-14")) do
              visit balance_path

              expect(page).to have_status(text: "Your payouts have been paused by Gumroad.")
              expect(page).to have_section("Next payout: paused")
              expect(page).not_to have_text("Payout on November 7, 2024 was skipped because a bank account wasn't added at the time.")
            end
          end

          it "does not expose the admin pause reason" do
            seller.comments.create!(
              author_id: User.last.id,
              content: "Chargeback rate is too high.",
              comment_type: Comment::COMMENT_TYPE_PAYOUTS_PAUSED
            )

            travel_to(Date.parse("2013-08-14")) do
              visit balance_path

              expect(page).to have_status(text: "Your payouts have been paused by Gumroad.")
              expect(page).not_to have_text("Chargeback rate is too high")
            end
          end
        end

        context "when payouts have been automatically paused by the system" do
          before do
            seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
          end

          it "renders notice and paused in the heading" do
            travel_to(Date.parse("2013-08-14")) do
              visit balance_path

              expect(page).to have_status(text: "Your payouts have been automatically paused for a security review and will be resumed once the review completes.")
              expect(page).to have_section("Next payout: paused")
              expect(page).not_to have_text("Payout on November 7, 2024 was skipped because a bank account wasn't added at the time.")
            end
          end
        end

        context "when payouts are paused and the destination is a PayPal account" do
          before do
            seller.update!(
              payouts_paused_internally: true,
              payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM,
              payment_address: "seller-paypal@example.com"
            )
          end

          it "reads the current period's destination in the future tense" do
            travel_to(Date.parse("2013-08-14")) do
              visit balance_path

              expect(page).to have_section("Next payout: paused")
              expect(page).to have_css("h4", text: "Will be sent to PayPal account: seller-paypal@example.com")
              expect(page).to have_no_css("h4", text: /\ASent to PayPal account:/)
            end
          end
        end

        context "when the chargeback-rate reserve is active" do
          before do
            seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
            seller.comments.create!(
              content: "Payouts automatically paused due to chargeback rate.",
              comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
              author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate]
            )
          end

          it "shows the reserve banner and a Held back line with the withheld dollar amount" do
            data = {
              should_be_shown_currencies_always: true,
              displayable_payout_period_range: "Activity up to May 6th, 2022",
              payout_date_formatted: "May 14th, 2022",
              payout_currency: "USD",
              payout_cents: 300_00,
              payout_displayed_amount: "$300.00 USD",
              arrival_date: nil,
              status: "paused",
              is_current_period: true,
              sales_cents: 400_00,
              refunds_cents: 0,
              chargebacks_cents: 0,
              credits_cents: 0,
              loan_repayment_cents: 0,
              fees_cents: 0,
              taxes_cents: 0,
              discover_fees_cents: 0,
              direct_fees_cents: 0,
              discover_sales_count: 0,
              direct_sales_count: 0,
              affiliate_credits_cents: 0,
              affiliate_fees_cents: 0,
              paypal_payout_cents: 0,
              stripe_connect_payout_cents: 0,
              payout_reserve_cents: 100_00,
              payout_reserve_percent: 25,
              payout_method_type: "none",
              payout_note: nil,
              type: Payouts::PAYOUT_TYPE_STANDARD,
              stripe_connect_routing_active: false
            }
            allow_any_instance_of(UserBalanceStatsService).to receive(:payout_period_data).and_return(data)

            visit balance_path

            expect(page).to have_status(text: "We hold 25% in reserve for chargebacks.")
            expect(page).to have_status(text: "Our daily check must show 1.5% or less before we lift the reserve.")
            expect(page).to have_content("Held back by chargeback reserve")
            expect(get_label_value.call("Held back by chargeback reserve")).to eq("- $100.00 USD")
            expect(page).to have_content("Sales")
            expect(page).to have_content("Fees")
          end

          it "shows only the 25% reserve on a cycle that pays nothing, with the rest waiting for a later payout" do
            data = {
              should_be_shown_currencies_always: true,
              displayable_payout_period_range: "Activity up to May 6th, 2022",
              payout_date_formatted: "May 14th, 2022",
              payout_currency: "USD",
              payout_cents: 0,
              payout_displayed_amount: "$0.00 USD",
              arrival_date: nil,
              status: "paused",
              is_current_period: true,
              minimum_payout_amount_cents: 100_00,
              sales_cents: 130_00,
              refunds_cents: 0,
              chargebacks_cents: 0,
              credits_cents: 0,
              loan_repayment_cents: 0,
              fees_cents: 0,
              taxes_cents: 0,
              discover_fees_cents: 0,
              direct_fees_cents: 0,
              discover_sales_count: 0,
              direct_sales_count: 0,
              affiliate_credits_cents: 0,
              affiliate_fees_cents: 0,
              paypal_payout_cents: 0,
              stripe_connect_payout_cents: 0,
              payout_reserve_cents: 32_50,
              payout_reserve_percent: 25,
              payout_waiting_cents: 97_50,
              payout_method_type: "none",
              payout_note: nil,
              type: Payouts::PAYOUT_TYPE_STANDARD,
              stripe_connect_routing_active: false
            }
            allow_any_instance_of(UserBalanceStatsService).to receive(:payout_period_data).and_return(data)

            visit balance_path

            expect(get_label_value.call("Held back by chargeback reserve")).to eq("- $32.50 USD")
            expect(page).to have_content("Waiting for a later payout")
            expect(page).to have_content("- $97.50 USD")
            expect(page).to have_content("You need at least $100.00 after the reserve.")
            expect(page).to have_section("No payout this period")
            expect(page).not_to have_content("Will be sent to")
          end
        end

        context "when payouts have been paused by Stripe" do
          before do
            seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)
          end

          it "renders notice and paused in the heading" do
            travel_to(Date.parse("2013-08-14")) do
              visit balance_path

              expect(page).to have_status(text: "Your payouts are currently paused by Stripe. Please check your Payment Settings for any verification requirements.")
              expect(page).to have_section("Next payout: paused")
              expect(page).not_to have_text("Payout on November 7, 2024 was skipped because a bank account wasn't added at the time.")
            end
          end
        end

        context "when payouts have been paused by the seller" do
          before do
            seller.update!(payouts_paused_by_user: true)
          end

          it "renders notice and paused in the heading" do
            travel_to(Date.parse("2013-08-14")) do
              visit balance_path

              expect(page).to have_status(text: "You have paused your payouts. Please go to Payment Settings to resume payouts.")
              expect(page).to have_section("Next payout: paused")
              expect(page).not_to have_text("Payout on November 7, 2024 was skipped because a bank account wasn't added at the time.")
            end
          end
        end

        describe "payout-skipped notes" do
          context "when the balance is below the payout minimum" do
            before do
              create(:payment_completed, user: seller)
              allow_any_instance_of(User).to receive(:unpaid_balance_cents).and_return(59_72)
            end

            it "shows the current balance alongside the minimum-payout notice" do
              visit balance_path

              expect(page).to have_text("Your balance is $59.72, below the $100 minimum. You'll be paid out automatically once your balance reaches $100.")
            end

            context "when a below-minimum payout note was recorded" do
              before do
                seller.payments.last.update!(created_at: 1.hour.ago)
                allow_any_instance_of(User).to receive(:unpaid_balance_cents_up_to_date).and_return(59_72)
                Payouts.is_user_payable(seller, Date.yesterday, add_comment: true, from_admin: false)
              end

              it "folds the skipped payout date into a single notice instead of showing the stored note" do
                visit balance_path

                expect(page).to have_text("Your balance is $59.72, below the $100 minimum — so your #{Time.current.to_fs(:formatted_date_full_month)} payout was skipped. You'll be paid out automatically once your balance reaches $100.")
                expect(page).not_to have_text("was skipped because your balance of")
              end
            end

            context "when a stale under-review payout note was recorded for a not-reviewed account" do
              before do
                seller.payments.last.update!(created_at: 1.hour.ago)
                seller.update!(user_risk_state: "not_reviewed")
                # Pre-fix payout notes blamed a review that doesn't exist; the page
                # folds them into the below-minimum notice for not-reviewed sellers.
                seller.add_payout_note(content: "Payout on June 12, 2026 was skipped because the account was under review.")
              end

              it "hides the stale note and shows the plain below-minimum notice" do
                visit balance_path

                # The old note doesn't record what the balance was at the time,
                # so the page doesn't claim that payout was skipped for the
                # current balance — it just shows the current below-minimum state.
                expect(page).to have_text("Your balance is $59.72, below the $100 minimum. You'll be paid out automatically once your balance reaches $100.")
                expect(page).not_to have_text("was skipped because the account was under review")
                expect(page).not_to have_text("so your June 12, 2026 payout was skipped")
              end
            end
          end

          context "when a below-minimum seller has never been paid out" do
            before do
              allow_any_instance_of(User).to receive(:unpaid_balance_cents).and_return(59_72)
            end

            it "shows the balance notice instead of the empty state" do
              visit balance_path

              expect(page).to have_text("Your balance is $59.72, below the $100 minimum. You'll be paid out automatically once your balance reaches $100.")
              expect(page).not_to have_content("Let's get you paid.")
            end
          end

          context "when the payout was skipped because the account was under review" do
            before do
              seller.update!(user_risk_state: "not_reviewed")
              Payouts.is_user_payable(seller, Date.yesterday, add_comment: true, from_admin: false)
              seller.mark_compliant!(author_name: "ContentModeration")
            end

            it "shows the payout-skipped notice" do
              visit balance_path

              expect(page).to have_text("Payout on #{Time.current.to_fs(:formatted_date_full_month)} was skipped because the account was under review.")
            end
          end

          context "when the payout was skipped because the account was not compliant" do
            before do
              seller.flag_for_tos_violation!(author_name: "ContentModeration", bulk: true)
              seller.suspend_for_tos_violation!(author_name: "ContentModeration", bulk: true)
              Payouts.is_user_payable(seller, Date.yesterday, add_comment: true, from_admin: false)
              seller.mark_compliant!(author_name: "ContentModeration", clear_suspension: true)
            end

            it "shows the payout-skipped notice" do
              visit balance_path

              expect(page).to have_text("Payout on #{Time.current.to_fs(:formatted_date_full_month)} was skipped because the account was not compliant.")
            end
          end

          {
            "admin" => { payouts_paused_internally: true },
            "system" => { payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM },
            "payout processor" => { payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE },
            "user" => { payouts_paused_by_user: true },
          }.each do |source, pause|
            it "keeps the note in history but hides it after the #{source} pause ends" do
              # Above the minimum the pause banner replaces the note.
              seller.update!(**pause, payout_threshold_cents: 300_00)
              expect(Payouts.is_user_payable(seller, Date.yesterday, add_comment: true)).to be(false)
              note = "Payout on #{Time.current.to_fs(:formatted_date_full_month)} was skipped because payouts on the account were paused by the #{source}."

              visit balance_path
              expect(page).to have_text(note)

              seller.update!(payouts_paused_internally: false, payouts_paused_by: nil, payouts_paused_by_user: false)
              visit balance_path
              expect(page).to have_text("below the $300 minimum")
              expect(page).not_to have_text(note)
              expect(seller.latest_seller_visible_payout_note.content).to eq(note)

              seller.update!(payout_threshold_cents: 100_00)
              visit balance_path
              expect(page).to have_text("Next payout:")
              expect(page).not_to have_text(note)
            end
          end

          context "when the payout was skipped because the payout amount was less than the threshold" do
            before do
              allow_any_instance_of(User).to receive(:unpaid_balance_cents_up_to_date).and_return(5_00)
              Payouts.is_user_payable(seller, Date.yesterday, add_comment: true, from_admin: false)
            end

            it "shows the payout-skipped notice" do
              visit balance_path

              expect(page).to have_text("Your payout on #{Time.current.to_fs(:formatted_date_full_month)} was skipped because your balance of $5 was below the $100 minimum. You'll be paid out automatically once your balance reaches $100.")
            end
          end

          context "when the payout was skipped because a payout was already in processing" do
            before do
              payment = create(:payment, user: seller)
              Payouts.is_user_payable(seller, Date.yesterday, add_comment: true, from_admin: false)
              payment.mark_failed!
            end

            it "shows the payout-skipped notice" do
              visit balance_path

              expect(page).to have_text("Payout on #{Time.current.to_fs(:formatted_date_full_month)} was skipped because there was already a payout in processing.")
            end
          end

          context "when the payout was skipped because there was no bank account on record" do
            before do
              Payouts.is_user_payable(seller, Date.yesterday, add_comment: true, from_admin: false)
            end

            it "shows the payout-skipped notice" do
              visit balance_path

              expect(page).to have_text("Payout on #{Time.current.to_fs(:formatted_date_full_month)} was skipped because a bank account wasn't added at the time.")
            end
          end

          context "when the payout was skipped because bank account info is not correctly updated" do
            before do
              create(:ach_account, user: seller)
              Payouts.is_user_payable(seller, Date.yesterday, add_comment: true, from_admin: false)
            end

            it "shows the payout-skipped notice" do
              visit balance_path

              expect(page).to have_text("Payout on #{Time.current.to_fs(:formatted_date_full_month)} was skipped because the payout bank account was not correctly set up.")
            end
          end

          context "when the payout was skipped because payout amount was less than the local currency threshold" do
            before do
              create(:user_compliance_info, user: seller, country: "South Korea")
              create(:korea_bank_account, user: seller, stripe_connect_account_id: "sc_id", stripe_bank_account_id: "ba_id")
              create(:merchant_account, user: seller)
              allow_any_instance_of(User).to receive(:unpaid_balance_cents_up_to_date).and_return(50_00)
              Payouts.is_user_payable(seller, Date.yesterday, add_comment: true, from_admin: false)
            end

            it "shows the payout-skipped notice" do
              visit balance_path

              expect(page).to have_text("Your payout on #{Time.current.to_fs(:formatted_date_full_month)} was skipped because your balance of $50 was below the $100 minimum. You'll be paid out automatically once your balance reaches $100.")
            end
          end
        end
      end

      it "shows currency conversion message when payout currency is not USD" do
        seller = create(:user, user_risk_state: "compliant")
        create(:ach_account, user: seller)

        data = {
          should_be_shown_currencies_always: true,
          displayable_payout_period_range: "Activity up to May 6th, 2022",
          payout_date_formatted: "May 14th, 2022",
          payout_currency: "EUR",
          payout_cents: 10000,
          payout_displayed_amount: "€100.00 EUR",
          is_processing: false,
          arrival_date: nil,
          status: "payable",
          is_current_period: true,
          payment_external_id: "l5C1XQfr2TG3WXcGY7YrUg==",
          sales_cents: 11000,
          refunds_cents: 0,
          chargebacks_cents: 0,
          credits_cents: 0,
          loan_repayment_cents: 0,
          fees_cents: 930,
          taxes_cents: 0,
          discover_fees_cents: 0,
          direct_fees_cents: 0,
          discover_sales_count: 0,
          direct_sales_count: 0,
          affiliate_credits_cents: 0,
          affiliate_fees_cents: 0,
          paypal_payout_cents: 0,
          stripe_connect_payout_cents: 0,
          account_number: "1112121234",
          bank_account_type: "ACH",
          bank_number: "9876",
          routing_number: "100",
          payout_method_type: "bank",
          payout_note: nil,
          type: Payouts::PAYOUT_TYPE_STANDARD,
          stripe_connect_routing_active: false
        }
        allow_any_instance_of(UserBalanceStatsService).to receive(:payout_period_data).and_return(data)

        visit balance_path

        expect(page).to have_text("Will be converted to EUR and sent to:")
      end

      it "shows expected deposit date and non-USD amount for processing payments" do
        seller = create(:user, user_risk_state: "compliant")
        create(:ach_account, user: seller)

        data = {
          should_be_shown_currencies_always: true,
          displayable_payout_period_range: "Activity up to #{2.days.ago.strftime('%B %-d, %Y')}",
          payout_date_formatted: Date.today.strftime("%B %-d, %Y"),
          payout_currency: "EUR",
          payout_cents: 10000,
          payout_displayed_amount: "€100.00 EUR",
          is_processing: true,
          arrival_date: 3.days.from_now.strftime("%B #{3.days.from_now.day.ordinalize}, %Y"),
          status: "processing",
          is_current_period: false,
          payment_external_id: "l5C1XQfr2TG3WXcGY7YrUg==",
          sales_cents: 11000,
          refunds_cents: 0,
          chargebacks_cents: 0,
          credits_cents: 0,
          loan_repayment_cents: 0,
          fees_cents: 930,
          taxes_cents: 0,
          direct_fees_cents: 0,
          discover_fees_cents: 0,
          discover_sales_count: 0,
          direct_sales_count: 0,
          affiliate_credits_cents: 0,
          affiliate_fees_cents: 0,
          paypal_payout_cents: 0,
          stripe_connect_payout_cents: 0,
          account_number: "1112121234",
          bank_account_type: "ACH",
          bank_number: "9876",
          routing_number: "100",
          payout_method_type: "bank",
          payout_note: nil,
          type: "standard",
          stripe_connect_routing_active: false,
          minimum_payout_amount_cents: 10_000,
          is_payable: true
        }
        allow_any_instance_of(UserBalanceStatsService).to receive(:payout_period_data).and_return(data)

        visit balance_path

        expect(page).to have_text("Expected deposit on")
        expect(page).to have_text("€100.00 EUR")
      end
    end

    describe "early payout" do
      before do
        Feature.activate_user(:early_payouts, seller)
        create(:user_compliance_info, user: seller)
        seller.update!(payment_address: "seller@example.com", user_risk_state: "compliant")
        create(:balance, user: seller, amount_cents: 40_00, holding_amount_cents: 40_00, date: 10.days.ago.to_date)
        allow(PaypalPayoutProcessor).to receive(:process_payments) { |payments| payments.each(&:mark_processing!) }
      end

      it "allows the user to get a balance under the minimum for a fee" do
        visit balance_path

        expect(page).to have_text("You can get $38.80 without reaching the minimum. The fee is $1.20.")
        click_on "Get paid early"
        within_modal "Early payout" do
          expect(page).to have_text("Early payout fee (3%) -$1.20", normalize_ws: true)
          expect(page).to have_text("You'll receive $38.80", normalize_ws: true)
          click_on "Confirm early payout"
        end

        expect(page).to have_alert(text: "Your early payout is on its way.")
        expect(page).to have_no_button("Get paid early")
        expect(seller.payments.last).to have_attributes(payout_type: "early", state: "processing", amount_cents: 38_80, gumroad_fee_cents: 1_20)
      end
    end

    describe "instant payout" do
      context "when user has a balance and is eligible for instant payouts" do
        before do
          create(:tos_agreement, user: seller)
          create(:user_compliance_info, user: seller)
          create_list(:payment_completed, 4, user: seller)
          create(:bank, routing_number: "110000000", name: "Bank of America")
          create(:ach_account_stripe_succeed,
                 user: seller,
                 routing_number: "110000000",
                 stripe_connect_account_id: "acct_12345",
                 stripe_external_account_id: "ba_12345",
                 stripe_fingerprint: "fingerprint",
                 )
          create(:merchant_account, user: seller, charge_processor_merchant_id: "acct_12345")

          Credit.create_for_credit!(user: seller, amount_cents: 110_00, crediting_user: seller)
          allow_any_instance_of(User).to receive(:compliant?).and_return(true)
          allow_any_instance_of(User).to receive(:eligible_for_instant_payouts?).and_return(true)
          allow_any_instance_of(BankAccount).to receive(:supports_instant_payouts?).and_return(true)
          allow(StripePayoutProcessor).to receive(:instantly_payable_amount_cents_on_stripe).and_return(106_79)
          allow_any_instance_of(InstantPayoutsService).to receive(:perform) do |_instance, *_args|
            create(:payment, user: seller, bank_account: seller.active_bank_account, amount_cents: 106_79,
                             json_data: { payout_type: Payouts::PAYOUT_TYPE_INSTANT, gumroad_fee_cents: 3_21, arrival_date: Time.current.to_i },
                             balances: seller.unpaid_balances)
            { success: true }
          end
        end

        it "allows the user to trigger an instant payout" do
          visit balance_path

          expect(page).to have_status(text: "You have $110.00 available for instant payout: No need to wait—get paid now!")
          click_on "Get paid!"
          within_modal "Instant payout" do
            expect(page).to have_text("You can request instant payouts 24/7, including weekends and holidays. Funds typically appear in your bank account within 30 minutes, though some payouts may take longer to be credited.")
            expect(page).to have_select("Pay out balance up to", selected: Date.current.strftime("%B %-d, %Y"))
            expect(page).to have_text("Sent to Bank of America", normalize_ws: true)
            expect(page).to have_text("Amount $110", normalize_ws: true)
            expect(page).to have_text("Instant payout fee (3%) -$3.21", normalize_ws: true)
            expect(page).to have_text("You'll receive $106.79", normalize_ws: true)
            click_on "Cancel"
          end
          expect(page).to_not have_modal("Instant payout")

          click_on "Get paid!"
          within_modal "Instant payout" do
            click_on "Get paid!"
          end

          current_date = Time.current.strftime("%B #{Time.current.day.ordinalize}, %Y")
          expect(page).to have_text("Payout initiated on #{current_date} Instant", normalize_ws: true)
          expect(page).to have_text("Sales $0.00", normalize_ws: true)
          expect(page).to have_text("Credits $110.00", normalize_ws: true)
          expect(page).to have_text("Direct sales fees - $3.21", normalize_ws: true)
          expect(page).to have_text("Expected deposit to Bank of America on #{current_date} Routing number: 110000000 Account: ******6789 $106.79", normalize_ws: true)
        end
      end

      context "when user's balance is greater than the maximum instant payout amount but a single balance does not exceed the maximum instant payout amount" do
        before do
          allow_any_instance_of(User).to receive(:instant_payouts_supported?).and_return(true)
          allow_any_instance_of(User).to receive(:instantly_payable_unpaid_balance_cents).and_return(1500000)
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :bank_account_type).and_return("ACH")
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :bank_name).and_return("Test Bank")
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :routing_number).and_return("110000000")
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :account_number_visual).and_return("******6789")
          allow_any_instance_of(User).to receive(:instantly_payable_unpaid_balances).and_return(
            [
              OpenStruct.new(
                external_id: "1",
                date: "2025-01-01",
                holding_amount_cents: 500000
              ),
              OpenStruct.new(
                external_id: "2",
                date: "2025-01-02",
                holding_amount_cents: 400000
              ),
              OpenStruct.new(
                external_id: "3",
                date: "2025-01-03",
                holding_amount_cents: 600000
              )
            ]
          )
        end

        it "displays a notice and allows instant payouts" do
          visit balance_path

          expect(page).to have_status(text: "You have $15,000.00 available for instant payout: No need to wait—get paid now!")
          click_on "Get paid!"
          within_modal "Instant payout" do
            expect(page).to have_text("You can request instant payouts 24/7, including weekends and holidays. Funds typically appear in your bank account within 30 minutes, though some payouts may take longer to be credited.")
            expect(page).to have_text("Sent to Test Bank", normalize_ws: true)

            expect(page).to have_select("Pay out balance up to", selected: "January 3, 2025")
            expect(page).to have_text("Amount $15,000", normalize_ws: true)
            expect(page).to have_text("Instant payout fee (3%) -$436.90", normalize_ws: true)
            expect(page).to have_text("You'll receive $14,563.10", normalize_ws: true)
            expect(page).to have_status(text: "Your balance exceeds the maximum amount for a single instant payout, so we'll automatically split your balance into multiple payouts.")
            select "January 2, 2025", from: "Pay out balance up to"
            click_on "Cancel"
          end
          click_on "Get paid!"
          within_modal "Instant payout" do
            expect(page).to have_text("Amount $9,000", normalize_ws: true)
            expect(page).to have_text("Instant payout fee (3%) -$262.14", normalize_ws: true)
            expect(page).to have_text("You'll receive $8,737.86", normalize_ws: true)
            expect(page).to_not have_status(text: "Your balance exceeds the maximum amount for a single instant payout, so we'll automatically split your balance into multiple payouts.")
            select "January 1, 2025", from: "Pay out balance up to"
            click_on "Cancel"
          end
          click_on "Get paid!"
          within_modal "Instant payout" do
            expect(page).to have_text("Amount $5,000", normalize_ws: true)
            expect(page).to have_text("Instant payout fee (3%) -$145.64", normalize_ws: true)
            expect(page).to have_text("You'll receive $4,854.36", normalize_ws: true)
            expect(page).to_not have_status(text: "Your balance exceeds the maximum amount for a single instant payout, so we'll automatically split your balance into multiple payouts.")
          end
        end

        it "keeps date-only balance labels unchanged west of UTC" do
          page.driver.browser.execute_cdp("Emulation.setTimezoneOverride", timezoneId: "America/Los_Angeles")

          visit balance_path
          click_on "Get paid!"

          within_modal "Instant payout" do
            expect(page).to have_select(
              "Pay out balance up to",
              options: ["January 3, 2025", "January 2, 2025", "January 1, 2025"],
              selected: "January 3, 2025"
            )
          end
        ensure
          page.driver.browser.execute_cdp("Emulation.setTimezoneOverride", timezoneId: "")
        end
      end

      context "when the user has a single balance that exceeds the maximum instant payout amount" do
        before do
          allow_any_instance_of(User).to receive(:instant_payouts_supported?).and_return(true)
          allow_any_instance_of(User).to receive(:instantly_payable_unpaid_balance_cents).and_return(1500000)
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :bank_account_type).and_return("ACH")
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :bank_name).and_return("Test Bank")
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :routing_number).and_return("110000000")
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :account_number_visual).and_return("******6789")
          allow_any_instance_of(User).to receive(:instantly_payable_unpaid_balances).and_return(
            [
              OpenStruct.new(
                external_id: "1",
                date: Time.current.to_s,
                holding_amount_cents: 1500000
              )
            ]
          )
        end

        it "shows instant payout alert" do
          visit balance_path

          expect(page).to have_status(text: "You have $15,000.00 available for instant payout")
          expect(page).to have_text("One day's earnings are over $9,999, the instant payout limit. We'll send them with your weekly payout.")
          expect(page).not_to have_text("Daily instant payouts pause")
          expect(page).not_to have_selector("a", text: "Contact us for an instant payout")
        end

        it "tells a daily seller the day goes out weekly and daily payouts pause over the cap" do
          seller.update!(payout_frequency: User::PayoutSchedule::DAILY)
          visit balance_path

          expect(page).to have_text("We'll send them with your weekly payout. Daily instant payouts pause while your balance is over $9,999.")
        end

        it "names the monthly payout for a monthly seller" do
          seller.update!(payout_frequency: User::PayoutSchedule::MONTHLY)
          visit balance_path

          expect(page).to have_text("We'll send them with your monthly payout.")
          expect(page).not_to have_text("Daily instant payouts pause")
        end
      end

      context "when user's settled balance is under $100 but at least $1" do
        before do
          allow_any_instance_of(User).to receive(:instant_payouts_supported?).and_return(true)
          allow_any_instance_of(User).to receive(:instantly_payable_unpaid_balance_cents).and_return(60_00)
          allow_any_instance_of(User).to receive(:instant_payout_pipeline_unpaid_balance_cents).and_return(60_00)
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :bank_account_type).and_return("ACH")
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :bank_name).and_return("Test Bank")
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :routing_number).and_return("110000000")
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :account_number_visual).and_return("******6789")
          allow_any_instance_of(User).to receive(:instantly_payable_unpaid_balances).and_return(
            [
              OpenStruct.new(
                external_id: "1",
                date: Time.current.to_s,
                holding_amount_cents: 60_00
              )
            ]
          )
        end

        it "shows the instant payout button" do
          visit balance_path

          expect(page).to have_status(text: "You have $60.00 available for instant payout: No need to wait—get paid now!")
          expect(page).to have_button("Get paid!")
        end
      end

      context "when the user is eligible but none of the balance has settled" do
        before do
          allow_any_instance_of(User).to receive(:instant_payouts_supported?).and_return(true)
          allow_any_instance_of(User).to receive(:instantly_payable_unpaid_balance_cents).and_return(0)
          allow_any_instance_of(User).to receive(:instant_payout_pipeline_unpaid_balance_cents).and_return(60_00)
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :bank_account_type).and_return("ACH")
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :bank_name).and_return("Test Bank")
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :routing_number).and_return("110000000")
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :account_number_visual).and_return("******6789")
          allow_any_instance_of(User).to receive(:instantly_payable_unpaid_balances).and_return([])
        end

        it "keeps Instant Payout visible and disabled" do
          visit balance_path

          expect(page).to have_status(text: "You have $60.00 that hasn't settled yet.")
          expect(page).to have_status(text: "Instant payout will be available here as soon as at least $1 of that balance clears")
          expect(page).to have_button("Get paid!", disabled: true)
        end
      end

      context "when leftover is settled but below the $1 Instant floor" do
        before do
          allow_any_instance_of(User).to receive(:instant_payouts_supported?).and_return(true)
          allow_any_instance_of(User).to receive(:instantly_payable_unpaid_balance_cents).and_return(50)
          allow_any_instance_of(User).to receive(:instant_payout_unsettled_balance_cents).and_return(0)
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :bank_account_type).and_return("ACH")
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :bank_name).and_return("Test Bank")
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :routing_number).and_return("110000000")
          allow_any_instance_of(User).to receive_message_chain(:active_bank_account, :account_number_visual).and_return("******6789")
          allow_any_instance_of(User).to receive(:instantly_payable_unpaid_balances).and_return(
            [
              OpenStruct.new(
                external_id: "1",
                date: Time.current.to_s,
                holding_amount_cents: 50
              )
            ]
          )
        end

        it "does not claim the leftover is still settling" do
          visit balance_path

          expect(page).not_to have_status(text: "hasn't settled yet")
          expect(page).not_to have_button("Get paid!")
        end
      end

      context "when user is eligible for instant payouts but their payout account does not support them" do
        before do
          allow_any_instance_of(User).to receive(:eligible_for_instant_payouts?).and_return(true)
        end

        it "shows the instant payout notice" do
          visit balance_path

          expect(page).to have_status(text: "To enable instant payouts, update your payout method to one of the supported bank accounts or debit cards.")
          expect(page).to have_link("update your payout method", href: settings_payments_path)
          expect(page).to have_link("supported bank accounts or debit cards", href: "https://docs.stripe.com/payouts/instant-payouts-banks")
        end
      end
    end

    describe "scheduled payout banner" do
      context "when seller is suspended with a pending payout" do
        let(:seller) { create(:named_seller, user_risk_state: "suspended_for_fraud") }
        let(:scheduled_date) { 21.days.from_now }
        let(:formatted_date) { scheduled_date.strftime("%-m/%-d/%Y") }

        it "displays payout scheduled message" do
          create(:scheduled_payout, user: seller, action: "payout", status: "pending", payout_amount_cents: 50_000, scheduled_at: scheduled_date)

          visit balance_path

          expect(page).to have_status(text: "Your balance of $500.00 is scheduled for payout on #{formatted_date}.")
        end

        it "displays flagged payout message" do
          create(:scheduled_payout, user: seller, action: "payout", status: "flagged", payout_amount_cents: 50_000, scheduled_at: scheduled_date)

          visit balance_path

          expect(page).to have_status(text: "Your balance of $500.00 is scheduled for payout on #{formatted_date}. Your payout is under review. Please contact support for details.")
        end

        it "displays refund scheduled message" do
          create(:scheduled_payout, user: seller, action: "refund", status: "pending", payout_amount_cents: 50_000, scheduled_at: scheduled_date)

          visit balance_path

          expect(page).to have_status(text: "Your balance will not be paid out. Unpaid sales are scheduled to be refunded to buyers on #{formatted_date}.")
        end

        it "displays hold message" do
          create(:scheduled_payout, user: seller, action: "hold", status: "held", payout_amount_cents: 50_000)

          visit balance_path

          expect(page).to have_status(text: "Your balance is on hold. Please contact support for details.")
        end

        it "displays executed payout message" do
          create(:scheduled_payout, user: seller, action: "payout", status: "executed", executed_at: Time.current, payout_amount_cents: 50_000)

          visit balance_path

          expect(page).to have_status(text: "Your balance of $500.00 has been paid out.")
        end

        it "displays executed refund message" do
          create(:scheduled_payout, user: seller, action: "refund", status: "executed", executed_at: Time.current, payout_amount_cents: 50_000)

          visit balance_path

          expect(page).to have_status(text: "Your unpaid sales have been refunded to buyers.")
        end
      end

      context "when seller is not suspended" do
        it "does not display the banner" do
          create(:scheduled_payout, user: seller, action: "payout", status: "pending", payout_amount_cents: 50_000)

          visit balance_path

          expect(page).not_to have_text("is scheduled for payout on")
        end
      end
    end

    # Tagged `spend_stripe_balance` because the `before` below really does move
    # money: it creates a verified Stripe connected account and then calls
    # `Payouts.create_payment`, which reaches
    # `StripeTransferInternallyToCreator.transfer_funds_to_account` and performs a
    # live `Stripe::Transfer` out of the shared platform balance. This is a `:js`
    # spec, so VCR is off and nothing replays it. The tag is what tells
    # `StripeBalanceEnforcer` to top the test account up before this file runs.
    describe "past payouts", spend_stripe_balance: true do
      let!(:now) { Time.current }
      let!(:payout_date) { 1.week.ago }
      let(:payout_processor_type) { PayoutProcessorType::STRIPE }

      before do
        # These payout fixtures are not representative of the seller's chargeback rate.
        allow_any_instance_of(Purchase).to receive(:pause_payouts_for_seller_based_on_chargeback_rate!)
        create(:merchant_account, user: seller, charge_processor_merchant_id: create_verified_stripe_account(country: "US").id)

        affiliate_product = create :product, price_cents: 1500
        creator_as_affiliate = create :direct_affiliate, affiliate_user: seller, seller: affiliate_product.user, affiliate_basis_points: 4000, products: [affiliate_product]

        base_past_date = 1.month.ago
        # These payout fixtures are not representative of the seller's chargeback rate.
        allow_any_instance_of(Purchase).to receive(:pause_payouts_for_seller_based_on_chargeback_rate!)
        travel_to(base_past_date) do
          @product = create :product, user: seller, name: "Hunting Capybaras For Fun And Profit"
        end
        direct_affiliate = create(:direct_affiliate, seller:, affiliate_user: create(:affiliate_user), affiliate_basis_points: 2000, products: [@product])

        travel_to(base_past_date - 2.days) do
          @purchase_to_chargeback = create_purchase price_cents: 1000, seller:, link: @product
        end

        travel_to(base_past_date) do
          event = OpenStruct.new(created_at: 1.day.ago, extras: {}, flow_of_funds: FlowOfFunds.build_simple_flow_of_funds(Currency::USD, @purchase_to_chargeback.total_transaction_cents))
          allow_any_instance_of(Purchase).to receive(:create_dispute_evidence_if_needed!).and_return(nil)
          @purchase_to_chargeback.handle_event_dispute_formalized!(event)

          @regular_purchase = create_purchase price_cents: 1000, seller:, link: @product
          create_purchase price_cents: 1000, seller:, link: @product,
                          affiliate: direct_affiliate,
                          charge_processor_id: PaypalChargeProcessor.charge_processor_id,
                          chargeable: create(:native_paypal_chargeable),
                          merchant_account: create(:merchant_account_paypal, user: seller,
                                                                             charge_processor_merchant_id: "CJS32DZ7NDN5L",
                                                                             country: "GB", currency: "gbp")
          @paypal_purchase_to_refund = create_purchase price_cents: 1000, seller:, link: @product,
                                                       charge_processor_id: PaypalChargeProcessor.charge_processor_id,
                                                       chargeable: create(:native_paypal_chargeable),
                                                       merchant_account: create(:merchant_account_paypal, user: seller,
                                                                                                          charge_processor_merchant_id: "CJS32DZ7NDN5L",
                                                                                                          country: "GB", currency: "gbp"),
                                                       affiliate: direct_affiliate
          create_purchase price_cents: 1500, link: affiliate_product, affiliate: creator_as_affiliate
          @purchase_with_tax = create_purchase price_cents: 1000, seller:, link: @product, tax_cents: 200
          @purchase_to_refund = create_purchase price_cents: 1000, seller:, link: @product
          @purchase_to_refund.refund_purchase!(FlowOfFunds.build_simple_flow_of_funds(Currency::USD, @purchase_to_refund.total_transaction_cents), seller)
          @paypal_purchase_to_refund.refund_purchase!(FlowOfFunds.build_simple_flow_of_funds(Currency::USD, @paypal_purchase_to_refund.total_transaction_cents / 2), seller)
          Credit.create_for_financing_paydown!(purchase: @regular_purchase, amount_cents: -150, merchant_account: seller.stripe_account, stripe_loan_paydown_id: "cptxn_1234567")
        end

        create(:ach_account_stripe_succeed, user: seller)
        create(:bank, routing_number: "110000000", name: "Bank of America N.A.")
        create_payout(payout_date, payout_processor_type, seller)
        allow_any_instance_of(Payment).to receive(:arrival_date).and_return 1.day.ago.to_i
      end

      it "displays past payouts, including correct gross sales, refunds, chargebacks, fees, taxes, and net" do
        visit balance_path

        past_payouts = page.all("[aria-label='Payout period']")

        expect(past_payouts.count).to eq 1

        latest_payout = past_payouts[0]

        expect(latest_payout).to have_text(humanize_date(Time.current), normalize_ws: true)
        expect(latest_payout).to have_text("Activity up to #{humanize_date payout_date}", normalize_ws: true)

        expect(latest_payout).to have_text("Sales $60.00", normalize_ws: true)
        expect(latest_payout).to have_text("Affiliate or collaborator fees received $4.90", normalize_ws: true)
        expect(latest_payout).to have_text("Refunds - $15.00", normalize_ws: true)
        expect(latest_payout).to have_text("Chargebacks - $10.00", normalize_ws: true)
        expect(latest_payout).not_to have_text("Discover sales fees", normalize_ws: true)
        expect(latest_payout).to have_text("Direct sales fees on 6 sales - $7.02", normalize_ws: true)
        expect(latest_payout).to have_text("Loan repayments - $1.50", normalize_ws: true)
        expect(latest_payout).to have_text("Affiliate or collaborator fees paid - $2.55", normalize_ws: true)
        expect(latest_payout).to have_text("PayPal payouts - $10.20", normalize_ws: true) # Remove (?) from this line
        expect(latest_payout).to have_text("Deposited to Bank of America N.A. on #{1.day.ago.strftime("%B #{1.day.ago.day.ordinalize}, %Y")}")
        expect(latest_payout).to have_text("Routing number: 110000000 Account: ******6789 $18.63", normalize_ws: true)
      end

      it "allows CSV download" do
        visit balance_path

        past_payouts = page.all("[aria-label='Payout period']")

        expect(past_payouts.count).to eq 1

        within past_payouts[0] do
          click_on "Export"
          wait_for_ajax
        end

        expect(page).to have_alert(text: "You will receive an email in your inbox shortly with the data you've requested.")

        payment = seller.payments.last
        expect(ExportPayoutData).to have_enqueued_sidekiq_job([payment.id], user_with_role_for_seller.id)
      end

      it "displays 'show older payouts' button when there's pagination" do
        product = create(:product, user: seller)
        [300, 400, 500, 600, 700, 1756].each do |days|
          travel_to((days + 10).days.ago) do
            purchase = create(:purchase_in_progress, link: product, price_cents: days, seller:, purchase_state: "in_progress")
            purchase.update_balance_and_mark_successful!
          end
          travel_to(days.days.ago) do
            create_payout(Time.current, PayoutProcessorType::PAYPAL, seller)
          end
        end
        index_model_records(Purchase)

        visit balance_path

        expect(page).to_not have_content("$7.00")
        expect(page).to_not have_content("$17.56")
        click_on "Show older payouts"

        expect(page).to have_content("$7.00")
        expect(page).to_not have_content("$17.56")
        click_on "Show older payouts"

        expect(page).to have_content("$17.56")
        expect(page).to_not have_content("Show older payouts")
      end

      def create_purchase(**attrs)
        purchase = create :purchase, **attrs, card_type: CardType::PAYPAL, purchase_state: "in_progress"
        purchase.update_balance_and_mark_successful!
        purchase
      end
    end

    def format_money_negative(amount)
      "- #{format_money(amount)}"
    end

    def format_money(amount, no_cents_if_whole: false)
      MoneyFormatter.format(amount, :usd, no_cents_if_whole:, symbol: true)
    end

    def create_payout(payout_date, processor_type, user)
      payment, _ = Payouts.create_payment(payout_date, processor_type, user)
      payment.update(correlation_id: "12345")
      payment.txn_id = 123
      payment.stripe_transfer_id = "tr_1234"
      payment.mark_completed!
      payment
    end

    def humanize_date(date)
      date = Time.zone.parse(date.to_s)
      date.strftime("%B #{date.day.ordinalize}, %Y")
    end
  end
end
