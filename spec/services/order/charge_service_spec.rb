# frozen_string_literal: false

describe Order::ChargeService, :vcr do
  include StripeMerchantAccountHelper

  describe "#perform" do
    # Builds a quote the way the surcharge endpoint would for an untaxed digital cart:
    # one price-only line per product. Keeps the specs in sync with the line-item quote API
    # (Checkout::BuyerCurrencyQuote.create takes line_items, not products).
    def buyer_currency_quote_for(*products, ip: "24.48.0.1", uids: nil)
      Checkout::BuyerCurrencyQuote.create(
        line_items: products.map.with_index do |product, line_index|
          Checkout::BuyerCurrencyQuote::LineItem.new(
            permalink: product.unique_permalink,
            uid: Array(uids)[line_index] || "unique-id-#{line_index}",
            line_index:,
            product:,
            price_cents: product.price_cents,
            tip_cents: 0,
            seller_tax_cents: 0,
            gumroad_tax_cents: 0,
            shipping_cents: 0
          )
        end,
        canonical_total_cents: products.sum(&:price_cents),
        ip:
      )
    end

    # Puts seller_1 into the state the buyer-presentment charge path needs.
    #
    # Rounding is switched off deliberately. The examples that call this cover the
    # presentment charge plumbing — the idempotency key, Gumroad's share of the charge,
    # which purchases get a presentment row — not price endings. Buyer-currency price
    # rounding (Checkout::PresentmentRounding) can move a converted total onto the
    # seller's price ending, by as much as half a major unit, so leaving it on would make
    # these examples assert the rounding rule's output instead of the behaviour they are
    # named for. The rounding rule has its own spec.
    def configure_seller_1_for_presentment_charges
      seller_1.update!(
        check_merchant_account_is_linked: true,
        disable_buyer_local_currency: false,
        disable_buyer_currency_rounding: true
      )
    end

    let(:seller_1) { create(:user) }
    let(:seller_2) { create(:user) }
    let(:seller_3) { create(:user) }
    let(:product_1) { create(:product, user: seller_1, price_cents: 10_00) }
    let(:product_2) { create(:product, user: seller_1, price_cents: 20_00) }
    let(:free_product_1) { create(:product, user: seller_1, price_cents: 0) }
    let(:free_product_2) { create(:product, user: seller_1, price_cents: 0) }
    let(:free_trial_membership_product) do
      recurrence_price_values = [
        { BasePrice::Recurrence::MONTHLY => { enabled: true, price_cents: 100_00 }, BasePrice::Recurrence::YEARLY => { enabled: true, price_cents: 1000_00 } },
        { BasePrice::Recurrence::MONTHLY => { enabled: true, price_cents: 50_00 }, BasePrice::Recurrence::YEARLY => { enabled: true, price_cents: 500_00 } }
      ]
      create(:membership_product_with_preset_tiered_pricing,
             :with_free_trial_enabled,
             user: seller_2,
             recurrence_price_values:)
    end
    let(:product_3) { create(:product, user: seller_2, price_cents: 30_00) }
    let(:product_4) { create(:product, user: seller_2, price_cents: 40_00) }
    let(:product_5) { create(:product, user: seller_2, price_cents: 50_00, discover_fee_per_thousand: 300) }
    let(:product_6) { create(:product, user: seller_3, price_cents: 60_00) }
    let(:product_7) { create(:product, user: seller_3, price_cents: 70_00, discover_fee_per_thousand: 400) }
    let(:browser_guid) { SecureRandom.uuid }

    let(:common_order_params_without_payment) do
      {
        email: "buyer@gumroad.com",
        cc_zipcode: "12345",
        purchase: {
          full_name: "Edgar Gumstein",
          street_address: "123 Gum Road",
          country: "US",
          state: "CA",
          city: "San Francisco",
          zip_code: "94117"
        },
        browser_guid:,
        ip_address: "0.0.0.0",
        session_id: "a107d0b7ab5ab3c1eeb7d3aaf9792977",
        is_mobile: false,
      }
    end

    let(:successful_payment_params) { StripePaymentMethodHelper.success.to_stripejs_params }
    let(:sca_payment_params) { StripePaymentMethodHelper.success_with_sca.to_stripejs_params }
    let(:indian_mandate_payment_params) { StripePaymentMethodHelper.success_indian_card_mandate.to_stripejs_params }
    let(:pp_native_payment_params) do
      {
        billing_agreement_id: "B-12345678910"
      }
    end
    let(:fail_payment_params) { StripePaymentMethodHelper.decline_expired.to_stripejs_params }
    let(:payment_params_with_future_charges) { StripePaymentMethodHelper.success.to_stripejs_params(prepare_future_payments: true) }

    let(:line_items_params) do
      {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: product_1.unique_permalink,
            perceived_price_cents: product_1.price_cents,
            quantity: 1
          },
          {
            uid: "unique-id-1",
            permalink: product_2.unique_permalink,
            perceived_price_cents: product_2.price_cents,
            quantity: 1
          }
        ]
      }
    end

    let(:two_seller_line_items_params) do
      {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: product_1.unique_permalink,
            perceived_price_cents: product_1.price_cents,
            quantity: 1
          },
          {
            uid: "unique-id-1",
            permalink: product_3.unique_permalink,
            perceived_price_cents: product_3.price_cents,
            quantity: 1
          }
        ]
      }
    end

    let(:multi_seller_line_items_params) do
      {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: product_1.unique_permalink,
            perceived_price_cents: product_1.price_cents,
            quantity: 1
          },
          {
            uid: "unique-id-1",
            permalink: product_2.unique_permalink,
            perceived_price_cents: product_2.price_cents,
            quantity: 1
          },
          {
            uid: "unique-id-2",
            permalink: product_3.unique_permalink,
            perceived_price_cents: product_3.price_cents,
            quantity: 1
          },
          {
            uid: "unique-id-3",
            permalink: product_4.unique_permalink,
            perceived_price_cents: product_4.price_cents,
            quantity: 1
          },
          {
            uid: "unique-id-4",
            permalink: product_5.unique_permalink,
            perceived_price_cents: product_5.price_cents,
            quantity: 1
          },
          {
            uid: "unique-id-5",
            permalink: product_6.unique_permalink,
            perceived_price_cents: product_6.price_cents,
            quantity: 1
          },
          {
            uid: "unique-id-6",
            permalink: product_7.unique_permalink,
            perceived_price_cents: product_7.price_cents,
            quantity: 1
          }
        ]
      }
    end

    it "charges all purchases in the order with the payment method provided in params" do
      create(:merchant_account, user: seller_1, charge_processor_merchant_id: create_verified_stripe_account(country: "US").id)

      params = line_items_params.merge!(common_order_params_without_payment).merge!(successful_payment_params)
      params[:payment_details_source] = "payment_element"

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(2)

      charge_responses = Order::ChargeService.new(order:, params:).perform

      expect(order.reload.purchases.successful.count).to eq(2)
      payment_flows = order.purchases.map(&:purchase_payment_flow)
      expect(payment_flows).to all(be_present)
      expect(payment_flows.map(&:payment_details_source).uniq).to eq(["payment_element"])
      expect(payment_flows.map(&:payment_details_transport).uniq).to eq(["payment_method"])
      expect(payment_flows.map(&:stripe_payment_method_type).uniq).to eq(["card"])
      expect(order.charges.count).to eq(1)
      charge = order.charges.last
      expect(charge.purchases.successful.count).to eq(2)
      expect(charge.amount_cents).to eq(order.purchases.sum(&:total_transaction_cents))
      expect(charge.gumroad_amount_cents).to eq(order.purchases.sum(&:total_transaction_amount_for_gumroad_cents))
      expect(order.purchases.pluck(:stripe_transaction_id).uniq).to eq([charge.processor_transaction_id])
      expect(order.purchases.pluck(:stripe_fingerprint).uniq).to eq([charge.payment_method_fingerprint])
      expect(charge.processor_fee_cents).to be_present
      expect(charge.processor_fee_currency).to eq("usd")
      expect(charge.stripe_payment_intent_id).to be_present
      expect(charge.purchases.where(link_id: product_1.id).last.fee_cents).to eq(209)
      expect(charge.purchases.where(link_id: product_2.id).last.fee_cents).to eq(338)

      expect(charge_responses.size).to eq(2)
      expect(charge_responses[charge_responses.keys[0]]).to eq(order.purchases.first.purchase_response)
      expect(charge_responses[charge_responses.keys[1]]).to eq(order.purchases.last.purchase_response)
    end

    it "reports a seller group that raises, while the other seller's charge still succeeds" do
      create(:merchant_account, user: seller_1, charge_processor_merchant_id: create_verified_stripe_account(country: "US").id)
      create(:merchant_account, user: seller_2, charge_processor_merchant_id: create_verified_stripe_account(country: "US").id)
      params = two_seller_line_items_params.merge!(common_order_params_without_payment).merge!(payment_params_with_future_charges)
      order, _ = Order::CreateService.new(params:).perform

      boom = StandardError.new("charge exploded")
      allow_any_instance_of(Order::ChargeService).to receive(:create_charge_for_seller_purchases).and_wrap_original do |original, purchases, *rest|
        raise boom if purchases.first.seller_id == seller_1.id
        original.call(purchases, *rest)
      end

      # The notifier raising too must not stop the loop — seller_2's group still charges.
      expect(ErrorNotifier).to receive(:notify).with(boom, hash_including(order_id: order.id, seller_id: seller_1.id)).once
        .and_raise(RuntimeError, "notification transport failed")

      Order::ChargeService.new(order:, params:).perform

      order.reload
      # The raise is confined to seller_1's group: seller_2's charge is captured afterwards,
      # which is what makes this a partial order rather than an aborted checkout.
      expect(order.purchases.successful.pluck(:link_id)).to eq([product_3.id])
      expect(order.purchases.where(link_id: product_1.id).sole).to be_failed
      expect(order.purchases.in_progress).to be_empty
    end

    it "charges all purchases in the order when seller has a Stripe merchant account" do
      seller_stripe_account = create(:merchant_account, user: seller_1, charge_processor_merchant_id: create_verified_stripe_account(country: "US").id)

      params = line_items_params.merge!(common_order_params_without_payment).merge!(successful_payment_params)

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(2)

      charge_responses = Order::ChargeService.new(order:, params:).perform

      expect(order.reload.purchases.successful.count).to eq(2)
      expect(order.charges.count).to eq(1)
      charge = order.charges.last
      expect(charge.purchases.successful.count).to eq(2)
      expect(charge.merchant_account).to eq(seller_stripe_account)
      expect(charge.amount_cents).to eq(order.purchases.sum(&:total_transaction_cents))
      expect(charge.gumroad_amount_cents).to eq(order.purchases.sum(&:total_transaction_amount_for_gumroad_cents))
      expect(order.purchases.pluck(:stripe_transaction_id).uniq).to eq([charge.processor_transaction_id])
      expect(order.purchases.pluck(:stripe_fingerprint).uniq).to eq([charge.payment_method_fingerprint])
      expect(charge.processor_fee_cents).to be_present
      expect(charge.processor_fee_currency).to eq("usd")
      expect(charge.stripe_payment_intent_id).to be_present
      expect(charge.purchases.where(link_id: product_1.id).last.merchant_account).to eq(seller_stripe_account)
      expect(charge.purchases.where(link_id: product_1.id).last.fee_cents).to eq(209)
      expect(charge.purchases.where(link_id: product_2.id).last.merchant_account).to eq(seller_stripe_account)
      expect(charge.purchases.where(link_id: product_2.id).last.fee_cents).to eq(338)

      expect(charge_responses.size).to eq(2)
      expect(charge_responses[charge_responses.keys[0]]).to eq(order.purchases.first.purchase_response)
      expect(charge_responses[charge_responses.keys[1]]).to eq(order.purchases.last.purchase_response)
    end

    it "creates a buyer-presentment charge through the order path when the internal flag is enabled in test mode" do
      configure_seller_1_for_presentment_charges
      merchant_account = create(:merchant_account_stripe_connect,
                                user: seller_1,
                                charge_processor_merchant_id: "acct_presentment",
                                currency: Currency::USD)
      Feature.activate_user(:buyer_local_currency, seller_1)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
      allow(Stripe).to receive(:api_key).and_return("sk_test_presentment")
      allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow_any_instance_of(Checkout::BuyerCurrencyEligibility).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow(CardParamsHelper).to receive(:build_chargeable).and_return(chargeable_for_buyer_presentment)

      stripe_fx_quote = StripeFxQuote::Quote.new(id: "fxq_test", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.8"))
      expect(StripeFxQuote).to receive(:create).once.and_return(stripe_fx_quote)

      quote = buyer_currency_quote_for(product_1)
      one_line_item_params = {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: product_1.unique_permalink,
            perceived_price_cents: product_1.price_cents,
            quantity: 1
          }
        ]
      }
      params = one_line_item_params.merge(common_order_params_without_payment).merge(buyer_currency_quote: quote.token)
      order, = Order::CreateService.new(params:).perform
      order.purchases.sole
      charge_processor_call = {}
      allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do |merchant_account_arg, chargeable_arg, amount_cents, gumroad_amount_cents, reference, description, **options|
        charge_processor_call.replace(
          merchant_account: merchant_account_arg,
          chargeable: chargeable_arg,
          amount_cents:,
          gumroad_amount_cents:,
          reference:,
          description:,
          options:
        )
        stripe_charge_intent_for_buyer_presentment(
          merchant_account: merchant_account_arg,
          canonical_total_cents: amount_cents,
          presentment_total_cents: options.fetch(:processor_amount_cents),
          gumroad_amount_cents:
        )
      end

      charge_responses = Order::ChargeService.new(order:, params:).perform

      charge = order.reload.charges.sole
      purchase = order.purchases.sole
      processor_gumroad_amount_cents = ((BigDecimal(charge.gumroad_amount_cents.to_s) / 100) / BigDecimal("0.8") * 100).round
      expect(charge_processor_call).to include(merchant_account:,
                                               chargeable: chargeable_for_buyer_presentment,
                                               amount_cents: purchase.total_transaction_cents,
                                               gumroad_amount_cents: charge.gumroad_amount_cents,
                                               reference: a_string_matching(/\ACH-/),
                                               description: a_string_matching(/\AGumroad Charge /))
      expect(charge_processor_call.fetch(:options)).to include(statement_description: seller_1.name_or_username,
                                                               transfer_group: a_string_matching(/\ACH-/),
                                                               off_session: false,
                                                               setup_future_charges: false,
                                                               metadata: { "purchases{0}" => purchase.external_id },
                                                               mandate_options: nil,
                                                               processor_amount_cents: quote.presentment_total_cents,
                                                               processor_currency: Currency::CAD,
                                                               processor_gumroad_amount_cents:,
                                                               stripe_fx_quote_id: "fxq_test",
                                                               idempotency_key: a_string_matching(/\Abuyer-currency-charge-.+-fxq_test\z/))
      expect(purchase).to be_successful
      expect(charge).to have_attributes(amount_cents: 10_00,
                                        gumroad_amount_cents: charge_processor_call.fetch(:gumroad_amount_cents),
                                        processor_transaction_id: "ch_presentment",
                                        stripe_payment_intent_id: "pi_presentment")
      expect(charge.charge_presentment).to have_attributes(presentment_currency: Currency::CAD,
                                                           presentment_total_cents: 12_50,
                                                           presentment_gumroad_amount_cents: processor_gumroad_amount_cents,
                                                           stripe_fx_quote_id: "fxq_test")
      expect(purchase.purchase_presentment).to have_attributes(charge_presentment: charge.charge_presentment,
                                                               presentment_currency: Currency::CAD,
                                                               presentment_total_cents: 12_50,
                                                               presentment_gumroad_amount_cents: processor_gumroad_amount_cents)
      # Currency is UPCASED in this payload on purpose. It feeds the Google Analytics
      # purchase event from the checkout and mobile paths, while the library/download page
      # feeds the same GA field via PurchaseSellerAnalyticsPresenter, which upcases. GA
      # event parameters are case-sensitive, so emitting "cad" here and "CAD" there would
      # split one dimension into two values depending on where the buyer landed — and GA
      # data cannot be corrected after collection.
      expect(charge_responses.fetch("unique-id-0")).to include(buyer_presentment_currency: "CAD",
                                                               buyer_presentment_total_cents: 12_50,
                                                               # Major units, for the GA event's `value`. 12_50 minor CAD units -> 12.5.
                                                               buyer_presentment_value: 12.5,
                                                               total_price_including_tax_and_shipping: purchase.formatted_buyer_presentment_total)
    ensure
      Feature.deactivate_user(:buyer_local_currency, seller_1)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
    end

    it "charges the rounded total end to end and leaves the canonical amounts alone" do
      # The one order-level example that runs with rounding ON, so a rounded quote is
      # actually charged: a $10 cart converts to CA$12.50 at 0.8, and the seller's ending
      # (a round unit) pulls it to CA$12.00. What must hold is that only the buyer-facing
      # presentment moves — the charge and purchase stay at $10.00 canonical — and that the
      # 50-cent reduction is recorded as such and comes out of Gumroad's share.
      seller_1.update!(check_merchant_account_is_linked: true, disable_buyer_local_currency: false)
      merchant_account = create(:merchant_account_stripe_connect,
                                user: seller_1,
                                charge_processor_merchant_id: "acct_presentment",
                                currency: Currency::USD)
      Feature.activate_user(:buyer_local_currency, seller_1)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
      allow(Stripe).to receive(:api_key).and_return("sk_test_presentment")
      allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow_any_instance_of(Checkout::BuyerCurrencyEligibility).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow(CardParamsHelper).to receive(:build_chargeable).and_return(chargeable_for_buyer_presentment)

      stripe_fx_quote = StripeFxQuote::Quote.new(id: "fxq_test", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.8"))
      expect(StripeFxQuote).to receive(:create).once.and_return(stripe_fx_quote)

      quote = buyer_currency_quote_for(product_1)
      expect(quote).to have_attributes(presentment_total_cents: 12_00, rounding_delta_cents: -50)

      params = {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: product_1.unique_permalink,
            perceived_price_cents: product_1.price_cents,
            quantity: 1
          }
        ]
      }.merge(common_order_params_without_payment).merge(buyer_currency_quote: quote.token)
      order, = Order::CreateService.new(params:).perform
      charge_processor_call = {}
      allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do |merchant_account_arg, chargeable_arg, amount_cents, gumroad_amount_cents, reference, description, **options|
        charge_processor_call.replace(amount_cents:, gumroad_amount_cents:, options:)
        stripe_charge_intent_for_buyer_presentment(
          merchant_account: merchant_account_arg,
          canonical_total_cents: amount_cents,
          presentment_total_cents: options.fetch(:processor_amount_cents),
          gumroad_amount_cents:
        )
      end

      charge_responses = Order::ChargeService.new(order:, params:).perform

      charge = order.reload.charges.sole
      purchase = order.purchases.sole
      exact_presentment_gumroad_amount_cents = ((BigDecimal(charge.gumroad_amount_cents.to_s) / 100) / BigDecimal("0.8") * 100).round
      # The reduction is Gumroad's to fund, so its share of the charge is the converted
      # share minus the 50 cents.
      expect(charge_processor_call.fetch(:options)).to include(
        processor_amount_cents: 12_00,
        processor_currency: Currency::CAD,
        processor_gumroad_amount_cents: exact_presentment_gumroad_amount_cents - 50
      )
      expect(charge_processor_call.fetch(:amount_cents)).to eq(10_00)
      expect(purchase).to be_successful
      # Canonical amounts are untouched by rounding: the seller's proceeds and the recorded
      # sale are the same as they would be without it.
      expect(charge.amount_cents).to eq(10_00)
      expect(purchase.total_transaction_cents).to eq(10_00)
      expect(charge.charge_presentment).to have_attributes(presentment_currency: Currency::CAD,
                                                           presentment_total_cents: 12_00,
                                                           rounding_delta_cents: -50,
                                                           presentment_gumroad_amount_cents: exact_presentment_gumroad_amount_cents - 50)
      expect(purchase.purchase_presentment).to have_attributes(presentment_total_cents: 12_00,
                                                               presentment_seller_tax_cents: 0,
                                                               presentment_gumroad_tax_cents: 0)
      expect(charge_responses.fetch("unique-id-0")).to include(buyer_presentment_currency: "CAD",
                                                               buyer_presentment_total_cents: 12_00)
      expect(merchant_account.reload.charge_processor_merchant_id).to eq("acct_presentment")
    ensure
      Feature.deactivate_user(:buyer_local_currency, seller_1)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
    end

    it "creates a buyer-presentment charge for a paid item alongside a free item" do
      configure_seller_1_for_presentment_charges
      create(:merchant_account_stripe_connect,
             user: seller_1,
             charge_processor_merchant_id: "acct_presentment",
             currency: Currency::USD)
      Feature.activate_user(:buyer_local_currency, seller_1)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
      allow(Stripe).to receive(:api_key).and_return("sk_test_presentment")
      allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow_any_instance_of(Checkout::BuyerCurrencyEligibility).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow(CardParamsHelper).to receive(:build_chargeable).and_return(chargeable_for_buyer_presentment)

      stripe_fx_quote = StripeFxQuote::Quote.new(id: "fxq_test", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.8"))
      expect(StripeFxQuote).to receive(:create).once.and_return(stripe_fx_quote)

      quote = buyer_currency_quote_for(product_1, free_product_1, uids: %w[paid-item free-item])
      params = {
        line_items: [
          {
            uid: "paid-item",
            permalink: product_1.unique_permalink,
            perceived_price_cents: product_1.price_cents,
            quantity: 1
          },
          {
            uid: "free-item",
            permalink: free_product_1.unique_permalink,
            perceived_price_cents: 0,
            quantity: 1
          }
        ]
      }.merge(common_order_params_without_payment).merge(buyer_currency_quote: quote.token)
      order, = Order::CreateService.new(params:).perform
      allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do |merchant_account_arg, _chargeable, amount_cents, gumroad_amount_cents, *, **options|
        stripe_charge_intent_for_buyer_presentment(
          merchant_account: merchant_account_arg,
          canonical_total_cents: amount_cents,
          presentment_total_cents: options.fetch(:processor_amount_cents),
          gumroad_amount_cents:
        )
      end

      charge_responses = Order::ChargeService.new(order:, params:).perform

      charge = order.reload.charges.sole
      paid_purchase = order.purchases.find_by!(link: product_1)
      free_purchase = order.purchases.find_by!(link: free_product_1)
      expect(paid_purchase).to be_successful
      expect(free_purchase).to be_successful
      expect(charge.charge_presentment).to have_attributes(presentment_currency: Currency::CAD,
                                                           presentment_total_cents: 12_50)
      expect(paid_purchase.purchase_presentment).to have_attributes(charge_presentment: charge.charge_presentment,
                                                                    presentment_total_cents: 12_50)
      expect(free_purchase.purchase_presentment).to be_nil
      expect(charge_responses.keys).to contain_exactly("paid-item", "free-item")
    ensure
      Feature.deactivate_user(:buyer_local_currency, seller_1)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
    end

    it "creates the presentment for the gifter purchase only on gift checkouts" do
      configure_seller_1_for_presentment_charges
      create(:merchant_account_stripe_connect,
             user: seller_1,
             charge_processor_merchant_id: "acct_presentment",
             currency: Currency::USD)
      Feature.activate_user(:buyer_local_currency, seller_1)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
      allow(Stripe).to receive(:api_key).and_return("sk_test_presentment")
      allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow_any_instance_of(Checkout::BuyerCurrencyEligibility).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow(CardParamsHelper).to receive(:build_chargeable).and_return(chargeable_for_buyer_presentment)

      stripe_fx_quote = StripeFxQuote::Quote.new(id: "fxq_test", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.8"))
      expect(StripeFxQuote).to receive(:create).once.and_return(stripe_fx_quote)

      quote = buyer_currency_quote_for(product_1)
      params = {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: product_1.unique_permalink,
            perceived_price_cents: product_1.price_cents,
            quantity: 1
          }
        ]
      }.merge(common_order_params_without_payment)
        .merge(buyer_currency_quote: quote.token,
               is_gift: "true",
               giftee_email: "giftee@example.com",
               gift_note: "Enjoy!")
        .deep_merge(purchase: { email: "buyer@gumroad.com" })
      order, = Order::CreateService.new(params:).perform
      gifter_purchase = order.purchases.sole
      allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do |merchant_account_arg, _chargeable, amount_cents, gumroad_amount_cents, *, **options|
        stripe_charge_intent_for_buyer_presentment(
          merchant_account: merchant_account_arg,
          canonical_total_cents: amount_cents,
          presentment_total_cents: options.fetch(:processor_amount_cents),
          gumroad_amount_cents:
        )
      end

      Order::ChargeService.new(order:, params:).perform

      charge = order.reload.charges.sole
      # The 0-cent giftee purchase is created beside the gifter purchase but never joins the
      # charge, so only the gifter purchase carries a presentment snapshot.
      expect(charge.purchases).to eq([gifter_purchase])
      expect(gifter_purchase.reload).to be_successful
      expect(gifter_purchase.purchase_presentment).to have_attributes(presentment_currency: Currency::CAD,
                                                                      presentment_total_cents: 12_50)
      giftee_purchase = Gift.last.giftee_purchase
      expect(giftee_purchase).to be_present
      expect(giftee_purchase.purchase_presentment).to be_nil
      expect(PurchasePresentment.count).to eq(1)
    ensure
      Feature.deactivate_user(:buyer_local_currency, seller_1)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
    end

    it "creates the presentment only on the bundle parent purchase" do
      configure_seller_1_for_presentment_charges
      bundle = create(:product, :bundle, user: seller_1, price_cents: 10_00)
      create(:merchant_account_stripe_connect,
             user: seller_1,
             charge_processor_merchant_id: "acct_presentment",
             currency: Currency::USD)
      Feature.activate_user(:buyer_local_currency, seller_1)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
      allow(Stripe).to receive(:api_key).and_return("sk_test_presentment")
      allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow_any_instance_of(Checkout::BuyerCurrencyEligibility).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow(CardParamsHelper).to receive(:build_chargeable).and_return(chargeable_for_buyer_presentment)

      stripe_fx_quote = StripeFxQuote::Quote.new(id: "fxq_test", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.8"))
      expect(StripeFxQuote).to receive(:create).once.and_return(stripe_fx_quote)

      quote = buyer_currency_quote_for(bundle)
      params = {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: bundle.unique_permalink,
            perceived_price_cents: bundle.price_cents,
            quantity: 1,
            bundle_products: bundle.bundle_products.map do |bundle_product|
              {
                product_id: bundle_product.product.external_id,
                variant_id: bundle_product.variant&.external_id,
                quantity: bundle_product.quantity,
              }
            end
          }
        ]
      }.merge(common_order_params_without_payment).merge(buyer_currency_quote: quote.token)
      order, = Order::CreateService.new(params:).perform
      allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do |merchant_account_arg, _chargeable, amount_cents, gumroad_amount_cents, *, **options|
        stripe_charge_intent_for_buyer_presentment(
          merchant_account: merchant_account_arg,
          canonical_total_cents: amount_cents,
          presentment_total_cents: options.fetch(:processor_amount_cents),
          gumroad_amount_cents:
        )
      end

      Order::ChargeService.new(order:, params:).perform

      parent_purchase = order.reload.purchases.sole
      # Bundle child purchases are 0-cent rows created after the charge succeeds; the
      # buyer-facing price lives on the parent, so only the parent carries the snapshot.
      expect(parent_purchase).to be_successful
      expect(parent_purchase.purchase_presentment).to have_attributes(presentment_currency: Currency::CAD,
                                                                      presentment_total_cents: 12_50)
      expect(parent_purchase.product_purchases).to be_present
      parent_purchase.product_purchases.each do |child_purchase|
        expect(child_purchase.purchase_presentment).to be_nil
      end
      expect(PurchasePresentment.count).to eq(1)
    ensure
      Feature.deactivate_user(:buyer_local_currency, seller_1)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
    end

    it "creates presentments for the gifter purchases only on a multi-item gift cart" do
      # Gifting is decided for the whole checkout, so a two-item gift cart produces four
      # purchase rows: two gifter rows that carry the money and two 0-cent giftee rows.
      # The giftee rows are built inside Purchase::CreateService and never joined to the
      # order, so they never reach the charge — which is the behaviour being pinned here.
      # If they ever did reach it they would be zero-weight lines in the allocation, and
      # the buyer would see presentment rows for purchases they were not charged for.
      configure_seller_1_for_presentment_charges
      create(:merchant_account_stripe_connect,
             user: seller_1,
             charge_processor_merchant_id: "acct_presentment",
             currency: Currency::USD)
      Feature.activate_user(:buyer_local_currency, seller_1)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
      allow(Stripe).to receive(:api_key).and_return("sk_test_presentment")
      allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow_any_instance_of(Checkout::BuyerCurrencyEligibility).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow(CardParamsHelper).to receive(:build_chargeable).and_return(chargeable_for_buyer_presentment)

      stripe_fx_quote = StripeFxQuote::Quote.new(id: "fxq_test", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.8"))
      expect(StripeFxQuote).to receive(:create).once.and_return(stripe_fx_quote)

      quote = buyer_currency_quote_for(product_1, product_2)
      params = {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: product_1.unique_permalink,
            perceived_price_cents: product_1.price_cents,
            quantity: 1
          },
          {
            uid: "unique-id-1",
            permalink: product_2.unique_permalink,
            perceived_price_cents: product_2.price_cents,
            quantity: 1
          }
        ]
      }.merge(common_order_params_without_payment)
        .merge(buyer_currency_quote: quote.token,
               is_gift: "true",
               giftee_email: "giftee@example.com",
               gift_note: "Enjoy!")
        .deep_merge(purchase: { email: "buyer@gumroad.com" })
      order, = Order::CreateService.new(params:).perform
      gifter_purchases = order.purchases.to_a
      expect(gifter_purchases.size).to eq(2)
      allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do |merchant_account_arg, _chargeable, amount_cents, gumroad_amount_cents, *, **options|
        stripe_charge_intent_for_buyer_presentment(
          merchant_account: merchant_account_arg,
          canonical_total_cents: amount_cents,
          presentment_total_cents: options.fetch(:processor_amount_cents),
          gumroad_amount_cents:
        )
      end

      Order::ChargeService.new(order:, params:).perform

      charge = order.reload.charges.sole
      # $30.00 at the 0.8 locked rate is CA$37.50, split across the two gifter lines in
      # proportion to their canonical totals ($10 and $20).
      expect(charge.charge_presentment).to have_attributes(presentment_currency: Currency::CAD,
                                                           presentment_total_cents: 37_50)
      expect(charge.purchases).to match_array(gifter_purchases)
      presentments = gifter_purchases.map { _1.reload.purchase_presentment }
      expect(presentments.map(&:charge_presentment).uniq).to eq([charge.charge_presentment])
      expect(presentments.map(&:presentment_total_cents)).to match_array([12_50, 25_00])
      expect(presentments.sum(&:presentment_total_cents)).to eq(charge.charge_presentment.presentment_total_cents)

      giftee_purchases = Gift.all.map(&:giftee_purchase)
      expect(giftee_purchases.size).to eq(2)
      expect(giftee_purchases.map(&:purchase_presentment)).to all(be_nil)
      # Exactly the two paying rows, so no zero-weight line ever entered the allocation.
      expect(PurchasePresentment.count).to eq(2)
    ensure
      Feature.deactivate_user(:buyer_local_currency, seller_1)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
    end

    it "creates presentments for the bundle parent only on a multi-item cart containing a bundle" do
      # A bundle in a multi-item cart: the buyer pays the bundle's own price, and the
      # 0-cent child rows are created by Purchase::CreateBundleProductPurchaseService
      # AFTER the charge succeeds. So the charge sees two paying rows (the bundle parent
      # and the standalone product), and the children — which exist only to grant access
      # — must stay out of the presentment records entirely.
      configure_seller_1_for_presentment_charges
      bundle = create(:product, :bundle, user: seller_1, price_cents: 10_00)
      create(:merchant_account_stripe_connect,
             user: seller_1,
             charge_processor_merchant_id: "acct_presentment",
             currency: Currency::USD)
      Feature.activate_user(:buyer_local_currency, seller_1)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
      allow(Stripe).to receive(:api_key).and_return("sk_test_presentment")
      allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow_any_instance_of(Checkout::BuyerCurrencyEligibility).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow(CardParamsHelper).to receive(:build_chargeable).and_return(chargeable_for_buyer_presentment)

      stripe_fx_quote = StripeFxQuote::Quote.new(id: "fxq_test", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.8"))
      expect(StripeFxQuote).to receive(:create).once.and_return(stripe_fx_quote)

      quote = buyer_currency_quote_for(bundle, product_2)
      params = {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: bundle.unique_permalink,
            perceived_price_cents: bundle.price_cents,
            quantity: 1,
            bundle_products: bundle.bundle_products.map do |bundle_product|
              {
                product_id: bundle_product.product.external_id,
                variant_id: bundle_product.variant&.external_id,
                quantity: bundle_product.quantity,
              }
            end
          },
          {
            uid: "unique-id-1",
            permalink: product_2.unique_permalink,
            perceived_price_cents: product_2.price_cents,
            quantity: 1
          }
        ]
      }.merge(common_order_params_without_payment).merge(buyer_currency_quote: quote.token)
      order, = Order::CreateService.new(params:).perform
      allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do |merchant_account_arg, _chargeable, amount_cents, gumroad_amount_cents, *, **options|
        stripe_charge_intent_for_buyer_presentment(
          merchant_account: merchant_account_arg,
          canonical_total_cents: amount_cents,
          presentment_total_cents: options.fetch(:processor_amount_cents),
          gumroad_amount_cents:
        )
      end

      Order::ChargeService.new(order:, params:).perform

      charge = order.reload.charges.sole
      bundle_purchase = order.purchases.find_by!(link: bundle)
      standalone_purchase = order.purchases.find_by!(link: product_2)
      # $30.00 at the 0.8 locked rate is CA$37.50: CA$12.50 for the bundle, CA$25.00 for
      # the standalone product.
      expect(charge.charge_presentment).to have_attributes(presentment_currency: Currency::CAD,
                                                           presentment_total_cents: 37_50)
      expect(bundle_purchase.purchase_presentment).to have_attributes(charge_presentment: charge.charge_presentment,
                                                                      presentment_total_cents: 12_50)
      expect(standalone_purchase.purchase_presentment).to have_attributes(charge_presentment: charge.charge_presentment,
                                                                          presentment_total_cents: 25_00)
      expect(bundle_purchase.product_purchases).to be_present
      expect(bundle_purchase.product_purchases.map(&:purchase_presentment)).to all(be_nil)
      expect(PurchasePresentment.count).to eq(2)
    ensure
      Feature.deactivate_user(:buyer_local_currency, seller_1)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
    end

    it "charges a commission deposit and fixes its completion price in the buyer currency" do
      seller_1.update!(check_merchant_account_is_linked: true,
                       disable_buyer_local_currency: false,
                       created_at: User::MIN_AGE_FOR_SERVICE_PRODUCTS.ago - 1.day)
      create(:merchant_account_stripe_connect,
             user: seller_1,
             charge_processor_merchant_id: "acct_presentment",
             currency: Currency::USD)
      Feature.activate_user(:buyer_local_currency, seller_1)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::SUBSCRIPTION_FEATURE_NAME, seller_1)
      allow(Stripe).to receive(:api_key).and_return("sk_test_presentment")
      allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow_any_instance_of(Checkout::BuyerCurrencyEligibility).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      # Commission deposits persist the card for the completion charge, so this chargeable
      # needs the card-persistence surface the shared presentment double leaves out.
      commission_chargeable = instance_double(
        Chargeable,
        can_be_saved?: true,
        card_type: CardType::VISA,
        charge_processor_id: StripeChargeProcessor.charge_processor_id,
        charge_processor_ids: [StripeChargeProcessor.charge_processor_id],
        country: Compliance::Countries::CAN.alpha2,
        expiry_month: 12,
        expiry_year: 2030,
        fingerprint: "card_fp",
        funding_type: "credit",
        get_chargeable_for: instance_double(StripeChargeablePaymentMethod),
        payment_method_id: "pm_test",
        prepare!: true,
        requires_mandate?: false,
        reusable_token_for!: "cus_test",
        visual: "**** **** **** 4242",
        zip_code: "H2X 1Y4"
      )
      allow(CardParamsHelper).to receive(:build_chargeable).and_return(commission_chargeable)

      commission_product = create(:commission_product, user: seller_1, price_cents: 10_00)
      stripe_fx_quote = StripeFxQuote::Quote.new(id: "fxq_test", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.8"))
      allow(StripeFxQuote).to receive(:create).and_return(stripe_fx_quote)

      deposit_cents = (commission_product.price_cents * Commission::COMMISSION_DEPOSIT_PROPORTION).round
      quote = Checkout::BuyerCurrencyQuote.create(
        line_items: [
          Checkout::BuyerCurrencyQuote::LineItem.new(
            permalink: commission_product.unique_permalink,
            uid: "unique-id-0",
            line_index: 0,
            product: commission_product,
            price_cents: commission_product.price_cents,
            tip_cents: 0,
            seller_tax_cents: 0,
            gumroad_tax_cents: 0,
            shipping_cents: 0,
            charge_price_cents: deposit_cents,
            charge_tip_cents: 0,
            charge_seller_tax_cents: 0,
            charge_gumroad_tax_cents: 0,
            charge_shipping_cents: 0,
            later_charge_kind: "commission",
            later_charge_price_cents: deposit_cents
          )
        ],
        canonical_total_cents: commission_product.price_cents,
        ip: "24.48.0.1"
      )
      params = {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: commission_product.unique_permalink,
            # The frontend submits the deposit as the price to charge now.
            perceived_price_cents: deposit_cents,
            quantity: 1
          }
        ]
      }.merge(common_order_params_without_payment).merge(buyer_currency_quote: quote.token)
      order, = Order::CreateService.new(params:).perform
      allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do |merchant_account_arg, _chargeable, amount_cents, gumroad_amount_cents, *, **options|
        stripe_charge_intent_for_buyer_presentment(
          merchant_account: merchant_account_arg,
          canonical_total_cents: amount_cents,
          presentment_total_cents: options.fetch(:processor_amount_cents),
          gumroad_amount_cents:
        )
      end

      Order::ChargeService.new(order:, params:).perform

      purchase = order.reload.purchases.sole
      expect(purchase).to be_successful
      expect(purchase.purchase_presentment).to have_attributes(presentment_currency: Currency::CAD,
                                                               presentment_price_cents: 6_25,
                                                               presentment_total_cents: 6_25)
      expect(purchase.commission.current_later_charge_presentment).to have_attributes(
        presentment_currency: Currency::CAD,
        presentment_price_cents: 6_25,
        canonical_price_cents: 5_00
      )
    ensure
      Feature.deactivate_user(:buyer_local_currency, seller_1)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::SUBSCRIPTION_FEATURE_NAME, seller_1)
    end

    it "charges the first installment and fixes the remaining installments in the buyer currency" do
      configure_seller_1_for_presentment_charges
      create(:merchant_account_stripe_connect,
             user: seller_1,
             charge_processor_merchant_id: "acct_presentment",
             currency: Currency::USD)
      Feature.activate_user(:buyer_local_currency, seller_1)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::SUBSCRIPTION_FEATURE_NAME, seller_1)
      allow(Stripe).to receive(:api_key).and_return("sk_test_presentment")
      allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow_any_instance_of(Checkout::BuyerCurrencyEligibility).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      installment_chargeable = instance_double(
        Chargeable,
        can_be_saved?: true,
        card_type: CardType::VISA,
        charge_processor_id: StripeChargeProcessor.charge_processor_id,
        charge_processor_ids: [StripeChargeProcessor.charge_processor_id],
        country: Compliance::Countries::CAN.alpha2,
        expiry_month: 12,
        expiry_year: 2030,
        fingerprint: "card_fp",
        funding_type: "credit",
        get_chargeable_for: instance_double(StripeChargeablePaymentMethod),
        payment_method_id: "pm_test",
        prepare!: true,
        requires_mandate?: false,
        reusable_token_for!: "cus_test",
        visual: "**** **** **** 4242",
        zip_code: "H2X 1Y4"
      )
      allow(CardParamsHelper).to receive(:build_chargeable).and_return(installment_chargeable)

      installment_product = create(:product, user: seller_1, price_cents: 10_00)
      create(:product_installment_plan, link: installment_product, number_of_installments: 3)
      stripe_fx_quote = StripeFxQuote::Quote.new(id: "fxq_test", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.8"))
      allow(StripeFxQuote).to receive(:create).and_return(stripe_fx_quote)
      quote = Checkout::BuyerCurrencyQuote.create(
        line_items: [
          Checkout::BuyerCurrencyQuote::LineItem.new(
            permalink: installment_product.unique_permalink,
            uid: "unique-id-0",
            line_index: 0,
            product: installment_product.reload,
            price_cents: 10_00,
            tip_cents: 0,
            seller_tax_cents: 0,
            gumroad_tax_cents: 0,
            shipping_cents: 0,
            charge_price_cents: 3_34,
            charge_tip_cents: 0,
            charge_seller_tax_cents: 0,
            charge_gumroad_tax_cents: 0,
            charge_shipping_cents: 0,
            later_charge_kind: "installment",
            later_charge_price_cents: 3_33
          )
        ],
        canonical_total_cents: 10_00,
        ip: "24.48.0.1"
      )
      params = {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: installment_product.unique_permalink,
            perceived_price_cents: 3_34,
            price_cents: 10_00,
            pay_in_installments: true,
            quantity: 1
          }
        ]
      }.merge(common_order_params_without_payment).merge(buyer_currency_quote: quote.token)
      order, = Order::CreateService.new(params:).perform
      allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do |merchant_account_arg, _chargeable, amount_cents, gumroad_amount_cents, *, **options|
        stripe_charge_intent_for_buyer_presentment(
          merchant_account: merchant_account_arg,
          canonical_total_cents: amount_cents,
          presentment_total_cents: options.fetch(:processor_amount_cents),
          gumroad_amount_cents:
        )
      end

      Order::ChargeService.new(order:, params:).perform

      purchase = order.reload.purchases.sole
      expect(purchase).to be_successful
      expect(purchase.purchase_presentment).to have_attributes(presentment_currency: Currency::CAD,
                                                               presentment_price_cents: 4_18,
                                                               presentment_total_cents: 4_18)
      expect(purchase.subscription.current_later_charge_presentment).to have_attributes(
        presentment_currency: Currency::CAD,
        presentment_price_cents: 4_16,
        canonical_price_cents: 3_33
      )
    ensure
      Feature.deactivate_user(:buyer_local_currency, seller_1)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::SUBSCRIPTION_FEATURE_NAME, seller_1)
    end

    it "keeps buyer-presentment purchases in progress when Stripe settlement data is not available yet" do
      configure_seller_1_for_presentment_charges
      create(:merchant_account_stripe_connect,
             user: seller_1,
             charge_processor_merchant_id: "acct_presentment",
             currency: Currency::USD)
      Feature.activate_user(:buyer_local_currency, seller_1)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
      allow(Stripe).to receive(:api_key).and_return("sk_test_presentment")
      allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow_any_instance_of(Checkout::BuyerCurrencyEligibility).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow(CardParamsHelper).to receive(:build_chargeable).and_return(chargeable_for_buyer_presentment)

      stripe_fx_quote = StripeFxQuote::Quote.new(id: "fxq_test", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.8"))
      expect(StripeFxQuote).to receive(:create).once.and_return(stripe_fx_quote)

      quote = buyer_currency_quote_for(product_1)
      params = {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: product_1.unique_permalink,
            perceived_price_cents: product_1.price_cents,
            quantity: 1
          }
        ]
      }.merge(common_order_params_without_payment).merge(buyer_currency_quote: quote.token)
      order, = Order::CreateService.new(params:).perform

      allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do |merchant_account_arg, _chargeable_arg, amount_cents, gumroad_amount_cents, _reference, _description, **options|
        stripe_charge_intent_for_buyer_presentment(
          merchant_account: merchant_account_arg,
          canonical_total_cents: amount_cents,
          presentment_total_cents: options.fetch(:processor_amount_cents),
          gumroad_amount_cents:,
          flow_of_funds: false
        )
      end

      charge_responses = Order::ChargeService.new(order:, params:).perform

      charge = order.reload.charges.sole
      purchase = order.purchases.sole
      expect(purchase).to be_in_progress
      expect(purchase.stripe_transaction_id).to eq("ch_presentment")
      expect(purchase.processor_payment_intent_id).to eq("pi_presentment")
      expect(purchase.purchase_success_balance_id).to be_nil
      expect(charge).to have_attributes(processor_transaction_id: "ch_presentment",
                                        stripe_payment_intent_id: "pi_presentment")
      expect(charge.charge_presentment).to be_present
      expect(purchase.purchase_presentment).to have_attributes(charge_presentment: charge.charge_presentment,
                                                               presentment_currency: Currency::CAD,
                                                               presentment_total_cents: 12_50)
      expect(charge_responses.fetch("unique-id-0")).to include(success: true,
                                                               content_url: nil,
                                                               should_show_receipt: false,
                                                               show_view_content_button_on_product_page: false,
                                                               buyer_presentment_currency: "CAD",
                                                               buyer_presentment_total_cents: 12_50,
                                                               buyer_presentment_value: 12.5)
      expect(FinalizeBuyerPresentmentChargeJob.jobs.size).to eq(1)
      expect(FinalizeBuyerPresentmentChargeJob.jobs.first["args"]).to eq([charge.id])
    ensure
      Feature.deactivate_user(:buyer_local_currency, seller_1)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
    end

    it "keeps seller-held Stripe purchases in progress when settlement data is not available yet" do
      seller_stripe_account = create(:merchant_account, user: seller_1,
                                                        charge_processor_merchant_id: "acct_seller_held_missing_settlement")
      seller_1.update!(check_merchant_account_is_linked: true)
      allow(CardParamsHelper).to receive(:build_chargeable).and_return(chargeable_for_buyer_presentment)
      params = line_items_params.merge!(common_order_params_without_payment)
      order, = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(2)

      allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do |merchant_account_arg, *_args|
        stripe_charge_intent_without_flow_of_funds(merchant_account: merchant_account_arg)
      end

      charge_responses = Order::ChargeService.new(order:, params:).perform

      charge = order.reload.charges.sole
      purchases = order.purchases.order(:id).to_a
      expect(charge.merchant_account).to eq(seller_stripe_account)
      expect(purchases).to all(be_in_progress)
      expect(purchases.map(&:stripe_transaction_id).uniq).to eq(["ch_missing_settlement"])
      expect(purchases.map(&:flow_of_funds)).to all(be_nil)
      expect(purchases.map(&:purchase_success_balance_id)).to all(be_nil)
      expect(purchases.map(&:purchase_presentment)).to all(be_nil)
      expect(charge).to have_attributes(processor_transaction_id: "ch_missing_settlement",
                                        stripe_payment_intent_id: "pi_missing_settlement")
      expect(charge_responses.fetch("unique-id-0")).to include(success: true,
                                                               content_url: nil,
                                                               should_show_receipt: false,
                                                               show_view_content_button_on_product_page: false)
      expect(charge_responses.fetch("unique-id-1")).to include(success: true,
                                                               content_url: nil,
                                                               should_show_receipt: false,
                                                               show_view_content_button_on_product_page: false)
      expect(FinalizeBuyerPresentmentChargeJob.jobs.size).to eq(1)
      expect(FinalizeBuyerPresentmentChargeJob.jobs.first["args"]).to eq([charge.id])
    end

    it "keeps captured purchases linked to the Stripe charge and in progress when the settlement job cannot be enqueued" do
      create(:merchant_account, user: seller_1, charge_processor_merchant_id: "acct_seller_held_missing_settlement")
      seller_1.update!(check_merchant_account_is_linked: true)
      allow(CardParamsHelper).to receive(:build_chargeable).and_return(chargeable_for_buyer_presentment)
      params = line_items_params.merge!(common_order_params_without_payment)
      order, = Order::CreateService.new(params:).perform

      allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do |merchant_account_arg, *_args|
        stripe_charge_intent_without_flow_of_funds(merchant_account: merchant_account_arg)
      end
      allow(FinalizeBuyerPresentmentChargeJob).to receive(:perform_in).and_raise(RedisClient::CannotConnectError)

      charge_responses = Order::ChargeService.new(order:, params:).perform

      purchases = order.reload.purchases.order(:id).to_a
      expect(purchases).to all(be_in_progress)
      expect(purchases.map(&:stripe_transaction_id).uniq).to eq(["ch_missing_settlement"])
      expect(purchases.map(&:processor_payment_intent_id).uniq).to eq(["pi_missing_settlement"])
      expect(charge_responses.fetch("unique-id-0")).to include(success: true)
      expect(charge_responses.fetch("unique-id-1")).to include(success: true)
    end

    it "charges 2.9% + 30c of processor fee when seller has a Stripe merchant account and existing credit card is used for payment" do
      seller_stripe_account = create(:merchant_account, user: seller_1, charge_processor_merchant_id: create_verified_stripe_account(country: "US").id)

      buyer = create(:user)
      buyer.credit_card = create(:credit_card)
      buyer.save!

      params = line_items_params.merge!(common_order_params_without_payment)

      order, _ = Order::CreateService.new(params:, buyer:).perform
      expect(order.purchases.in_progress.count).to eq(2)

      charge_responses = Order::ChargeService.new(order:, params:).perform

      expect(order.reload.purchases.successful.count).to eq(2)
      expect(order.charges.count).to eq(1)
      charge = order.charges.last
      expect(charge.purchases.successful.count).to eq(2)
      expect(charge.merchant_account).to eq(seller_stripe_account)
      expect(charge.amount_cents).to eq(order.purchases.sum(&:total_transaction_cents))
      expect(charge.gumroad_amount_cents).to eq(order.purchases.sum(&:total_transaction_amount_for_gumroad_cents))
      expect(order.purchases.pluck(:stripe_transaction_id).uniq).to eq([charge.processor_transaction_id])
      expect(order.purchases.pluck(:stripe_fingerprint).uniq).to eq([charge.payment_method_fingerprint])
      expect(charge.processor_fee_cents).to be_present
      expect(charge.processor_fee_currency).to eq("usd")
      expect(charge.stripe_payment_intent_id).to be_present
      expect(charge.credit_card).to eq(buyer.credit_card)
      expect(charge.payment_method_fingerprint).to eq(buyer.credit_card.stripe_fingerprint)
      expect(charge.purchases.where(link_id: product_1.id).last.merchant_account).to eq(seller_stripe_account)
      expect(charge.purchases.where(link_id: product_1.id).last.fee_cents).to eq(209)
      expect(charge.purchases.where(link_id: product_2.id).last.merchant_account).to eq(seller_stripe_account)
      expect(charge.purchases.where(link_id: product_2.id).last.fee_cents).to eq(338)

      expect(charge_responses.size).to eq(2)
      expect(charge_responses[charge_responses.keys[0]]).to eq(order.purchases.first.purchase_response)
      expect(charge_responses[charge_responses.keys[1]]).to eq(order.purchases.last.purchase_response)
    end

    it "does not charge Gumroad fee and taxes when seller has a Brazilian Stripe Connect account" do
      seller_1.update!(check_merchant_account_is_linked: true)
      seller_stripe_account = create(:merchant_account_stripe_connect, user: seller_1, country: "BR", charge_processor_merchant_id: "acct_1SOZwzEbKUAyPzq3")

      params = line_items_params.merge!(common_order_params_without_payment).merge!(successful_payment_params)

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(2)

      charge_responses = Order::ChargeService.new(order:, params:).perform

      expect(order.reload.purchases.successful.count).to eq(2)
      expect(order.charges.count).to eq(1)
      charge = order.charges.last
      expect(charge.purchases.successful.count).to eq(2)
      expect(charge.merchant_account).to eq(seller_stripe_account)
      expect(charge.amount_cents).to eq(order.purchases.sum(&:total_transaction_cents))
      expect(charge.gumroad_amount_cents).to eq 0
      expect(order.purchases.pluck(:stripe_transaction_id).uniq).to eq([charge.processor_transaction_id])
      expect(order.purchases.pluck(:stripe_fingerprint).uniq).to eq([charge.payment_method_fingerprint])
      expect(charge.processor_fee_cents).to be_present
      expect(charge.processor_fee_currency).to eq("brl")
      expect(charge.stripe_payment_intent_id).to be_present
      expect(charge.purchases.where(link_id: product_1.id).last.merchant_account).to eq(seller_stripe_account)
      expect(charge.purchases.where(link_id: product_1.id).last.fee_cents).to eq 0
      expect(charge.purchases.where(link_id: product_2.id).last.merchant_account).to eq(seller_stripe_account)
      expect(charge.purchases.where(link_id: product_2.id).last.fee_cents).to eq 0

      expect(charge_responses.size).to eq(2)
      expect(charge_responses[charge_responses.keys[0]]).to eq(order.purchases.first.purchase_response)
      expect(charge_responses[charge_responses.keys[1]]).to eq(order.purchases.last.purchase_response)
    end

    it "charges the correct custom fee when seller has custom Gumroad fee set" do
      seller_1.update!(custom_fee_per_thousand: 50)

      seller_stripe_account = create(:merchant_account, user: seller_1, charge_processor_merchant_id: create_verified_stripe_account(country: "US").id)

      params = line_items_params.merge!(common_order_params_without_payment).merge!(successful_payment_params)

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(2)

      charge_responses = Order::ChargeService.new(order:, params:).perform

      expect(order.reload.purchases.successful.count).to eq(2)
      expect(order.charges.count).to eq(1)
      charge = order.charges.last
      expect(charge.purchases.successful.count).to eq(2)
      expect(charge.merchant_account).to eq(seller_stripe_account)
      expect(charge.amount_cents).to eq(order.purchases.sum(&:total_transaction_cents))
      expect(charge.gumroad_amount_cents).to eq 397
      expect(order.purchases.pluck(:stripe_transaction_id).uniq).to eq([charge.processor_transaction_id])
      expect(order.purchases.pluck(:stripe_fingerprint).uniq).to eq([charge.payment_method_fingerprint])
      expect(charge.stripe_payment_intent_id).to be_present
      expect(charge.purchases.where(link_id: product_1.id).last.merchant_account).to eq(seller_stripe_account)
      expect(charge.purchases.where(link_id: product_1.id).last.fee_cents).to eq 159 # 5% of $10 + 50c + 2.9% of $10 + 30c
      expect(charge.purchases.where(link_id: product_2.id).last.merchant_account).to eq(seller_stripe_account)
      expect(charge.purchases.where(link_id: product_2.id).last.fee_cents).to eq 238 # 5% of $20 + 50c + 2.9% of $20 + 30c

      expect(charge_responses.size).to eq(2)
      expect(charge_responses[charge_responses.keys[0]]).to eq(order.purchases.first.purchase_response)
      expect(charge_responses[charge_responses.keys[1]]).to eq(order.purchases.last.purchase_response)
    end

    it "returns error responses for all purchases if corresponding charge fails" do
      params = line_items_params.merge!(common_order_params_without_payment).merge!(fail_payment_params)

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(2)

      charge_responses = Order::ChargeService.new(order:, params:).perform
      expect(order.purchases.failed.count).to eq(2)
      expect(charge_responses.size).to eq(2)
      expect(charge_responses[charge_responses.keys[0]]).to include(success: false, error_message: "Your card has expired.")
      expect(charge_responses[charge_responses.keys[1]]).to include(success: false, error_message: "Your card has expired.")
    end

    it "returns error responses with USD formatted price even when product display currency is EUR" do
      allow_any_instance_of(Purchase)
        .to receive(:get_rate).with(Currency::EUR.to_sym).and_return(0.8)

      eur_product = create(:product, user: seller_1, price_cents: 10_00, price_currency_type: Currency::EUR)
      eur_line_items_params = {
        line_items: [
          {
            uid: "unique-id-eur",
            permalink: eur_product.unique_permalink,
            perceived_price_cents: eur_product.price_cents,
            quantity: 1
          }
        ]
      }
      params = eur_line_items_params.merge!(common_order_params_without_payment).merge!(fail_payment_params)

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(1)

      charge_responses = Order::ChargeService.new(order:, params:).perform
      expect(order.purchases.failed.count).to eq(1)
      expect(charge_responses.size).to eq(1)
      response = charge_responses[charge_responses.keys[0]]
      expect(response).to include(success: false)
      expect(response[:formatted_price]).to eq("$12.50")
    end

    it "returns SCA response if the payment method provided in params requires SCA" do
      params = line_items_params.merge!(common_order_params_without_payment).merge!(sca_payment_params)

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(2)

      charge_responses = Order::ChargeService.new(order:, params:).perform
      expect(order.purchases.in_progress.count).to eq(2)
      expect(charge_responses.size).to eq(2)
      expect(charge_responses[charge_responses.keys[0]]).to include(success: true, requires_card_action: true, client_secret: anything)
      expect(Order.find_by_secure_external_id(charge_responses[charge_responses.keys[0]][:order][:id], scope: "confirm")).to eq(order)
      expect(charge_responses[charge_responses.keys[1]]).to include(success: true, requires_card_action: true, client_secret: anything)
      expect(Order.find_by_secure_external_id(charge_responses[charge_responses.keys[1]][:order][:id], scope: "confirm")).to eq(order)
    end

    it "creates multiple charges in case of purchases from different sellers" do
      params = multi_seller_line_items_params.merge!(common_order_params_without_payment).merge!(payment_params_with_future_charges)

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(7)

      charge_responses = nil

      expect do
        expect do
          charge_responses = Order::ChargeService.new(order:, params:).perform
        end.to change(Charge, :count).by(3)
      end.to change(Purchase.successful, :count).by(7)

      expect(order.reload.charges.count).to eq(3)
      expect(order.purchases.successful.count).to eq(7)

      charge1 = order.charges.first
      expect(charge1.seller).to eq(product_1.user)
      expect(charge1.purchases.successful.count).to eq(2)
      expect(charge1.purchases.pluck(:link_id)).to eq([product_1.id, product_2.id])
      expect(charge1.amount_cents).to eq(product_1.price_cents + product_2.price_cents)
      expect(charge1.amount_cents).to eq(charge1.purchases.sum(:total_transaction_cents))
      expect(charge1.gumroad_amount_cents).to eq(charge1.purchases.sum(&:total_transaction_amount_for_gumroad_cents))

      charge2 = order.charges.second
      expect(charge2.seller).to eq(product_3.user)
      expect(charge2.purchases.successful.count).to eq(3)
      expect(charge2.purchases.pluck(:link_id)).to eq([product_3.id, product_4.id, product_5.id])
      expect(charge2.amount_cents).to eq(product_3.price_cents + product_4.price_cents + product_5.price_cents)
      expect(charge2.amount_cents).to eq(charge2.purchases.sum(:total_transaction_cents))
      expect(charge2.gumroad_amount_cents).to eq(charge2.purchases.sum(&:total_transaction_amount_for_gumroad_cents))

      charge3 = order.charges.last
      expect(charge3.seller).to eq(product_6.user)
      expect(charge3.purchases.successful.count).to eq(2)
      expect(charge3.purchases.pluck(:link_id)).to eq([product_6.id, product_7.id])
      expect(charge3.amount_cents).to eq(product_6.price_cents + product_7.price_cents)
      expect(charge3.amount_cents).to eq(charge3.purchases.sum(:total_transaction_cents))
      expect(charge3.gumroad_amount_cents).to eq(charge3.purchases.sum(&:total_transaction_amount_for_gumroad_cents))

      expect(charge_responses.size).to eq(7)
      7.times do |index|
        expect(charge_responses[charge_responses.keys[index]]).to eq(order.purchases[index].purchase_response)
      end
    end

    it "creates a charge with no amount if all the items from a seller are free" do
      free_line_items_params = {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: free_product_1.unique_permalink,
            perceived_price_cents: 0,
            quantity: 1
          },
          {
            uid: "unique-id-1",
            permalink: free_product_2.unique_permalink,
            perceived_price_cents: 0,
            quantity: 1
          }
        ]
      }
      params = free_line_items_params.merge!(common_order_params_without_payment)

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(2)

      charge_responses = Order::ChargeService.new(order:, params:).perform

      expect(order.reload.purchases.successful.count).to eq(2)
      expect(order.charges.count).to eq(1)
      charge = order.charges.last
      expect(charge.purchases.successful.count).to eq(2)
      expect(charge.amount_cents).to be(nil)
      expect(charge.gumroad_amount_cents).to be(nil)
      expect(charge.processor).to be(nil)
      expect(charge.processor_transaction_id).to be(nil)
      expect(charge.merchant_account_id).to be(nil)

      expect(charge_responses.size).to eq(2)
      expect(charge_responses[charge_responses.keys[0]]).to eq(order.purchases.first.purchase_response)
      expect(charge_responses[charge_responses.keys[1]]).to eq(order.purchases.last.purchase_response)
    end

    it "keys a free purchase's response by the submitted uid when its permalink differs in case" do
      params = {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: free_product_1.unique_permalink.upcase,
            perceived_price_cents: 0,
            quantity: 1
          }
        ]
      }.merge!(common_order_params_without_payment)

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(1)

      charge_responses = Order::ChargeService.new(order:, params:).perform

      expect(order.reload.purchases.successful.count).to eq(1)
      expect(charge_responses.keys).to contain_exactly("unique-id-0")
    end

    it "keys each free purchase's response by its own line when two lines share a permalink with different variants" do
      category = create(:variant_category, title: "Tier", link: free_product_1)
      variant_a = create(:variant, name: "A", variant_category: category)
      variant_b = create(:variant, name: "B", variant_category: category)
      params = {
        line_items: [variant_a, variant_b].map do |variant|
          { uid: "uid-#{variant.name}", permalink: free_product_1.unique_permalink, variants: [variant.external_id], perceived_price_cents: 0, quantity: 1 }
        end
      }.merge!(common_order_params_without_payment)

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(2)

      charge_responses = Order::ChargeService.new(order:, params:).perform

      purchase_a, purchase_b = order.reload.purchases.successful.partition { _1.variant_attributes.first == variant_a }.map(&:sole)
      expect(charge_responses.keys).to contain_exactly("uid-A", "uid-B")
      expect(charge_responses["uid-A"]).to eq(purchase_a.purchase_response)
      expect(charge_responses["uid-B"]).to eq(purchase_b.purchase_response)
    end

    it "creates a charge with no amount for a free trial membership product" do
      line_items_params = {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: free_trial_membership_product.unique_permalink,
            perceived_price_cents: 100_00,
            is_free_trial_purchase: true,
            perceived_free_trial_duration: {
              amount: free_trial_membership_product.free_trial_duration_amount,
              unit: free_trial_membership_product.free_trial_duration_unit
            },
            quantity: 1
          }
        ]
      }
      params = line_items_params.merge!(common_order_params_without_payment).merge!(successful_payment_params)

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(1)

      charge_responses = Order::ChargeService.new(order:, params:).perform

      expect(order.reload.purchases.not_charged.count).to eq(1)
      expect(order.charges.count).to eq(1)
      charge = order.charges.last
      expect(charge.purchases.not_charged.count).to eq(1)
      expect(charge.amount_cents).to be(nil)
      expect(charge.gumroad_amount_cents).to be(nil)
      expect(charge.processor).to be(nil)
      expect(charge.processor_transaction_id).to be(nil)
      expect(charge.merchant_account_id).to be(nil)
      expect(charge.credit_card_id).to be_present
      expect(charge.stripe_setup_intent_id).to be_present

      expect(charge_responses.size).to eq(1)
      expect(charge_responses[charge_responses.keys[0]]).to eq(order.purchases.last.purchase_response)
    end

    it "creates an exact mandate source for a saved Indian card on a free trial" do
      Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller_2)
      merchant_account = MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) ||
        create(
          :merchant_account,
          user: nil,
          charge_processor_id: StripeChargeProcessor.charge_processor_id,
          charge_processor_merchant_id: nil
        )
      saved_card = CreditCard.create!(
        charge_processor_id: StripeChargeProcessor.charge_processor_id,
        stripe_customer_id: "cus_saved_indian_card",
        processor_payment_method_id: "pm_saved_indian_card",
        stripe_fingerprint: "saved_indian_card_fingerprint",
        visual: "**** **** **** 4242",
        card_type: CardType::VISA,
        card_country: Compliance::Countries::IND.alpha2,
        expiry_month: 12,
        expiry_year: 2030,
        json_data: { stripe_setup_intent_id: "seti_existing" }
      )
      buyer = create(:user, credit_card: saved_card)
      setup_intent = instance_double(
        StripeSetupIntent,
        id: "seti_saved_indian_free_trial",
        succeeded?: true,
        requires_action?: false,
        mandate: "mandate_saved_indian_free_trial"
      )
      mandate_amount = nil
      setup_seller = nil
      expect(ChargeProcessor).to receive(:setup_future_charges!) do |account, chargeable, mandate_options:, **rest|
        expect(account).to eq(merchant_account)
        expect(chargeable).to be_a(Chargeable)
        mandate = mandate_options.dig(:payment_method_options, :card, :mandate_options)
        expect(mandate[:supported_types]).to eq(["india"])
        mandate_amount = mandate[:amount]
        setup_seller = rest[:seller]
        setup_intent
      end
      params = {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: free_trial_membership_product.unique_permalink,
            perceived_price_cents: 100_00,
            is_free_trial_purchase: true,
            perceived_free_trial_duration: {
              amount: free_trial_membership_product.free_trial_duration_amount,
              unit: free_trial_membership_product.free_trial_duration_unit
            },
            quantity: 1
          }
        ]
      }.merge(common_order_params_without_payment)
      order, = Order::CreateService.new(params:, buyer:).perform

      Order::ChargeService.new(order:, params:).perform

      purchase = order.reload.purchases.sole
      expect(purchase).to be_not_charged
      expect(purchase).to be_is_indian_card_mandate_registration
      expect(purchase.processor_setup_intent_id).to eq("seti_saved_indian_free_trial")
      expect(purchase.charge.stripe_setup_intent_id).to eq("seti_saved_indian_free_trial")
      expect(purchase.subscription.indian_card_mandate_source_purchase(saved_card.id)).to eq(purchase)
      expect(saved_card.reload.stripe_setup_intent_id).to eq("seti_existing")
      expect(mandate_amount).to eq(purchase.mandate_maximum_amount_cents)
      expect(mandate_amount).to be_positive
      expect(setup_seller).to eq(seller_2)
    ensure
      Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller_2)
    end

    describe "free trial setup failures" do
      let(:buyer) do
        saved_card = create(
          :credit_card,
          card_country: Compliance::Countries::IND.alpha2,
          json_data: { stripe_setup_intent_id: "seti_existing" }
        )
        create(:user, credit_card: saved_card)
      end
      let(:params) do
        {
          line_items: [
            {
              uid: "unique-id-0",
              permalink: free_trial_membership_product.unique_permalink,
              perceived_price_cents: 100_00,
              is_free_trial_purchase: true,
              perceived_free_trial_duration: {
                amount: free_trial_membership_product.free_trial_duration_amount,
                unit: free_trial_membership_product.free_trial_duration_unit
              },
              quantity: 1
            }
          ]
        }.merge(common_order_params_without_payment)
      end

      before do
        Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller_2)
        MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) ||
          create(:merchant_account, user: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id, charge_processor_merchant_id: nil)
      end

      after { Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller_2) }

      def charge_free_trial(order_params = params)
        order, = Order::CreateService.new(params: order_params, buyer:).perform
        responses = Order::ChargeService.new(order:, params: order_params).perform
        [order.reload.purchases.sole, responses]
      end

      it "records a card error raised while preparing the submitted payment method" do
        chargeable = instance_double(Chargeable)
        card_error = ChargeProcessorCardError.new("card_declined", "Your card was declined.", charge_id: "ch_declined")
        allow(CardParamsHelper).to receive(:build_chargeable).and_return(chargeable)
        allow(chargeable).to receive(:prepare!).and_raise(card_error)

        purchase, responses = charge_free_trial

        expect(purchase).to be_failed
        expect(purchase.error_code).to be_nil
        expect(purchase.stripe_error_code).to eq("card_declined")
        expect(purchase.stripe_transaction_id).to eq("ch_declined")
        expect(responses.values.sole[:error_message]).to eq(PurchaseErrorCode.customer_error_message(card_error.message))
      end

      it "keeps the generic failure when a card error is raised while preparing a paid purchase" do
        paid_product = create(:product, user: seller_2, price_cents: 30_00)
        params[:line_items] = [
          { uid: "unique-id-0", permalink: paid_product.unique_permalink, perceived_price_cents: 30_00, quantity: 1 }
        ]
        chargeable = instance_double(Chargeable)
        allow(CardParamsHelper).to receive(:build_chargeable).and_return(chargeable)
        allow(chargeable).to receive(:prepare!)
          .and_raise(ChargeProcessorCardError.new("card_declined", "Your card was declined.", charge_id: "ch_declined"))

        purchase, = charge_free_trial

        expect(purchase).to be_failed
        expect(purchase.error_code).to be_blank
        expect(purchase.stripe_error_code).to be_blank
        expect(purchase.stripe_transaction_id).to be_nil
      end

      it "records stripe_unavailable when the setup intent request hits a connection failure" do
        allow(ChargeProcessor).to receive(:setup_future_charges!).and_raise(ChargeProcessorUnavailableError)

        purchase, responses = charge_free_trial

        expect(purchase).to be_failed
        expect(purchase.error_code).to eq(PurchaseErrorCode::STRIPE_UNAVAILABLE)
        expect(responses.values.sole[:success]).to eq(false)
        expect(responses.values.sole[:error_message]).to eq("There is a temporary problem, please try again (your card was not charged).")
      end

      it "records processor_invalid_request when Stripe rejects the setup intent request" do
        allow(ChargeProcessor).to receive(:setup_future_charges!)
          .and_raise(ChargeProcessorInvalidRequestError.new("bad request", processor_error_code: "payment_intent_invalid_parameter"))

        purchase, responses = charge_free_trial

        expect(purchase).to be_failed
        expect(purchase.error_code).to eq(PurchaseErrorCode::PROCESSOR_INVALID_REQUEST)
        expect(purchase.stripe_error_code).to eq("payment_intent_invalid_parameter")
        expect(responses.values.sole[:error_message]).to eq(PurchaseErrorCode::PLATFORM_REQUEST_FAILURE_MESSAGE)
      end

      it "records stripe_unavailable when the setup intent request is rate limited" do
        allow(ChargeProcessor).to receive(:setup_future_charges!).and_raise(ChargeProcessorErrorRateLimit)

        purchase, responses = charge_free_trial

        expect(purchase).to be_failed
        expect(purchase.error_code).to eq(PurchaseErrorCode::STRIPE_UNAVAILABLE)
        expect(responses.values.sole[:error_message]).to eq("There is a temporary problem, please try again (your card was not charged).")
      end

      it "records the processor code when the setup intent request reports a generic error" do
        allow(ChargeProcessor).to receive(:setup_future_charges!)
          .and_raise(ChargeProcessorErrorGeneric.new("setup_intent_error", message: "setup failed"))

        purchase, responses = charge_free_trial

        expect(purchase).to be_failed
        expect(purchase.error_code).to be_nil
        expect(purchase.stripe_error_code).to eq("setup_intent_error")
        expect(responses.values.sole[:error_message]).to eq("There is a temporary problem, please try again (your card was not charged).")
      end

      it "records stripe_unavailable when preparing the submitted payment method hits an outage" do
        chargeable = instance_double(Chargeable)
        allow(CardParamsHelper).to receive(:build_chargeable).and_return(chargeable)
        allow(chargeable).to receive(:prepare!).and_raise(ChargeProcessorUnavailableError)

        purchase, responses = charge_free_trial

        expect(purchase).to be_failed
        expect(purchase.error_code).to eq(PurchaseErrorCode::STRIPE_UNAVAILABLE)
        expect(responses.values.sole[:error_message]).to eq("There is a temporary problem, please try again (your card was not charged).")
      end

      it "records processing_error when preorder authorization reports an error" do
        preorder_product = create(:product, user: seller_2, price_cents: 10_00, is_in_preorder_state: true)
        create(:preorder_link, link: preorder_product, release_at: 1.month.from_now)
        params[:line_items] = [
          { uid: "unique-id-0", permalink: preorder_product.unique_permalink, perceived_price_cents: 10_00, price_cents: 10_00, is_preorder: true, quantity: 1 }
        ]
        setup_intent = instance_double(
          StripeSetupIntent,
          id: "seti_preorder_failure",
          succeeded?: true,
          requires_action?: false,
          mandate: "mandate_preorder_failure"
        )
        allow(ChargeProcessor).to receive(:setup_future_charges!).and_return(setup_intent)
        allow_any_instance_of(Preorder).to receive(:authorize!) do |preorder|
          preorder.errors.add(:base, "authorization failed")
        end

        purchase, = charge_free_trial

        expect(purchase).to be_preorder_authorization_failed
        expect(purchase.error_code).to eq(PurchaseErrorCode::PROCESSING_ERROR)
      end

      it "limits the processing_error fallback to setup-only free trials" do
        paid_product = create(:product, user: seller_2, price_cents: 30_00)
        paid_line_item = { uid: "unique-id-1", permalink: paid_product.unique_permalink, perceived_price_cents: 30_00, quantity: 1 }
        paid_only_params = params.deep_dup
        paid_only_params[:line_items] = [paid_line_item.merge(uid: "unique-id-0")]
        mixed_params = params.deep_dup
        mixed_params[:line_items] << paid_line_item
        setup_only_params = params.deep_dup
        allow_any_instance_of(Charge::CreateService).to receive(:perform).and_return(instance_double(Charge, charge_intent: nil))

        purchase, = charge_free_trial(paid_only_params)

        expect(purchase).to be_failed
        expect(purchase.error_code).to be_blank

        order, = Order::CreateService.new(params: mixed_params, buyer:).perform
        Order::ChargeService.new(order:, params: mixed_params).perform

        free_trial_purchase = order.reload.purchases.find_by!(link: free_trial_membership_product)
        paid_purchase = order.purchases.find_by!(link: paid_product)
        expect(free_trial_purchase).to be_failed
        expect(free_trial_purchase.error_code).to be_blank
        expect(paid_purchase).to be_failed
        expect(paid_purchase.error_code).to be_blank

        allow(ChargeProcessor).to receive(:setup_future_charges!).and_return(nil)

        purchase, = charge_free_trial(setup_only_params)

        expect(purchase.error_code).to eq(PurchaseErrorCode::PROCESSING_ERROR)
      end

      it "records processing_error when an unexpected exception is swallowed by the seller rescue" do
        allow(ChargeProcessor).to receive(:setup_future_charges!).and_raise(NoMethodError, "undefined method for nil")

        purchase, responses = charge_free_trial

        expect(purchase).to be_failed
        expect(purchase.error_code).to eq(PurchaseErrorCode::PROCESSING_ERROR)
        expect(responses.values.sole[:success]).to eq(false)
      end

      it "keeps a setup-only error code that was set before the failure fallback runs" do
        params[:buyer_currency_quote] = "quote-token"
        allow(Checkout::BuyerCurrencyQuote).to receive(:verify!)
          .and_raise(Checkout::BuyerCurrencyQuote::InvalidToken, "total mismatch")
        allow_any_instance_of(Checkout::BuyerCurrencyEligibility).to receive(:decision)
          .and_return(Checkout::BuyerCurrencyEligibility::Decision.new(eligible: true, currency: Currency::INR, fallback_reason: nil, direct_listed_amount: nil))
        expect(ChargeProcessor).not_to receive(:setup_future_charges!)

        purchase, = charge_free_trial

        expect(purchase).to be_failed
        expect(purchase.error_code).to eq(PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID)
      end

      it "records processing_error when no setup intent is returned" do
        allow(ChargeProcessor).to receive(:setup_future_charges!).and_return(nil)

        purchase, responses = charge_free_trial

        expect(purchase).to be_failed
        expect(purchase.error_code).to eq(PurchaseErrorCode::PROCESSING_ERROR)
        expect(responses.values.sole[:success]).to eq(false)
      end

      it "records processing_error when the setup intent neither succeeds nor requires action" do
        setup_intent = instance_double(
          StripeSetupIntent,
          id: "seti_setup_failure_canceled",
          succeeded?: false,
          requires_action?: false,
          mandate: nil
        )
        allow(ChargeProcessor).to receive(:setup_future_charges!).and_return(setup_intent)

        purchase, responses = charge_free_trial

        expect(purchase).to be_failed
        expect(purchase.error_code).to eq(PurchaseErrorCode::PROCESSING_ERROR)
        expect(responses.values.sole[:success]).to eq(false)
      end
    end

    it "keeps scoped mandate enforcement off for a mixed cart" do
      Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller_1)
      merchant_account = MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) ||
        create(
          :merchant_account,
          user: nil,
          charge_processor_id: StripeChargeProcessor.charge_processor_id,
          charge_processor_merchant_id: nil
        )
      paid_membership = create(:membership_product, user: seller_1, price_cents: 10_00)
      free_trial_membership = create(
        :membership_product,
        :with_free_trial_enabled,
        user: seller_1,
        price_cents: 20_00
      )
      saved_card = CreditCard.create!(
        charge_processor_id: StripeChargeProcessor.charge_processor_id,
        stripe_customer_id: "cus_mixed_cart_indian_card",
        processor_payment_method_id: "pm_mixed_cart_indian_card",
        stripe_fingerprint: "mixed_cart_indian_card_fingerprint",
        visual: "**** **** **** 4242",
        card_type: CardType::VISA,
        card_country: Compliance::Countries::IND.alpha2,
        expiry_month: 12,
        expiry_year: 2030
      )
      buyer = create(:user, credit_card: saved_card)
      params = {
        line_items: [
          {
            uid: "paid-membership",
            permalink: paid_membership.unique_permalink,
            perceived_price_cents: 10_00,
            quantity: 1
          },
          {
            uid: "free-trial-membership",
            permalink: free_trial_membership.unique_permalink,
            perceived_price_cents: 20_00,
            is_free_trial_purchase: true,
            perceived_free_trial_duration: {
              amount: free_trial_membership.free_trial_duration_amount,
              unit: free_trial_membership.free_trial_duration_unit
            },
            quantity: 1
          }
        ]
      }.merge(common_order_params_without_payment)
      order, = Order::CreateService.new(params:, buyer:).perform
      charge_intent = instance_double(
        StripeChargeIntent,
        id: "pi_mixed_recurring_cart",
        client_secret: "pi_mixed_recurring_cart_secret",
        succeeded?: false,
        requires_action?: true
      )
      mandate_options = nil
      allow(Charge::CreateService).to receive(:new) do |**args|
        mandate_options = args[:mandate_options]
        service = instance_double(Charge::CreateService)
        allow(service).to receive(:perform) do
          charge = order.charges.where(seller: seller_1).last
          charge.update!(credit_card: saved_card, merchant_account:, stripe_payment_intent_id: charge_intent.id)
          charge.charge_intent = charge_intent
          charge
        end
        service
      end

      Order::ChargeService.new(order:, params:).perform

      purchases = order.reload.purchases.order(:id).to_a
      expect(purchases).to all(satisfy { !_1.is_indian_card_mandate_registration? })
      mandate = mandate_options.dig(:payment_method_options, :card, :mandate_options)
      expect(mandate[:amount]).to eq(purchases.map(&:mandate_maximum_amount_cents).max)
      expect(mandate[:interval]).to eq("sporadic")
      expect(order.charges.sole.merchant_account).to eq(merchant_account)
    ensure
      Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller_1)
    end

    it "includes commission deposits in a shared mandate cap" do
      Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller_1)
      seller_1.update!(created_at: User::MIN_AGE_FOR_SERVICE_PRODUCTS.ago - 1.day)
      merchant_account = MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) ||
        create(:merchant_account, user: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id)
      membership = create(
        :purchase_in_progress,
        link: create(:membership_product, user: seller_1),
        seller: seller_1,
        merchant_account:,
        is_original_subscription_purchase: true,
        total_transaction_cents: 10_00
      )
      commission = create(
        :purchase_in_progress,
        link: create(:commission_product, user: seller_1),
        seller: seller_1,
        merchant_account:,
        setup_future_charges: true,
        total_transaction_cents: 50_00
      )
      order = create(:order, purchases: [membership, commission])
      mandate_options = {
        payment_method_options: { card: { mandate_options: { amount: 50_00 } } }
      }
      charge = instance_double(Charge, charge_intent: nil, credit_card: nil)
      create_service = instance_double(Charge::CreateService, perform: charge)
      allow(Charge::CreateService).to receive(:new).and_return(create_service)
      service = described_class.new(order:, params: {})
      expect(service).to receive(:mandate_options_for_stripe)
        .with(purchases: match_array([membership, commission]))
        .and_return(mandate_options)

      service.send(
        :create_charge_for_seller_purchases,
        [membership, commission],
        instance_double(Chargeable, requires_mandate?: true),
        false,
        true
      )
    ensure
      Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller_1)
    end

    it "registers an India e-mandate setup intent before an off-session charge with no prior setup intent" do
      order = create(:order)
      merchant_account = create(:merchant_account_stripe_connect, user: seller_1)
      purchase = create(:purchase,
                        link: product_1,
                        seller: seller_1,
                        merchant_account:,
                        purchase_state: "in_progress",
                        is_multi_buy: true,
                        total_transaction_cents: 10_00)
      chargeable = instance_double(Chargeable, requires_mandate?: true, stripe_setup_intent_id: nil)
      allow(chargeable).to receive(:stripe_setup_intent_id=)
      setup_intent = instance_double(
        StripeSetupIntent,
        id: "seti_india",
        payment_method_id: "pm_seti_india",
        customer_id: nil,
        mandate: "mandate_seti_india",
        card_mandate_options: { amount: 10_00, currency: "usd" },
        succeeded?: true,
        requires_action?: false
      )
      allow(ChargeProcessor).to receive(:setup_future_charges!).and_return(setup_intent)
      charge = instance_double(Charge, charge_intent: nil, credit_card: nil)
      create_service = instance_double(Charge::CreateService, perform: charge)
      captured_kwargs = nil
      allow(Charge::CreateService).to receive(:new) do |**kwargs|
        captured_kwargs = kwargs
        create_service
      end
      mandate_options = { payment_method_options: { card: { mandate_options: { amount: 10_00 } } } }
      service = described_class.new(order:, params: {})
      allow(service).to receive(:mandate_options_for_stripe).and_return(mandate_options)

      service.send(:create_charge_for_seller_purchases, [purchase], chargeable, true, false)

      expect(ChargeProcessor).to have_received(:setup_future_charges!).with(
        merchant_account,
        chargeable,
        mandate_options:,
        seller: purchase.seller
      )
      expect(captured_kwargs[:off_session]).to eq(true)
      # No mandate_options on the charge: the processor resolves the mandate from the
      # freshly-set stripe_setup_intent_id; sending both would skip that lookup for
      # saved cards and confirm off-session without referencing the mandate.
      expect(captured_kwargs[:mandate_options]).to be_nil
      expect(captured_kwargs[:setup_future_charges]).to eq(false)
      expect(purchase.reload.processor_setup_intent_id).to eq("seti_india")
      # The SetupIntent is scoped to this seller group's Stripe account; leaking it
      # into params would make later seller groups inherit and misresolve it.
      expect(service.params).not_to have_key(:stripe_setup_intent_id)
    end

    it "registers the India e-mandate in the quoted presentment currency, capped to cover the group's locked total" do
      order = create(:order)
      merchant_account = create(:merchant_account_stripe_connect, user: seller_1)
      purchase = create(:purchase,
                        link: product_1,
                        seller: seller_1,
                        merchant_account:,
                        purchase_state: "in_progress",
                        is_multi_buy: true,
                        total_transaction_cents: 10_00)
      chargeable = instance_double(Chargeable, requires_mandate?: true, stripe_setup_intent_id: nil)
      allow(chargeable).to receive(:stripe_setup_intent_id=)
      setup_intent = instance_double(
        StripeSetupIntent,
        id: "seti_india_quote",
        payment_method_id: "pm_seti_india_quote",
        customer_id: nil,
        mandate: "mandate_seti_india_quote",
        card_mandate_options: { amount: 10_00, currency: "usd" },
        succeeded?: false,
        requires_action?: true
      )
      captured_mandate_options = nil
      allow(ChargeProcessor).to receive(:setup_future_charges!) do |_account, _chargeable, mandate_options:, **_rest|
        captured_mandate_options = mandate_options
        setup_intent
      end
      decision = Checkout::BuyerCurrencyEligibility::Decision.new(eligible: true, currency: Currency::INR, fallback_reason: nil, direct_listed_amount: nil)
      allow(Checkout::BuyerCurrencyEligibility).to receive(:new)
        .with(hash_including(setup_future_charges: false, off_session: true))
        .and_return(instance_double(Checkout::BuyerCurrencyEligibility, decision:))
      # 10_00 USD cents at this rate converts to 833_34 INR cents (ceil), below the quote's
      # locked presentment total — the cap must be raised to cover the charge itself.
      locked_quote = Checkout::BuyerCurrencyQuote::Result.new(
        currency: Currency::INR,
        fx_rate: BigDecimal("0.012"),
        presentment_total_cents: 850_00
      )
      captured_verify_kwargs = nil
      expect(Checkout::BuyerCurrencyQuote).to receive(:verify!) do |**kwargs|
        captured_verify_kwargs = kwargs
        locked_quote
      end
      service = described_class.new(order:, params: { buyer_currency_quote: "quote-token" })
      allow(service).to receive(:mandate_options_for_stripe).and_return(
        { payment_method_options: { card: { mandate_options: { amount: 10_00, currency: Currency::USD } } } }
      )

      service.send(:create_charge_for_seller_purchases, [purchase], chargeable, true, false)

      # The mandate is held to this group's own totals — the same equality the resume
      # charge's Charge::CreateService enforces when it locks the quote again.
      expect(captured_verify_kwargs).to include(
        token: "quote-token",
        currency: Currency::INR,
        canonical_total_cents: 10_00,
        canonical_line_items: [{ permalink: product_1.unique_permalink, total_cents: 10_00, purchase: }]
      )
      mandate = captured_mandate_options.dig(:payment_method_options, :card, :mandate_options)
      expect(mandate[:currency]).to eq(Currency::INR)
      expect(mandate[:amount]).to eq(850_00)
      expect(purchase.reload.processor_setup_intent_id).to eq("seti_india_quote")
    end

    it "fails the group closed without registering a mandate when the buyer currency quote is invalid" do
      order = create(:order)
      merchant_account = create(:merchant_account_stripe_connect, user: seller_1)
      purchase = create(:purchase,
                        link: product_1,
                        seller: seller_1,
                        merchant_account:,
                        purchase_state: "in_progress",
                        is_multi_buy: true,
                        total_transaction_cents: 10_00)
      chargeable = instance_double(Chargeable, requires_mandate?: true, stripe_setup_intent_id: nil)
      decision = Checkout::BuyerCurrencyEligibility::Decision.new(eligible: true, currency: Currency::INR, fallback_reason: nil, direct_listed_amount: nil)
      allow(Checkout::BuyerCurrencyEligibility).to receive(:new)
        .and_return(instance_double(Checkout::BuyerCurrencyEligibility, decision:))
      allow(Checkout::BuyerCurrencyQuote).to receive(:verify!)
        .and_raise(Checkout::BuyerCurrencyQuote::InvalidToken, "total mismatch")
      service = described_class.new(order:, params: { buyer_currency_quote: "quote-token" })
      allow(service).to receive(:mandate_options_for_stripe).and_return(
        { payment_method_options: { card: { mandate_options: { amount: 10_00, currency: Currency::USD } } } }
      )

      expect(ChargeProcessor).not_to receive(:setup_future_charges!)
      expect(Charge::CreateService).not_to receive(:new)
      service.send(:create_charge_for_seller_purchases, [purchase], chargeable, true, false)

      expect(purchase.error_code).to eq(PurchaseErrorCode::BUYER_CURRENCY_QUOTE_INVALID)
      expect(purchase.errors[:base]).to include(Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE)
    end

    it "fails the purchase with an actionable error when India e-mandate setup neither succeeds nor requires action" do
      order = create(:order)
      merchant_account = create(:merchant_account_stripe_connect, user: seller_1)
      purchase = create(:purchase,
                        link: product_1,
                        seller: seller_1,
                        merchant_account:,
                        purchase_state: "in_progress",
                        is_multi_buy: true,
                        total_transaction_cents: 10_00)
      chargeable = instance_double(Chargeable, requires_mandate?: true, stripe_setup_intent_id: nil)
      allow(chargeable).to receive(:stripe_setup_intent_id=)
      setup_intent = instance_double(
        StripeSetupIntent,
        id: "seti_india_failed",
        payment_method_id: "pm_seti_india_failed",
        customer_id: nil,
        mandate: "mandate_seti_india_failed",
        card_mandate_options: { amount: 10_00, currency: "usd" },
        succeeded?: false,
        requires_action?: false
      )
      allow(ChargeProcessor).to receive(:setup_future_charges!).and_return(setup_intent)
      service = described_class.new(order:, params: {})
      allow(service).to receive(:mandate_options_for_stripe).and_return(
        { payment_method_options: { card: { mandate_options: { amount: 10_00 } } } }
      )

      expect(Charge::CreateService).not_to receive(:new)
      service.send(:create_charge_for_seller_purchases, [purchase], chargeable, true, false)

      expect(purchase.error_code).to eq(PurchaseErrorCode::INDIA_CARD_MANDATE_MISSING)
      expect(purchase.errors[:base]).to include("We couldn't authorize your card for this payment. Please try again or use a different payment method.")
    end

    it "does not off-session charge an India card whose mandate setup still requires action" do
      order = create(:order)
      merchant_account = create(:merchant_account_stripe_connect, user: seller_1)
      purchase = create(:purchase,
                        link: product_1,
                        seller: seller_1,
                        merchant_account:,
                        purchase_state: "in_progress",
                        is_multi_buy: true,
                        total_transaction_cents: 10_00)
      chargeable = instance_double(Chargeable, requires_mandate?: true, stripe_setup_intent_id: nil)
      allow(chargeable).to receive(:stripe_setup_intent_id=)
      setup_intent = instance_double(
        StripeSetupIntent,
        id: "seti_india_sca",
        payment_method_id: "pm_seti_india_sca",
        customer_id: nil,
        mandate: "mandate_seti_india_sca",
        card_mandate_options: { amount: 10_00, currency: "usd" },
        succeeded?: false,
        requires_action?: true
      )
      allow(ChargeProcessor).to receive(:setup_future_charges!).and_return(setup_intent)
      service = described_class.new(order:, params: {})
      allow(service).to receive(:mandate_options_for_stripe).and_return(
        { payment_method_options: { card: { mandate_options: { amount: 10_00 } } } }
      )

      expect(Charge::CreateService).not_to receive(:new)
      service.send(:create_charge_for_seller_purchases, [purchase], chargeable, true, false)
      expect(purchase.reload.purchase_state).to eq("in_progress")
      expect(purchase.processor_setup_intent_id).to eq("seti_india_sca")
    end

    it "keeps the group in progress and defers to webhooks when the immediate off-session debit is processing" do
      order = create(:order)
      merchant_account = create(:merchant_account_stripe_connect, user: seller_1)
      purchase = create(:purchase,
                        link: product_1,
                        seller: seller_1,
                        merchant_account:,
                        purchase_state: "in_progress",
                        is_multi_buy: true,
                        total_transaction_cents: 10_00)
      charge = create(:charge, order:, seller: seller_1, merchant_account:)
      charge.purchases << purchase
      # The saved card's e-mandate already exists, so there is no SetupIntent pause and the
      # group's off-session charge runs synchronously inside ChargeService.
      chargeable = instance_double(
        Chargeable,
        requires_mandate?: true,
        stripe_setup_intent_id: "seti_existing_india",
        payment_method_id: "pm_existing_india"
      )
      allow(chargeable).to receive(:stripe_setup_intent_id=)
      allow(chargeable).to receive(:use_connected_account_payment_method!)
      allow(chargeable).to receive(:respond_to?) do |method_name, *_|
        %i[use_connected_account_payment_method! stripe_setup_intent_id= payment_method_id].include?(method_name.to_sym)
      end
      existing_si = instance_double(
        StripeSetupIntent,
        id: "seti_existing_india",
        succeeded?: true,
        requires_action?: false,
        payment_method_id: "pm_existing_india",
        customer_id: nil,
        present?: true,
        mandate: "mandate_existing_india",
        card_mandate_options: { amount: 10_00, currency: "usd" }
      )
      allow(ChargeProcessor).to receive(:get_setup_intent).with(merchant_account, "seti_existing_india").and_return(existing_si)
      charge_intent = StripeChargeIntent.new(
        payment_intent: Stripe::PaymentIntent.construct_from(id: "pi_india_processing", status: StripeIntentStatus::PROCESSING)
      )
      create_service = instance_double(Charge::CreateService)
      allow(Charge::CreateService).to receive(:new).and_return(create_service)
      allow(create_service).to receive(:perform) do
        charge.charge_intent = charge_intent
        charge
      end
      service = described_class.new(
        order:,
        params: { line_items: [{ uid: "india-line-item", permalink: product_1.unique_permalink }] }
      )
      allow(service).to receive(:mandate_options_for_stripe).and_return(
        { payment_method_options: { card: { mandate_options: { amount: 10_00, currency: Currency::USD } } } }
      )

      service.send(:create_charge_for_seller_purchases, [purchase], chargeable, true, false)
      service.send(:ensure_all_purchases_processed, [purchase])

      # The debit is scheduled at Stripe (up to 26h for India cards): the purchase must not be
      # failed or marked successful until the payment_intent webhooks resolve it.
      expect(purchase.reload.purchase_state).to eq("in_progress")
      expect(purchase.stripe_status).to eq(StripeIntentStatus::PROCESSING)
      expect(purchase.processor_payment_intent.intent_id).to eq("pi_india_processing")
      # The buyer gets no retry prompt here, so client_confirmed is what routes the intent's
      # payment_intent.succeeded / payment_failed webhooks into the async finalize/fail rails.
      expect(charge.reload.client_confirmed?).to be(true)
      expect(service.charge_responses["india-line-item"]).to eq(
        success: true, processing: true, permalink: product_1.unique_permalink
      )
      expect(FailAbandonedPurchaseWorker.jobs.size).to eq(0)
    end

    it "binds the Connect payment method when reusing a stored setup intent on a Connect merchant" do
      order = create(:order)
      merchant_account = create(:merchant_account_stripe_connect, user: seller_1)
      saved_card = CreditCard.create!(
        charge_processor_id: StripeChargeProcessor.charge_processor_id,
        stripe_customer_id: "cus_existing_connect",
        processor_payment_method_id: "pm_platform_existing",
        stripe_fingerprint: "existing_connect_fp",
        visual: "**** **** **** 4242",
        card_type: CardType::VISA,
        card_country: Compliance::Countries::IND.alpha2,
        expiry_month: 12,
        expiry_year: 2030,
        json_data: { "stripe_setup_intent_ids" => { merchant_account.charge_processor_merchant_id => "seti_existing_connect" } }
      )
      purchase = create(:purchase,
                        link: product_1,
                        seller: seller_1,
                        merchant_account:,
                        credit_card: saved_card,
                        purchase_state: "in_progress",
                        is_multi_buy: true,
                        total_transaction_cents: 10_00)
      charge = create(:charge, order:, seller: seller_1, merchant_account:)
      charge.purchases << purchase
      purchase.update!(charge:)
      chargeable = instance_double(
        Chargeable,
        requires_mandate?: true,
        stripe_setup_intent_id: "seti_existing_connect",
        fingerprint: "existing_connect_fp"
      )
      allow(chargeable).to receive(:stripe_setup_intent_id=)
      allow(chargeable).to receive(:use_connected_account_payment_method!)
      allow(chargeable).to receive(:respond_to?) do |method_name, *_|
        %i[use_connected_account_payment_method! stripe_setup_intent_id= payment_method_id].include?(method_name.to_sym)
      end
      existing_si = instance_double(StripeSetupIntent,
                                    id: "seti_existing_connect",
                                    succeeded?: true,
                                    requires_action?: false,
                                    payment_method_id: "pm_on_connect",
                                    customer_id: nil,
                                    present?: true,
                                    mandate: "mandate_existing_connect",
                                    card_mandate_options: { amount: 10_00, currency: "usd" })
      allow(ChargeProcessor).to receive(:get_setup_intent).with(merchant_account, "seti_existing_connect").and_return(existing_si)
      allow(ChargeProcessor).to receive(:setup_future_charges!)
      processor_charge = BaseProcessorCharge.new
      processor_charge.charge_processor_id = StripeChargeProcessor.charge_processor_id
      processor_charge.id = "ch_connect"
      processor_charge.refunded = false
      processor_charge.fee = 59
      processor_charge.fee_currency = Currency::USD
      processor_charge.card_fingerprint = "existing_connect_fp"
      processor_charge.card_expiry_month = 12
      processor_charge.card_expiry_year = 2030
      processor_charge.zip_check_result = "pass"
      stripe_charge_processor = instance_double(StripeChargeProcessor)
      allow(StripeChargeProcessor).to receive(:new).and_return(stripe_charge_processor)
      allow(stripe_charge_processor).to receive(:get_charge).with(processor_charge.id, merchant_account:).and_return(processor_charge)
      charge_intent = StripeChargeIntent.new(
        payment_intent: Stripe::PaymentIntent.construct_from(
          id: "pi_connect",
          status: StripeIntentStatus::SUCCESS,
          latest_charge: processor_charge.id
        ),
        merchant_account:
      )
      create_service = instance_double(Charge::CreateService)
      allow(Charge::CreateService).to receive(:new).and_return(create_service)
      allow(create_service).to receive(:perform) do
        charge.charge_intent = charge_intent
        charge
      end
      service = described_class.new(
        order:,
        params: { line_items: [{ uid: "connect-pm-test", permalink: product_1.unique_permalink }] }
      )
      allow(service).to receive(:mandate_options_for_stripe).and_return(
        { payment_method_options: { card: { mandate_options: { amount: 10_00, currency: Currency::USD } } } }
      )

      service.send(:create_charge_for_seller_purchases, [purchase], chargeable, true, false)

      expect(chargeable).to have_received(:use_connected_account_payment_method!).with("pm_on_connect")
      expect(ChargeProcessor).not_to have_received(:setup_future_charges!)
      expect(purchase.reload.processor_setup_intent_id).to eq("seti_existing_connect")
      expect(charge.reload.stripe_setup_intent_id).to eq("seti_existing_connect")
    end

    it "re-registers a fresh setup intent when the stored one is canceled" do
      order = create(:order)
      merchant_account = create(:merchant_account_stripe_connect, user: seller_1)
      purchase = create(:purchase,
                        link: product_1,
                        seller: seller_1,
                        merchant_account:,
                        purchase_state: "in_progress",
                        is_multi_buy: true,
                        total_transaction_cents: 10_00)
      stored_si_id = "seti_canceled"
      chargeable = instance_double(Chargeable, requires_mandate?: true)
      allow(chargeable).to receive(:stripe_setup_intent_id) { stored_si_id }
      allow(chargeable).to receive(:stripe_setup_intent_id=) { |value| stored_si_id = value }
      allow(chargeable).to receive(:use_connected_account_payment_method!)
      allow(chargeable).to receive(:respond_to?) do |method_name, *_|
        %i[use_connected_account_payment_method! stripe_setup_intent_id= payment_method_id].include?(method_name.to_sym)
      end
      canceled_si = instance_double(StripeSetupIntent,
                                    id: "seti_canceled",
                                    succeeded?: false,
                                    requires_action?: false,
                                    payment_method_id: nil,
                                    customer_id: nil,
                                    present?: true,
                                    mandate: nil,
                                    card_mandate_options: nil)
      allow(ChargeProcessor).to receive(:get_setup_intent).with(merchant_account, "seti_canceled").and_return(canceled_si)
      fresh_si = instance_double(StripeSetupIntent, id: "seti_fresh", payment_method_id: "pm_fresh", customer_id: nil, mandate: "mandate_fresh", card_mandate_options: { amount: 10_00, currency: "usd" }, succeeded?: true, requires_action?: false)
      allow(fresh_si).to receive_messages(succeeded?: true, requires_action?: false, present?: true, payment_method_id: "pm_fresh_connect")
      captured_mandate = nil
      allow(ChargeProcessor).to receive(:setup_future_charges!) do |_account, _chargeable, mandate_options:, **_rest|
        captured_mandate = mandate_options
        fresh_si
      end
      charge = instance_double(Charge, charge_intent: nil, credit_card: nil)
      create_service = instance_double(Charge::CreateService, perform: charge)
      allow(Charge::CreateService).to receive(:new).and_return(create_service)
      locked_quote = Checkout::BuyerCurrencyQuote::Result.new(
        currency: Currency::INR,
        fx_rate: BigDecimal("0.012"),
        presentment_total_cents: 850_00
      )
      service = described_class.new(order:, params: { buyer_currency_quote: "quote-token" })
      allow(service).to receive(:mandate_options_for_stripe).and_return(
        { payment_method_options: { card: { mandate_options: { amount: 10_00, currency: Currency::USD } } } }
      )
      allow(service).to receive(:locked_off_session_mandate_quote).and_return(locked_quote)

      service.send(:create_charge_for_seller_purchases, [purchase], chargeable, true, false)

      expect(chargeable).to have_received(:stripe_setup_intent_id=).with(nil)
      expect(ChargeProcessor).to have_received(:setup_future_charges!)
      expect(purchase.reload.processor_setup_intent_id).to eq("seti_fresh")
      expect(chargeable).to have_received(:use_connected_account_payment_method!).with("pm_fresh_connect")
      expect(captured_mandate.dig(:payment_method_options, :card, :mandate_options, :currency)).to eq(Currency::INR)
    end

    it "re-registers a fresh setup intent when the submitted one is scoped to another Stripe account" do
      order = create(:order)
      merchant_account = create(:merchant_account_stripe_connect, user: seller_1)
      purchase = create(:purchase,
                        link: product_1,
                        seller: seller_1,
                        merchant_account:,
                        purchase_state: "in_progress",
                        is_multi_buy: true,
                        total_transaction_cents: 10_00)
      submitted_si_id = "seti_platform_checkout"
      chargeable = instance_double(Chargeable, requires_mandate?: true)
      allow(chargeable).to receive(:stripe_setup_intent_id) { submitted_si_id }
      allow(chargeable).to receive(:stripe_setup_intent_id=) { |value| submitted_si_id = value }
      allow(chargeable).to receive(:use_connected_account_payment_method!)
      allow(chargeable).to receive(:respond_to?) do |method_name, *_|
        %i[use_connected_account_payment_method! stripe_setup_intent_id= payment_method_id].include?(method_name.to_sym)
      end
      allow(ChargeProcessor).to receive(:get_setup_intent)
        .with(merchant_account, "seti_platform_checkout")
        .and_raise(ChargeProcessorInvalidRequestError.new("No such setupintent: 'seti_platform_checkout'"))
      fresh_si = instance_double(
        StripeSetupIntent,
        id: "seti_connect_fresh",
        payment_method_id: "pm_connect_fresh",
        customer_id: nil,
        mandate: "mandate_connect_fresh",
        card_mandate_options: { amount: 10_00, currency: "usd" },
        succeeded?: true,
        requires_action?: false
      )
      allow(ChargeProcessor).to receive(:setup_future_charges!).and_return(fresh_si)
      charge = instance_double(Charge, charge_intent: nil, credit_card: nil)
      create_service = instance_double(Charge::CreateService, perform: charge)
      allow(Charge::CreateService).to receive(:new).and_return(create_service)
      service = described_class.new(order:, params: {})
      allow(service).to receive(:mandate_options_for_stripe).and_return(
        { payment_method_options: { card: { mandate_options: { amount: 10_00, currency: Currency::USD } } } }
      )

      service.send(:create_charge_for_seller_purchases, [purchase], chargeable, true, false)

      expect(chargeable).to have_received(:stripe_setup_intent_id=).with(nil)
      expect(ChargeProcessor).to have_received(:setup_future_charges!).with(
        merchant_account,
        chargeable,
        mandate_options: { payment_method_options: { card: { mandate_options: { amount: 10_00, currency: Currency::USD } } } },
        seller: purchase.seller
      )
      expect(purchase.reload.processor_setup_intent_id).to eq("seti_connect_fresh")
    end

    it "binds the Connect payment method when reusing a shared setup intent" do
      seller_1.update!(check_merchant_account_is_linked: true)
      seller_2.update!(check_merchant_account_is_linked: true)
      # Same Stripe Connect account id so account_setup_intents shares one SI across sellers.
      create(:merchant_account_stripe_connect, user: seller_1, charge_processor_merchant_id: "acct_shared_connect")
      create(:merchant_account_stripe_connect, user: seller_2, charge_processor_merchant_id: "acct_shared_connect")
      saved_card = CreditCard.create!(
        charge_processor_id: StripeChargeProcessor.charge_processor_id,
        stripe_customer_id: "cus_shared_connect",
        processor_payment_method_id: "pm_shared_connect",
        stripe_fingerprint: "shared_connect_fingerprint",
        visual: "**** **** **** 4242",
        card_type: CardType::VISA,
        card_country: Compliance::Countries::IND.alpha2,
        expiry_month: 12,
        expiry_year: 2030
      )
      buyer = create(:user, credit_card: saved_card)
      allow_any_instance_of(StripeChargeableCreditCard).to receive(:prepare_for_direct_charge)
      shared_si = instance_double(
        StripeSetupIntent,
        id: "seti_connect_shared",
        succeeded?: false,
        requires_action?: true,
        client_secret: "seti_connect_shared_secret_abc",
        payment_method_id: "pm_on_connect_shared",
        customer_id: nil,
        present?: true,
        mandate: nil,
        card_mandate_options: nil
      )
      allow(ChargeProcessor).to receive(:setup_future_charges!).and_return(shared_si)
      expect(Charge::CreateService).not_to receive(:new)
      connect_chargeables = []
      allow_any_instance_of(StripeChargeableCreditCard).to receive(:use_connected_account_payment_method!) do |chargeable_instance, pm_id|
        connect_chargeables << [chargeable_instance, pm_id]
      end
      # bind_connect prefers prepare_with_trusted_setup_intent!; route it through the Connect PM stub
      # so this example does not hit Stripe::SetupIntent.retrieve.
      allow_any_instance_of(StripeChargeableCreditCard).to receive(:prepare_with_trusted_setup_intent!) do |instance|
        instance.use_connected_account_payment_method!("pm_on_connect_shared")
      end
      params = {
        line_items: [
          {
            uid: "seller1-connect",
            permalink: product_1.unique_permalink,
            perceived_price_cents: product_1.price_cents,
            is_multi_buy: true,
            quantity: 1
          },
          {
            uid: "seller2-connect",
            permalink: product_3.unique_permalink,
            perceived_price_cents: product_3.price_cents,
            is_multi_buy: true,
            quantity: 1
          }
        ]
      }.merge(common_order_params_without_payment)
      # Two purchases from different sellers on the same Connect account
      order, = Order::CreateService.new(params:, buyer:).perform

      Order::ChargeService.new(order:, params:).perform

      # The second group reuses the shared SI — its chargeable must be bound to the SI's PM.
      # First call: register_india_mandate binds it. Second call: shared_si path binds it.
      expect(connect_chargeables.map(&:last)).to all(eq("pm_on_connect_shared"))
      expect(connect_chargeables.size).to be >= 2
    end

    it "registers an independent India e-mandate setup intent per seller group in a two-seller cart" do
      seller_1.update!(check_merchant_account_is_linked: true)
      connect_account = create(:merchant_account_stripe_connect, user: seller_1)
      platform_account = MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) ||
        create(
          :merchant_account,
          user: nil,
          charge_processor_id: StripeChargeProcessor.charge_processor_id,
          charge_processor_merchant_id: nil
        )
      saved_card = CreditCard.create!(
        charge_processor_id: StripeChargeProcessor.charge_processor_id,
        stripe_customer_id: "cus_two_seller_indian_card",
        processor_payment_method_id: "pm_two_seller_indian_card",
        stripe_fingerprint: "two_seller_indian_card_fingerprint",
        visual: "**** **** **** 4242",
        card_type: CardType::VISA,
        card_country: Compliance::Countries::IND.alpha2,
        expiry_month: 12,
        expiry_year: 2030
      )
      buyer = create(:user, credit_card: saved_card)
      allow_any_instance_of(StripeChargeableCreditCard).to receive(:prepare_for_direct_charge)
      # Avoid Stripe::SetupIntent.retrieve inside bind_connect's prepare_with_trusted path.
      allow_any_instance_of(StripeChargeableCreditCard).to receive(:prepare_with_trusted_setup_intent!)
      chargeables_by_account = {}
      mandate_caps_by_account = {}
      allow(ChargeProcessor).to receive(:setup_future_charges!) do |account, group_chargeable, mandate_options:, **_rest|
        key = account.is_a_stripe_connect_account? ? :connect : :platform
        chargeables_by_account[key] = group_chargeable
        mandate_caps_by_account[key] = mandate_options.dig(:payment_method_options, :card, :mandate_options)
        instance_double(
          StripeSetupIntent,
          id: "seti_#{key}",
          succeeded?: false,
          requires_action?: true,
          client_secret: "seti_#{key}_secret_abc",
          payment_method_id: (key == :connect ? "pm_two_seller_connect" : nil),
          customer_id: nil,
          present?: true,
          mandate: nil,
          card_mandate_options: nil
        )
      end
      expect(Charge::CreateService).not_to receive(:new)
      params = {
        line_items: [
          {
            uid: "connect-line-item",
            permalink: product_1.unique_permalink,
            perceived_price_cents: product_1.price_cents,
            is_multi_buy: true,
            quantity: 1
          },
          {
            uid: "platform-line-item",
            permalink: product_3.unique_permalink,
            perceived_price_cents: product_3.price_cents,
            is_multi_buy: true,
            quantity: 1
          }
        ]
      }.merge(common_order_params_without_payment)
      order, = Order::CreateService.new(params:, buyer:).perform

      charge_responses = Order::ChargeService.new(order:, params:).perform

      connect_purchase = order.reload.purchases.find { _1.seller_id == seller_1.id }
      platform_purchase = order.purchases.find { _1.seller_id == seller_2.id }
      expect(connect_purchase.merchant_account).to eq(connect_account)
      expect(platform_purchase.merchant_account).to eq(platform_account)
      expect(connect_purchase.processor_setup_intent_id).to eq("seti_connect")
      expect(platform_purchase.processor_setup_intent_id).to eq("seti_platform")
      expect(connect_purchase.charge.stripe_setup_intent_id).to eq("seti_connect")
      expect(platform_purchase.charge.stripe_setup_intent_id).to eq("seti_platform")

      # Each group's chargeable carries its own SetupIntent — a real StripeChargeableCreditCard,
      # so this also proves the writable stripe_setup_intent_id sticks on saved cards.
      expect(chargeables_by_account[:connect]).not_to equal(chargeables_by_account[:platform])
      expect(chargeables_by_account[:connect].stripe_setup_intent_id).to eq("seti_connect")
      expect(chargeables_by_account[:platform].stripe_setup_intent_id).to eq("seti_platform")

      # The intent must stay scoped to its group: not in the shared params, not on the card.
      expect(order.purchases.map(&:purchase_state)).to all(eq("in_progress"))
      expect(saved_card.reload.stripe_setup_intent_id).to be_nil

      expect(mandate_caps_by_account[:connect][:currency]).to eq("usd")
      expect(mandate_caps_by_account[:connect][:amount]).to be >= connect_purchase.total_transaction_cents
      expect(mandate_caps_by_account[:platform][:amount]).to be >= platform_purchase.total_transaction_cents

      expect(charge_responses["connect-line-item"]).to include(
        success: true,
        requires_card_setup: true,
        client_secret: "seti_connect_secret_abc"
      )
      expect(charge_responses["connect-line-item"][:order][:stripe_connect_account_id]).to eq(connect_account.charge_processor_merchant_id)
      expect(charge_responses["platform-line-item"]).to include(
        success: true,
        requires_card_setup: true,
        client_secret: "seti_platform_secret_abc"
      )
      expect(charge_responses["platform-line-item"][:order][:stripe_connect_account_id]).to be_nil
      expect(FailAbandonedPurchaseWorker.jobs.size).to eq(2)
    end

    it "shares one setup intent across same-account sellers in a two-seller platform cart" do
      platform_account = MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) ||
        create(
          :merchant_account,
          user: nil,
          charge_processor_id: StripeChargeProcessor.charge_processor_id,
          charge_processor_merchant_id: nil
        )
      saved_card = CreditCard.create!(
        charge_processor_id: StripeChargeProcessor.charge_processor_id,
        stripe_customer_id: "cus_shared_si",
        processor_payment_method_id: "pm_shared_si",
        stripe_fingerprint: "shared_si_fingerprint",
        visual: "**** **** **** 4242",
        card_type: CardType::VISA,
        card_country: Compliance::Countries::IND.alpha2,
        expiry_month: 12,
        expiry_year: 2030
      )
      buyer = create(:user, credit_card: saved_card)
      allow_any_instance_of(StripeChargeableCreditCard).to receive(:prepare_for_direct_charge)
      setup_calls = []
      shared_si = instance_double(
        StripeSetupIntent,
        id: "seti_platform_shared",
        succeeded?: false,
        requires_action?: true,
        client_secret: "seti_platform_shared_secret_abc",
        payment_method_id: nil,
        customer_id: nil,
        present?: true,
        mandate: nil,
        card_mandate_options: nil
      )
      allow(ChargeProcessor).to receive(:setup_future_charges!) do |_account, _chargeable, mandate_options:, **_rest|
        setup_calls << mandate_options
        shared_si
      end
      expect(Charge::CreateService).not_to receive(:new)
      params = {
        line_items: [
          {
            uid: "seller1-line",
            permalink: product_1.unique_permalink,
            perceived_price_cents: product_1.price_cents,
            is_multi_buy: true,
            quantity: 1
          },
          {
            uid: "seller2-line",
            permalink: product_3.unique_permalink,
            perceived_price_cents: product_3.price_cents,
            is_multi_buy: true,
            quantity: 1
          }
        ]
      }.merge(common_order_params_without_payment)
      order, = Order::CreateService.new(params:, buyer:).perform

      charge_responses = Order::ChargeService.new(order:, params:).perform

      # Only one SetupIntent.create call — the second seller group reuses the first's SI.
      expect(setup_calls.size).to eq(1)
      seller1_purchase = order.reload.purchases.find { _1.seller_id == seller_1.id }
      seller2_purchase = order.purchases.find { _1.seller_id == seller_2.id }
      expect(seller1_purchase.merchant_account).to eq(platform_account)
      expect(seller2_purchase.merchant_account).to eq(platform_account)
      expect(seller1_purchase.processor_setup_intent_id).to eq("seti_platform_shared")
      expect(seller2_purchase.processor_setup_intent_id).to eq("seti_platform_shared")

      # Both line items share the same client_secret — one browser confirm covers both groups.
      expect(charge_responses["seller1-line"][:client_secret]).to eq("seti_platform_shared_secret_abc")
      expect(charge_responses["seller2-line"][:client_secret]).to eq("seti_platform_shared_secret_abc")
      expect(charge_responses["seller1-line"][:intent_id]).to eq("seti_platform_shared")
      expect(charge_responses["seller2-line"][:intent_id]).to eq("seti_platform_shared")
      expect(FailAbandonedPurchaseWorker.jobs.size).to eq(2)

      # Pending SetupIntents stay on the purchases until confirmation succeeds; the saved card
      # map is only updated after success so renewals keep their prior mandate.
      expect(saved_card.reload.stripe_setup_intent_id_for(platform_account)).to be_nil
    end

    it "does not read a missing payment intent when a mandate card's processor outcome is already handled" do
      order = create(:order)
      merchant_account = create(:merchant_account_stripe_connect, user: seller_1)
      purchase = create(:purchase,
                        link: product_1,
                        seller: seller_1,
                        merchant_account:,
                        purchase_state: "in_progress",
                        total_transaction_cents: 10_00)
      credit_card = instance_double(CreditCard, requires_mandate?: true, update!: true)
      charge = instance_double(Charge, charge_intent: nil, credit_card:)
      processor_error = Charge::CreateService::BUYER_CURRENCY_QUOTE_INVALID_MESSAGE
      create_service = instance_double(Charge::CreateService)
      allow(create_service).to receive(:perform) do
        purchase.errors.add(:base, processor_error)
        charge
      end
      service = Order::ChargeService.new(order:, params: {})
      allow(service).to receive(:mandate_options_for_stripe).and_return(nil)
      allow(Charge::CreateService).to receive(:new).and_return(create_service)

      expect { service.send(:create_charge_for_seller_purchases, [purchase], instance_double(Chargeable), false, false) }.not_to raise_error
      expect(purchase.errors[:base]).to eq([processor_error])
      expect(credit_card).not_to have_received(:update!)
    end

    it "fixes a preorder release price when its setup intent is created" do
      configure_seller_1_for_presentment_charges
      create(:merchant_account_stripe_connect,
             user: seller_1,
             charge_processor_merchant_id: "acct_presentment",
             currency: Currency::USD)
      Feature.activate_user(:buyer_local_currency, seller_1)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
      Feature.activate_user(Checkout::BuyerCurrencyEligibility::SUBSCRIPTION_FEATURE_NAME, seller_1)
      allow(Stripe).to receive(:api_key).and_return("sk_test_presentment")
      allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      allow_any_instance_of(Checkout::BuyerCurrencyEligibility).to receive(:buyer_currency_for_ip).and_return(Currency::CAD)
      preorder_chargeable = instance_double(
        Chargeable,
        can_be_saved?: true,
        card_type: CardType::VISA,
        charge_processor_id: StripeChargeProcessor.charge_processor_id,
        charge_processor_ids: [StripeChargeProcessor.charge_processor_id],
        country: Compliance::Countries::CAN.alpha2,
        expiry_month: 12,
        expiry_year: 2030,
        fingerprint: "card_fp",
        funding_type: "credit",
        get_chargeable_for: instance_double(StripeChargeablePaymentMethod),
        payment_method_id: "pm_test",
        prepare!: true,
        requires_mandate?: false,
        reusable_token_for!: "cus_test",
        visual: "**** **** **** 4242",
        zip_code: "H2X 1Y4"
      )
      allow(CardParamsHelper).to receive(:build_chargeable).and_return(preorder_chargeable)
      setup_intent = instance_double(
        StripeSetupIntent,
        id: "seti_presentment",
        payment_method_id: "pm_presentment",
        customer_id: nil,
        mandate: "mandate_presentment",
        card_mandate_options: { amount: 10_00, currency: "usd" },
        succeeded?: true,
        requires_action?: false
      )
      allow(ChargeProcessor).to receive(:setup_future_charges!).and_return(setup_intent)

      preorder_product = create(:product, user: seller_1, price_cents: 10_00, is_in_preorder_state: true)
      create(:preorder_link, link: preorder_product, release_at: 1.month.from_now)
      stripe_fx_quote = StripeFxQuote::Quote.new(id: "fxq_test", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.8"))
      allow(StripeFxQuote).to receive(:create).and_return(stripe_fx_quote)
      quote = Checkout::BuyerCurrencyQuote.create(
        line_items: [
          Checkout::BuyerCurrencyQuote::LineItem.new(
            permalink: preorder_product.unique_permalink,
            product: preorder_product,
            price_cents: 10_00,
            tip_cents: 0,
            seller_tax_cents: 0,
            gumroad_tax_cents: 0,
            shipping_cents: 0,
            charge_price_cents: 0,
            charge_tip_cents: 0,
            charge_seller_tax_cents: 0,
            charge_gumroad_tax_cents: 0,
            charge_shipping_cents: 0,
            later_charge_kind: "preorder",
            later_charge_price_cents: 10_00
          )
        ],
        canonical_total_cents: 10_00,
        ip: "24.48.0.1"
      )
      params = {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: preorder_product.unique_permalink,
            perceived_price_cents: 10_00,
            price_cents: 10_00,
            is_preorder: true,
            quantity: 1
          }
        ]
      }.merge(common_order_params_without_payment).merge(buyer_currency_quote: quote.token)
      order, = Order::CreateService.new(params:).perform

      Order::ChargeService.new(order:, params:).perform

      purchase = order.reload.purchases.sole
      expect(purchase).to be_preorder_authorization_successful
      expect(purchase.preorder.current_later_charge_presentment).to have_attributes(
        presentment_currency: Currency::CAD,
        presentment_price_cents: 12_50,
        canonical_price_cents: 10_00
      )
    ensure
      Feature.deactivate_user(:buyer_local_currency, seller_1)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
      Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::SUBSCRIPTION_FEATURE_NAME, seller_1)
    end

    it "creates charges with no amounts for sellers whose items don't require an immediate payment" do
      line_items_params = {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: free_trial_membership_product.unique_permalink,
            perceived_price_cents: 100_00,
            is_free_trial_purchase: true,
            perceived_free_trial_duration: {
              amount: free_trial_membership_product.free_trial_duration_amount,
              unit: free_trial_membership_product.free_trial_duration_unit
            },
            quantity: 1
          },
          {
            uid: "unique-id-1",
            permalink: free_product_2.unique_permalink,
            perceived_price_cents: 0,
            quantity: 1
          }
        ]
      }
      params = line_items_params.merge!(common_order_params_without_payment).merge!(successful_payment_params)

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(2)

      charge_responses = Order::ChargeService.new(order:, params:).perform

      expect(order.reload.purchases.not_charged.count).to eq(1)
      expect(order.reload.purchases.successful.count).to eq(1)
      expect(order.charges.count).to eq(2)

      charge_1 = order.charges.where(seller_id: seller_1.id).last
      expect(charge_1.purchases.successful.count).to eq(1)
      expect(charge_1.amount_cents).to be(nil)
      expect(charge_1.gumroad_amount_cents).to be(nil)
      expect(charge_1.processor).to be(nil)
      expect(charge_1.processor_transaction_id).to be(nil)
      expect(charge_1.merchant_account_id).to be(nil)
      expect(charge_1.credit_card_id).to be(nil)
      expect(charge_1.stripe_setup_intent_id).to be(nil)

      charge_2 = order.charges.where(seller_id: seller_2.id).last
      expect(charge_2.purchases.not_charged.count).to eq(1)
      expect(charge_2.amount_cents).to be(nil)
      expect(charge_2.gumroad_amount_cents).to be(nil)
      expect(charge_2.processor).to be(nil)
      expect(charge_2.processor_transaction_id).to be(nil)
      expect(charge_2.merchant_account_id).to be(nil)
      expect(charge_2.credit_card_id).to be_present
      expect(charge_2.stripe_setup_intent_id).to be_present

      expect(charge_responses.size).to eq(2)
      expect(charge_responses[charge_responses.keys[0]]).to eq(order.purchases.first.purchase_response)
      expect(charge_responses[charge_responses.keys[1]]).to eq(order.purchases.last.purchase_response)
    end

    it "includes free purchases in charges along with the paid purchases" do
      expect(CustomerMailer).not_to receive(:receipt)

      free_line_items_params = {
        line_items: [
          {
            uid: "unique-id-7",
            permalink: free_trial_membership_product.unique_permalink,
            perceived_price_cents: 100_00,
            is_free_trial_purchase: true,
            perceived_free_trial_duration: {
              amount: free_trial_membership_product.free_trial_duration_amount,
              unit: free_trial_membership_product.free_trial_duration_unit
            },
            quantity: 1
          },
          {
            uid: "unique-id-8",
            permalink: free_product_1.unique_permalink,
            perceived_price_cents: 0,
            quantity: 1
          },
          {
            uid: "unique-id-9",
            permalink: free_product_2.unique_permalink,
            perceived_price_cents: 0,
            quantity: 1
          }
        ]
      }
      line_items_params = { line_items: multi_seller_line_items_params[:line_items] + free_line_items_params[:line_items] }
      params = line_items_params.merge!(common_order_params_without_payment).merge!(payment_params_with_future_charges)

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(10)

      charge_responses = nil

      expect do
        charge_responses = Order::ChargeService.new(order:, params:).perform
      end.to change(Charge, :count).by(3)
        .and change(Purchase.successful, :count).by(9)
        .and change(Purchase.not_charged, :count).by(1)

      expect(order.reload.charges.count).to eq(3)
      expect(order.purchases.successful.count).to eq(9)
      expect(order.purchases.not_charged.count).to eq(1)

      charge1 = order.charges.first
      expect(charge1.seller).to eq(product_1.user)
      expect(charge1.purchases.successful.count).to eq(4)
      expect(charge1.purchases.pluck(:link_id)).to eq([product_1.id, product_2.id, free_product_1.id, free_product_2.id])
      expect(charge1.amount_cents).to eq(product_1.price_cents + product_2.price_cents)
      expect(charge1.amount_cents).to eq(charge1.purchases.sum(:total_transaction_cents))
      expect(charge1.gumroad_amount_cents).to eq(charge1.purchases.sum(&:total_transaction_amount_for_gumroad_cents))

      charge2 = order.charges.second
      expect(charge2.seller).to eq(product_3.user)
      expect(charge2.purchases.successful.count).to eq(3)
      expect(charge2.purchases.not_charged.count).to eq(1)
      expect(charge2.purchases.pluck(:link_id)).to eq([product_3.id, product_4.id, product_5.id, free_trial_membership_product.id])
      expect(charge2.amount_cents).to eq(product_3.price_cents + product_4.price_cents + product_5.price_cents)
      expect(charge2.amount_cents).to eq(charge2.purchases.successful.sum(:total_transaction_cents))
      expect(charge2.gumroad_amount_cents).to eq(charge2.purchases.successful.sum(&:total_transaction_amount_for_gumroad_cents))

      charge3 = order.charges.last
      expect(charge3.seller).to eq(product_6.user)
      expect(charge3.purchases.successful.count).to eq(2)
      expect(charge3.purchases.pluck(:link_id)).to eq([product_6.id, product_7.id])
      expect(charge3.amount_cents).to eq(product_6.price_cents + product_7.price_cents)
      expect(charge3.amount_cents).to eq(charge3.purchases.sum(:total_transaction_cents))
      expect(charge3.gumroad_amount_cents).to eq(charge3.purchases.sum(&:total_transaction_amount_for_gumroad_cents))

      expect(charge_responses.size).to eq(10)
      expect(charge_responses.values).to match_array(order.purchases.map { _1.purchase_response })
    end

    it "skips purchases that already have a processor payment intent" do
      create(:merchant_account, user: seller_1, charge_processor_merchant_id: create_verified_stripe_account(country: "US").id)

      params = line_items_params.merge!(common_order_params_without_payment).merge!(successful_payment_params)

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(2)

      # Simulate a subscription restart SCA purchase that was added to the order
      # by Order::CreateService (for the confirm endpoint) but should not be charged again
      membership_product = create(:membership_product, user: seller_1, price_cents: 500)
      sca_purchase = create(:purchase_in_progress,
                            link: membership_product,
                            seller_id: seller_1.id,
                            price_cents: 500,
                            total_transaction_cents: 500)
      sca_purchase.create_processor_payment_intent!(intent_id: "pi_existing_#{SecureRandom.hex(8)}")
      order.purchases << sca_purchase

      charge_responses = Order::ChargeService.new(order:, params:).perform

      # The two normal purchases should be charged successfully
      expect(order.reload.purchases.successful.count).to eq(2)
      expect(order.charges.count).to eq(1)
      charge = order.charges.last
      expect(charge.purchases.successful.count).to eq(2)
      expect(charge.purchases.pluck(:link_id)).to match_array([product_1.id, product_2.id])

      # The SCA purchase should remain in progress (awaiting SCA confirmation)
      expect(sca_purchase.reload).to be_in_progress
      expect(sca_purchase.charge).to be_nil

      expect(charge_responses.size).to eq(2)
    end

    context "when payment method requires mandate" do
      let!(:membership_product) { create(:membership_product_with_preset_tiered_pricing, user: seller_1) }
      let!(:membership_product_2) { create(:membership_product, price_cents: 10_00, user: seller_1) }

      let(:single_line_item_params_for_mandate) do
        {
          line_items: [
            {
              uid: "unique-id-0",
              permalink: membership_product.unique_permalink,
              perceived_price_cents: 3_00,
              quantity: 1
            }
          ]
        }
      end

      let(:line_items_params_for_mandate) do
        {
          line_items: [
            {
              uid: "unique-id-0",
              permalink: membership_product.unique_permalink,
              perceived_price_cents: 3_00,
              quantity: 1
            },
            {
              uid: "unique-id-1",
              permalink: membership_product_2.unique_permalink,
              perceived_price_cents: 10_00,
              quantity: 1
            }
          ]
        }
      end

      it "creates a mandate for a single membership purchase" do
        params = single_line_item_params_for_mandate.merge!(common_order_params_without_payment).merge!(indian_mandate_payment_params)

        order, _ = Order::CreateService.new(params:).perform
        expect(order.purchases.in_progress.count).to eq(1)

        Order::ChargeService.new(order:, params:).perform
        expect(order.purchases.in_progress.count).to eq(1)
        expect(order.charges.count).to eq(1)

        charge = order.charges.last
        expect(charge.credit_card.stripe_payment_intent_id).to be_present
        expect(charge.credit_card.stripe_payment_intent_id).to eq(charge.stripe_payment_intent_id)

        stripe_payment_intent = Stripe::PaymentIntent.retrieve(charge.credit_card.stripe_payment_intent_id)
        expect(stripe_payment_intent.payment_method_options.card.mandate_options).to be_present

        mandate_options = stripe_payment_intent.payment_method_options.card.mandate_options
        expect(mandate_options.amount).to eq(3_00)
        expect(mandate_options.amount_type).to eq("maximum")
        expect(mandate_options.interval).to eq("month")
        expect(mandate_options.interval_count).to eq(1)
      end

      it "creates an INR mandate when a buyer uses a saved Indian card" do
        configure_seller_1_for_presentment_charges
        Feature.activate_user(:buyer_local_currency, seller_1)
        Feature.activate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
        Feature.activate_user(Checkout::BuyerCurrencyEligibility::SUBSCRIPTION_FEATURE_NAME, seller_1)
        Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller_1)
        allow_any_instance_of(Checkout::BuyerCurrencyQuote).to receive(:buyer_currency_for_ip).and_return(Currency::INR)
        allow_any_instance_of(Checkout::BuyerCurrencyEligibility).to receive(:buyer_currency_for_ip).and_return(Currency::INR)
        create(:merchant_account, user: nil, charge_processor_merchant_id: nil, currency: Currency::USD)
        allow(StripeFxQuote).to receive(:create).and_return(
          StripeFxQuote::Quote.new(
            id: "fxq_1U4M5cIBOqvOFDrfTPo6y5Y7",
            expires_at: 30.minutes.from_now,
            fx_rate: BigDecimal("0.0103528")
          )
        )

        buyer = create(:user)
        saved_card_params = indian_mandate_payment_params.merge(product_permalink: membership_product_2.unique_permalink)
        saved_chargeable = CardParamsHelper.build_chargeable(saved_card_params, browser_guid)
        saved_chargeable.prepare!
        buyer.credit_card = CreditCard.create(
          saved_chargeable,
          CardDataHandlingMode::TOKENIZE_VIA_STRIPEJS,
          buyer
        )
        buyer.save!
        buyer.credit_card.update!(json_data: { stripe_setup_intent_id: "seti_old_terms" })

        quote_line_item = Checkout::BuyerCurrencyQuote::LineItem.new(
          permalink: membership_product_2.unique_permalink,
          uid: "unique-id-0",
          line_index: 0,
          product: membership_product_2,
          price_cents: 10_00,
          tip_cents: 0,
          seller_tax_cents: 0,
          gumroad_tax_cents: 0,
          shipping_cents: 0,
          later_charge_kind: "subscription",
          later_charge_price_cents: 10_00
        )
        quote_service = Checkout::BuyerCurrencyQuote.new(
          line_items: [quote_line_item],
          canonical_total_cents: 10_00,
          ip: "103.48.196.103"
        )
        quote = quote_service.create
        params = {
          line_items: [
            {
              uid: "unique-id-0",
              permalink: membership_product_2.unique_permalink,
              perceived_price_cents: 10_00,
              quantity: 1
            }
          ]
        }.merge(common_order_params_without_payment).merge(buyer_currency_quote: quote.token)
        order, = Order::CreateService.new(params:, buyer:).perform

        Order::ChargeService.new(order:, params:).perform

        charge = order.reload.charges.sole
        expect(charge.credit_card.stripe_setup_intent_id).to be_nil
        stripe_payment_intent = Stripe::PaymentIntent.retrieve(charge.stripe_payment_intent_id)
        mandate_options = stripe_payment_intent.payment_method_options.card.mandate_options
        expect(stripe_payment_intent.currency).to eq(Currency::INR)
        expect(mandate_options).to be_present
        expect(mandate_options.amount).to eq(stripe_payment_intent.amount)
        expect(mandate_options.interval).to eq("month")
        expect(mandate_options.interval_count).to eq(1)
      ensure
        Feature.deactivate_user(:buyer_local_currency, seller_1)
        Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::FEATURE_NAME, seller_1)
        Feature.deactivate_user(Checkout::BuyerCurrencyEligibility::SUBSCRIPTION_FEATURE_NAME, seller_1)
        Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller_1)
      end

      it "creates a mandate for multiple membership purchases" do
        params = line_items_params_for_mandate.merge!(common_order_params_without_payment).merge!(indian_mandate_payment_params)

        order, _ = Order::CreateService.new(params:).perform
        expect(order.purchases.in_progress.count).to eq(2)

        Order::ChargeService.new(order:, params:).perform
        expect(order.purchases.in_progress.count).to eq(2)
        expect(order.charges.count).to eq(1)

        charge = order.charges.last
        expect(charge.credit_card.stripe_payment_intent_id).to be_present
        expect(charge.credit_card.stripe_payment_intent_id).to eq(charge.stripe_payment_intent_id)

        stripe_payment_intent = Stripe::PaymentIntent.retrieve(charge.credit_card.stripe_payment_intent_id)
        expect(stripe_payment_intent.payment_method_options.card.mandate_options).to be_present

        mandate_options = stripe_payment_intent.payment_method_options.card.mandate_options
        expect(mandate_options.amount).to eq(10_00)
        expect(mandate_options.amount_type).to eq("maximum")
        expect(mandate_options.interval).to eq("sporadic")
        expect(mandate_options.interval_count).to be nil
      end
    end

    def chargeable_for_buyer_presentment
      @chargeable_for_buyer_presentment ||= instance_double(
        Chargeable,
        can_be_saved?: false,
        card_type: CardType::VISA,
        charge_processor_id: StripeChargeProcessor.charge_processor_id,
        charge_processor_ids: [StripeChargeProcessor.charge_processor_id],
        country: Compliance::Countries::CAN.alpha2,
        expiry_month: 12,
        expiry_year: 2030,
        fingerprint: "card_fp",
        get_chargeable_for: instance_double(StripeChargeablePaymentMethod),
        prepare!: true,
        requires_mandate?: false,
        visual: "**** **** **** 4242",
        zip_code: "H2X 1Y4"
      )
    end

    def stripe_charge_intent_without_flow_of_funds(merchant_account:)
      processor_charge = BaseProcessorCharge.new
      processor_charge.charge_processor_id = StripeChargeProcessor.charge_processor_id
      processor_charge.id = "ch_missing_settlement"
      processor_charge.refunded = false
      processor_charge.fee = 59
      processor_charge.fee_currency = Currency::USD
      processor_charge.card_fingerprint = "card_fp"
      processor_charge.card_expiry_month = 12
      processor_charge.card_expiry_year = 2030
      processor_charge.zip_check_result = "pass"

      stripe_charge_processor = instance_double(StripeChargeProcessor)
      allow(StripeChargeProcessor).to receive(:new).and_return(stripe_charge_processor)
      allow(stripe_charge_processor).to receive(:get_charge).with(processor_charge.id, merchant_account:).and_return(processor_charge)

      StripeChargeIntent.new(
        payment_intent: Stripe::PaymentIntent.construct_from(
          id: "pi_missing_settlement",
          status: StripeIntentStatus::SUCCESS,
          latest_charge: processor_charge.id
        ),
        merchant_account:
      )
    end

    def stripe_charge_intent_for_buyer_presentment(merchant_account:, canonical_total_cents:, presentment_total_cents:, gumroad_amount_cents:, flow_of_funds: true)
      processor_charge = BaseProcessorCharge.new
      processor_charge.charge_processor_id = StripeChargeProcessor.charge_processor_id
      processor_charge.id = "ch_presentment"
      processor_charge.refunded = false
      processor_charge.fee = 59
      processor_charge.fee_currency = Currency::USD
      processor_charge.card_fingerprint = "card_fp"
      processor_charge.card_expiry_month = 12
      processor_charge.card_expiry_year = 2030
      processor_charge.zip_check_result = "pass"
      if flow_of_funds
        processor_charge.flow_of_funds = FlowOfFunds.new(
          issued_amount: FlowOfFunds::Amount.new(currency: Currency::CAD, cents: presentment_total_cents),
          settled_amount: FlowOfFunds::Amount.new(currency: Currency::USD, cents: canonical_total_cents),
          gumroad_amount: FlowOfFunds::Amount.new(currency: Currency::USD, cents: gumroad_amount_cents)
        )
      end

      stripe_charge_processor = instance_double(StripeChargeProcessor)
      allow(StripeChargeProcessor).to receive(:new).and_return(stripe_charge_processor)
      allow(stripe_charge_processor).to receive(:get_charge).with(processor_charge.id, merchant_account:).and_return(processor_charge)

      StripeChargeIntent.new(
        payment_intent: Stripe::PaymentIntent.construct_from(
          id: "pi_presentment",
          status: StripeIntentStatus::SUCCESS,
          latest_charge: processor_charge.id
        ),
        merchant_account:
      )
    end

    describe "skipping the platform customer for a one-off card checkout" do
      let(:chargeable) { instance_double(Chargeable) }
      let(:params) do
        {
          line_items: [{ uid: "unique-id-0", permalink: product_1.unique_permalink, perceived_price_cents: 10_00, quantity: 1 }]
        }.merge(common_order_params_without_payment)
      end

      before do
        Feature.activate_user(described_class::SKIP_PLATFORM_CUSTOMER_FEATURE, seller_1)
        allow(CardParamsHelper).to receive(:build_chargeable).and_return(chargeable)
        allow(chargeable).to receive(:skip_platform_customer_on_clone!)
        # Stops the checkout before any Stripe request.
        allow(chargeable).to receive(:prepare!).and_raise(ChargeProcessorUnavailableError)
      end

      def charge(buyer:)
        order, = Order::CreateService.new(params:, buyer:).perform
        Order::ChargeService.new(order:, params:).perform
      end

      it "marks the chargeable before preparing it for a logged-in buyer" do
        charge(buyer: create(:user))

        expect(chargeable).to have_received(:skip_platform_customer_on_clone!).ordered
        expect(chargeable).to have_received(:prepare!).ordered
      end

      it "keeps the platform customer for a logged-out buyer who can sign up from the receipt" do
        charge(buyer: nil)

        expect(chargeable).to have_received(:prepare!)
        expect(chargeable).not_to have_received(:skip_platform_customer_on_clone!)
      end

      it "skips the platform customer for a logged-out buyer whose email already has an account" do
        create(:user, email: common_order_params_without_payment[:email])

        charge(buyer: nil)

        expect(chargeable).to have_received(:skip_platform_customer_on_clone!)
      end

      context "when the cart has a second line" do
        let(:params) do
          {
            line_items: [
              { uid: "unique-id-0", permalink: product_1.unique_permalink, perceived_price_cents: 10_00, quantity: 1 },
              { uid: "unique-id-1", permalink: second_product.unique_permalink, perceived_price_cents: second_product.price_cents, quantity: 1 }
            ]
          }.merge(common_order_params_without_payment)
        end

        context "that is refused as a duplicate" do
          let(:second_product) { product_2 }

          before do
            create(:purchase, link: product_2, email: common_order_params_without_payment[:email], ip_address: common_order_params_without_payment[:ip_address])
          end

          it "keeps the platform customer so the buy-again retry can reuse the payment method" do
            order, purchase_responses = Order::CreateService.new(params:, buyer: create(:user)).perform
            Order::ChargeService.new(order:, params:).perform

            expect(purchase_responses["unique-id-1"][:error_code]).to eq(PurchaseErrorCode::DUPLICATE_PURCHASE_CONFIRMATION_REQUIRED)
            expect(chargeable).to have_received(:prepare!)
            expect(chargeable).not_to have_received(:skip_platform_customer_on_clone!)
          end
        end

        context "that is free" do
          let(:second_product) { free_product_1 }

          it "skips the platform customer" do
            charge(buyer: create(:user))

            expect(chargeable).to have_received(:skip_platform_customer_on_clone!)
          end
        end
      end
    end
  end

  describe "#ensure_all_purchases_processed" do
    it "does not raise when purchases is nil" do
      order = create(:order)
      service = Order::ChargeService.new(order:, params: { line_items: [] })
      expect { service.send(:ensure_all_purchases_processed, nil) }.not_to raise_error
    end

    it "does not raise NoMethodError when an error occurs before non_free_seller_purchases is assigned" do
      seller = create(:user)
      product = create(:product, user: seller, price_cents: 10_00)
      line_items = {
        line_items: [
          { uid: "uid-1", permalink: product.unique_permalink, perceived_price_cents: product.price_cents, quantity: 1 }
        ]
      }
      params = line_items.merge(
        email: "buyer@example.com",
        cc_zipcode: "12345",
        purchase: { full_name: "Test Buyer", street_address: "123 Test St", country: "US", state: "CA", city: "San Francisco", zip_code: "94117" },
        browser_guid: SecureRandom.uuid,
        ip_address: "0.0.0.0",
        session_id: SecureRandom.hex,
        is_mobile: false,
      )

      order, _ = Order::CreateService.new(params:).perform

      allow(order.charges).to receive(:create!).and_raise(ActiveRecord::RecordInvalid)

      expect { Order::ChargeService.new(order:, params:).perform }.not_to raise_error
    end

    it "falls back to seller_purchases for cleanup when non_free_seller_purchases is nil" do
      seller = create(:user)
      product = create(:product, user: seller, price_cents: 10_00)
      line_items = {
        line_items: [
          { uid: "uid-1", permalink: product.unique_permalink, perceived_price_cents: product.price_cents, quantity: 1 }
        ]
      }
      params = line_items.merge(
        email: "buyer@example.com",
        cc_zipcode: "12345",
        purchase: { full_name: "Test Buyer", street_address: "123 Test St", country: "US", state: "CA", city: "San Francisco", zip_code: "94117" },
        browser_guid: SecureRandom.uuid,
        ip_address: "0.0.0.0",
        session_id: SecureRandom.hex,
        is_mobile: false,
      )

      order, _ = Order::CreateService.new(params:).perform
      purchase = order.purchases.first

      allow(order.charges).to receive(:create!).and_raise(ActiveRecord::RecordInvalid)

      Order::ChargeService.new(order:, params:).perform
      purchase.reload
      expect(purchase).to be_failed
    end

    it "marks free purchases as successful in the fallback path when an exception occurs before non_free_seller_purchases is assigned" do
      seller = create(:user)
      free_product = create(:product, user: seller, price_cents: 0)
      paid_product = create(:product, user: seller, price_cents: 10_00)
      params = {
        line_items: [
          { uid: "uid-free", permalink: free_product.unique_permalink, perceived_price_cents: 0, quantity: 1 },
          { uid: "uid-paid", permalink: paid_product.unique_permalink, perceived_price_cents: paid_product.price_cents, quantity: 1 }
        ],
        email: "buyer@example.com",
        cc_zipcode: "12345",
        purchase: { full_name: "Test Buyer", street_address: "123 Test St", country: "US", state: "CA", city: "San Francisco", zip_code: "94117" },
        browser_guid: SecureRandom.uuid,
        ip_address: "0.0.0.0",
        session_id: SecureRandom.hex,
        is_mobile: false,
      }

      order, _ = Order::CreateService.new(params:).perform
      allow(order.charges).to receive(:create!).and_raise(ActiveRecord::RecordInvalid)

      Order::ChargeService.new(order:, params:).perform

      expect(order.purchases.find_by(link: free_product).reload).to be_successful
      expect(order.purchases.find_by(link: paid_product).reload).to be_failed
    end

    it "does not schedule FailAbandonedPurchaseWorker due to stale charge_intent from a prior seller when an exception occurs" do
      seller_a = create(:user)
      seller_b = create(:user)
      product_a = create(:product, user: seller_a, price_cents: 10_00)
      product_b = create(:product, user: seller_b, price_cents: 20_00)
      params = {
        line_items: [
          { uid: "uid-a", permalink: product_a.unique_permalink, perceived_price_cents: product_a.price_cents, quantity: 1 },
          { uid: "uid-b", permalink: product_b.unique_permalink, perceived_price_cents: product_b.price_cents, quantity: 1 }
        ],
        email: "buyer@example.com",
        cc_zipcode: "12345",
        purchase: { full_name: "Test Buyer", street_address: "123 Test St", country: "US", state: "CA", city: "San Francisco", zip_code: "94117" },
        browser_guid: SecureRandom.uuid,
        ip_address: "0.0.0.0",
        session_id: SecureRandom.hex,
        is_mobile: false,
      }

      order, _ = Order::CreateService.new(params:).perform
      purchase_b = order.purchases.find_by(link: product_b)

      service = Order::ChargeService.new(order:, params:)
      requires_action_intent = double("charge_intent", requires_action?: true, succeeded?: false, processing?: false, client_secret: "cs_test_xxx", id: "pi_test_xxx")

      call_count = 0
      allow(service).to receive(:create_charge_for_seller_purchases) do |purchases, *|
        call_count += 1
        if call_count == 1
          service.charge_intent = requires_action_intent
          purchases.each { |p| p.create_processor_payment_intent!(intent_id: requires_action_intent.id) }
        else
          raise StandardError, "Simulated failure for seller B"
        end
      end

      service.perform

      expect(purchase_b.reload).to be_failed
      expect(FailAbandonedPurchaseWorker.jobs.select { |j| j["args"] == [purchase_b.id] }.size).to eq(0)
    end

    it "retries marking as successful when charge_intent succeeded but post-charge processing failed" do
      seller = create(:user)
      merchant_account = create(:merchant_account, user: nil)
      product = create(:product, user: seller, price_cents: 10_00)
      params = {
        line_items: [
          { uid: "uid-1", permalink: product.unique_permalink, perceived_price_cents: product.price_cents, quantity: 1 }
        ],
        email: "buyer@example.com",
        cc_zipcode: "12345",
        purchase: { full_name: "Test Buyer", street_address: "123 Test St", country: "US", state: "CA", city: "San Francisco", zip_code: "94117" },
        browser_guid: SecureRandom.uuid,
        ip_address: "0.0.0.0",
        session_id: SecureRandom.hex,
        is_mobile: false,
      }

      order, _ = Order::CreateService.new(params:).perform
      purchase = order.purchases.first

      service = Order::ChargeService.new(order:, params:)
      chargeable = double("chargeable", fingerprint: "fingerprint")
      succeeded_intent = double(
        "charge_intent",
        succeeded?: true,
        requires_action?: false,
        processing?: false,
        id: "pi_test_xxx",
        charge: double("charge", id: "ch_test", fee: 30, fee_currency: "usd")
      )

      mark_call_count = 0
      allow(Purchase::MarkSuccessfulService).to receive(:new).and_wrap_original do |method, purchase_to_mark|
        instance = method.call(purchase_to_mark)
        allow(instance).to receive(:perform) do
          mark_call_count += 1
          if mark_call_count == 1
            raise ActiveRecord::LockWaitTimeout.new("Lock wait timeout exceeded")
          end
          purchase_to_mark.update_columns(purchase_state: "successful", succeeded_at: Time.current)
        end
        instance
      end

      allow(service).to receive(:create_chargeable_from_params).and_return([nil, nil, chargeable])
      allow(service).to receive(:prepare_purchases_for_charge).and_return(chargeable)
      allow(service).to receive(:create_charge_for_seller_purchases) do |purchases, chargeable, off_session, setup_future_charges|
        service.charge_intent = succeeded_intent
        purchases.each do |p|
          p.errors.clear
          next unless p.in_progress?
          p.update!(
            charge_processor_id: StripeChargeProcessor.charge_processor_id,
            flow_of_funds: FlowOfFunds.build_simple_flow_of_funds(Currency::USD, p.total_transaction_cents),
            merchant_account:,
            stripe_fingerprint: chargeable.fingerprint,
            stripe_transaction_id: succeeded_intent.charge.id
          )
          Purchase::MarkSuccessfulService.new(p).perform
        end
      end

      service.perform
      purchase.reload
      expect(purchase).to be_successful
      expect(mark_call_count).to eq(2)
    end

    it "marks successful without recreating balance transactions when charge data was already saved" do
      seller = create(:user)
      merchant_account = create(:merchant_account, user: nil)
      product = create(:product, user: seller, price_cents: 10_00)
      order = create(:order)
      purchase = create(:purchase_in_progress, link: product, seller:, merchant_account:,
                                               charge_processor_id: StripeChargeProcessor.charge_processor_id,
                                               stripe_fingerprint: "fingerprint", stripe_transaction_id: "ch_test")
      order.purchases << purchase
      balance = create(:balance, user: seller, merchant_account:, amount_cents: 0, holding_amount_cents: 0)
      balance_transaction = BalanceTransaction.new(
        user: seller,
        merchant_account:,
        purchase:,
        balance:,
        issued_amount_currency: Currency::USD,
        issued_amount_gross_cents: 10_00,
        issued_amount_net_cents: 8_90,
        holding_amount_currency: Currency::USD,
        holding_amount_gross_cents: 10_00,
        holding_amount_net_cents: 8_90
      )
      balance_transaction.save!
      purchase.update!(purchase_success_balance: balance)
      params = {
        line_items: [
          { uid: "uid-1", permalink: product.unique_permalink, perceived_price_cents: product.price_cents, quantity: 1 }
        ],
        email: "buyer@example.com",
        browser_guid: SecureRandom.uuid,
        ip_address: "0.0.0.0",
        session_id: SecureRandom.hex,
        is_mobile: false,
      }
      service = Order::ChargeService.new(order:, params:)
      service.charge_intent = double("charge_intent", succeeded?: true, requires_action?: false, processing?: false)

      balance_transaction_count = purchase.balance_transactions.count
      expect { service.ensure_all_purchases_processed([purchase]) }.to change { ActivateIntegrationsWorker.jobs.size }.by(1)

      expect(purchase.balance_transactions.count).to eq(balance_transaction_count)
      expect(purchase.reload).to be_successful
    end

    it "applies an orphan seller balance transaction before marking successful" do
      seller = create(:user)
      merchant_account = create(:merchant_account, user: nil)
      product = create(:product, user: seller, price_cents: 10_00)
      order = create(:order)
      purchase = create(:purchase_in_progress, link: product, seller:, merchant_account:,
                                               charge_processor_id: StripeChargeProcessor.charge_processor_id,
                                               stripe_fingerprint: "fingerprint", stripe_transaction_id: "ch_test")
      order.purchases << purchase
      balance_transaction = BalanceTransaction.new(
        user: seller,
        merchant_account:,
        purchase:,
        issued_amount_currency: Currency::USD,
        issued_amount_gross_cents: 10_00,
        issued_amount_net_cents: 8_90,
        holding_amount_currency: Currency::USD,
        holding_amount_gross_cents: 10_00,
        holding_amount_net_cents: 8_90
      )
      balance_transaction.save!
      params = {
        line_items: [
          { uid: "uid-1", permalink: product.unique_permalink, perceived_price_cents: product.price_cents, quantity: 1 }
        ],
        email: "buyer@example.com",
        browser_guid: SecureRandom.uuid,
        ip_address: "0.0.0.0",
        session_id: SecureRandom.hex,
        is_mobile: false,
      }
      service = Order::ChargeService.new(order:, params:)
      service.charge_intent = double("charge_intent", succeeded?: true, requires_action?: false, processing?: false)

      expect do
        expect { service.ensure_all_purchases_processed([purchase]) }.to change { ActivateIntegrationsWorker.jobs.size }.by(1)
      end.to change { seller.reload.unpaid_balance_cents }.by(8_90)

      expect(balance_transaction.reload.balance_id).to be_present
      expect(purchase.reload.purchase_success_balance_id).to eq(balance_transaction.balance_id)
      expect(purchase).to be_successful
    end

    it "keeps lock timeouts while applying orphan seller balance transactions from escaping" do
      seller = create(:user)
      merchant_account = create(:merchant_account, user: nil)
      product = create(:product, user: seller, price_cents: 10_00)
      order = create(:order)
      purchase = create(:purchase_in_progress, link: product, seller:, merchant_account:,
                                               charge_processor_id: StripeChargeProcessor.charge_processor_id,
                                               stripe_fingerprint: "fingerprint", stripe_transaction_id: "ch_test")
      order.purchases << purchase
      balance_transaction = BalanceTransaction.new(
        user: seller,
        merchant_account:,
        purchase:,
        issued_amount_currency: Currency::USD,
        issued_amount_gross_cents: 10_00,
        issued_amount_net_cents: 8_90,
        holding_amount_currency: Currency::USD,
        holding_amount_gross_cents: 10_00,
        holding_amount_net_cents: 8_90
      )
      balance_transaction.save!
      params = {
        line_items: [
          { uid: "uid-1", permalink: product.unique_permalink, perceived_price_cents: product.price_cents, quantity: 1 }
        ],
        email: "buyer@example.com",
        browser_guid: SecureRandom.uuid,
        ip_address: "0.0.0.0",
        session_id: SecureRandom.hex,
        is_mobile: false,
      }
      service = Order::ChargeService.new(order:, params:)
      service.charge_intent = double("charge_intent", succeeded?: true, requires_action?: false, processing?: false)
      allow_any_instance_of(BalanceTransaction).to receive(:update_balance!).and_raise(ActiveRecord::LockWaitTimeout.new("Lock wait timeout exceeded"))

      expect { service.ensure_all_purchases_processed([purchase]) }.not_to raise_error

      expect(service.charge_responses["uid-1"][:success]).to eq(false)
      expect(purchase.reload).to be_in_progress
    end

    it "keeps record validation errors while applying orphan seller balance transactions from escaping" do
      seller = create(:user)
      merchant_account = create(:merchant_account, user: nil)
      product = create(:product, user: seller, price_cents: 10_00)
      order = create(:order)
      purchase = create(:purchase_in_progress, link: product, seller:, merchant_account:,
                                               charge_processor_id: StripeChargeProcessor.charge_processor_id,
                                               stripe_fingerprint: "fingerprint", stripe_transaction_id: "ch_test")
      order.purchases << purchase
      balance_transaction = BalanceTransaction.new(
        user: seller,
        merchant_account:,
        purchase:,
        issued_amount_currency: Currency::USD,
        issued_amount_gross_cents: 10_00,
        issued_amount_net_cents: 8_90,
        holding_amount_currency: Currency::USD,
        holding_amount_gross_cents: 10_00,
        holding_amount_net_cents: 8_90
      )
      balance_transaction.save!
      params = {
        line_items: [
          { uid: "uid-1", permalink: product.unique_permalink, perceived_price_cents: product.price_cents, quantity: 1 }
        ],
        email: "buyer@example.com",
        browser_guid: SecureRandom.uuid,
        ip_address: "0.0.0.0",
        session_id: SecureRandom.hex,
        is_mobile: false,
      }
      service = Order::ChargeService.new(order:, params:)
      service.charge_intent = double("charge_intent", succeeded?: true, requires_action?: false, processing?: false)
      allow_any_instance_of(BalanceTransaction).to receive(:update_balance!).and_raise(ActiveRecord::RecordInvalid.new(Balance.new))

      expect { service.ensure_all_purchases_processed([purchase]) }.not_to raise_error

      expect(service.charge_responses["uid-1"][:success]).to eq(false)
      expect(purchase.reload).to be_in_progress
    end

    it "keeps recommended purchase failures from turning successful charged retries into errors" do
      seller = create(:user)
      merchant_account = create(:merchant_account, user: nil)
      product = create(:product, user: seller, price_cents: 10_00)
      order = create(:order)
      purchase = create(:purchase_in_progress, link: product, seller:, merchant_account:,
                                               charge_processor_id: StripeChargeProcessor.charge_processor_id,
                                               stripe_fingerprint: "fingerprint", stripe_transaction_id: "ch_test",
                                               was_product_recommended: true)
      order.purchases << purchase
      balance = create(:balance, user: seller, merchant_account:, amount_cents: 0, holding_amount_cents: 0)
      balance_transaction = BalanceTransaction.new(
        user: seller,
        merchant_account:,
        purchase:,
        balance:,
        issued_amount_currency: Currency::USD,
        issued_amount_gross_cents: 10_00,
        issued_amount_net_cents: 8_90,
        holding_amount_currency: Currency::USD,
        holding_amount_gross_cents: 10_00,
        holding_amount_net_cents: 8_90
      )
      balance_transaction.save!
      purchase.update!(purchase_success_balance: balance)
      params = {
        line_items: [
          { uid: "uid-1", permalink: product.unique_permalink, perceived_price_cents: product.price_cents, quantity: 1 }
        ],
        email: "buyer@example.com",
        browser_guid: SecureRandom.uuid,
        ip_address: "0.0.0.0",
        session_id: SecureRandom.hex,
        is_mobile: false,
      }
      service = Order::ChargeService.new(order:, params:)
      service.charge_intent = double("charge_intent", succeeded?: true, requires_action?: false, processing?: false)
      allow(purchase).to receive(:handle_recommended_purchase).and_raise(ActiveRecord::StatementInvalid.new("RecommendedPurchaseInfo failed"))

      expect { service.ensure_all_purchases_processed([purchase]) }.not_to raise_error

      expect(purchase.errors).to be_empty
      expect(purchase.reload).to be_successful
      expect(service.charge_responses["uid-1"][:success]).to eq(true)
    end

    it "keeps post-success finalization failures from turning successful charged retries into errors" do
      seller = create(:user)
      merchant_account = create(:merchant_account, user: nil)
      product = create(:product, user: seller, price_cents: 10_00)
      order = create(:order)
      purchase = create(:purchase_in_progress, link: product, seller:, merchant_account:,
                                               charge_processor_id: StripeChargeProcessor.charge_processor_id,
                                               stripe_fingerprint: "fingerprint", stripe_transaction_id: "ch_test")
      order.purchases << purchase
      balance = create(:balance, user: seller, merchant_account:, amount_cents: 0, holding_amount_cents: 0)
      balance_transaction = BalanceTransaction.new(
        user: seller,
        merchant_account:,
        purchase:,
        balance:,
        issued_amount_currency: Currency::USD,
        issued_amount_gross_cents: 10_00,
        issued_amount_net_cents: 8_90,
        holding_amount_currency: Currency::USD,
        holding_amount_gross_cents: 10_00,
        holding_amount_net_cents: 8_90
      )
      balance_transaction.save!
      purchase.update!(purchase_success_balance: balance)
      params = {
        line_items: [
          { uid: "uid-1", permalink: product.unique_permalink, perceived_price_cents: product.price_cents, quantity: 1 }
        ],
        email: "buyer@example.com",
        browser_guid: SecureRandom.uuid,
        ip_address: "0.0.0.0",
        session_id: SecureRandom.hex,
        is_mobile: false,
      }
      service = Order::ChargeService.new(order:, params:)
      service.charge_intent = double("charge_intent", succeeded?: true, requires_action?: false, processing?: false)
      allow_any_instance_of(User).to receive(:save_gumroad_day_timezone).and_raise(ActiveRecord::RecordInvalid.new(seller))

      expect { service.ensure_all_purchases_processed([purchase]) }.not_to raise_error

      expect(purchase.errors).to be_empty
      expect(purchase.reload).to be_successful
      expect(service.charge_responses["uid-1"][:success]).to eq(true)
    end

    it "creates affiliate credit from an applied affiliate balance transaction without duplicating it" do
      seller = create(:user)
      merchant_account = create(:merchant_account, user: nil)
      product = create(:product, user: seller, price_cents: 10_00)
      affiliate_user = create(:affiliate_user)
      affiliate = create(:direct_affiliate, affiliate_user:, seller:, affiliate_basis_points: 1000)
      order = create(:order)
      purchase = create(:purchase_in_progress, link: product, seller:, merchant_account:, affiliate:,
                                               charge_processor_id: StripeChargeProcessor.charge_processor_id,
                                               stripe_fingerprint: "fingerprint", stripe_transaction_id: "ch_test",
                                               affiliate_credit_cents: 1_00)
      order.purchases << purchase
      affiliate_balance = create(:balance, user: affiliate_user, merchant_account: purchase.affiliate_merchant_account, amount_cents: 1_00, holding_amount_cents: 1_00)
      affiliate_balance_transaction = BalanceTransaction.new(
        user: affiliate_user,
        merchant_account: purchase.affiliate_merchant_account,
        purchase:,
        balance: affiliate_balance,
        issued_amount_currency: Currency::USD,
        issued_amount_gross_cents: 1_00,
        issued_amount_net_cents: 1_00,
        holding_amount_currency: Currency::USD,
        holding_amount_gross_cents: 1_00,
        holding_amount_net_cents: 1_00
      )
      affiliate_balance_transaction.save!
      params = {
        line_items: [
          { uid: "uid-1", permalink: product.unique_permalink, perceived_price_cents: product.price_cents, quantity: 1 }
        ],
        email: "buyer@example.com",
        browser_guid: SecureRandom.uuid,
        ip_address: "0.0.0.0",
        session_id: SecureRandom.hex,
        is_mobile: false,
      }
      service = Order::ChargeService.new(order:, params:)
      service.charge_intent = double("charge_intent", succeeded?: true, requires_action?: false, processing?: false)

      expect { service.ensure_all_purchases_processed([purchase]) }.not_to change { purchase.balance_transactions.where(user: affiliate_user).count }

      expect(purchase.reload).to be_successful
      expect(purchase.affiliate_credit).to be_present
      expect(purchase.affiliate_credit.affiliate_credit_success_balance).to eq(affiliate_balance)
    end

    it "does not retry marking as successful for errored purchases without charge data" do
      seller = create(:user)
      product = create(:product, user: seller, price_cents: 10_00)
      order = create(:order)
      purchase = create(:purchase_in_progress, link: product, seller:, merchant_account: nil, charge_processor_id: nil,
                                               stripe_fingerprint: nil, stripe_transaction_id: nil)
      order.purchases << purchase
      params = {
        line_items: [
          { uid: "uid-1", permalink: product.unique_permalink, perceived_price_cents: product.price_cents, quantity: 1 }
        ],
        email: "buyer@example.com",
        browser_guid: SecureRandom.uuid,
        ip_address: "0.0.0.0",
        session_id: SecureRandom.hex,
        is_mobile: false,
      }
      service = Order::ChargeService.new(order:, params:)
      service.charge_intent = double("charge_intent", succeeded?: true, requires_action?: false, processing?: false)
      purchase.errors.add(:base, "The purchase was not charged")

      expect(Purchase::MarkSuccessfulService).not_to receive(:new).with(purchase)

      service.ensure_all_purchases_processed([purchase])

      expect(purchase).to be_failed
    end
  end

  describe "#mandate_options_for_stripe" do
    let!(:seller) { create(:user) }
    let!(:membership_product) { create(:membership_product_with_preset_tiered_pricing, user: seller) }
    let!(:membership_product_2) { create(:membership_product, price_cents: 10_00, user: seller) }

    it "returns mandate options of the purchase in case of single purchase" do
      allow_any_instance_of(StripeChargeablePaymentMethod).to receive(:country).and_return("IN")

      order = create(:order)
      purchase = create(:purchase_in_progress, link: membership_product, is_original_subscription_purchase: true,
                                               total_transaction_cents: 5_00, card_country: "IN", charge_processor_id: StripeChargeProcessor.charge_processor_id,
                                               chargeable: create(:chargeable))
      order.purchases << purchase

      allow_any_instance_of(Purchase).to receive(:subscription_duration).and_return("biannually")
      expect_any_instance_of(Purchase).to receive(:mandate_options_for_stripe).and_call_original

      charge_service = Order::ChargeService.new(order:, params: nil)
      mandate_options = charge_service.mandate_options_for_stripe(purchases: [purchase])

      expect(mandate_options[:payment_method_options][:card][:mandate_options][:interval]).to eq("month")
      expect(mandate_options[:payment_method_options][:card][:mandate_options][:interval_count]).to eq(6)
      expect(mandate_options[:payment_method_options][:card][:mandate_options][:amount]).to eq(5_00)
      expect(mandate_options[:payment_method_options][:card][:mandate_options][:amount_type]).to eq("maximum")
    end

    it "returns mandate options with sporadic interval and amount as the largest single renewal the mandate can be asked to authorize" do
      # Renewals are charged one subscription at a time (RecurringChargeWorker runs per
      # subscription), so no future charge is ever the cart's combined total. The cap is a
      # per-charge ceiling, so it tracks the biggest individual renewal (10_00 here) rather than
      # the 13_00 sum, which would let either renewal grow to the whole cart before Stripe asks
      # the buyer to authenticate again.
      order = create(:order)
      purchase = create(:purchase_in_progress, link: membership_product, is_original_subscription_purchase: true,
                                               total_transaction_cents: 3_00, card_country: "IN", charge_processor_id: StripeChargeProcessor.charge_processor_id)
      purchase2 = create(:purchase_in_progress, link: membership_product, is_original_subscription_purchase: true,
                                                total_transaction_cents: 10_00, card_country: "IN", charge_processor_id: StripeChargeProcessor.charge_processor_id)
      order.purchases << purchase
      order.purchases << purchase2

      expect_any_instance_of(Purchase).not_to receive(:mandate_options_for_stripe).and_call_original

      charge_service = Order::ChargeService.new(order:, params: nil)
      mandate_options = charge_service.mandate_options_for_stripe(purchases: order.purchases)

      expect(mandate_options[:payment_method_options][:card][:mandate_options][:interval]).to eq("sporadic")
      expect(mandate_options[:payment_method_options][:card][:mandate_options][:interval_count]).to be nil
      expect(mandate_options[:payment_method_options][:card][:mandate_options][:amount]).to eq(10_00)
      expect(mandate_options[:payment_method_options][:card][:mandate_options][:amount_type]).to eq("maximum")
    end

    it "covers a temporarily-discounted subscription's later undiscounted renewal, even when another line is charged more today" do
      # This is what a multi-item cart was missing. The discounted line is charged only 3_00
      # today but renews at 12_00 once its discount's billing cycles run out, so comparing
      # today's charged totals would cap the mandate at the other line's 10_00 and the eventual
      # 12_00 renewal would be declined with no way for the buyer to recover it. Each line
      # contributes its own mandate_maximum_amount_cents, so the cap follows the real ceiling.
      order = create(:order)
      discounted = create(:purchase_in_progress, link: membership_product, is_original_subscription_purchase: true,
                                                 total_transaction_cents: 3_00, card_country: "IN", charge_processor_id: StripeChargeProcessor.charge_processor_id)
      plain = create(:purchase_in_progress, link: membership_product_2, is_original_subscription_purchase: true,
                                            total_transaction_cents: 10_00, card_country: "IN", charge_processor_id: StripeChargeProcessor.charge_processor_id)
      order.purchases << discounted
      order.purchases << plain

      allow(discounted).to receive(:mandate_maximum_amount_cents).and_return(12_00)
      allow(plain).to receive(:mandate_maximum_amount_cents).and_return(10_00)

      charge_service = Order::ChargeService.new(order:, params: nil)
      mandate_options = charge_service.mandate_options_for_stripe(purchases: [discounted, plain])

      expect(mandate_options[:payment_method_options][:card][:mandate_options][:amount]).to eq(12_00)
    end
  end

  describe "#mandate_options_in_setup_currency" do
    it "converts a preorder SetupIntent mandate cap with the locked rate" do
      order = create(:order)
      service = described_class.new(order:, params: nil)
      mandate_options = {
        payment_method_options: {
          card: { mandate_options: { amount: 10_00, currency: Currency::USD } }
        }
      }
      locked_quote = Checkout::BuyerCurrencyQuote::Result.new(
        currency: Currency::CAD,
        fx_rate: BigDecimal("0.8")
      )

      converted = service.mandate_options_in_setup_currency(mandate_options, locked_quote)

      expect(converted.dig(:payment_method_options, :card, :mandate_options)).to include(
        amount: 12_50,
        currency: Currency::CAD
      )
      expect(mandate_options.dig(:payment_method_options, :card, :mandate_options)).to include(
        amount: 10_00,
        currency: Currency::USD
      )
    end

    it "keeps an unsupported setup currency in USD" do
      order = create(:order)
      service = described_class.new(order:, params: nil)
      mandate_options = {
        payment_method_options: {
          card: { mandate_options: { amount: 10_00, currency: Currency::USD } }
        }
      }
      locked_quote = Checkout::BuyerCurrencyQuote::Result.new(
        currency: Currency::DKK,
        fx_rate: BigDecimal("0.65")
      )

      expect(service.mandate_options_in_setup_currency(mandate_options, locked_quote)).to eq(mandate_options)
    end
  end

  describe "#perform rejecting a cart that overruns an offer code limit" do
    it "fails the offending line items, skips Stripe, and returns an error response per line item" do
      seller = create(:user)
      product = create(:product, user: seller, price_cents: 1_000)
      category = create(:variant_category, title: "Tier", link: product)
      variant_a = create(:variant, name: "A", variant_category: category)
      variant_b = create(:variant, name: "B", variant_category: category)
      offer_code = create(:offer_code, products: [product], code: "once", amount_cents: 100, max_purchase_count: 1)

      order = create(:order)
      [variant_a, variant_b].each do |variant|
        purchase = build(:purchase_in_progress, link: product, seller:, offer_code:, quantity: 1)
        purchase.variant_attributes << variant
        purchase.save(validate: false)
        order.purchases << purchase
      end

      params = {
        line_items: [
          { uid: "uid-a", permalink: product.unique_permalink, variants: [variant_a.external_id] },
          { uid: "uid-b", permalink: product.unique_permalink, variants: [variant_b.external_id] },
        ]
      }

      expect(Stripe::PaymentIntent).not_to receive(:create)

      charge_responses = Order::ChargeService.new(order:, params:).perform

      expect(order.purchases.reload.map(&:purchase_state).uniq).to eq(["failed"])
      expect(charge_responses.keys).to contain_exactly("uid-a", "uid-b")
      charge_responses.each_value do |response|
        expect(response[:success]).to eq(false)
        expect(response[:error_message]).to match(/quantity you have selected/)
        expect(response[:error_code]).to eq(PurchaseErrorCode::EXCEEDING_OFFER_CODE_QUANTITY)
      end
    end

    it "uses the snapshotted once-per-cart allocation if the seller changes the code before charging" do
      seller = create(:user)
      product = create(:product, user: seller, price_cents: 1_000)
      category = create(:variant_category, title: "Tier", link: product)
      variant_a = create(:variant, name: "A", variant_category: category)
      variant_b = create(:variant, name: "B", variant_category: category)
      # One use left, two lines. OfferCodeDiscountComputingService#usage_units spends exactly one
      # use for a once-per-cart code, so this cart quotes fine; the charge gate has to agree.
      offer_code = create(:offer_code, products: [product], code: "once", amount_cents: 100, max_purchase_count: 1)
      offer_code.once_per_cart = true
      offer_code.save!(validate: false)

      order = create(:order)
      allocation_id = SecureRandom.uuid
      [variant_a, variant_b].each do |variant|
        purchase = build(:purchase_in_progress, link: product, seller:, offer_code:, quantity: 1)
        purchase.variant_attributes << variant
        purchase.save(validate: false)
        purchase.create_purchase_offer_code_discount!(
          offer_code:,
          offer_code_amount: 50,
          offer_code_is_percent: false,
          once_per_cart: true,
          once_per_cart_allocation_id: allocation_id,
          pre_discount_minimum_price_cents: product.price_cents
        )
        order.purchases << purchase
      end
      offer_code.once_per_cart = false
      offer_code.save!(validate: false)

      rejected = Purchase.validate_offer_code_usage_across_line_items(order.purchases.to_a)

      expect(rejected).to be_empty
      expect(order.purchases.reload.map(&:purchase_state).uniq).to eq(["in_progress"])
    end

    it "does not count a completed fragment twice when validating the rest of its allocation" do
      seller = create(:user)
      product = create(:product, user: seller, price_cents: 1_000)
      offer_code = create(
        :offer_code,
        products: [product],
        code: "once",
        amount_cents: 100,
        max_purchase_count: 1,
        once_per_cart: true
      )
      allocation_id = SecureRandom.uuid
      completed_fragment = create(:purchase, link: product, seller:, offer_code:)
      completed_fragment.create_purchase_offer_code_discount!(
        offer_code:,
        offer_code_amount: 100,
        offer_code_is_percent: false,
        once_per_cart: true,
        once_per_cart_allocation_id: allocation_id,
        pre_discount_minimum_price_cents: product.price_cents
      )

      order = create(:order)
      2.times do
        purchase = create(:purchase_in_progress, link: product, seller:, offer_code:)
        purchase.create_purchase_offer_code_discount!(
          offer_code:,
          offer_code_amount: 50,
          offer_code_is_percent: false,
          once_per_cart: true,
          once_per_cart_allocation_id: allocation_id,
          pre_discount_minimum_price_cents: product.price_cents
        )
        order.purchases << purchase
      end

      rejected = Purchase.validate_offer_code_usage_across_line_items(order.purchases.to_a)

      expect(rejected).to be_empty
      expect(order.purchases.reload.map(&:purchase_state).uniq).to eq(["in_progress"])
    end

    it "uses the snapshotted per-item mode if the seller changes the code before charging" do
      seller = create(:user)
      product = create(:product, user: seller, price_cents: 1_000)
      category = create(:variant_category, title: "Tier", link: product)
      variant_a = create(:variant, name: "A", variant_category: category)
      variant_b = create(:variant, name: "B", variant_category: category)
      offer_code = create(:offer_code, products: [product], code: "once", amount_cents: 100, max_purchase_count: 1)

      order = create(:order)
      [variant_a, variant_b].each do |variant|
        purchase = build(:purchase_in_progress, link: product, seller:, offer_code:, quantity: 1)
        purchase.variant_attributes << variant
        purchase.save(validate: false)
        purchase.create_purchase_offer_code_discount!(
          offer_code:,
          offer_code_amount: 100,
          offer_code_is_percent: false,
          once_per_cart: false,
          pre_discount_minimum_price_cents: product.price_cents
        )
        order.purchases << purchase
      end
      offer_code.once_per_cart = true
      offer_code.save!(validate: false)

      rejected = Purchase.validate_offer_code_usage_across_line_items(order.purchases.to_a)

      expect(rejected.size).to eq(2)
      expect(order.purchases.reload.map(&:purchase_state).uniq).to eq(["failed"])
    end
  end

  describe "#perform with a same-seller cart where one line item fails before charging" do
    it "keeps the failed line item off the charge so only the chargeable line items are captured" do
      seller = create(:user)
      create(:merchant_account, user: seller, charge_processor_merchant_id: create_verified_stripe_account(country: "US").id)
      chargeable_product = create(:product, user: seller, price_cents: 10_00)
      failing_product = create(:product, user: seller, price_cents: 10_00)
      create(:offer_code, products: [failing_product], code: "expired", valid_at: 2.years.ago, expires_at: 1.year.ago)

      params = {
        email: "buyer@gumroad.com",
        cc_zipcode: "12345",
        purchase: {
          full_name: "Edgar Gumstein",
          street_address: "123 Gum Road",
          country: "US",
          state: "CA",
          city: "San Francisco",
          zip_code: "94117"
        },
        browser_guid: SecureRandom.uuid,
        ip_address: "0.0.0.0",
        session_id: "a107d0b7ab5ab3c1eeb7d3aaf9792977",
        is_mobile: false,
        line_items: [
          { uid: "uid-ok", permalink: chargeable_product.unique_permalink, perceived_price_cents: chargeable_product.price_cents, quantity: 1 },
          { uid: "uid-expired", permalink: failing_product.unique_permalink, perceived_price_cents: failing_product.price_cents, quantity: 1, discount_code: "expired" },
        ]
      }.merge(StripePaymentMethodHelper.success.to_stripejs_params)

      order, _ = Order::CreateService.new(params:).perform

      chargeable_purchase = order.purchases.find_by(link: chargeable_product)
      failed_purchase = order.purchases.find_by(link: failing_product)
      expect(failed_purchase.error_code).to eq(PurchaseErrorCode::OFFER_CODE_INACTIVE)

      Order::ChargeService.new(order:, params:).perform

      expect(order.charges.count).to eq(1)
      charge = order.charges.last
      expect(charge.purchases).to contain_exactly(chargeable_purchase)
      expect(charge.purchases).not_to include(failed_purchase)
      expect(charge.amount_cents).to eq(chargeable_purchase.reload.total_transaction_cents)

      expect(chargeable_purchase.reload).to be_successful
      expect(failed_purchase.reload).to be_failed
    end
  end

  describe "#perform with a native PayPal cart where one line item fails validation at charge time" do
    let(:seller) { create(:user) }
    let(:valid_product) { create(:product, user: seller, price_cents: 10_00) }
    let(:rejected_product) { create(:product, user: seller, price_cents: 10_00) }
    let(:ppp_message) { "In order to apply a purchasing power parity discount, you must use a card issued in the country you are in." }

    before do
      allow_any_instance_of(User).to receive(:native_paypal_payment_enabled?).and_return(true)
      create(:merchant_account_paypal, user: seller, charge_processor_merchant_id: "B66YJBBNCRW6L")
      rejected_link_id = rejected_product.id
      message = ppp_message
      allow_any_instance_of(Purchase).to receive(:validate_purchasing_power_parity) do |purchase|
        next unless purchase.link_id == rejected_link_id
        purchase.errors.add :base, message
        purchase.error_code = PurchaseErrorCode::PPP_CARD_COUNTRY_NOT_MATCHING
      end
    end

    def order_params(payment_params)
      {
        email: "buyer@gumroad.com",
        purchase: { full_name: "Edgar Gumstein", country: "US", zip_code: "94117" },
        browser_guid: SecureRandom.uuid,
        ip_address: "0.0.0.0",
        session_id: "a107d0b7ab5ab3c1eeb7d3aaf9792977",
        is_mobile: false,
        line_items: [
          { uid: "uid-ok", permalink: valid_product.unique_permalink, perceived_price_cents: valid_product.price_cents, quantity: 1 },
          { uid: "uid-rejected", permalink: rejected_product.unique_permalink, perceived_price_cents: rejected_product.price_cents, quantity: 1 },
        ]
      }.merge(payment_params)
    end

    shared_examples "fails the whole seller group without calling PayPal" do
      it "does not capture and fails every line with the rejection message" do
        order, _ = Order::CreateService.new(params:).perform
        expect(order.purchases.in_progress.count).to eq(2)
        expect(ChargeProcessor).not_to receive(:create_payment_intent_or_charge!)

        charge_responses = Order::ChargeService.new(order:, params:).perform

        expect(order.purchases.reload.map(&:purchase_state).uniq).to eq(["failed"])
        expect(order.purchases.find_by(link: valid_product).error_code).to eq(PurchaseErrorCode::PPP_CARD_COUNTRY_NOT_MATCHING)
        expect(order.charges.pluck(:processor_transaction_id).compact).to be_empty
        expect(charge_responses.keys).to contain_exactly("uid-ok", "uid-rejected")
        expect(charge_responses.values.map { _1[:success] }.uniq).to eq([false])
        expect(charge_responses["uid-ok"][:error_message]).to include(ppp_message)
      end
    end

    context "with a buyer-approved PayPal order" do
      let(:params) { order_params(paypal_order_id: "9XX680320L106570A", visual: "buyer@example.com", card_country: "RS") }

      include_examples "fails the whole seller group without calling PayPal"
    end

    context "with a PayPal billing agreement" do
      let(:params) { order_params(billing_agreement_id: "B-12345678910", visual: "buyer@example.com", card_country: "RS") }

      include_examples "fails the whole seller group without calling PayPal"
    end
  end

  describe "#one_off_card_checkout?" do
    let(:seller) { create(:user, :eligible_for_service_products) }
    let(:order) { create(:order) }
    let(:service) { described_class.new(order:, params: {}) }
    let(:product) { create(:product, user: seller) }
    let(:membership) { create(:membership_product, user: seller) }

    def one_off?(*purchases) = service.send(:one_off_card_checkout?, purchases)

    context "when the flag is on for the seller" do
      before { Feature.activate_user(described_class::SKIP_PLATFORM_CUSTOMER_FEATURE, seller) }

      it "is true for a plain purchase" do
        expect(one_off?(build(:purchase, link: product))).to be(true)
      end

      it "is false when the card is saved" do
        expect(one_off?(build(:purchase, link: product, save_card: true))).to be(false)
      end

      it "is false for recurring billing" do
        expect(one_off?(build(:purchase, link: membership))).to be(false)
      end

      it "is false for a free trial or a preorder authorization" do
        expect(one_off?(build(:purchase, link: product, is_preorder_authorization: true))).to be(false)
        expect(one_off?(build(:free_trial_membership_purchase, link: membership))).to be(false)
      end

      # Unlike installments, Purchase::CreateService does not force save_card for a commission
      # deposit, yet its completion charge reuses the card.
      it "is false for a commission deposit without save_card" do
        expect(one_off?(build(:purchase, link: create(:commission_product, user: seller), save_card: false))).to be(false)
      end

      it "is false when any purchase in the group needs the card kept" do
        expect(one_off?(build(:purchase, link: product), build(:purchase, link: product, save_card: true))).to be(false)
      end

      context "when the buyer is logged out" do
        before { order.update!(purchaser: nil) }

        it "is false when the receipt will offer to create an account and save the card" do
          expect(one_off?(build(:purchase, link: product, email: "new-buyer@example.com"))).to be(false)
        end

        it "is true when the email already belongs to an account" do
          create(:user, email: "existing-buyer@example.com")

          expect(one_off?(build(:purchase, link: product, email: "existing-buyer@example.com"))).to be(true)
        end
      end
    end

    it "is false for a cart with more than one seller" do
      Feature.activate_user(described_class::SKIP_PLATFORM_CUSTOMER_FEATURE, seller)
      mine = create(:purchase, link: product, seller:)
      theirs = create(:purchase, link: create(:product))
      order.purchases << [mine, theirs]

      expect(one_off?(mine)).to be(false)
    end

    it "is true for a single-seller cart" do
      Feature.activate_user(described_class::SKIP_PLATFORM_CUSTOMER_FEATURE, seller)
      mine = create(:purchase, link: product, seller:)
      order.purchases << mine

      expect(one_off?(mine)).to be(true)
    end

    it "is false when the flag is off" do
      expect(one_off?(build(:purchase, link: product))).to be(false)
    end
  end
end
