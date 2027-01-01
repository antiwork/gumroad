# frozen_string_literal: true

require "spec_helper"

describe StripeChargeProcessor, :vcr do
  include CurrencyHelper
  include StripeMerchantAccountHelper
  include StripeChargesHelper

  describe ".charge_processor_id" do
    it "is 'stripe'" do
      expect(described_class.charge_processor_id).to eq "stripe"
    end
  end

  describe ".indian_card_mandate_interval" do
    it "uses a sporadic mandate for a two-year recurrence" do
      expect(described_class.indian_card_mandate_interval("every_two_years")).to eq(["sporadic", nil])
    end
  end

  describe ".indian_card_mandate_reference_for_subscription?" do
    let(:subscription_external_id) { "subscription-id" }

    it "accepts a unique reference for the subscription" do
      reference = described_class.indian_card_mandate_reference(subscription_external_id)

      expect(described_class.indian_card_mandate_reference_for_subscription?(reference, subscription_external_id)).to be(true)
    end

    it "accepts the legacy reference during a deploy" do
      reference = "#{described_class::MANDATE_PREFIX}#{subscription_external_id}"

      expect(described_class.indian_card_mandate_reference_for_subscription?(reference, subscription_external_id)).to be(true)
    end

    it "rejects a reference for a different subscription" do
      reference = described_class.indian_card_mandate_reference("different-subscription")

      expect(described_class.indian_card_mandate_reference_for_subscription?(reference, subscription_external_id)).to be(false)
    end
  end

  describe ".indian_card_mandate_currency_supported?" do
    it "allows Stripe India mandate currencies" do
      expect(described_class.indian_card_mandate_currency_supported?(Currency::INR)).to be(true)
      expect(described_class.indian_card_mandate_currency_supported?(Currency::USD)).to be(true)
      expect(described_class.indian_card_mandate_currency_supported?(Currency::CAD)).to be(true)
      expect(described_class.indian_card_mandate_currency_supported?(Currency::AUD)).to be(true)
    end

    it "rejects other Stripe charge currencies" do
      expect(described_class.indian_card_mandate_currency_supported?(Currency::NZD)).to be(false)
      expect(described_class.indian_card_mandate_currency_supported?(Currency::BRL)).to be(false)
    end
  end

  describe "#mandate_options_without_nested_currency" do
    it "strips nested currency from string-keyed options without adding a symbol-keyed branch" do
      options = {
        "payment_method_options" => {
          "card" => {
            "mandate_options" => { "amount" => 100, "currency" => "inr", "interval" => "month" }
          }
        }
      }

      cleaned = subject.send(:mandate_options_without_nested_currency, options)

      expect(cleaned.dig("payment_method_options", "card", "mandate_options")).to eq(
        "amount" => 100,
        "interval" => "month"
      )
      expect(cleaned).not_to have_key(:payment_method_options)
    end

    it "strips nested currency from symbol-keyed options" do
      options = {
        payment_method_options: {
          card: {
            mandate_options: { amount: 100, currency: "inr", interval: "month" }
          }
        }
      }

      cleaned = subject.send(:mandate_options_without_nested_currency, options)

      expect(cleaned.dig(:payment_method_options, :card, :mandate_options)).to eq(
        amount: 100,
        interval: "month"
      )
    end
  end

  describe ".charge_minor_units_compatible?" do
    it "allows currencies whose stored minor units match what Stripe charges" do
      expect(described_class.charge_minor_units_compatible?("usd")).to be(true)
      expect(described_class.charge_minor_units_compatible?("cad")).to be(true)
      expect(described_class.charge_minor_units_compatible?("jpy")).to be(true)
    end

    it "allows KRW by converting presentment amounts to Stripe's whole-won units" do
      expect(described_class.charge_minor_units_compatible?("krw")).to be(true)
      expect(described_class.charge_minor_units_compatible?(Currency::KRW)).to be(true)
      expect(described_class.charge_subunit_to_unit("krw")).to eq(1)
      expect(Money::Currency.new("krw").subunit_to_unit).to eq(100)
    end

    it "allows TWD by rounding presentment amounts to whole NT$" do
      expect(described_class.charge_minor_units_compatible?("twd")).to be(true)
      expect(described_class.charge_minor_units_compatible?(Currency::TWD)).to be(true)
      expect(described_class.align_charge_amount_cents(32_258, "twd")).to eq(32_300)
      expect(described_class.align_charge_amount_cents(50, "twd")).to eq(100)
    end

    it "quotes KRW in whole won and TWD in whole NT$ from a USD total" do
      expect(described_class.presentment_cents_for(10_00, BigDecimal("0.00072"), "krw")).to eq(13_889)
      expect(described_class.presentment_cents_for(10_00, BigDecimal("0.031"), "twd")).to eq(32_300)
    end

    it "formats KRW charge units through Money's 100-subunit scale" do
      expect(described_class.money_subunits_from_charge_amount(13_889, "krw")).to eq(1_388_900)
      expect(described_class.format_charge_presentment_amount(13_889, "krw")).to eq(
        MoneyFormatter.format(1_388_900, :krw, no_cents_if_whole: true, symbol: true)
      )
      expect(described_class.format_charge_presentment_amount(13_889, "krw")).not_to eq(
        MoneyFormatter.format(13_889, :krw, no_cents_if_whole: true, symbol: true)
      )
      expect(described_class.format_charge_presentment_amount(12_50, "cad")).to eq(
        MoneyFormatter.format(12_50, :cad, no_cents_if_whole: true, symbol: true)
      )
      expect(described_class.listed_amount_matches_charge_units?("krw")).to be(false)
      # Stripe rejects a TWD amount that is not a multiple of 100, and this lane charges the
      # stored listed cents verbatim, so TWD has to quote on the FX lane instead.
      expect(described_class.listed_amount_matches_charge_units?("twd")).to be(false)
      expect(described_class.listed_amount_matches_charge_units?("cad")).to be(true)
      expect(described_class.listed_amount_matches_charge_units?("jpy")).to be(true)
    end

    it "rejects blank currencies" do
      expect(described_class.charge_minor_units_compatible?(nil)).to be(false)
      expect(described_class.charge_minor_units_compatible?("")).to be(false)
    end
  end

  describe "#get_chargeable_for_params" do
    describe "with invalid params" do
      it "returns nil" do
        expect(subject.get_chargeable_for_params({}, nil)).to be(nil)
      end

      # A forged request sends `stripe_token[]=x` (Array) or `product_permalink[a]=b` (Parameters),
      # which used to reach `Stripe::Token.retrieve` / `Link.find_by` and raise TypeError.
      it "ignores a non-scalar stripe_token, stripe_payment_method_id or product_permalink" do
        expect(subject.get_chargeable_for_params({ stripe_token: ["tok_x"] }, nil)).to be(nil)
        expect(subject.get_chargeable_for_params({ stripe_token: { "a" => "b" } }, nil)).to be(nil)
        expect(subject.get_chargeable_for_params({ stripe_payment_method_id: ["pm_x"] }, nil)).to be(nil)
        expect(subject.get_chargeable_for_params({ stripe_payment_method_id: "pm_x", product_permalink: { "a" => "b" } }, nil)).to be_a(StripeChargeablePaymentMethod)
      end
    end

    context "with Stripe token" do
      describe "with only token" do
        let(:token) { CardParamsSpecHelper.success.to_stripejs_token }

        it "returns a chargeable token" do
          expect(StripeChargeableToken).to receive(:new).with(token, nil, product_permalink: nil).and_call_original

          expect(subject.get_chargeable_for_params({ stripe_token: token }, nil)).to be_a(StripeChargeableToken)
        end
      end

      describe "with token and zip code" do
        let(:token) { CardParamsSpecHelper.success.to_stripejs_token }

        it "returns a chargeable token" do
          expect(StripeChargeableToken).to receive(:new).with(token, nil, product_permalink: nil).and_call_original
          chargeable_token = subject.get_chargeable_for_params({ stripe_token: token, cc_zipcode: "12345" }, nil)
          expect(chargeable_token).to be_a(StripeChargeableToken)
          expect(chargeable_token.zip_code).to be(nil)
        end
      end

      describe "with token and zip code and zip code required" do
        let(:token) { CardParamsSpecHelper.success.with_zip_code("12345").to_stripejs_token }

        it "returns a chargeable token" do
          expect(StripeChargeableToken).to receive(:new).with(token, "12345", product_permalink: nil).and_call_original
          chargeable_token = subject.get_chargeable_for_params({ stripe_token: token, cc_zipcode: "12345", cc_zipcode_required: "true" }, nil)
          expect(chargeable_token).to be_a(StripeChargeableToken)
          expect(chargeable_token.zip_code).to eq("12345")
        end
      end
    end

    context "with Stripe payment method" do
      describe "with only a payment method" do
        let(:payment_method_id) { StripePaymentMethodHelper.success.to_stripejs_payment_method_id }

        it "returns a chargeable payment method" do
          chargeable_payment_method = subject.get_chargeable_for_params({ stripe_payment_method_id: payment_method_id }, nil)

          expect(chargeable_payment_method).to be_a(StripeChargeablePaymentMethod)
          expect(chargeable_payment_method.payment_method_id).to eq(payment_method_id)
        end
      end

      describe "with a payment method" do
        let(:payment_method_id) { StripePaymentMethodHelper.success.to_stripejs_payment_method_id }

        it "returns a chargeable payment method" do
          chargeable_payment_method = subject.get_chargeable_for_params({ stripe_payment_method_id: payment_method_id }, nil)

          expect(chargeable_payment_method).to be_a(StripeChargeablePaymentMethod)
        end
      end

      describe "with a payment method and a zip code and zip code not required" do
        let(:payment_method_id) { StripePaymentMethodHelper.success.to_stripejs_payment_method_id }

        it "returns a chargeable payment method" do
          chargeable_payment_method = subject.get_chargeable_for_params({ stripe_payment_method_id: payment_method_id, cc_zipcode: "12345" }, nil)

          expect(chargeable_payment_method).to be_a(StripeChargeablePaymentMethod)
          expect(chargeable_payment_method.zip_code).to be(nil)
        end
      end

      describe "with a payment method and a zip code and zip code required" do
        let(:payment_method_id) { StripePaymentMethodHelper.success.with_zip_code("12345").to_stripejs_payment_method_id }

        it "returns a chargeable payment method" do
          chargeable_payment_method = subject.get_chargeable_for_params({ stripe_payment_method_id: payment_method_id, cc_zipcode: "12345", cc_zipcode_required: "true" }, nil)

          expect(chargeable_payment_method).to be_a(StripeChargeablePaymentMethod)
          expect(chargeable_payment_method.zip_code).to eq("12345")
        end
      end
    end
  end

  describe "#get_chargeable_for_data" do
    describe "with data" do
      it "returns a chargeable" do
        chargeable = subject.get_chargeable_for_data(
          "customer-id",
          "payment_method_id",
          "fingerprint",
          nil,
          nil,
          "4242",
          16,
          "**** **** **** 4242",
          1,
          2015,
          CardType::VISA,
          "US"
        )
        expect(chargeable.reusable_token!(nil)).to eq("customer-id")
        expect(chargeable.payment_method_id).to eq("payment_method_id")
        expect(chargeable.fingerprint).to eq("fingerprint")
        expect(chargeable.last4).to eq("4242")
        expect(chargeable.number_length).to eq(16)
        expect(chargeable.visual).to eq("**** **** **** 4242")
        expect(chargeable.expiry_month).to eq(1)
        expect(chargeable.expiry_year).to eq(2015)
        expect(chargeable.card_type).to eq(CardType::VISA)
        expect(chargeable.country).to eq("US")
        expect(chargeable.zip_code).to be(nil)
      end
    end

    describe "with data including zip code" do
      it "returns a chargeable with zip code" do
        chargeable = subject.get_chargeable_for_data(
          "customer-id",
          "payment_method_id",
          "fingerprint",
          nil,
          nil,
          "4242",
          16,
          "**** **** **** 4242",
          1,
          2015,
          CardType::VISA,
          "US",
          "94107"
        )
        expect(chargeable.reusable_token!(nil)).to eq("customer-id")
        expect(chargeable.payment_method_id).to eq("payment_method_id")
        expect(chargeable.fingerprint).to eq("fingerprint")
        expect(chargeable.last4).to eq("4242")
        expect(chargeable.number_length).to eq(16)
        expect(chargeable.visual).to eq("**** **** **** 4242")
        expect(chargeable.expiry_month).to eq(1)
        expect(chargeable.expiry_year).to eq(2015)
        expect(chargeable.card_type).to eq(CardType::VISA)
        expect(chargeable.country).to eq("US")
        expect(chargeable.zip_code).to eq("94107")
      end
    end
  end

  describe "#get_charge" do
    describe "with an invalid charge id" do
      let(:charge_id) { "an-invalid-charge-id" }

      it "raises error" do
        expect { subject.get_charge(charge_id) }.to raise_error(ChargeProcessorInvalidRequestError)
      end
    end

    describe "when the charge processor is unavailable" do
      before do
        expect(Stripe::Charge).to receive(:retrieve).and_raise(Stripe::APIConnectionError)
      end

      it "raises error" do
        expect { subject.get_charge("a-charge-id") }.to raise_error(ChargeProcessorUnavailableError)
      end
    end

    describe "with a valid charge id" do
      let(:stripe_charge) do
        stripe_charge = create_stripe_charge(StripePaymentMethodHelper.success.to_stripejs_payment_method_id,
                                             amount: 1_00,
                                             currency: "usd",
        )
        Stripe::Charge.retrieve(id: stripe_charge.id, expand: %w[balance_transaction])
      end

      let(:charge_id) { stripe_charge.id }

      let(:charge) { subject.get_charge(charge_id) }

      it "returns a charge object" do
        expect(charge).to be_a(BaseProcessorCharge)
      end

      it "has matching id" do
        expect(charge.id).to eq(stripe_charge.id)
      end

      it "has matching fingerprint" do
        expect(charge.card_fingerprint).to eq(stripe_charge.payment_method_details.card.fingerprint)
      end

      it "has matching fee" do
        expect(charge.fee).to eq(stripe_charge.balance_transaction.fee_details.first.amount)
      end

      it "has matching fee cents" do
        expect(charge.fee_currency).to eq(stripe_charge.balance_transaction.fee_details.first.currency)
      end
    end

    describe "when Stripe::BalanceTransaction.retrieve raises Stripe::InvalidRequestError" do
      it "returns a charge with nil balance transaction data" do
        mock_charge = Stripe::Charge.construct_from(
          id: "ch_test_123",
          status: "succeeded",
          refunded: false,
          dispute: nil,
          amount: 100,
          currency: "usd",
          destination: nil,
          transfer_data: nil,
          transfer_group: nil,
          balance_transaction: "txn_test_123",
          application_fee: nil,
          payment_method: "pm_test_123",
          payment_method_details: nil,
          outcome: nil
        )

        allow(Stripe::Charge).to receive(:retrieve).and_return(mock_charge)
        allow(Stripe::BalanceTransaction).to receive(:retrieve)
          .and_raise(Stripe::InvalidRequestError.new("No such balance transaction: 'txn_test_123'", "id"))

        charge = subject.get_charge("ch_test_123")

        expect(charge).to be_a(BaseProcessorCharge)
        expect(charge.id).to eq("ch_test_123")
        expect(charge.fee).to be_nil
      end
    end

    describe "when the charge has transfer_data but no transfer yet" do
      # A failed (or still-pending) destination charge carries `transfer_data` but Stripe has not
      # created the transfer, so the `transfer` attribute is absent from the payload entirely.
      # Accessing `charge.transfer` on such an object raises NoMethodError (seen in production via
      # SyncStatusWithChargeProcessorService syncing failed purchases — Sentry GUMROAD-YV).
      it "returns a charge object without attempting to retrieve the destination transfer" do
        mock_charge = Stripe::Charge.construct_from(
          id: "ch_test_456",
          status: "failed",
          refunded: false,
          dispute: nil,
          amount: 100,
          currency: "usd",
          destination: nil,
          transfer_data: { destination: "acct_test_123" },
          transfer_group: nil,
          balance_transaction: nil,
          application_fee: nil,
          payment_method: "pm_test_456",
          payment_method_details: nil,
          outcome: nil
        )

        allow(Stripe::Charge).to receive(:retrieve).and_return(mock_charge)
        expect(Stripe::Transfer).not_to receive(:retrieve)

        charge = subject.get_charge("ch_test_456")

        expect(charge).to be_a(BaseProcessorCharge)
        expect(charge.id).to eq("ch_test_456")
        expect(charge.status).to eq("failed")
      end
    end

    describe "when the destination payment has no balance transaction" do
      # gumroad-private#1608: StripeCharge can only tell a permanently-uncredited destination
      # payment from an unsettled one if it is handed the payment object AND the destination
      # account's own currency, so verify the processor actually supplies both.
      let(:merchant_account) { create(:merchant_account, currency: Currency::EUR, charge_processor_merchant_id: "acct_test_1608") }

      # The platform side of these charges is fully settled; only the connected account's tiny
      # destination payment is missing its balance transaction.
      let(:platform_balance_transaction) do
        Stripe::BalanceTransaction.construct_from(
          id: "txn_test_1608", currency: "usd", amount: 93, net: 63, status: "available",
          fee_details: [{ type: "stripe_fee", currency: "usd", amount: 30 }]
        )
      end

      let(:mock_charge) do
        Stripe::Charge.construct_from(
          id: "ch_test_1608",
          status: "succeeded",
          refunded: false,
          dispute: nil,
          amount: 93,
          currency: "usd",
          destination: "acct_test_1608",
          transfer: "tr_test_1608",
          transfer_data: { destination: "acct_test_1608", amount: 1 },
          transfer_group: "CH-85441166",
          balance_transaction: platform_balance_transaction,
          application_fee: nil,
          payment_method: "pm_test_1608",
          payment_method_details: nil,
          outcome: nil
        )
      end

      before do
        allow(Stripe::Charge).to receive(:retrieve).with(hash_including(id: "ch_test_1608")).and_return(mock_charge)
        allow(Stripe::Charge).to receive(:retrieve).with(hash_including(id: "py_test_1608"), anything)
          .and_return(Stripe::Charge.construct_from(id: "py_test_1608", status: "succeeded", captured: true,
                                                    currency: "usd", amount: 1, balance_transaction: nil,
                                                    created: 48.hours.ago.to_i,
                                                    refunds: Stripe::ListObject.construct_from(object: "list", data: []),
                                                    application_fee: nil))
        allow(Stripe::Transfer).to receive(:retrieve)
          .and_return(Stripe::Transfer.construct_from(id: "tr_test_1608", amount: 1, currency: "usd",
                                                      destination: "acct_test_1608", destination_payment: "py_test_1608"))
        allow(subject).to receive(:merchant_account_for_transfer_group).with("CH-85441166").and_return(merchant_account)
      end

      it "passes the destination payment and the account's currency through to StripeCharge" do
        expect(StripeCharge).to receive(:new)
          .with(mock_charge, platform_balance_transaction, nil, nil, anything,
                hash_including(merchant_account_currency: Currency::EUR))
          .and_call_original

        subject.get_charge("ch_test_1608")
      end

      it "builds merchant account amounts of zero in the account's own currency" do
        flow_of_funds = subject.get_charge("ch_test_1608").flow_of_funds

        expect(flow_of_funds).to be_present
        expect(flow_of_funds.merchant_account_gross_amount.currency).to eq(Currency::EUR)
        expect(flow_of_funds.merchant_account_gross_amount.cents).to eq(0)
      end

      # The reversal must be told the same thing, or the refund debits a different Balance row
      # than the credit it reverses.
      describe "and the charge is later refunded" do
        let(:stripe_refund) do
          Stripe::Refund.construct_from(id: "re_test_1608", charge: "ch_test_1608",
                                        currency: "usd", amount: 93,
                                        balance_transaction: Stripe::BalanceTransaction.construct_from(
                                          id: "txn_test_1608r", currency: "usd", amount: -93
                                        ))
        end

        before do
          allow(Stripe::Refund).to receive(:retrieve).with(hash_including(id: "re_test_1608")).and_return(stripe_refund)
        end

        it "reverses to zero in the account's own currency" do
          flow_of_funds = subject.get_refund("re_test_1608").flow_of_funds

          expect(flow_of_funds.merchant_account_gross_amount.currency).to eq(Currency::EUR)
          expect(flow_of_funds.merchant_account_gross_amount.cents).to eq(0)
          expect(flow_of_funds.merchant_account_net_amount.currency).to eq(Currency::EUR)
          expect(flow_of_funds.merchant_account_net_amount.cents).to eq(0)
        end
      end
    end
  end

  describe "#search_charge" do
    it "returns a Stripe::Charge object with details of the charge attached to the given purchase" do
      allow_any_instance_of(Purchase).to receive(:id).and_return(115787) # Charge with no destination connect account

      charge = subject.search_charge(purchase: create(:purchase))

      expect(charge).to be_a(Stripe::Charge)
      expect(charge.id).to eq("ch_0IvAB29e1RjUNIyY1hyx6deT")
      expect(charge.status).to eq("succeeded")

      allow_any_instance_of(Purchase).to receive(:id).and_return(115780) # Charge with a destination connect account

      charge = subject.search_charge(purchase: create(:purchase))

      expect(charge).to be_a(Stripe::Charge)
      expect(charge.id).to eq("ch_0Iv6ZR9e1RjUNIyYVBMK1ueH")
      expect(charge.status).to eq("succeeded")

      # Charge where transfer_group does not match but metadata matches
      allow_any_instance_of(Purchase).to receive(:id).and_return(1234567890)
      allow_any_instance_of(Purchase).to receive(:external_id).and_return("6RNPNSondrJ8t9SqSjxTjw==")

      charge = subject.search_charge(purchase: create(:purchase, created_at: Time.zone.at(1621973384)))

      expect(charge).to be_a(Stripe::Charge)
      expect(charge.id).to eq("ch_0Iv6ZR9e1RjUNIyYVBMK1ueH")
      expect(charge.status).to eq("succeeded")
    end

    it "returns a Stripe::Charge object for the given Stripe Connect purchase" do
      merchant_account = create(:merchant_account_stripe_connect, charge_processor_merchant_id: "acct_1SOb0DEwFhlcVS6d", currency: "usd")

      allow_any_instance_of(Purchase).to receive(:id).and_return(88) # Charge on a Stripe Connect account

      charge = subject.search_charge(purchase: create(:purchase, link: create(:product, user: merchant_account.user), merchant_account:))

      expect(charge).to be_a(Stripe::Charge)
      expect(charge.id).to eq("ch_3Mf0bBKQKir5qdfM1FZ0agOH")
      expect(charge.status).to eq("succeeded")
    end

    it "returns nil if no stripe charge is found for the given purchase" do
      allow_any_instance_of(Purchase).to receive(:id).and_return(1234567890)

      expect(subject.search_charge(purchase: create(:purchase, created_at: Time.zone.at(1621973384)))).to be(nil)
    end
  end

  describe "#fight_chargeback" do
    let(:disputed_purchase) do
      create(
        :disputed_purchase,
        full_name: "John Example",
        street_address: "123 Sample St",
        city: "San Francisco",
        state: "CA",
        country: "United States",
        zip_code: "12343",
        ip_state: "California",
        ip_country: "United States",
        credit_card_zipcode: "1234",
        link: create(:physical_product),
        url_redirect: create(:url_redirect)
      )
    end
    let(:purchase_product_url) do
      Rails.application.routes.url_helpers.purchase_product_url(
        disputed_purchase.external_id,
        host: DOMAIN,
        protocol: PROTOCOL,
        anchor: "refund-policy",
      )
    end

    let!(:shipment) do
      create(
        :shipment,
        carrier: "UPS",
        tracking_number: "123456",
        purchase: disputed_purchase,
        ship_state: "shipped",
        shipped_at: DateTime.parse("2023-02-10 14:55:32")
      )
    end

    before do
      dispute = create(:dispute_formalized, purchase: disputed_purchase)

      disputed_purchase.create_purchase_refund_policy!(
        title: ProductRefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS[30],
        max_refund_period_in_days: 30,
        fine_print: "This is the fine print."
      )

      disputed_purchase.events.create!(
        event_name: Event::NAME_PRODUCT_REFUND_POLICY_FINE_PRINT_VIEW,
        link_id: disputed_purchase.link_id,
        browser_guid: disputed_purchase.browser_guid,
        created_at: disputed_purchase.created_at - 1.second
      )

      sample_image = File.read(Rails.root.join("spec", "support", "fixtures", "test-small.jpg"))
      allow(DisputeEvidence::GenerateReceiptImageService).to(
        receive(:perform).with(disputed_purchase).and_return(sample_image)
      )

      allow(DisputeEvidence::GenerateRefundPolicyImageService).to(
        receive(:perform)
          .with(url: purchase_product_url, mobile_purchase: false, open_fine_print_modal: true, max_size_allowed: anything)
          .and_return(sample_image)
      )
      DisputeEvidence.create_from_dispute!(dispute)
    end

    let!(:stripe_charge) do
      create_stripe_charge(StripePaymentMethodHelper.success_charge_disputed.to_stripejs_payment_method_id,
                           amount: 10_00,
                           currency: "usd")
    end

    let(:charge_id) do
      stripe_charge.refresh
      while stripe_charge.dispute.nil?
        stripe_charge.refresh
      end
      stripe_charge.id
    end

    it "retrieves charge from stripe" do
      expect(Stripe::Charge).to receive(:retrieve).with(charge_id).and_call_original
      subject.fight_chargeback(charge_id, disputed_purchase.dispute.dispute_evidence)
    end

    it "calls update_dispute on the stripe charge with the evidence as a parameter" do
      stripe_charge.refresh
      dispute_evidence = disputed_purchase.dispute.dispute_evidence
      dispute_evidence.update!(
        reason_for_winning: "reason_for_winning text",
        cancellation_rebuttal: "cancellation_rebuttal text",
        refund_refusal_explanation: "refund_refusal_explanation text"
      )
      expect(Stripe::Charge).to receive(:retrieve).with(charge_id).and_call_original
      expected_uncategorized_text = [
        "The merchant should win the dispute because:\n#{dispute_evidence.reason_for_winning}",
        dispute_evidence.uncategorized_text
      ].join("\n\n")
      expect(Stripe::Dispute).to receive(:update).with(
        stripe_charge.dispute,
        hash_including(evidence: hash_including({
          billing_address: dispute_evidence.billing_address,
          customer_email_address: dispute_evidence.customer_email,
          customer_name: dispute_evidence.customer_name,
          customer_purchase_ip: dispute_evidence.customer_purchase_ip,
          product_description: dispute_evidence.product_description,
          service_date: dispute_evidence.purchased_at.to_fs(:formatted_date_full_month),
          shipping_address: dispute_evidence.shipping_address,
          shipping_carrier: dispute_evidence.shipping_carrier,
          shipping_date: dispute_evidence.shipped_at&.to_fs(:formatted_date_full_month),
          shipping_tracking_number: dispute_evidence.shipping_tracking_number,
          uncategorized_text: expected_uncategorized_text,
          access_activity_log: dispute_evidence.access_activity_log,
          refund_policy_disclosure: dispute_evidence.refund_policy_disclosure,
          cancellation_rebuttal: dispute_evidence.cancellation_rebuttal,
          refund_refusal_explanation: dispute_evidence.refund_refusal_explanation
        }.compact_blank)),
        hash_including(:idempotency_key)
      ).and_call_original
      subject.fight_chargeback(charge_id, disputed_purchase.dispute.dispute_evidence)
    end

    it "includes the receipt image's Stripe file id in the dispute evidence" do
      allow(Stripe::File).to receive(:create).and_return(double(id: "receipt_file"))
      stripe_charge.refresh
      expect(Stripe::Dispute).to receive(:update).with(
        stripe_charge.dispute,
        hash_including(evidence: hash_including({ receipt: "receipt_file" })),
        hash_including(:idempotency_key)
      )

      subject.fight_chargeback(charge_id, disputed_purchase.dispute.dispute_evidence)
    end

    it "includes the customer communication file's Stripe file id in the dispute evidence" do
      dispute_evidence = disputed_purchase.dispute.dispute_evidence
      dispute_evidence.customer_communication_file.attach(fixture_file_upload("smilie.png"))

      allow(Stripe::File).to receive(:create).and_return(double(id: "customer_communication_file"))
      stripe_charge.refresh
      expect(Stripe::Dispute).to receive(:update).with(
        stripe_charge.dispute,
        hash_including(evidence: hash_including({ customer_communication: "customer_communication_file" })),
        hash_including(:idempotency_key)
      )

      subject.fight_chargeback(charge_id, disputed_purchase.dispute.dispute_evidence)
    end

    context "when the associated product is not a membership" do
      it "includes the refund_policy's Stripe file id in the dispute evidence" do
        allow(Stripe::File).to receive(:create).and_return(double(id: "refund_policy_file"))
        stripe_charge.refresh
        expect(Stripe::Dispute).to receive(:update).with(
          stripe_charge.dispute,
          hash_including(evidence: hash_including({ refund_policy: "refund_policy_file" })),
          hash_including(:idempotency_key)
        )

        subject.fight_chargeback(charge_id, disputed_purchase.dispute.dispute_evidence)
      end
    end

    context "when the associated product is a membership" do
      # A membership never ships, so the shared shipment let can't build against it.
      let!(:shipment) { nil }
      let(:disputed_purchase) do
        create(
          :membership_purchase,
          price_cents: 100,
          url_redirect: create(:url_redirect),
          chargeable: build(:chargeable_success_charge_disputed),
          chargeback_date: Time.current
        )
      end

      it "includes the cancellation_policy's Stripe file id in the dispute evidence" do
        allow(Stripe::File).to receive(:create).and_return(double(id: "cancellation_policy_file"))
        stripe_charge.refresh
        expect(Stripe::Dispute).to receive(:update).with(
          stripe_charge.dispute,
          hash_including(evidence: hash_including({ cancellation_policy: "cancellation_policy_file" })),
          hash_including(:idempotency_key)
        )

        subject.fight_chargeback(charge_id, disputed_purchase.dispute.dispute_evidence)
      end
    end

    context "with seller statement fields left blank" do
      # Stripe treats an empty evidence string as "clear this field", which would wipe the refund
      # line it drafts on a dispute filed after a refund, so blanks must not reach the request.
      # A free purchase so the setup never charges: these assert the request body, not the charge.
      let(:disputed_purchase) do
        create(:free_purchase, link: create(:physical_product), full_name: "John Example",
                               street_address: "123 Sample St", city: "San Francisco", state: "CA",
                               country: "United States", zip_code: "12343")
      end
      let!(:stripe_charge) { nil }
      let(:charge_id) { "ch_blank_fields" }
      let(:dispute_evidence) { disputed_purchase.dispute.dispute_evidence }

      before do
        allow(Stripe::Charge).to receive(:retrieve).and_return(Stripe::Charge.construct_from(id: charge_id, dispute: "dp_blank_fields"))
        allow(Stripe::File).to receive(:create).and_return(double(id: "file_blank_fields"))
        stub_request(:post, "https://api.stripe.com/v1/disputes/dp_blank_fields")
          .to_return(status: 200, body: { id: "dp_blank_fields", object: "dispute" }.to_json)
      end

      def request_body
        subject.fight_chargeback(charge_id, dispute_evidence)
        body = nil
        expect(a_request(:post, "https://api.stripe.com/v1/disputes/dp_blank_fields").with { |req| body = req.body }).to have_been_made.once
        Rack::Utils.parse_nested_query(body)
      end

      it "does not send blank text fields, so they cannot clear what Stripe drafted" do
        # stripped_fields nilifies blanks on save, so write the raw empty strings past it.
        dispute_evidence.update_columns(reason_for_winning: "", cancellation_rebuttal: "", refund_refusal_explanation: "", uncategorized_text: "")

        body = request_body

        expect(body["evidence"]).not_to have_key("refund_refusal_explanation")
        expect(body["evidence"]).not_to have_key("cancellation_rebuttal")
        expect(body["evidence"].values).not_to include("")
        expect(body["evidence"]["product_description"]).to eq(dispute_evidence.product_description)
      end

      it "sends the text fields the seller filled in" do
        dispute_evidence.update!(cancellation_rebuttal: "Cancelled after delivery.", refund_refusal_explanation: "Refunded in full on Nov 6.")

        body = request_body

        expect(body["evidence"]["refund_refusal_explanation"]).to eq("Refunded in full on Nov 6.")
        expect(body["evidence"]["cancellation_rebuttal"]).to eq("Cancelled after delivery.")
      end

      it "leaves out the win headline when there is no reason for winning" do
        dispute_evidence.update!(reason_for_winning: "", uncategorized_text: "Device location: GA, United States")

        expect(request_body["evidence"]["uncategorized_text"]).to eq("Device location: GA, United States")
      end

      it "does not send uncategorized_text at all when it and the reason for winning are both blank" do
        dispute_evidence.update!(reason_for_winning: nil, uncategorized_text: nil)

        expect(request_body["evidence"]).not_to have_key("uncategorized_text")
      end

      it "keeps the win headline above the reason when there is one" do
        dispute_evidence.update!(reason_for_winning: "The buyer downloaded the file.", uncategorized_text: "Device location: GA, United States")

        expect(request_body["evidence"]["uncategorized_text"]).to eq(
          "The merchant should win the dispute because:\nThe buyer downloaded the file.\n\nDevice location: GA, United States"
        )
      end
    end
  end

  describe "#fight_chargeback with a Stripe Connect merchant account" do
    subject { described_class.new }

    let(:stripe_account_id) { "acct_1ConnectDispute" }
    let(:merchant_account) { double("MerchantAccount", is_a_stripe_connect_account?: true, charge_processor_merchant_id: stripe_account_id) }
    let(:dispute_evidence) do
      instance_double(
        DisputeEvidence,
        external_id: "de_connect",
        billing_address: nil,
        customer_email: "buyer@example.com",
        customer_name: "Buyer",
        customer_purchase_ip: "203.0.113.7",
        product_description: "Product description",
        receipt_image: nil,
        purchased_at: Time.current,
        shipping_address: nil,
        shipping_carrier: nil,
        shipped_at: nil,
        shipping_tracking_number: nil,
        reason_for_winning: "Access log shows the buyer downloaded the file",
        uncategorized_text: "Uncategorized",
        access_activity_log: "Downloaded 3 times",
        cancellation_policy_image: nil,
        cancellation_policy_disclosure: nil,
        refund_policy_image: nil,
        refund_policy_disclosure: nil,
        cancellation_rebuttal: nil,
        refund_refusal_explanation: nil,
        customer_communication_file: nil
      )
    end

    before do
      allow(Stripe::Charge).to receive(:retrieve).and_return(double(dispute: "dp_connect"))
      allow(Stripe::Dispute).to receive(:update).and_return(double(id: "dp_connect"))
      allow(subject).to receive(:create_dispute_evidence_stripe_file).and_return("file_connect")
    end

    it "reads the charge and submits the evidence on the connected account" do
      expect(subject).to receive(:create_dispute_evidence_stripe_file)
        .with(anything, request_options: { stripe_account: stripe_account_id })
        .at_least(:once)
        .and_return("file_connect")

      subject.fight_chargeback("ch_connect", dispute_evidence, merchant_account:)

      expect(Stripe::Charge).to have_received(:retrieve).with("ch_connect", { stripe_account: stripe_account_id })
      expect(Stripe::Dispute).to have_received(:update).with(
        "dp_connect",
        { evidence: hash_including(receipt: "file_connect") },
        hash_including(stripe_account: stripe_account_id, idempotency_key: kind_of(String))
      )
    end

    it "uploads the evidence file on the connected account" do
      allow(subject).to receive(:create_dispute_evidence_stripe_file).and_call_original
      blob = double(attached?: true, filename: double(to_s: "receipt.png"), download: "bytes", id: 1)
      expect(Stripe::File).to receive(:create)
        .with({ file: kind_of(Tempfile), purpose: described_class::STRIPE_FILE_PURPOSE_DISPUTE_EVIDENCE }, { stripe_account: stripe_account_id })
        .and_return(double(id: "file_connect"))

      expect(subject.send(:create_dispute_evidence_stripe_file, blob, request_options: { stripe_account: stripe_account_id })).to eq("file_connect")
    end

    it "keeps the platform-account submission unchanged" do
      subject.fight_chargeback("ch_platform", dispute_evidence)

      expect(Stripe::Charge).to have_received(:retrieve).with("ch_platform")
      expect(Stripe::Dispute).to have_received(:update).with(
        "dp_connect",
        { evidence: kind_of(Hash) },
        { idempotency_key: kind_of(String) }
      )
    end
  end

  describe "#create_dispute_evidence_stripe_file" do
    let(:dispute_evidence) { create(:dispute_evidence) }
    let(:attached) { dispute_evidence.receipt_image }
    let(:unattached) { create(:dispute_evidence).customer_communication_file }

    it "returns the Stripe::File id when the attachment downloads successfully" do
      expect(Stripe::File).to receive(:create).and_return(double(id: "file_abc"))
      expect(subject.send(:create_dispute_evidence_stripe_file, attached)).to eq("file_abc")
    end

    it "returns nil when no file is attached" do
      expect(Stripe::File).not_to receive(:create)
      expect(subject.send(:create_dispute_evidence_stripe_file, unattached)).to be_nil
    end

    it "returns nil and notifies when the underlying file is missing from storage" do
      allow(attached.blob).to receive(:download).and_raise(ActiveStorage::FileNotFoundError)
      expect(ErrorNotifier).to receive(:notify).with(/Dispute evidence file missing from storage/)
      expect(Stripe::File).not_to receive(:create)
      expect(subject.send(:create_dispute_evidence_stripe_file, attached)).to be_nil
    end
  end

  describe "#setup_future_charges!" do
    let(:merchant_account) { create(:merchant_account, user: nil, charge_processor_id: described_class.charge_processor_id, charge_processor_merchant_id: nil) }
    let(:stripe_card) { StripePaymentMethodHelper.success }
    let(:payment_method_id) { stripe_card.to_stripejs_payment_method_id }
    let(:customer_id) { stripe_card.to_stripejs_customer_id }
    let(:chargeable) { StripeChargeablePaymentMethod.new(payment_method_id, customer_id:, zip_code: "12345", product_permalink: "xx") }

    it "creates a setup intent" do
      expect(Stripe::SetupIntent).to receive(:create).with(hash_including(payment_method: payment_method_id, customer: customer_id)).and_call_original
      setup_intent = subject.setup_future_charges!(merchant_account, chargeable)

      expect(setup_intent).to be_a(StripeSetupIntent)
      expect(setup_intent.succeeded?).to eq(true)
      expect(setup_intent.requires_action?).to eq(false)
    end

    context "for a managed Stripe account" do
      let(:user) { create(:user) }
      let(:stripe_account) { create_verified_stripe_account(country: "US") }

      let(:merchant_account) do
        create(:merchant_account, user:, charge_processor_id: described_class.charge_processor_id, charge_processor_merchant_id: stripe_account.id)
      end

      it "creates a setup intent on behalf of a managed account" do
        expect(Stripe::SetupIntent).to receive(:create).with(hash_including(payment_method: payment_method_id, customer: customer_id)).and_call_original
        subject.setup_future_charges!(merchant_account, chargeable)
      end
    end

    context "for a card with SCA support" do
      let(:stripe_card) { StripePaymentMethodHelper.success_with_sca }

      it "creates a setup intent that requires action" do
        expect(Stripe::SetupIntent).to receive(:create).with(hash_including(payment_method: payment_method_id, customer: customer_id)).and_call_original
        setup_intent = subject.setup_future_charges!(merchant_account, chargeable)

        expect(setup_intent).to be_a(StripeSetupIntent)
        expect(setup_intent.succeeded?).to eq(false)
        expect(setup_intent.requires_action?).to eq(true)
      end
    end

    # https://support.stripe.com/questions/faqs-for-setup-intents-and-payment-intents-api-recurring-charges-from-indian-cardholders
    describe "Support for RBI regulations for Indian cards" do
      let(:manual_3ds_params) { { payment_method_options: { card: { request_three_d_secure: "any" } } } }

      context "for an Indian card with SCA support" do
        let(:stripe_card) { StripePaymentMethodHelper.build(token: "tok_in") } # https://stripe.com/docs/testing#international-cards

        it "ignores the default Radar rules and always requests 3DS" do
          expect(Stripe::SetupIntent).to receive(:create).with(hash_including(manual_3ds_params)).and_call_original
          setup_intent = subject.setup_future_charges!(merchant_account, chargeable)

          expect(setup_intent).to be_a(StripeSetupIntent)
          expect(setup_intent.succeeded?).to eq(false)
          expect(setup_intent.requires_action?).to eq(true)
        end

        it "creates a mandate if future off-session charges are required" do
          mandate_options = {
            payment_method_options: {
              card: {
                mandate_options: {
                  reference: StripeChargeProcessor::MANDATE_PREFIX + "UniqueMandateID",
                  amount_type: "maximum",
                  amount: 10_00,
                  currency: "usd",
                  start_date: Date.new(2023, 12, 25).to_time.to_i,
                  interval: "sporadic",
                  supported_types: ["india"]
                },
                request_three_d_secure: "any"
              }
            }
          }

          expect(Stripe::SetupIntent).to receive(:create).with(hash_including(mandate_options)).and_call_original
          setup_intent = subject.setup_future_charges!(merchant_account, chargeable, mandate_options:)

          expect(setup_intent).to be_a(StripeSetupIntent)
          expect(setup_intent.succeeded?).to eq(false)
          expect(setup_intent.requires_action?).to eq(true)
        end
      end

      context "for a non-Indian card" do
        context "with SCA support" do
          let(:stripe_card) { StripePaymentMethodHelper.success_with_sca }

          it "follows the default Radar rules and does not request 3DS manually" do
            expect(Stripe::SetupIntent).to receive(:create).with(hash_excluding(manual_3ds_params)).and_call_original
            setup_intent = subject.setup_future_charges!(merchant_account, chargeable)

            expect(setup_intent).to be_a(StripeSetupIntent)
            expect(setup_intent.succeeded?).to eq(false)
            expect(setup_intent.requires_action?).to eq(true)
          end
        end

        context "without SCA support" do
          let(:stripe_card) { StripePaymentMethodHelper.success }

          it "follows the default Radar rules and does not request 3DS manually" do
            expect(Stripe::SetupIntent).to receive(:create).with(hash_excluding(manual_3ds_params)).and_call_original
            setup_intent = subject.setup_future_charges!(merchant_account, chargeable)

            expect(setup_intent).to be_a(StripeSetupIntent)
            expect(setup_intent.succeeded?).to eq(true)
            expect(setup_intent.requires_action?).to eq(false)
          end
        end
      end
    end
  end

  describe "#create_payment_intent_or_charge!" do
    let(:merchant_account) { create(:merchant_account, user: nil, charge_processor_id: described_class.charge_processor_id, charge_processor_merchant_id: nil) }
    let(:payment_method_id) { StripePaymentMethodHelper.success.to_stripejs_payment_method_id }
    let(:chargeable) { StripeChargeablePaymentMethod.new(payment_method_id, zip_code: "12345", product_permalink: "xx") }

    it "creates payment intent" do
      expect(Stripe::PaymentIntent).to receive(:create).with(hash_including(payment_method: payment_method_id)).and_call_original
      subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description")
    end

    it "passes on the reference" do
      expect(Stripe::PaymentIntent).to receive(:create).with(hash_including(metadata: hash_including(purchase: "reference"))).and_call_original
      subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description")
    end

    it "passes on the description" do
      expect(Stripe::PaymentIntent).to receive(:create).with(hash_including(description: "test description")).and_call_original
      subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description")
    end

    it "strips nested currency from mandate_options on the PaymentIntent.create payload" do
      stubbed_chargeable = instance_double(
        StripeChargeablePaymentMethod,
        requires_mandate?: false,
        stripe_charge_params: { customer: "cus_mandate_currency", payment_method: "pm_mandate_currency" }
      )
      payment_intent = Stripe::PaymentIntent.construct_from(
        id: "pi_mandate_currency_strip",
        status: StripeIntentStatus::PROCESSING,
        client_secret: "secret"
      )
      mandate_options = {
        payment_method_options: {
          card: {
            mandate_options: {
              amount: 1_00,
              currency: "inr",
              interval: "sporadic",
              amount_type: "maximum"
            }
          }
        }
      }

      expect(Stripe::PaymentIntent).to receive(:create) do |stripe_params|
        nested = stripe_params.dig(:payment_method_options, :card, :mandate_options)
        expect(nested).to include(amount: 1_00)
        expect(nested).not_to have_key(:currency)
        payment_intent
      end
      expect(payment_intent).not_to receive(:confirm)

      subject.create_payment_intent_or_charge!(
        merchant_account,
        stubbed_chargeable,
        1_00,
        30,
        "reference",
        "test description",
        off_session: false,
        mandate_options:
      )
    end

    context "when the India card's checkout mandate is not active yet" do
      let(:india_chargeable) do
        instance_double(
          StripeChargeablePaymentMethod,
          requires_mandate?: true,
          stripe_setup_intent_id: "seti_india",
          stripe_charge_params: { customer: "cus_india", payment_method: "pm_india" }
        )
      end
      let(:payment_intent) { Stripe::PaymentIntent.construct_from(id: "pi_india", status: StripeIntentStatus::PROCESSING, client_secret: "s") }

      before do
        allow(india_chargeable).to receive(:validated_stripe_mandate_id).and_return(nil)
        allow(Stripe::SetupIntent).to receive(:retrieve).with("seti_india").and_return(double(mandate: "mandate_india"))
      end

      def create_charge(**options)
        subject.create_payment_intent_or_charge!(merchant_account, india_chargeable, 1_00, 30, "reference", "desc", off_session: true, **options)
      end

      it "rejects a pending mandate before submitting the PaymentIntent" do
        allow(Stripe::Mandate).to receive(:retrieve).with("mandate_india").and_return(double(status: "pending"))
        expect(Stripe::PaymentIntent).not_to receive(:create)
        expect(ErrorNotifier).to receive(:notify).with(anything, hash_including(reference: "reference", mandate_id: "mandate_india"))

        expect { create_charge }.to raise_error(ChargeProcessorCardError) do |error|
          expect(error.error_code).to eq(PurchaseErrorCode::INDIA_CARD_MANDATE_PENDING)
          expect(error.message).to include("buy from one creator at a time")
        end
      end

      %w[active inactive].each do |status|
        it "submits the PaymentIntent with an #{status} mandate" do
          allow(Stripe::Mandate).to receive(:retrieve).with("mandate_india").and_return(double(status:))
          expect(Stripe::PaymentIntent).to receive(:create).with(hash_including(mandate: "mandate_india")).and_return(payment_intent)

          create_charge
        end
      end

      it "submits the PaymentIntent with the resolved mandate when the mandate lookup fails" do
        allow(Stripe::Mandate).to receive(:retrieve).with("mandate_india").and_raise(Stripe::APIConnectionError.new("timeout"))
        expect(ErrorNotifier).to receive(:notify).with(instance_of(ChargeProcessorUnavailableError), hash_including(mandate_id: "mandate_india"))
        expect(Stripe::PaymentIntent).to receive(:create).with(hash_including(mandate: "mandate_india")).and_return(payment_intent)

        create_charge
      end

      it "does not check the mandate of a saved-card rebill" do
        expect(Stripe::Mandate).not_to receive(:retrieve)
        expect(Stripe::PaymentIntent).to receive(:create).with(hash_including(mandate: "mandate_india")).and_return(payment_intent)

        create_charge(mandate_expected: true)
      end
    end

    context "with a saved UPI Autopay instrument" do
      let(:chargeable) do
        StripeChargeableUpi.new(
          merchant_account:,
          customer_id: "cus_upi_renewal",
          payment_method_id: "pm_upi_renewal",
          fingerprint: "pm_upi_renewal",
          stripe_payment_intent_id: "pi_upi_signup",
          stripe_account_id: nil,
          recurring_authorization_verified_at: Time.current,
          recurring_authorization_currency: Currency::INR,
          recurring_authorization_max_amount_cents: 150_000
        )
      end
      let(:payment_intent) do
        Stripe::PaymentIntent.construct_from(
          id: "pi_upi_renewal",
          status: StripeIntentStatus::PROCESSING,
          client_secret: "secret"
        )
      end

      it "submits an off-session INR UPI intent without a card mandate lookup" do
        expect(subject).not_to receive(:get_mandate_id_from_chargeable)
        expect(Stripe::PaymentIntent).to receive(:create).with(
          hash_including(
            amount: 100_000,
            currency: Currency::INR,
            customer: "cus_upi_renewal",
            payment_method: "pm_upi_renewal",
            payment_method_types: ["upi"],
            off_session: true,
            confirm: true
          )
        ).and_return(payment_intent)

        result = subject.create_payment_intent_or_charge!(
          merchant_account, chargeable, 10_00, 3_00, "reference", "test description",
          processor_amount_cents: 100_000,
          processor_currency: Currency::INR,
          processor_gumroad_amount_cents: 30_000,
          mandate_expected: true
        )

        expect(result).to be_a(StripeChargeIntent)
      end

      it "uses the UPI preview version when the INR renewal also carries an FX quote" do
        expect(Stripe::PaymentIntent).to receive(:create).with(
          hash_including(
            currency: Currency::INR,
            payment_method_types: ["upi"],
            fx_quote: "fxq_upi_renewal"
          ),
          hash_including(stripe_version: StripeFxQuote::API_VERSION)
        ).and_return(payment_intent)

        subject.create_payment_intent_or_charge!(
          merchant_account, chargeable, 10_00, 3_00, "reference", "test description",
          processor_amount_cents: 100_000,
          processor_currency: Currency::INR,
          processor_gumroad_amount_cents: 30_000,
          stripe_fx_quote_id: "fxq_upi_renewal"
        )
      end

      it "fails before Stripe instead of falling back to USD" do
        expect(ErrorNotifier).to receive(:notify).with(
          "UPI Autopay renewal rejected before Stripe submit",
          reason: a_string_including("charge currency")
        )
        expect(Stripe::PaymentIntent).not_to receive(:create)

        expect do
          subject.create_payment_intent_or_charge!(
            merchant_account, chargeable, 10_00, 3_00, "reference", "test description"
          )
        end.to raise_error(ChargeProcessorCardError) do |error|
          expect(error.error_code).to eq(PurchaseErrorCode::UPI_RECURRING_AUTHORIZATION_REQUIRED)
        end
      end

      it "fails before Stripe when the debit exceeds the registered maximum" do
        expect(ErrorNotifier).to receive(:notify).with(
          "UPI Autopay renewal rejected before Stripe submit",
          reason: a_string_including("exceeded stored maximum")
        )
        expect(Stripe::PaymentIntent).not_to receive(:create)

        expect do
          subject.create_payment_intent_or_charge!(
            merchant_account, chargeable, 10_00, 3_00, "reference", "test description",
            processor_amount_cents: 150_001,
            processor_currency: Currency::INR,
            processor_gumroad_amount_cents: 30_000
          )
        end.to raise_error(ChargeProcessorCardError) do |error|
          expect(error.error_code).to eq(PurchaseErrorCode::UPI_RECURRING_AUTHORIZATION_REQUIRED)
        end
      end
    end

    it "raises a quote-invalid error when Stripe rejects a drift-invalidated FX quote" do
      merchant_account = create(:merchant_account_stripe_connect, user: create(:user), charge_processor_merchant_id: "acct_presentment")
      quote_chargeable = instance_double(StripeChargeablePaymentMethod, stripe_charge_params: { payment_method: "pm_test" })

      expect(Stripe::PaymentIntent).to receive(:create).and_raise(
        Stripe::InvalidRequestError.new("The provided FX quote is no longer valid.", "fx_quote", code: "payment_intent_fx_quote_invalid")
      )

      expect do
        subject.create_payment_intent_or_charge!(
          merchant_account,
          quote_chargeable,
          10_00,
          3_00,
          "reference",
          "test description",
          off_session: false,
          processor_amount_cents: 12_50,
          processor_currency: Currency::CAD,
          processor_gumroad_amount_cents: 3_75,
          stripe_fx_quote_id: "fxq_test"
        )
      end.to raise_error(ChargeProcessorFxQuoteInvalidError)
    end

    it "uses buyer-presentment params for direct connected-account charges" do
      stripe_account_id = "acct_presentment"
      merchant_account = create(:merchant_account_stripe_connect, user: create(:user), charge_processor_merchant_id: stripe_account_id)
      payment_intent = Stripe::PaymentIntent.construct_from(
        id: "pi_presentment",
        status: StripeIntentStatus::PROCESSING,
        client_secret: "secret"
      )

      expect(Stripe::PaymentIntent).to receive(:create).with(
        hash_including(
          amount: 12_50,
          currency: Currency::CAD,
          application_fee_amount: 3_75,
          fx_quote: "fxq_test"
        ),
        {
          stripe_account: stripe_account_id,
          stripe_version: StripeFxQuote::API_VERSION,
          idempotency_key: "buyer-currency-charge-test-fxq_test",
        }
      ).and_return(payment_intent)
      expect(StripeChargeIntent).to receive(:new)
        .with(payment_intent:, merchant_account:)
        .and_call_original

      charge_intent = subject.create_payment_intent_or_charge!(
        merchant_account,
        chargeable,
        10_00,
        3_00,
        "reference",
        "test description",
        processor_amount_cents: 12_50,
        processor_currency: Currency::CAD,
        processor_gumroad_amount_cents: 3_75,
        stripe_fx_quote_id: "fxq_test",
        idempotency_key: "buyer-currency-charge-test-fxq_test"
      )

      expect(charge_intent).to be_a(StripeChargeIntent)
      expect(charge_intent.processing?).to eq(true)
    end

    it "allows a direct-charge payment intent when Gumroad's fee equals the whole total" do
      merchant_account = create(:merchant_account_stripe_connect, user: create(:user), charge_processor_merchant_id: "acct_presentment")
      payment_intent = Stripe::PaymentIntent.construct_from(
        id: "pi_direct_charge_zero_proceeds",
        status: StripeIntentStatus::PROCESSING,
        client_secret: "secret"
      )

      expect(Stripe::PaymentIntent).to receive(:create).with(
        hash_including(amount: 100, application_fee_amount: 100),
        { stripe_account: merchant_account.charge_processor_merchant_id }
      ).and_return(payment_intent)
      expect(ErrorNotifier).not_to receive(:notify)

      charge_intent = subject.create_payment_intent_or_charge!(merchant_account, chargeable, 100, 100, "reference", "test description")

      expect(charge_intent).to be_a(StripeChargeIntent)
      expect(charge_intent.processing?).to eq(true)
    end

    it "fails fast before creating a direct-charge payment intent when Gumroad's fee is greater than the total" do
      merchant_account = create(:merchant_account_stripe_connect, user: create(:user), charge_processor_merchant_id: "acct_presentment")

      expect(Stripe::PaymentIntent).not_to receive(:create)
      expect(ErrorNotifier).to receive(:notify).with(
        "Charge rejected before Stripe submit: seller proceeds would be non-positive",
        hash_including(reference: "reference", charge_amount_cents: 85, gumroad_amount_cents: 100, seller_amount_cents: -15)
      )

      expect do
        subject.create_payment_intent_or_charge!(merchant_account, chargeable, 85, 100, "reference", "test description")
      end.to raise_error(ChargeProcessorCardError) do |error|
        expect(error.error_code).to eq(PurchaseErrorCode::NET_NEGATIVE_SELLER_REVENUE)
      end
    end

    context "for a card without SCA support" do
      let(:payment_method_id) { StripePaymentMethodHelper.success.to_stripejs_payment_method_id }

      it "returns a successful StripeChargeIntent with a charge" do
        charge_intent = subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description")

        expect(charge_intent).to be_a(StripeChargeIntent)
        expect(charge_intent.succeeded?).to eq(true)
        expect(charge_intent.requires_action?).to eq(false)
        expect(charge_intent.charge).to be_a(StripeCharge)
      end
    end

    context "for a card with SCA support" do
      let(:payment_method_id) { StripePaymentMethodHelper.success_with_sca.to_stripejs_payment_method_id }

      context "when on-session" do
        it "returns a StripeChargeIntent that requires action" do
          charge_intent = subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description", off_session: false)

          expect(charge_intent).to be_a(StripeChargeIntent)
          expect(charge_intent.succeeded?).to eq(false)
          expect(charge_intent.requires_action?).to eq(true)
          expect(charge_intent.charge).to be_blank
        end
      end

      context "when off-session" do
        context "usage was prepared for card" do
          let(:payment_method_id) { StripePaymentMethodHelper.success_future_usage_set_up.to_stripejs_payment_method_id }

          it "returns a successful StripeChargeIntent" do
            charge_intent = subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description", off_session: true)

            expect(charge_intent).to be_a(StripeChargeIntent)
            expect(charge_intent.succeeded?).to eq(true)
            expect(charge_intent.requires_action?).to eq(false)
            expect(charge_intent.charge).to be_a(StripeCharge)
          end
        end

        context "usage was not prepared for card" do
          it "fails with ChargeProcessorCardError" do
            expect do
              subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description", off_session: true)
            end.to raise_error(ChargeProcessorCardError)
          end
        end
      end
    end

    describe "asking the buyer when the bank refuses a charge made without them" do
      let(:chargeable) do
        instance_double(
          StripeChargeablePaymentMethod,
          prepare!: true,
          country: "US",
          requires_mandate?: false,
          stripe_charge_params: { customer: "cus_1", payment_method: "pm_1" }
        )
      end
      let(:asking_intent) { Stripe::PaymentIntent.construct_from(id: "pi_1", status: "requires_action", client_secret: "pi_1_secret", next_action: { type: "use_stripe_sdk" }) }

      def stub_refusal(code)
        error = Stripe::CardError.new("Refused", nil, code:, json_body: { error: { code:, payment_intent: { id: "pi_1" } } })
        allow(Stripe::PaymentIntent).to receive(:create).and_raise(error)
      end

      def charge(account: merchant_account, **options)
        subject.create_payment_intent_or_charge!(account, chargeable, 1_00, 30, "reference", "test description", off_session: true, **options)
      end

      it "confirms the same intent with the buyer present" do
        stub_refusal("authentication_required")
        expect(Stripe::PaymentIntent).to receive(:confirm)
          .with("pi_1", { payment_method: "pm_1", off_session: false, setup_future_usage: "off_session" }, {}).and_return(asking_intent)

        charge_intent = charge(ask_buyer_when_bank_requires: true)

        expect(charge_intent.id).to eq("pi_1")
        expect(charge_intent.requires_action?).to eq(true)
        expect(charge_intent.client_secret).to eq("pi_1_secret")
      end

      it "confirms on the seller's own Stripe account for a direct charge" do
        account = create(:merchant_account_stripe_connect)
        stub_refusal("authentication_required")
        expect(Stripe::PaymentIntent).to receive(:confirm)
          .with("pi_1", { payment_method: "pm_1", off_session: false, setup_future_usage: "off_session" }, { stripe_account: account.charge_processor_merchant_id })
          .and_return(asking_intent)

        expect(charge(account:, ask_buyer_when_bank_requires: true).requires_action?).to eq(true)
      end

      it "keeps the intent when Stripe confirms but the charge lookup fails" do
        stub_refusal("authentication_required")
        intent = Stripe::PaymentIntent.construct_from(id: "pi_1", status: "succeeded", latest_charge: "ch_1")
        allow(Stripe::PaymentIntent).to receive(:confirm).and_return(intent)
        allow_any_instance_of(StripeChargeProcessor).to receive(:get_charge).and_raise(ChargeProcessorUnavailableError)

        result = charge(ask_buyer_when_bank_requires: true)

        expect(result.id).to eq("pi_1")
        expect(result).to be_a(StripeChargeIntent::Unconfirmed)
        expect(result).not_to be_succeeded
      end

      it "keeps the refusal when the buyer cannot be asked" do
        stub_refusal("authentication_required")
        expect(Stripe::PaymentIntent).not_to receive(:confirm)

        expect { charge }.to raise_error(ChargeProcessorCardError) { |error| expect(error.error_code).to eq("authentication_required") }
      end

      it "keeps a refusal for another reason" do
        stub_refusal("expired_card")
        expect(Stripe::PaymentIntent).not_to receive(:confirm)

        expect { charge(ask_buyer_when_bank_requires: true) }.to raise_error(ChargeProcessorCardError)
      end

      it "reports a refusal of the second confirmation" do
        stub_refusal("authentication_required")
        allow(Stripe::PaymentIntent).to receive(:confirm)
          .and_raise(Stripe::CardError.new("Declined", nil, code: "card_declined", json_body: { error: { code: "card_declined", decline_code: "do_not_honor" } }))

        expect { charge(ask_buyer_when_bank_requires: true) }
          .to raise_error(ChargeProcessorCardError) { |error| expect(error.error_code).to eq("card_declined_do_not_honor") }
      end
    end

    describe "3DS challenge on customer-present charges" do
      let(:chargeable) do
        instance_double(
          StripeChargeablePaymentMethod,
          prepare!: true,
          country: "US",
          requires_mandate?: false,
          stripe_charge_params: { payment_method: "pm_3ds" }
        )
      end

      # The flag is scoped per seller, and the merchant account a seller charges through has no user
      # when it is the shared Gumroad account, so the seller arrives as an argument on both paths.
      let(:flagged_seller) { create(:user) }

      after do
        Feature.deactivate(:card_3ds_challenge)
        Feature.deactivate_user(:card_3ds_challenge, flagged_seller)
      end

      def captured_intent_params(off_session:, seller: nil)
        params = nil
        allow(Stripe::PaymentIntent).to receive(:create) do |stripe_params, _options = {}|
          params = stripe_params
          raise "stop after capture"
        end

        expect do
          subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description", off_session:, seller:)
        end.to raise_error(RuntimeError, "stop after capture")
        params
      end

      it "requests authentication when the flag is on and the buyer is present" do
        Feature.activate(:card_3ds_challenge)

        params = captured_intent_params(off_session: false)

        expect(params.dig(:payment_method_options, :card, :request_three_d_secure)).to eq("any")
      end

      it "reads the flag off the seller, so a seller on the shared Gumroad merchant account still gets the request" do
        expect(merchant_account.user).to be_nil
        Feature.activate_user(:card_3ds_challenge, flagged_seller)

        params = captured_intent_params(off_session: false, seller: flagged_seller)

        expect(params.dig(:payment_method_options, :card, :request_three_d_secure)).to eq("any")
      end

      it "leaves a seller the flag is off for alone while another seller is on" do
        Feature.activate_user(:card_3ds_challenge, flagged_seller)

        params = captured_intent_params(off_session: false, seller: create(:user))

        expect(params.dig(:payment_method_options, :card)).to be_nil
      end

      it "reads the card-save request off the seller too" do
        Feature.activate_user(:card_3ds_challenge, flagged_seller)
        params = nil
        allow(Stripe::SetupIntent).to receive(:create) do |setup_params, _options = {}|
          params = setup_params
          raise "stop after capture"
        end

        expect do
          subject.setup_future_charges!(merchant_account, chargeable, seller: flagged_seller)
        end.to raise_error(RuntimeError, "stop after capture")

        expect(params.dig(:payment_method_options, :card, :request_three_d_secure)).to eq("any")
      end

      it "adds no authentication request on an off-session charge, where there is no buyer to authenticate" do
        Feature.activate(:card_3ds_challenge)

        params = captured_intent_params(off_session: true)

        expect(params.dig(:payment_method_options, :card)).to be_nil
      end

      it "leaves the decision to Stripe when the flag is off" do
        params = captured_intent_params(off_session: false)

        expect(params.dig(:payment_method_options, :card)).to be_nil
      end

      it "requests authentication at card save too, so a saved card is verified before it is ever charged off-session" do
        Feature.activate(:card_3ds_challenge)
        params = nil
        allow(Stripe::SetupIntent).to receive(:create) do |setup_params, _options = {}|
          params = setup_params
          raise "stop after capture"
        end

        expect do
          subject.setup_future_charges!(merchant_account, chargeable)
        end.to raise_error(RuntimeError, "stop after capture")

        expect(params.dig(:payment_method_options, :card, :request_three_d_secure)).to eq("any")
      end
    end


    # https://support.stripe.com/questions/faqs-for-setup-intents-and-payment-intents-api-recurring-charges-from-indian-cardholders
    describe "Support for RBI regulations for Indian cards" do
      before do
        chargeable.prepare!
      end

      let(:manual_3ds_params) { { payment_method_options: { card: { request_three_d_secure: "any" } } } }

      context "when off-session" do
        context "for an Indian card with SCA support" do
          let(:payment_method_id) { StripePaymentMethodHelper.build(token: "tok_in").to_stripejs_payment_method_id } # https://stripe.com/docs/testing#international-cards

          it "follows the default Radar rules and does not request 3DS manually" do
            expect(Stripe::PaymentIntent).to receive(:create).with(hash_excluding(manual_3ds_params)).and_call_original
            charge_intent = subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description", off_session: true)
            expect(charge_intent).to be_a(StripeChargeIntent)
          end

          context "when the saved card has a registered e-mandate" do
            it "references the mandate on the payment intent" do
              allow(subject).to receive(:get_mandate_id_from_chargeable).with(chargeable, merchant_account).and_return("mandate_123")
              allow(subject).to receive(:get_mandate).and_return(double(status: "active"))
              payment_intent = Stripe::PaymentIntent.construct_from(id: "pi_india_renewal", status: StripeIntentStatus::PROCESSING, client_secret: "secret")

              expect(Stripe::PaymentIntent).to receive(:create).with(hash_including(mandate: "mandate_123")).and_return(payment_intent)
              charge_intent = subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description", off_session: true)
              expect(charge_intent).to be_a(StripeChargeIntent)
            end

            it "uses new terms instead of an unvalidated saved-card mandate",
               vcr: { cassette_name: "StripeChargeProcessor/_create_payment_intent_or_charge_/Support_for_RBI_regulations_for_Indian_cards/when_off-session/for_an_Indian_card_with_SCA_support/when_the_saved_card_has_a_registered_e-mandate/does_not_send_new_terms_with_an_existing_mandate" } do
              saved_chargeable = instance_double(
                StripeChargeableCreditCard,
                validated_stripe_mandate_id: nil,
                requires_mandate?: true,
                stripe_charge_params: { customer: "cus_saved", payment_method: "pm_saved" }
              )
              expect(subject).not_to receive(:get_mandate_id_from_chargeable)
              payment_intent = Stripe::PaymentIntent.construct_from(id: "pi_india_renewal", status: StripeIntentStatus::PROCESSING, client_secret: "secret")
              mandate_options = { payment_method_options: { card: { mandate_options: { amount: 1_00 } } } }

              expect(Stripe::PaymentIntent).to receive(:create) do |stripe_params|
                expect(stripe_params).not_to have_key(:mandate)
                expect(stripe_params).to include(mandate_options)
                payment_intent
              end

              subject.create_payment_intent_or_charge!(
                merchant_account,
                saved_chargeable,
                1_00,
                30,
                "reference",
                "test description",
                off_session: true,
                mandate_options:
              )
            end

            it "reuses the mandate authenticated for the current checkout",
               vcr: { cassette_name: "StripeChargeProcessor/_create_payment_intent_or_charge_/Support_for_RBI_regulations_for_Indian_cards/when_off-session/for_an_Indian_card_with_SCA_support/when_the_saved_card_has_a_registered_e-mandate/references_the_mandate_on_the_payment_intent" } do
              allow(subject).to receive(:get_mandate_id_from_chargeable).with(chargeable, merchant_account).and_return("mandate_checkout")
              allow(subject).to receive(:get_mandate).and_return(double(status: "active"))
              payment_intent = Stripe::PaymentIntent.construct_from(id: "pi_india_checkout", status: StripeIntentStatus::PROCESSING, client_secret: "secret")
              mandate_options = { payment_method_options: { card: { mandate_options: { amount: 1_00 } } } }

              expect(Stripe::PaymentIntent).to receive(:create) do |stripe_params|
                expect(stripe_params[:mandate]).to eq("mandate_checkout")
                expect(stripe_params).not_to have_key(:payment_method_options)
                payment_intent
              end

              subject.create_payment_intent_or_charge!(
                merchant_account,
                chargeable,
                1_00,
                30,
                "reference",
                "test description",
                off_session: true,
                mandate_options:
              )
            end

            it "prefers the mandate validated for this subscription",
               vcr: { cassette_name: "StripeChargeProcessor/_create_payment_intent_or_charge_/Support_for_RBI_regulations_for_Indian_cards/when_off-session/for_an_Indian_card_with_SCA_support/when_the_saved_card_has_a_registered_e-mandate/references_the_mandate_on_the_payment_intent" } do
              chargeable.validated_stripe_mandate_id = "mandate_subscription"
              expect(subject).not_to receive(:get_mandate_id_from_chargeable)
              expect(Stripe::Mandate).not_to receive(:retrieve)
              payment_intent = Stripe::PaymentIntent.construct_from(id: "pi_india_renewal", status: StripeIntentStatus::PROCESSING, client_secret: "secret")
              mandate_options = { payment_method_options: { card: { mandate_options: { amount: 1_00 } } } }

              expect(Stripe::PaymentIntent).to receive(:create) do |stripe_params|
                expect(stripe_params[:mandate]).to eq("mandate_subscription")
                expect(stripe_params).not_to have_key(:payment_method_options)
                payment_intent
              end
              subject.create_payment_intent_or_charge!(
                merchant_account,
                chargeable,
                1_00,
                30,
                "reference",
                "test description",
                off_session: true,
                mandate_options:
              )
            end
          end

          context "when the saved card has no registered e-mandate" do
            before do
              allow(subject).to receive(:get_mandate_id_from_chargeable).with(chargeable, merchant_account).and_return(nil)
            end

            it "reports the missing mandate and still submits the charge when the fail-fast flag is off" do
              payment_intent = Stripe::PaymentIntent.construct_from(id: "pi_india_renewal", status: StripeIntentStatus::PROCESSING, client_secret: "secret")

              expect(ErrorNotifier).to receive(:notify).with(
                "Off-session charge on an Indian card has no e-mandate to reference",
                reference: "reference",
                fail_fast: false
              )
              expect(Stripe::PaymentIntent).to receive(:create).with(hash_excluding(:mandate)).and_return(payment_intent)

              charge_intent = subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description", off_session: true, mandate_expected: true)
              expect(charge_intent).to be_a(StripeChargeIntent)
            end

            it "fails fast without calling Stripe when the fail-fast flag is on" do
              Feature.activate(:fail_india_recurring_charge_without_mandate)

              expect(ErrorNotifier).to receive(:notify)
              expect(Stripe::PaymentIntent).not_to receive(:create)

              expect do
                subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description", off_session: true, mandate_expected: true)
              end.to raise_error(ChargeProcessorCardError) do |error|
                expect(error.error_code).to eq(PurchaseErrorCode::INDIA_CARD_MANDATE_MISSING)
              end
            ensure
              Feature.deactivate(:fail_india_recurring_charge_without_mandate)
            end

            it "does not report or fail fast when no mandate is expected, even with the flag on" do
              # First-time checkout charges (e.g. multi-seller carts) also run off-session but
              # are not rebills of a previously registered mandate — they must submit as-is.
              Feature.activate(:fail_india_recurring_charge_without_mandate)
              payment_intent = Stripe::PaymentIntent.construct_from(id: "pi_india_checkout", status: StripeIntentStatus::PROCESSING, client_secret: "secret")

              expect(ErrorNotifier).not_to receive(:notify)
              expect(Stripe::PaymentIntent).to receive(:create).with(hash_excluding(:mandate)).and_return(payment_intent)

              charge_intent = subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description", off_session: true)
              expect(charge_intent).to be_a(StripeChargeIntent)
            ensure
              Feature.deactivate(:fail_india_recurring_charge_without_mandate)
            end
          end
        end

        context "for a non-Indian card with SCA support" do
          let(:payment_method_id) { StripePaymentMethodHelper.success_future_usage_set_up.to_stripejs_payment_method_id }

          it "follows the default Radar rules and does not request 3DS manually" do
            expect(Stripe::PaymentIntent).to receive(:create).with(hash_excluding(manual_3ds_params)).and_call_original
            charge_intent = subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description", off_session: true)
            expect(charge_intent).to be_a(StripeChargeIntent)
          end
        end
      end

      context "when on-session" do
        context "when NOT setting up future usage" do
          context "for an Indian card with SCA support" do
            let(:payment_method_id) { StripePaymentMethodHelper.build(token: "tok_in").to_stripejs_payment_method_id } # https://stripe.com/docs/testing#international-cards

            it "follows the default Radar rules and does not request 3DS manually" do
              expect(Stripe::PaymentIntent).to receive(:create).with(hash_excluding(manual_3ds_params)).and_call_original
              charge_intent = subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description", off_session: false)
              expect(charge_intent).to be_a(StripeChargeIntent)
            end
          end

          context "for a non-Indian card with SCA support" do
            let(:payment_method_id) { StripePaymentMethodHelper.success_future_usage_set_up.to_stripejs_payment_method_id }

            it "follows the default Radar rules and does not request 3DS manually" do
              expect(Stripe::PaymentIntent).to receive(:create).with(hash_excluding(manual_3ds_params)).and_call_original
              charge_intent = subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description", off_session: false)
              expect(charge_intent).to be_a(StripeChargeIntent)
            end
          end
        end

        context "when setting up future usage" do
          context "for an Indian card with SCA support" do
            let(:payment_method_id) { StripePaymentMethodHelper.build(token: "tok_in").to_stripejs_payment_method_id } # https://stripe.com/docs/testing#international-cards

            it "ignores the default Radar rules and always requests 3DS" do
              expect(Stripe::PaymentIntent).to receive(:create).with(hash_including(manual_3ds_params)).and_call_original
              charge_intent = subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description", off_session: false, setup_future_charges: true)
              expect(charge_intent).to be_a(StripeChargeIntent)
            end
          end

          context "for a non-Indian card with SCA support" do
            let(:payment_method_id) { StripePaymentMethodHelper.success_future_usage_set_up.to_stripejs_payment_method_id }

            it "follows the default Radar rules and does not request 3DS manually" do
              expect(Stripe::PaymentIntent).to receive(:create).with(hash_excluding(manual_3ds_params)).and_call_original
              charge_intent = subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description", off_session: false, setup_future_charges: true)
              expect(charge_intent).to be_a(StripeChargeIntent)
            end
          end
        end
      end
    end

    describe "if a reusable token has been requested already" do
      let(:reusable_token) { chargeable.reusable_token!(nil) }

      it "charges the persistable token (stripe customer)" do
        expect(Stripe::PaymentIntent).to receive(:create).with(hash_including(customer: reusable_token)).and_call_original
        subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description", off_session: false)
      end
    end

    it "does not set a destination since it's on our stripe account" do
      expect(Stripe::PaymentIntent).to receive(:create).with(hash_not_including(destination: anything)).and_call_original
      subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 0_30, "reference", "test description")
    end

    describe "on the merchant account mirroring a Stripe managed account" do
      let(:user) { create(:user) }
      let(:stripe_account) { create_verified_stripe_account(country: "US") }

      let(:merchant_account) do
        create(:merchant_account, user:, charge_processor_id: described_class.charge_processor_id, charge_processor_merchant_id: stripe_account.id)
      end

      it "creates payment intent" do
        expect(Stripe::PaymentIntent).to receive(:create).with(hash_including(payment_method: payment_method_id)).and_call_original
        subject.create_payment_intent_or_charge!(merchant_account, chargeable, 100, 30, "reference", "test description")
      end

      describe "if a reusable token has been requested already" do
        let(:reusable_token) { chargeable.reusable_token!(nil) }

        it "charges the persistable token (stripe customer)" do
          expect(Stripe::PaymentIntent).to receive(:create).with(hash_including(customer: reusable_token)).and_call_original
          subject.create_payment_intent_or_charge!(merchant_account, chargeable, 100, 30, "reference", "test description", off_session: false)
        end
      end

      it "sets a stripe_account for the managed account" do
        expect(Stripe::PaymentIntent).to receive(:create).with(hash_including(transfer_data: { destination: stripe_account.id, amount: 70 })).and_call_original
        subject.create_payment_intent_or_charge!(merchant_account, chargeable, 100, 30, "reference", "test description")
      end

      it "sets the application fee to gumroad's portion of the transaction" do
        expect(Stripe::PaymentIntent).to receive(:create).with(hash_including(transfer_data: { destination: stripe_account.id, amount: 70 })).and_call_original
        subject.create_payment_intent_or_charge!(merchant_account, chargeable, 100, 30, "reference", "test description")
      end

      describe "when the total is so small that gumroad's fee leaves the seller nothing" do
        # Stripe rejects transfer_data[amount] below 1 with `parameter_invalid_integer` before
        # the card attaches, so we fail these ourselves with a clear buyer-facing error.
        it "fails fast with net_negative_seller_revenue when the seller transfer would be negative" do
          expect(Stripe::PaymentIntent).not_to receive(:create)
          expect(ErrorNotifier).to receive(:notify).with(
            "Charge rejected before Stripe submit: seller proceeds would be non-positive",
            hash_including(reference: "reference", charge_amount_cents: 85, gumroad_amount_cents: 100, seller_amount_cents: -15)
          )

          expect do
            subject.create_payment_intent_or_charge!(merchant_account, chargeable, 85, 100, "reference", "test description")
          end.to raise_error(ChargeProcessorCardError) do |error|
            expect(error.error_code).to eq(PurchaseErrorCode::NET_NEGATIVE_SELLER_REVENUE)
          end
        end

        it "fails fast when the seller transfer would be exactly zero" do
          expect(Stripe::PaymentIntent).not_to receive(:create)
          allow(ErrorNotifier).to receive(:notify)

          expect do
            subject.create_payment_intent_or_charge!(merchant_account, chargeable, 100, 100, "reference", "test description")
          end.to raise_error(ChargeProcessorCardError) do |error|
            expect(error.error_code).to eq(PurchaseErrorCode::NET_NEGATIVE_SELLER_REVENUE)
          end
        end

        it "applies the guard to buyer-presentment processor amounts, not the USD canonical amounts" do
          expect(Stripe::PaymentIntent).not_to receive(:create)
          allow(ErrorNotifier).to receive(:notify)

          expect do
            subject.create_payment_intent_or_charge!(
              merchant_account, chargeable, 10_00, 3_00, "reference", "test description",
              processor_amount_cents: 85, processor_currency: Currency::GBP, processor_gumroad_amount_cents: 100
            )
          end.to raise_error(ChargeProcessorCardError) do |error|
            expect(error.error_code).to eq(PurchaseErrorCode::NET_NEGATIVE_SELLER_REVENUE)
          end
        end
      end

      describe "if the charge_processor_merchant_id isn't set for some reason" do
        describe "nil" do
          before do
            merchant_account.charge_processor_merchant_id = nil
          end

          it "raises an error" do
            expect do
              subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 0_30, "reference", "test description")
            end.to raise_error("Merchant Account #{merchant_account.external_id} assigned to user #{merchant_account.user.external_id} but has no Charge Processor Merchant ID.")
          end
        end

        describe "empty string" do
          before do
            merchant_account.charge_processor_merchant_id = ""
          end

          it "raises an error" do
            expect do
              subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 0_30, "reference", "test description")
            end.to raise_error("Merchant Account #{merchant_account.external_id} assigned to user #{merchant_account.user.external_id} but has no Charge Processor Merchant ID.")
          end
        end
      end
    end

    describe "card error" do
      describe "card declined" do
        let(:payment_method_id) { StripePaymentMethodHelper.decline.to_stripejs_payment_method_id }

        it "raises an error" do
          expect { subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description") }.to raise_error(ChargeProcessorCardError)
        end

        it "raises an error containing card_declined error code" do
          subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description")
        rescue ChargeProcessorCardError => e
          expect(e.error_code).to eq("card_declined_generic_decline")
        end

        it "raises an error containing the charge id" do
          subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description")
        rescue ChargeProcessorCardError => e
          expect(e.charge_id).to start_with("ch_")
        end
      end

      describe "incorrect cvc" do
        let(:payment_method_id) { StripePaymentMethodHelper.decline_cvc_check_fails.to_stripejs_payment_method_id }

        it "raises an error" do
          expect { subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description") }.to raise_error(ChargeProcessorCardError)
        end

        it "raises an error containing incorrect_cvc error code" do
          subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description")
        rescue ChargeProcessorCardError => e
          expect(e.error_code).to eq("incorrect_cvc")
        end

        it "raises an error containing the charge id" do
          subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description")
        rescue ChargeProcessorCardError => e
          expect(e.charge_id).to start_with("ch_")
        end
      end

      describe "card declined due to Stripe expecting it's fraudulent" do
        let(:payment_method_id) { StripePaymentMethodHelper.decline_fraudulent.to_stripejs_payment_method_id }

        it "raises an error" do
          expect { subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description") }.to raise_error(ChargeProcessorCardError)
        end

        it "raises an error containing card_declined error code" do
          subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description")
        rescue ChargeProcessorCardError => e
          expect(e.error_code).to eq("card_declined_fraudulent")
        end

        it "raises an error containing the charge id" do
          subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "test description")
        rescue ChargeProcessorCardError => e
          expect(e.charge_id).to start_with("ch_")
        end
      end
    end

    describe "statement description provided" do
      it "is sent if the statement description is provided" do
        expect(Stripe::PaymentIntent).to receive(:create).with(hash_including(statement_descriptor_suffix: "Josiah Carberr")).and_call_original
        subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "the description", statement_description: "Josiah Carberr")
      end

      it "allows dot and slashes but limit to 22 chars" do
        expect(Stripe::PaymentIntent).to receive(:create).with(hash_including(statement_descriptor_suffix: "GUM.CO/CC Josiah Carbe")).and_call_original
        subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "the description", statement_description: "GUM.CO/CC Josiah Carberr")
      end

      it "sanitizes the statement description" do
        expect(Stripe::PaymentIntent).to receive(:create).with(hash_including(statement_descriptor_suffix: "Josiah Carberry")).and_call_original
        subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "the description", statement_description: "Josiah!@日本語 Carberry")
      end

      it "is not sent if the statement description is blank" do
        expect(Stripe::PaymentIntent).to receive(:create).with(hash_not_including(:statement_descriptor_suffix)).and_call_original
        subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "the description", statement_description: "")
      end

      it "is not sent if the statement description is nil" do
        expect(Stripe::PaymentIntent).to receive(:create).with(hash_not_including(:statement_descriptor_suffix)).and_call_original
        subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "the description", statement_description: nil)
      end

      it "is not sent if the statement description is not provided" do
        expect(Stripe::PaymentIntent).to receive(:create).with(hash_not_including(:statement_descriptor_suffix)).and_call_original
        subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "the description")
      end

      it "is not sent if the statement description only has invalid characters" do
        expect(Stripe::PaymentIntent).to receive(:create).with(hash_not_including(:statement_descriptor_suffix)).and_call_original
        subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "the description", statement_description: "日本語日本語")
      end

      it "is not sent if the statement description only has invalid characters with whitespace" do
        expect(Stripe::PaymentIntent).to receive(:create).with(hash_not_including(:statement_descriptor_suffix)).and_call_original
        subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "the description", statement_description: "日本語 日本語")
      end
    end
  end

  describe "#get_charge_intent" do
    let(:merchant_account) { create(:merchant_account, user: nil, charge_processor_id: described_class.charge_processor_id, charge_processor_merchant_id: nil) }
    let(:payment_method_id) { StripePaymentMethodHelper.success.to_stripejs_payment_method_id }
    let(:chargeable) { StripeChargeablePaymentMethod.new(payment_method_id, zip_code: "12345", product_permalink: "xx") }
    let(:charge_intent_id) { subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "the description").id }

    it "returns a ChargeIntent object" do
      charge_intent = subject.get_charge_intent(charge_intent_id, merchant_account:)

      expect(charge_intent).to be_kind_of(ChargeIntent)
      expect(charge_intent.id).to eq(charge_intent_id)
    end

    context "when a blank charge intent ID is passed" do
      it "raises an error" do
        expect do
          subject.get_charge_intent(nil, merchant_account:)
        end.to raise_error ChargeProcessorInvalidRequestError
      end
    end

    context "when non-existing charge intent ID is passed" do
      it "raises an error" do
        expect do
          subject.get_charge_intent("does not exist", merchant_account:)
        end.to raise_error ChargeProcessorInvalidRequestError
      end
    end
  end

  describe "#get_setup_intent" do
    let(:merchant_account) { create(:merchant_account, user: nil, charge_processor_id: described_class.charge_processor_id, charge_processor_merchant_id: nil) }
    let(:payment_method_id) { StripePaymentMethodHelper.success.to_stripejs_payment_method_id }
    let(:chargeable) { StripeChargeablePaymentMethod.new(payment_method_id, zip_code: "12345", product_permalink: "xx") }
    let(:setup_intent_id) { subject.setup_future_charges!(merchant_account, chargeable).id }

    it "returns a SetupIntent object" do
      setup_intent = subject.get_setup_intent(setup_intent_id, merchant_account:)

      expect(setup_intent).to be_kind_of(SetupIntent)
      expect(setup_intent.id).to eq(setup_intent_id)
    end

    context "when a blank setup intent ID is passed" do
      it "raises an error" do
        expect do
          subject.get_setup_intent(nil, merchant_account:)
        end.to raise_error ChargeProcessorInvalidRequestError
      end
    end

    context "when non-existing setup intent ID is passed" do
      it "raises an error" do
        expect do
          subject.get_setup_intent("does not exist", merchant_account:)
        end.to raise_error ChargeProcessorInvalidRequestError
      end
    end
  end

  describe "#confirm_payment_intent!" do
    let(:merchant_account) { create(:merchant_account, user: nil, charge_processor_id: described_class.charge_processor_id, charge_processor_merchant_id: nil) }
    let(:chargeable) { StripeChargeablePaymentMethod.new(payment_method_id, zip_code: "12345", product_permalink: "xx") }
    let(:charge_intent_id) { subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "the description").id }

    context "when SCA was not performed" do
      let(:payment_method_id) { StripePaymentMethodHelper.success_with_sca.to_stripejs_payment_method_id }

      it "fails with ChargeProcessorCardError" do
        expect do
          subject.confirm_payment_intent!(merchant_account, charge_intent_id)
        end.to raise_error(ChargeProcessorCardError)
      end
    end

    context "when SCA was performed" do
      let(:payment_method_id) { StripePaymentMethodHelper.success_sca_not_required.to_stripejs_payment_method_id }
      let(:charge_intent_id) do
        charge_intent = Stripe::PaymentIntent.create(
          payment_method: payment_method_id,
          amount: 1_00,
          currency: "usd",
          payment_method_types: ["card"],
        )
        charge_intent.id
      end

      it "confirms the payment intent" do
        charge_intent = subject.confirm_payment_intent!(merchant_account, charge_intent_id)

        expect(charge_intent).to be_a(StripeChargeIntent)
        expect(charge_intent.succeeded?).to eq(true)
        expect(charge_intent.charge).to be_a(StripeCharge)
      end
    end
  end

  describe "#cancel_payment_intent!" do
    let(:merchant_account) { create(:merchant_account, user: nil, charge_processor_id: described_class.charge_processor_id, charge_processor_merchant_id: nil) }
    let(:chargeable) { StripeChargeablePaymentMethod.new(payment_method_id, zip_code: "12345", product_permalink: "xx") }
    let(:charge_intent_id) { subject.create_payment_intent_or_charge!(merchant_account, chargeable, 1_00, 30, "reference", "the description", off_session: false).id }

    context "when intent is pending SCA" do
      let(:payment_method_id) { StripePaymentMethodHelper.success_with_sca.to_stripejs_payment_method_id }

      it "cancels intent" do
        subject.cancel_payment_intent!(merchant_account, charge_intent_id)

        stripe_payment_intent = Stripe::PaymentIntent.retrieve(charge_intent_id)
        expect(stripe_payment_intent.status).to eq("canceled")
      end
    end

    context "when intent has already succeeded" do
      let(:payment_method_id) { StripePaymentMethodHelper.success.to_stripejs_payment_method_id }

      it "fails with ChargeProcessorError" do
        expect { subject.cancel_payment_intent!(merchant_account, charge_intent_id) }.to raise_error(ChargeProcessorError)
      end
    end
  end

  describe "#cancel_setup_intent!" do
    let(:merchant_account) { create(:merchant_account, user: nil, charge_processor_id: described_class.charge_processor_id, charge_processor_merchant_id: nil) }
    let(:chargeable) { StripeChargeablePaymentMethod.new(payment_method_id, zip_code: "12345", product_permalink: "xx") }
    let(:setup_intent_id) { subject.setup_future_charges!(merchant_account, chargeable).id }

    context "when intent is pending SCA" do
      let(:payment_method_id) { StripePaymentMethodHelper.success_with_sca.to_stripejs_payment_method_id }

      it "cancels intent" do
        subject.cancel_setup_intent!(merchant_account, setup_intent_id)

        stripe_setup_intent = Stripe::SetupIntent.retrieve(setup_intent_id)
        expect(stripe_setup_intent.status).to eq("canceled")
      end
    end

    context "when intent has already succeeded" do
      let(:payment_method_id) { StripePaymentMethodHelper.success.to_stripejs_payment_method_id }

      it "fails with ChargeProcessorError" do
        expect do
          subject.cancel_setup_intent!(merchant_account, setup_intent_id)
        end.to raise_error(ChargeProcessorError, /You cannot cancel this SetupIntent because it has a status of succeeded./)
      end
    end
  end

  describe "#get_refund" do
    def stripe(**attrs)
      Stripe::StripeObject.construct_from(attrs)
    end

    it "pairs the destination refund when the seller charge has no fee refund" do
      fee = stripe(id: "fee_test", refunds: { object: "list", data: [stripe(id: "fr_new", amount: 30, balance_transaction: stripe(amount: -30, currency: "usd"))], has_more: false, url: "/v1/application_fees/fee_test/refunds" })
      refund = stripe(id: "re_old", charge: "ch_test", amount: 200, currency: "usd", transfer_reversal: "trr_old", balance_transaction: stripe(amount: -200, currency: "usd"))
      charge = stripe(id: "ch_test", destination: "acct_test", transfer: "tr_test", application_fee: fee, on_behalf_of: nil)
      transfer = stripe(id: "tr_test", destination: "acct_test", destination_payment: "py_test",
                        reversals: [stripe(id: "trr_old", destination_payment_refund: "pyr_old")])
      destination_new = stripe(id: "pyr_new", amount: 300, balance_transaction: stripe(amount: -300, currency: "usd"))
      destination_old = stripe(id: "pyr_old", amount: 200, balance_transaction: stripe(amount: -200, currency: "usd"))
      payment = stripe(id: "py_test", refunds: [destination_new, destination_old], application_fee: nil, balance_transaction: "txn_credit")
      allow(Stripe::Refund).to receive(:retrieve).with(id: "re_old", expand: %w[balance_transaction]).and_return(refund)
      allow(Stripe::Charge).to receive(:retrieve).with(id: "ch_test", expand: %w[balance_transaction application_fee.refunds.data.balance_transaction]).and_return(charge)
      allow(Stripe::Transfer).to receive(:retrieve).with(id: "tr_test").and_return(transfer)
      allow(Stripe::Charge).to receive(:retrieve).with({ id: "py_test", expand: %w[refunds.data.balance_transaction application_fee.refunds] }, { stripe_account: "acct_test" }).and_return(payment)

      result = StripeChargeProcessor.new.get_refund("re_old")

      expect(result.destination_payment_refund.id).to eq("pyr_old")
      expect(result.flow_of_funds.merchant_account_gross_amount.cents).to eq(-200)
      expect(result.flow_of_funds.merchant_account_net_amount.cents).to eq(-200)
      expect(result.flow_of_funds.gumroad_amount.cents).to eq(0)
    end

    it "keeps both legs on the newest refunds when both fee refunds are used" do
      fee = stripe(id: "fee_test", refunds: { object: "list", data: [
                     stripe(id: "fr_new", amount: 30, balance_transaction: stripe(amount: -30, currency: "usd")),
                     stripe(id: "fr_old", amount: 50, balance_transaction: stripe(amount: -50, currency: "usd"))
                   ], has_more: false, url: "/v1/application_fees/fee_test/refunds" })
      seller_fee = stripe(id: "fee_seller", refunds: { object: "list", data: [
                            stripe(id: "sfr_new", amount: 30, currency: "usd"),
                            stripe(id: "sfr_old", amount: 50, currency: "usd")
                          ], has_more: false, url: "/v1/application_fees/fee_seller/refunds" })
      refund = stripe(id: "re_old", charge: "ch_test", amount: 200, currency: "usd", transfer_reversal: "trr_old", balance_transaction: stripe(amount: -200, currency: "usd"))
      charge = stripe(id: "ch_test", destination: "acct_test", transfer: "tr_test", application_fee: fee, on_behalf_of: nil)
      transfer = stripe(id: "tr_test", destination: "acct_test", destination_payment: "py_test",
                        reversals: [stripe(id: "trr_old", destination_payment_refund: "pyr_old")])
      destination_new = stripe(id: "pyr_new", amount: 300, balance_transaction: stripe(amount: -300, currency: "usd"))
      destination_old = stripe(id: "pyr_old", amount: 200, balance_transaction: stripe(amount: -200, currency: "usd"))
      payment = stripe(id: "py_test", refunds: [destination_new, destination_old], application_fee: seller_fee, balance_transaction: "txn_credit")
      allow(Stripe::Refund).to receive(:retrieve).with(id: "re_old", expand: %w[balance_transaction]).and_return(refund)
      allow(Stripe::Charge).to receive(:retrieve).with(id: "ch_test", expand: %w[balance_transaction application_fee.refunds.data.balance_transaction]).and_return(charge)
      allow(Stripe::Transfer).to receive(:retrieve).with(id: "tr_test").and_return(transfer)
      allow(Stripe::Charge).to receive(:retrieve).with({ id: "py_test", expand: %w[refunds.data.balance_transaction application_fee.refunds] }, { stripe_account: "acct_test" }).and_return(payment)

      result = StripeChargeProcessor.new.get_refund("re_old")

      expect(result.destination_payment_refund.id).to eq("pyr_new")
      expect(result.flow_of_funds.gumroad_amount.cents).to eq(-30)
      expect(result.flow_of_funds.merchant_account_gross_amount.cents).to eq(-300)
      expect(result.flow_of_funds.merchant_account_net_amount.cents).to eq(-270)
    end

    [false, true].product([false, true]).each do |paginated, expanded|
      it "reads the exact older destination refund (paginated: #{paginated}, expanded: #{expanded})" do
        refund = stripe(id: "re_old", charge: "ch_test", amount: 200, currency: "usd", transfer_reversal: expanded ? stripe(id: "trr_old") : "trr_old", balance_transaction: stripe(amount: -200, currency: "usd"))
        charge = stripe(id: "ch_test", destination: "acct_test", transfer: "tr_test", application_fee: nil, on_behalf_of: nil)
        reversal = stripe(id: "trr_old", destination_payment_refund: expanded ? stripe(id: "pyr_old") : "pyr_old")
        transfer = stripe(id: "tr_test", destination: "acct_test", destination_payment: "py_test", reversals: paginated ? [] : [reversal])
        destination_old = stripe(id: "pyr_old", amount: 200, balance_transaction: stripe(amount: -200, currency: "usd"))
        destination_new = stripe(id: "pyr_new", amount: 300, balance_transaction: stripe(amount: -300, currency: "usd"))
        payment = stripe(id: "py_test", refunds: paginated ? [destination_new] : [destination_new, destination_old], application_fee: nil, balance_transaction: "txn_credit")
        allow(Stripe::Refund).to receive(:retrieve).with(id: "re_old", expand: %w[balance_transaction]).and_return(refund)
        allow(Stripe::Charge).to receive(:retrieve).with(id: "ch_test", expand: %w[balance_transaction application_fee.refunds.data.balance_transaction]).and_return(charge)
        allow(Stripe::Transfer).to receive(:retrieve).with(id: "tr_test").and_return(transfer)
        allow(Stripe::Charge).to receive(:retrieve).with({ id: "py_test", expand: %w[refunds.data.balance_transaction application_fee.refunds] }, { stripe_account: "acct_test" }).and_return(payment)
        if paginated
          expect(Stripe::Transfer).to receive(:retrieve_reversal).with("tr_test", "trr_old").and_return(reversal)
          expect(Stripe::Refund).to receive(:retrieve).with({ id: "pyr_old", expand: %w[balance_transaction] }, { stripe_account: "acct_test" }).and_return(destination_old)
        else
          expect(Stripe::Transfer).not_to receive(:retrieve_reversal)
        end
        result = StripeChargeProcessor.new.get_refund("re_old")
        expect(result.destination_payment_refund.id).to eq("pyr_old")
        expect(result.flow_of_funds.merchant_account_net_amount.cents).to eq(-200)
      end
    end
  end

  describe "#refund!" do
    let(:currency) { Currency::USD }
    let(:amount_cents) { 10_00 }
    let(:payment_method_id) { StripePaymentMethodHelper.success.to_stripejs_payment_method_id }
    let(:stripe_charge) { create_stripe_charge(payment_method_id, amount: amount_cents, currency:) }
    let(:charge_id) { stripe_charge.id }

    describe "full refund" do
      it "calls refund on the stripe charge without an amount" do
        expect(Stripe::Refund).to receive(:create).with({ charge: charge_id }).and_call_original
        subject.refund!(charge_id)
      end

      it "reports fraudulent refunds for live charges" do
        charge = Stripe::Charge.construct_from(id: "ch_live", livemode: true, destination: nil)
        refund = Stripe::Refund.construct_from(id: "re_live")
        allow(Stripe::Charge).to receive(:retrieve).with(charge.id).and_return(charge)
        allow(subject).to receive(:get_refund).with(refund.id, merchant_account: nil).and_return(refund)

        # Keep fraud reporting off the network even when VCR records new interactions.
        expect(Stripe::Refund).to receive(:create)
          .with({ charge: charge.id, reason: StripeChargeProcessor::REFUND_REASON_FRAUDULENT }).and_return(refund)

        expect(subject.refund!(charge.id, is_for_fraud: true)).to eq(refund)
      end

      it "omits the fraud reason for test charges" do
        charge = create_stripe_charge(payment_method_id, amount: amount_cents, currency:, confirm: true)

        expect(charge.livemode).to be(false)
        expect(Stripe::Refund).to receive(:create).with({ charge: charge.id }).and_call_original

        refund = subject.refund!(charge.id, is_for_fraud: true)
        expect(refund.refund.status).to eq("succeeded")
        expect(refund.refund.reason).to be_nil
      end

      describe "return value" do
        let(:charge_refund) { subject.refund!(charge_id) }

        it "returns a StripeChargeRefund" do
          expect(charge_refund).to be_a(StripeChargeRefund)
        end

        it "returns a StripeChargeRefund with a simple flow_of_funds" do
          expect(charge_refund.flow_of_funds.issued_amount.currency).to eq(Currency::USD)
          expect(charge_refund.flow_of_funds.issued_amount.cents).to eq(-amount_cents)
          expect(charge_refund.flow_of_funds.settled_amount.currency).to eq(Currency::USD)
          expect(charge_refund.flow_of_funds.settled_amount.cents).to eq(-amount_cents)
          expect(charge_refund.flow_of_funds.gumroad_amount.currency).to eq(Currency::USD)
          expect(charge_refund.flow_of_funds.gumroad_amount.cents).to eq(-amount_cents)
          expect(charge_refund.flow_of_funds.merchant_account_gross_amount).to be_nil
          expect(charge_refund.flow_of_funds.merchant_account_net_amount).to be_nil
        end
      end

      describe "stripe connect" do
        let(:destination_currency) { Currency::CAD }

        let(:application_fee) { 30 }

        let(:stripe_account) { create_verified_stripe_account(country: "CA", default_currency: destination_currency) }

        let(:stripe_charge) do
          create_stripe_charge(
            payment_method_id,
            amount: amount_cents,
            currency:,
            transfer_data: { destination: stripe_account },
            on_behalf_of: stripe_account,
            application_fee_amount: application_fee
          )
        end

        it "calls refund on the stripe charge with reverse transaction and refund fees" do
          expect(Stripe::Refund).to receive(:create).with({ charge: charge_id, reverse_transfer: true, refund_application_fee: true }).and_call_original
          subject.refund!(charge_id)
        end

        it "has refunded the application fee" do
          subject.refund!(charge_id)
          stripe_charge = Stripe::Charge.retrieve(id: charge_id, expand: %w[application_fee])
          expect(stripe_charge.application_fee.refunded).to eq(true)
        end

        it "has reversed the transfer" do
          subject.refund!(charge_id)
          stripe_charge = Stripe::Charge.retrieve(id: charge_id, expand: %w[transfer])
          expect(stripe_charge.transfer.reversed).to eq(true)
        end

        describe "return value" do
          let(:charge_refund) { subject.refund!(charge_id) }

          it "returns a StripeChargeRefund" do
            expect(charge_refund).to be_a(StripeChargeRefund)
          end

          it "returns a StripeChargeRefund with a flow_of_funds" do
            usd_to_cad = charge_refund.refund.balance_transaction.exchange_rate
            expect(charge_refund.flow_of_funds.issued_amount.currency).to eq(Currency::USD)
            expect(charge_refund.flow_of_funds.issued_amount.cents).to eq(-amount_cents)
            expect(charge_refund.flow_of_funds.settled_amount.currency).to eq(destination_currency)
            expect(charge_refund.flow_of_funds.settled_amount.cents).to be_within(1).of(-10_00 * usd_to_cad)
            expect(charge_refund.flow_of_funds.gumroad_amount.currency).to eq(Currency::USD)
            expect(charge_refund.flow_of_funds.gumroad_amount.cents).to eq(-application_fee)
            expect(charge_refund.flow_of_funds.merchant_account_gross_amount.currency).to eq(destination_currency)
            expect(charge_refund.flow_of_funds.merchant_account_net_amount.currency).to eq(destination_currency)

            charge = Stripe::Charge.retrieve(id: stripe_charge.id, expand: %w[application_fee balance_transaction])
            destination_transfer = Stripe::Transfer.retrieve(id: charge.transfer)
            stripe_destination_payment = Stripe::Charge.retrieve({ id: destination_transfer.destination_payment,
                                                                   expand: %w[refunds.data.balance_transaction application_fee.refunds] },
                                                                 { stripe_account: destination_transfer.destination })
            expect(charge_refund.flow_of_funds.merchant_account_gross_amount.cents).to eq(
              -stripe_destination_payment.refunds.first.amount
            )
            expect(charge_refund.flow_of_funds.merchant_account_net_amount.cents).to eq(
              -(stripe_destination_payment.refunds.first.amount - charge.application_fee.refunds.first.amount)
            )
          end
        end

        describe "without application fee" do
          let(:destination_currency) { Currency::CAD }

          let(:stripe_account) { create_verified_stripe_account(country: "CA", default_currency: destination_currency) }

          let(:stripe_charge) do
            create_stripe_charge(
              payment_method_id,
              amount: amount_cents,
              currency:,
              transfer_data: { destination: stripe_account },
              on_behalf_of: stripe_account
            )
          end

          it "calls refund! on the stripe charge with reverse transaction and refund fees" do
            expect(Stripe::Refund).to receive(:create).with({ charge: charge_id, reverse_transfer: true, refund_application_fee: true }).and_call_original
            subject.refund!(charge_id)
          end

          it "does not have an application fee" do
            subject.refund!(charge_id)
            stripe_charge = Stripe::Charge.retrieve(id: charge_id, expand: %w[application_fee])
            expect(stripe_charge.application_fee).to be(nil)
          end

          it "reverses the transfer" do
            subject.refund!(charge_id)
            stripe_charge = Stripe::Charge.retrieve(id: charge_id, expand: %w[transfer])
            expect(stripe_charge.transfer.reversed).to eq(true)
          end

          it "reads an earlier partial refund with its own destination refund after a later refund" do
            charge_id = create_stripe_charge(payment_method_id, amount: amount_cents, currency:, confirm: true,
                                                                transfer_data: { destination: stripe_account }, on_behalf_of: stripe_account).id
            first_refund = subject.refund!(charge_id, amount_cents: 3_00)
            subject.refund!(charge_id, amount_cents: 5_00)

            reread = subject.get_refund(first_refund.id)

            expect(reread.flow_of_funds.merchant_account_gross_amount.cents).to eq(first_refund.flow_of_funds.merchant_account_gross_amount.cents)
            expect(reread.flow_of_funds.merchant_account_net_amount.cents).to eq(first_refund.flow_of_funds.merchant_account_net_amount.cents)
          end

          describe "return value" do
            let(:charge_refund) { subject.refund!(charge_id) }

            it "returns a StripeChargeRefund" do
              expect(charge_refund).to be_a(StripeChargeRefund)
            end

            it "returns a StripeChargeRefund with a flow_of_funds" do
              charge = Stripe::Charge.retrieve(id: stripe_charge.id, expand: %w[balance_transaction])
              stripe_refund = Stripe::Refund.retrieve(id: charge_refund.id, expand: %w[balance_transaction])
              destination_transfer = Stripe::Transfer.retrieve(id: charge.transfer)
              stripe_destination_payment = Stripe::Charge.retrieve({ id: destination_transfer.destination_payment,
                                                                     expand: %w[refunds.data.balance_transaction application_fee.refunds] },
                                                                   { stripe_account: destination_transfer.destination })
              expect(charge_refund.flow_of_funds.issued_amount.currency).to eq(currency)
              expect(charge_refund.flow_of_funds.issued_amount.cents).to eq(-amount_cents)

              expect(charge_refund.flow_of_funds.settled_amount.currency).to eq(destination_currency)
              expect(charge_refund.flow_of_funds.settled_amount.cents).to eq(-(amount_cents * stripe_refund.balance_transaction.exchange_rate).round)

              expect(charge_refund.flow_of_funds.gumroad_amount).to be(nil)

              expect(charge_refund.flow_of_funds.merchant_account_gross_amount.currency).to eq(destination_currency)
              expect(charge_refund.flow_of_funds.merchant_account_gross_amount.cents).to eq(-stripe_destination_payment.refunds.first.amount)

              expect(charge_refund.flow_of_funds.merchant_account_net_amount.currency).to eq(destination_currency)
              expect(charge_refund.flow_of_funds.merchant_account_net_amount.cents).to eq(-stripe_destination_payment.refunds.first.amount)
            end
          end
        end

        describe "for a charge with affiliate and without on_behalf_of & application_fee_amount parameters" do
          let(:stripe_charge) do
            stripe_charge = create_stripe_charge(
              StripePaymentMethodHelper.success.to_stripejs_payment_method_id,
              currency: "usd",
              amount: 10_00,
              transfer_data: { destination: stripe_account, amount: 7_70 },
              )
            stripe_charge.refresh
            stripe_charge
          end

          let!(:purchase) do
            product = create(:product)
            direct_affiliate = create(:direct_affiliate, seller: product.user, affiliate_basis_points: 2000, products: [product])
            create(:purchase, link: product, total_transaction_cents: 10_00, stripe_transaction_id: stripe_charge.id,
                              fee_cents: 30,
                              affiliate_credit_cents: 2_00,
                              affiliate: direct_affiliate)
          end

          it "returns a StripeChargeRefund with a flow_of_funds containing correct merchant and gumroad amounts" do
            charge_refund = subject.refund!(stripe_charge.id)

            charge = Stripe::Charge.retrieve(id: stripe_charge.id, expand: %w[balance_transaction])
            stripe_refund = Stripe::Refund.retrieve(id: charge_refund.id, expand: %w[balance_transaction])
            destination_transfer = Stripe::Transfer.retrieve(id: charge.transfer)
            stripe_destination_payment = Stripe::Charge.retrieve({ id: destination_transfer.destination_payment,
                                                                   expand: %w[refunds.data.balance_transaction application_fee.refunds] },
                                                                 { stripe_account: destination_transfer.destination })
            expect(charge_refund).to be_a(StripeChargeRefund)
            expect(charge_refund.flow_of_funds.issued_amount.currency).to eq(currency)
            expect(charge_refund.flow_of_funds.issued_amount.cents).to eq(-amount_cents)

            expect(charge_refund.flow_of_funds.settled_amount.currency).to eq(currency)
            expect(charge_refund.flow_of_funds.settled_amount.cents).to eq(-amount_cents)

            expect(charge_refund.flow_of_funds.gumroad_amount.currency).to eq(currency)
            expect(charge_refund.flow_of_funds.gumroad_amount.cents).to eq(stripe_refund.amount - stripe_destination_payment.refunds.first.amount)

            expect(charge_refund.flow_of_funds.merchant_account_gross_amount.currency).to eq(destination_currency)
            expect(charge_refund.flow_of_funds.merchant_account_gross_amount.cents).to eq(stripe_destination_payment.refunds.first.balance_transaction.amount)

            expect(charge_refund.flow_of_funds.merchant_account_net_amount.currency).to eq(destination_currency)
            expect(charge_refund.flow_of_funds.merchant_account_net_amount.cents).to eq(stripe_destination_payment.refunds.first.balance_transaction.amount)
          end
        end
      end

      describe "with standard stripe connect account" do
        let!(:stripe_charge_id) { "ch_3OFXziKQKir5qdfM1dSA3Ui0" }

        let!(:merchant_account) { create(:merchant_account_stripe_connect, charge_processor_merchant_id: "acct_1SOb0DEwFhlcVS6d") }

        let!(:stripe_charge) do
          Stripe::Charge.retrieve(stripe_charge_id, { stripe_account: merchant_account.charge_processor_merchant_id })
        end

        it "calls refund on the stripe charge with refund_application_fee flag set to false" do
          expect(Stripe::Refund).to receive(:create).with({ charge: stripe_charge_id, refund_application_fee: false }, { stripe_account: merchant_account.charge_processor_merchant_id }).and_call_original

          subject.refund!(charge_id, merchant_account:)
        end
      end

      describe "already refunded" do
        before do
          subject.refund!(charge_id)
        end

        it "raises already refunded error" do
          expect { subject.refund!(charge_id) }.to raise_error(ChargeProcessorAlreadyRefundedError)
        end
      end

      describe "error with charge id" do
        it "raises invalid request error" do
          expect { subject.refund!("invalid-charge-id") }.to raise_error(ChargeProcessorInvalidRequestError)
        end
      end

      describe "insufficient Stripe balance" do
        # Bank-transfer refunds (iDEAL, Bancontact, ACH) are rejected immediately by
        # Stripe when the platform balance can't cover them, unlike card refunds which
        # queue until the balance recovers. Fully stubbed: no live charge needed to
        # exercise the error-mapping path.
        let(:stubbed_charge_id) { "ch_balance_insufficient_test" }

        before do
          allow(Stripe::Charge).to receive(:retrieve).with(stubbed_charge_id).and_return(
            Stripe::Charge.construct_from(id: stubbed_charge_id, destination: nil)
          )
        end

        it "raises an insufficient funds error when Stripe rejects for balance_insufficient" do
          expect(Stripe::Refund).to receive(:create).and_raise(
            Stripe::InvalidRequestError.new("You have insufficient funds in your Stripe account.", "amount", code: "balance_insufficient")
          )
          expect { subject.refund!(stubbed_charge_id) }.to raise_error(ChargeProcessorInsufficientFundsError)
        end

        it "raises an insufficient funds error when only the message indicates the balance shortfall" do
          expect(Stripe::Refund).to receive(:create).and_raise(
            Stripe::InvalidRequestError.new("Insufficient funds in Stripe balance to process refund.", "amount")
          )
          expect { subject.refund!(stubbed_charge_id) }.to raise_error(ChargeProcessorInsufficientFundsError)
        end
      end

      describe "error accessing stripe due to connection error" do
        before do
          expect(Stripe::Refund).to receive(:create).and_raise(Stripe::APIConnectionError)
        end

        it "raises unavailable error" do
          expect { subject.refund!(charge_id) }.to raise_error(ChargeProcessorUnavailableError)
        end
      end
      describe "error accessing stripe due to api error" do
        before do
          expect(Stripe::Refund).to receive(:create).and_raise(Stripe::APIError)
        end

        it "raises unavailable error" do
          expect { subject.refund!(charge_id) }.to raise_error(ChargeProcessorUnavailableError)
        end
      end
    end

    describe "partial refund" do
      let(:refund_amount_cents) { 5_00 }

      it "calls refund on the stripe charge with an amount" do
        expect(Stripe::Refund).to receive(:create).with({ charge: charge_id, amount: refund_amount_cents }).and_call_original
        subject.refund!(charge_id, amount_cents: refund_amount_cents)
      end

      it "returns a StripeChargeRefund" do
        expect(subject.refund!(charge_id, amount_cents: refund_amount_cents)).to be_a(StripeChargeRefund)
      end

      describe "return value" do
        let(:charge_refund) { subject.refund!(charge_id, amount_cents: refund_amount_cents) }

        it "returns a StripeChargeRefund" do
          expect(charge_refund).to be_a(StripeChargeRefund)
        end

        it "returns a StripeChargeRefund with a simple flow_of_funds" do
          expect(charge_refund.flow_of_funds.issued_amount.currency).to eq(Currency::USD)
          expect(charge_refund.flow_of_funds.issued_amount.cents).to eq(-refund_amount_cents)
          expect(charge_refund.flow_of_funds.settled_amount.currency).to eq(Currency::USD)
          expect(charge_refund.flow_of_funds.settled_amount.cents).to eq(-refund_amount_cents)
          expect(charge_refund.flow_of_funds.gumroad_amount.currency).to eq(Currency::USD)
          expect(charge_refund.flow_of_funds.gumroad_amount.cents).to eq(-refund_amount_cents)
          expect(charge_refund.flow_of_funds.merchant_account_gross_amount).to be_nil
          expect(charge_refund.flow_of_funds.merchant_account_net_amount).to be_nil
        end
      end

      describe "stripe connect" do
        let(:destination_currency) { Currency::CAD }

        let(:application_fee) { 30 }

        let(:stripe_account) { create_verified_stripe_account(country: "CA", default_currency: destination_currency) }

        let(:stripe_charge) do
          create_stripe_charge(
            payment_method_id,
            amount: amount_cents,
            currency:,
            transfer_data: { destination: stripe_account },
            on_behalf_of: stripe_account,
            application_fee_amount: application_fee
          )
        end

        it "calls refund on the stripe charge with the amount" do
          expect(Stripe::Refund).to receive(:create).with({ charge: charge_id, amount: refund_amount_cents, refund_application_fee: true, reverse_transfer: true }).and_call_original
          subject.refund!(charge_id, amount_cents: refund_amount_cents)
        end

        it "has not refunded the application fee" do
          subject.refund!(charge_id, amount_cents: refund_amount_cents)
          stripe_charge = Stripe::Charge.retrieve(id: charge_id, expand: %w[application_fee])
          expect(stripe_charge.application_fee.refunded).to eq(false)
        end

        it "has not reversed the transfer" do
          subject.refund!(charge_id, amount_cents: refund_amount_cents)
          stripe_charge = Stripe::Charge.retrieve(id: charge_id, expand: %w[transfer])
          expect(stripe_charge.transfer.reversed).to eq(false)
        end

        describe "return value" do
          let(:charge_refund) { subject.refund!(charge_id, amount_cents: refund_amount_cents) }

          it "returns a StripeChargeRefund" do
            expect(charge_refund).to be_a(StripeChargeRefund)
          end

          it "returns a StripeChargeRefund with a flow_of_funds" do
            usd_to_cad = charge_refund.charge.balance_transaction.exchange_rate
            expect(charge_refund.flow_of_funds.issued_amount.currency).to eq(Currency::USD)
            expect(charge_refund.flow_of_funds.issued_amount.cents).to eq(-refund_amount_cents)
            expect(charge_refund.flow_of_funds.settled_amount.currency).to eq(destination_currency)
            expect(charge_refund.flow_of_funds.settled_amount.cents).to be_within(1).of(-5_00 * charge_refund.refund.balance_transaction.exchange_rate)
            expect(charge_refund.flow_of_funds.gumroad_amount.currency).to eq(Currency::USD)
            expect(charge_refund.flow_of_funds.gumroad_amount.cents).to eq(-15) # 1/2 of application fee; proportional to refund amount
            expect(charge_refund.flow_of_funds.merchant_account_gross_amount.currency).to eq(destination_currency)
            expect(charge_refund.flow_of_funds.merchant_account_gross_amount.cents).to be_within(1).of(-5_00 * usd_to_cad)
            expect(charge_refund.flow_of_funds.merchant_account_net_amount.currency).to eq(destination_currency)
            expect(charge_refund.flow_of_funds.merchant_account_net_amount.cents).to be_within(1).of(-4_85 * usd_to_cad) # 4_85 = 5_00 (gross merchant amount) - 15 (application fee)
          end
        end
      end

      describe "already fully refunded" do
        before do
          subject.refund!(charge_id, amount_cents: 10_00)
        end

        it "raises already refunded error" do
          expect { subject.refund!(charge_id, amount_cents: 1_00) }.to raise_error(ChargeProcessorAlreadyRefundedError)
        end
      end

      describe "refunding more than original amount" do
        it "raises invalid request error" do
          expect { subject.refund!(charge_id, amount_cents: 11_00) }.to raise_error(ChargeProcessorInvalidRequestError)
        end
      end

      describe "multiple refunds" do
        before do
          subject.refund!(charge_id, amount_cents: 5_00)
        end

        it "allows a second partial refund" do
          expect { subject.refund!(charge_id, amount_cents: 5_00) }.to_not raise_error
        end

        describe "when total partials would be more than original" do
          it "raises invalid request error" do
            expect { subject.refund!(charge_id, amount_cents: 6_00) }.to raise_error(ChargeProcessorInvalidRequestError)
          end
        end

        describe "stripe connect" do
          let(:destination_currency) { Currency::CAD }

          let(:application_fee) { 30 }

          let(:stripe_account) { create_verified_stripe_account(country: "CA", default_currency: destination_currency) }

          let(:stripe_charge) do
            create_stripe_charge(
              payment_method_id,
              amount: amount_cents,
              currency:,
              transfer_data: { destination: stripe_account },
              on_behalf_of: stripe_account,
              application_fee_amount: application_fee
            )
          end

          describe "refund another portion" do
            describe "return value" do
              let(:charge_refund) { subject.refund!(charge_id, amount_cents: 1_00) }

              it "returns a StripeChargeRefund" do
                expect(charge_refund).to be_a(StripeChargeRefund)
              end

              it "returns a StripeChargeRefund with a flow_of_funds" do
                usd_to_cad = charge_refund.charge.balance_transaction.exchange_rate
                expect(charge_refund.flow_of_funds.issued_amount.currency).to eq(Currency::USD)
                expect(charge_refund.flow_of_funds.issued_amount.cents).to eq(-1_00)
                expect(charge_refund.flow_of_funds.settled_amount.currency).to eq(destination_currency)
                expect(charge_refund.flow_of_funds.settled_amount.cents).to be_within(1).of(-1_00 * usd_to_cad)
                expect(charge_refund.flow_of_funds.gumroad_amount.currency).to eq(Currency::USD)
                expect(charge_refund.flow_of_funds.gumroad_amount.cents).to eq(-3) # 1/10th of the charge amount; proportional to refund_amount
                expect(charge_refund.flow_of_funds.merchant_account_gross_amount.currency).to eq(destination_currency)
                expect(charge_refund.flow_of_funds.merchant_account_gross_amount.cents).to be_within(1).of(-1_00 * usd_to_cad)
                expect(charge_refund.flow_of_funds.merchant_account_net_amount.currency).to eq(destination_currency)
                expect(charge_refund.flow_of_funds.merchant_account_net_amount.cents).to be_within(1).of(-97 * usd_to_cad)
              end
            end
          end

          describe "refund another portion that happens to be all remaining" do
            describe "return value" do
              let(:charge_refund) { subject.refund!(charge_id, amount_cents: 5_00) }

              it "returns a StripeChargeRefund" do
                expect(charge_refund).to be_a(StripeChargeRefund)
              end

              it "returns a StripeChargeRefund with a flow_of_funds" do
                usd_to_cad = charge_refund.charge.balance_transaction.exchange_rate
                expect(charge_refund.flow_of_funds.issued_amount.currency).to eq(Currency::USD)
                expect(charge_refund.flow_of_funds.issued_amount.cents).to eq(-5_00)
                expect(charge_refund.flow_of_funds.settled_amount.currency).to eq(destination_currency)
                expect(charge_refund.flow_of_funds.settled_amount.cents).to be_within(1).of(-5_00 * usd_to_cad)
                expect(charge_refund.flow_of_funds.gumroad_amount.currency).to eq(Currency::USD)
                expect(charge_refund.flow_of_funds.gumroad_amount.cents).to eq(-15) # 1/2 of application fee; proportional to refund amount
                expect(charge_refund.flow_of_funds.merchant_account_gross_amount.currency).to eq(destination_currency)
                expect(charge_refund.flow_of_funds.merchant_account_gross_amount.cents).to be_within(1).of(-5_00 * usd_to_cad)
                expect(charge_refund.flow_of_funds.merchant_account_net_amount.currency).to eq(destination_currency)
                expect(charge_refund.flow_of_funds.merchant_account_net_amount.cents).to be_within(1).of(-4_85 * usd_to_cad) # 4_85 = 5_00 (gross merchant amount) - 15 (application fee)
              end
            end
          end

          describe "refund all remaining" do
            describe "return value" do
              let(:charge_refund) { subject.refund!(charge_id) }

              it "returns a StripeChargeRefund" do
                expect(charge_refund).to be_a(StripeChargeRefund)
              end

              it "returns a StripeChargeRefund with a flow_of_funds" do
                usd_to_cad = charge_refund.charge.balance_transaction.exchange_rate
                expect(charge_refund.flow_of_funds.issued_amount.currency).to eq(Currency::USD)
                expect(charge_refund.flow_of_funds.issued_amount.cents).to eq(-5_00)
                expect(charge_refund.flow_of_funds.settled_amount.currency).to eq(destination_currency)
                expect(charge_refund.flow_of_funds.settled_amount.cents).to be_within(1).of(-5_00 * usd_to_cad)
                expect(charge_refund.flow_of_funds.gumroad_amount.currency).to eq(Currency::USD)
                expect(charge_refund.flow_of_funds.gumroad_amount.cents).to eq(-15) # 1/2 of application fee; proportional to refund amount

                charge = Stripe::Charge.retrieve(id: stripe_charge.id, expand: %w[application_fee balance_transaction])
                destination_transfer = Stripe::Transfer.retrieve(id: charge.transfer)
                stripe_destination_payment = Stripe::Charge.retrieve({ id: destination_transfer.destination_payment,
                                                                       expand: %w[refunds.data.balance_transaction application_fee.refunds] },
                                                                     { stripe_account: destination_transfer.destination })
                expect(charge_refund.flow_of_funds.merchant_account_gross_amount.cents).to eq(
                  -stripe_destination_payment.refunds.first.amount
                )
                expect(charge_refund.flow_of_funds.merchant_account_net_amount.cents).to eq(
                  -(stripe_destination_payment.refunds.first.amount - stripe_destination_payment.application_fee.refunds.first.amount)
                )
              end
            end
          end
        end
      end

      describe "error with charge id" do
        it "raises invalid request error" do
          expect { subject.refund!("invalid-charge-id", amount_cents: 5_00) }.to raise_error(ChargeProcessorInvalidRequestError)
        end
      end

      describe "error accessing stripe due to connection error" do
        before do
          expect(Stripe::Refund).to receive(:create).and_raise(Stripe::APIConnectionError)
        end

        it "raises unavailable error" do
          expect { subject.refund!(charge_id, amount_cents: 5_00) }.to raise_error(ChargeProcessorUnavailableError)
        end
      end

      describe "error accessing stripe due to api error" do
        before do
          expect(Stripe::Refund).to receive(:create).and_raise(Stripe::APIError)
        end
        it "raises unavailable error" do
          expect { subject.refund!(charge_id, amount_cents: 5_00) }.to raise_error(ChargeProcessorUnavailableError)
        end
      end
    end
  end

  describe "holder_of_funds" do
    describe "merchant account is a stripe managed account" do
      let(:merchant_account) { MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) }

      it "returns Gumroad" do
        expect(subject.holder_of_funds(merchant_account)).to eq(HolderOfFunds::GUMROAD)
      end
    end

    describe "merchant account is not a stripe managed account" do
      let(:merchant_account) { create(:merchant_account) }

      it "returns Stripe" do
        expect(subject.holder_of_funds(merchant_account)).to eq(HolderOfFunds::STRIPE)
      end
    end
  end

  describe ".handle_stripe_event" do
    let(:stripe_event_id) { "evt_eventid" }
    let(:stripe_charge_id) { "charge-id" }
    let(:stripe_event_type) { raise "Define `stripe_event_type` in your `handle_stripe_event` test." }
    let(:stripe_event_object) { raise "Define `stripe_event_object` in your `handle_stripe_event` test." }
    let(:stripe_event) do
      {
        "id" => stripe_event_id,
        "created" => "1406748559", # "2014-07-30T19:29:19+00:00"
        "type" => stripe_event_type,
        "data" => {
          "object" => stripe_event_object
        }
      }
    end

    describe "event object unrecognised" do
      let(:stripe_event_type) { "invoice.created" }
      let(:stripe_event_object) { { "object" => "invoice" } }

      it "calls charge processors handle event with correct event info" do
        expect(ChargeProcessor).to_not(receive(:handle_event))
        StripeChargeProcessor.handle_stripe_event(stripe_event)
      end
    end

    describe "a PaymentIntent lifecycle event without a payment_intent object" do
      let(:stripe_event_type) { "payment_intent.succeeded" }
      let(:stripe_event_object) { { "object" => "charge" } }

      it "raises rather than mis-handling a malformed payload" do
        expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }
          .to raise_error(/does not contain a 'payment_intent' object/)
      end
    end

    describe "event object: charge" do
      let(:stripe_event_type) { "charge.happened" }
      let(:stripe_event_object) { { "object" => "charge", "metadata" => "hi", "id" => stripe_charge_id } }

      it "calls charge processors handle event with correct event info" do
        expect(ChargeProcessor).to(receive(:handle_event)).with(an_instance_of(ChargeEvent)).and_call_original
        StripeChargeProcessor.handle_stripe_event(stripe_event)
      end

      describe "event charge succeeded" do
        let(:stripe_event_type) { "charge.succeeded" }
        let(:purchase_external_id) { "qMqa0TLcYiy4yKiY_EHQKQ==" }
        let(:stripe_event) do
          {
            "id" => "evt_2ORDpK9e1RjUNIyY09crh62H",
            "object" => "event",
            "account" => "9e1RjUNIyYGpA9Cfh3RmQxxTzb1aakpE",
            "api_version" => "2023-10-16",
            "created" => 1703509963,
            "data" => {
              "object" => {
                "id" => "ch_2ORDpK9e1RjUNIyY0eJyh91P",
                "object" => "charge",
                "amount" => 1705,
                "amount_captured" => 1705,
                "amount_refunded" => 0,
                "application" => nil,
                "application_fee" => nil,
                "application_fee_amount" => nil,
                "balance_transaction" => "txn_2ORDpK9e1RjUNIyY0D2RrELS",
                "billing_details" => {
                  "address" => {
                    "city" => nil,
                    "country" => nil,
                    "line1" => nil,
                    "line2" => nil,
                    "postal_code" => "",
                    "state" => nil
                  },
                  "email" => nil,
                  "name" => nil,
                  "phone" => nil
                },
                "calculated_statement_descriptor" => "GUMRD.COM* 55571275760",
                "captured" => true,
                "created" => 1703509957,
                "currency" => "usd",
                "customer" => "cus_PFjCvrVcjT3anY",
                "description" => "You bought https://5557127576064.gumroad.dev/l/mb",
                "destination" => "acct_1MltEr2mZ9S5oOnc",
                "dispute" => nil,
                "disputed" => false,
                "failure_balance_transaction" => nil,
                "failure_code" => nil,
                "failure_message" => nil,
                "fraud_details" => {},
                "invoice" => nil,
                "livemode" => false,
                "metadata" => {
                  "purchase" => "qMqa0TLcYiy4yKiY_EHQKQ=="
                },
                "on_behalf_of" => nil,
                "order" => nil,
                "outcome" => {
                  "network_status" => "approved_by_network",
                  "reason" => nil,
                  "risk_level" => "normal",
                  "risk_score" => 21,
                  "seller_message" => "Payment complete.",
                  "type" => "authorized"
                },
                "paid" => true,
                "payment_intent" => "pi_2ORDpK9e1RjUNIyY0HzsOweC",
                "payment_method" => "pm_0ORDjt9e1RjUNIyYKOfpIQNI",
                "payment_method_details" => {
                  "card" => {
                    "amount_authorized" => 1705,
                    "brand" => "visa",
                    "checks" => {
                      "address_line1_check" => nil,
                      "address_postal_code_check" => nil,
                      "cvc_check" => nil
                    },
                    "country" => Compliance::Countries::IND.alpha2,
                    "exp_month" => 12,
                    "exp_year" => 2034,
                    "extended_authorization" => {
                      "status" => "disabled"
                    },
                    "fingerprint" => "Jc8MwNDiNvhPqNky",
                    "funding" => "credit",
                    "incremental_authorization" => {
                      "status" => "unavailable"
                    },
                    "installments" => nil,
                    "last4" => "0123",
                    "mandate" => nil,
                    "multicapture" => {
                      "status" => "unavailable"
                    },
                    "network" => "visa",
                    "network_token" => {
                      "used" => false
                    },
                    "overcapture" => {
                      "maximum_amount_capturable" => 1705,
                      "status" => "unavailable"
                    },
                    "three_d_secure" => nil,
                    "wallet" => nil
                  },
                  "type" => "card"
                },
                "radar_options" => {},
                "receipt_email" => nil,
                "receipt_number" => nil,
                "receipt_url" => "https://pay.stripe.com/receipts/payment/CAcaIgogOWUxUmpVTkl5WUdwQTlDZmgzUm1ReHhUemIxYWFrcEUoyv-lrAYyBpZkLXKmpzosFtE_G_bNU3FdP_bLsEB2Yqebx1WRowK1WL2lvnXkk0khgSgBG4kYP8Pa97I",
                "refunded" => false,
                "review" => nil,
                "shipping" => nil,
                "source" => nil,
                "source_transfer" => nil,
                "statement_descriptor" => nil,
                "statement_descriptor_suffix" => "5557127576064",
                "status" => "succeeded",
                "transfer" => "tr_2ORDpK9e1RjUNIyY0qZQ2QFQ",
                "transfer_data" => {
                  "amount" => 1455,
                  "destination" => "acct_1MltEr2mZ9S5oOnc"
                },
                "transfer_group" => "1231"
              }
            },
            "livemode" => false,
            "pending_webhooks" => 5,
            "request" => {
              "id" => nil,
              "idempotency_key" => nil
            },
            "type" => "charge.succeeded"
          }
        end

        it "works as only informational event if corresponding purchase is not on an Indian card" do
          expect(ChargeProcessor).to(receive(:handle_event)).with(an_instance_of(ChargeEvent)).and_call_original

          purchase = create(:purchase, id: ObfuscateIds.decrypt(purchase_external_id))
          expect_any_instance_of(Purchase).to receive(:handle_event_succeeded!).and_call_original
          expect_any_instance_of(Purchase).to receive(:handle_event_informational!).and_call_original
          expect_any_instance_of(Purchase).not_to receive(:save_charge_data)
          expect_any_instance_of(Purchase).not_to receive(:mark_successful!)
          allow(Purchase).to receive(:find_by_external_id).with(purchase_external_id).and_return(purchase)

          StripeChargeProcessor.handle_stripe_event(stripe_event)
        end

        it "works as only informational event if corresponding purchase is not an off-session purchase" do
          expect(ChargeProcessor).to(receive(:handle_event)).with(an_instance_of(ChargeEvent)).and_call_original

          purchase = create(:purchase, id: ObfuscateIds.decrypt(purchase_external_id), card_country: Compliance::Countries::IND.alpha2)
          expect_any_instance_of(Purchase).to receive(:handle_event_succeeded!).and_call_original
          expect_any_instance_of(Purchase).to receive(:handle_event_informational!).and_call_original
          expect_any_instance_of(Purchase).not_to receive(:save_charge_data)
          expect_any_instance_of(Purchase).not_to receive(:mark_successful!)
          allow(Purchase).to receive(:find_by_external_id).with(purchase_external_id).and_return(purchase)

          StripeChargeProcessor.handle_stripe_event(stripe_event)
        end

        it "marks the corresponding purchase successful if it's in progress for an off-session charge on an Indian card" do
          expect(ChargeProcessor).to(receive(:handle_event)).with(an_instance_of(ChargeEvent)).and_call_original

          original_membership_purchase = create(:membership_purchase)
          recurring_membership_purchase = create(
            :purchase,
            subscription: original_membership_purchase.subscription,
            purchase_state: "in_progress",
            id: ObfuscateIds.decrypt(purchase_external_id),
            card_country: Compliance::Countries::IND.alpha2
          )
          expect_any_instance_of(Purchase).to receive(:handle_event_succeeded!).and_call_original
          expect_any_instance_of(Purchase).to receive(:handle_event_informational!).and_call_original
          expect_any_instance_of(Purchase).to receive(:save_charge_data).and_call_original
          expect_any_instance_of(Purchase).to receive(:update_balance_and_mark_successful!).and_call_original
          allow(Purchase).to receive(:find_by_external_id).with(purchase_external_id).and_return(recurring_membership_purchase)

          StripeChargeProcessor.handle_stripe_event(stripe_event)

          expect(recurring_membership_purchase.reload.successful?).to be true
          expect(recurring_membership_purchase.stripe_transaction_id).to eq(stripe_event["data"]["object"]["id"])
        end
      end

      describe "event charge refund updated" do
        let(:stripe_event_type) { "charge.refund.updated" }

        let(:stripe_event) do
          {
            "id" => "evt_2Q7bRK9e1RjUNIyY1R1OIZDn",
            "object" => "event",
            "api_version" => "2023-10-16",
            "created" => 1728386835,
            "data" => {
              "object" => {
                "id" => "re_2Q7bRK9e1RjUNIyY1icyswlr",
                "object" => "refund",
                "amount" => 1700,
                "balance_transaction" => "txn_2Q7bRK9e1RjUNIyY1hpvIOPN",
                "charge" => "ch_2Q7bRK9e1RjUNIyY1SMUhNqu",
                "created" => 1728386832,
                "currency" => "usd",
                "destination_details" => {
                  "card" => {
                    "reference" => "9737533023580908",
                    "reference_status" => "available",
                    "reference_type" => "acquirer_reference_number",
                    "type" => "refund"
                  },
                  "type" => "card"
                },
                "metadata" => {},
                "payment_intent" => "pi_2Q7bRK9e1RjUNIyY1J2BBTCh",
                "reason" => "fraudulent",
                "receipt_number" => nil,
                "source_transfer_reversal" => nil,
                "status" => "succeeded",
                "transfer_reversal" => "trr_0Q7bZN9e1RjUNIyYH7vxI14k"
              },
              "previous_attributes" => {
                "destination_details" => {
                  "card" => {
                    "reference_status" => "pending",
                    "reference" => nil
                  }
                }
              }
            },
            "livemode" => false,
            "pending_webhooks" => 2,
            "request" => {
              "id" => nil,
              "idempotency_key" => nil
            },
            "type" => "charge.refund.updated"
          }
        end

        it "refunds the purchase corresponding to the Stripe charge" do
          stripe_event["data"]["object"]["reason"] = "requested_by_customer"

          expect(ChargeProcessor).to(receive(:handle_event)).with(an_instance_of(ChargeEvent)).and_call_original

          purchase = create(:purchase,
                            price_cents: 1700,
                            total_transaction_cents: 1700,
                            stripe_transaction_id: "ch_2Q7bRK9e1RjUNIyY1SMUhNqu")
          expect_any_instance_of(Purchase).to receive(:handle_event_refund_updated!).and_call_original

          expect do
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end.to have_enqueued_mail(ContactingCreatorMailer, :purchase_refunded).with(purchase.id)
             .and not_have_enqueued_mail(ContactingCreatorMailer, :purchase_refunded_for_fraud)

          expect(purchase.reload.stripe_refunded?).to be true
          expect(purchase.refunds.count).to eq 1
          expect(purchase.refunds.last.amount_cents).to eq 1700
          expect(purchase.refunds.last.total_transaction_cents).to eq 1700
        end

        it "refunds the purchases corresponding to the Stripe charge in case of combined charge" do
          stripe_account = create_verified_stripe_account(country: "CA")
          merchant_account = create(:merchant_account, charge_processor_merchant_id: stripe_account.id)
          stripe_charge = create_stripe_charge(StripePaymentMethodHelper.build(token: "tok_mastercard").to_stripejs_payment_method_id,
                                               amount: 17_00, currency: "usd", confirm: true,
                                               transfer_data: { destination: stripe_account.id, amount: 15_00 })
          # Made outside the app, as a Dashboard refund with "reverse transfer" would be. The reason is set
          # only on the event: a live fraudulent refund puts the test card on the account's Radar block list.
          stripe_refund = Stripe::Refund.create(charge: stripe_charge.id, reverse_transfer: true)
          stripe_event["data"]["object"] = stripe_refund.to_hash.deep_stringify_keys.merge("reason" => "fraudulent")
          expect(ChargeProcessor).to(receive(:handle_event)).with(an_instance_of(ChargeEvent)).and_call_original

          purchase = create(:purchase,
                            link: create(:product, user: merchant_account.user),
                            merchant_account:,
                            price_cents: 1000,
                            total_transaction_cents: 1000,
                            is_part_of_combined_charge: true,
                            stripe_transaction_id: stripe_charge.id)
          purchase_2 = create(:purchase,
                              link: create(:product, user: merchant_account.user),
                              merchant_account:,
                              price_cents: 700,
                              total_transaction_cents: 700,
                              is_part_of_combined_charge: true,
                              stripe_transaction_id: stripe_charge.id)
          charge = create(:charge, amount_cents: 1700, processor_transaction_id: stripe_charge.id, merchant_account:)
          charge.purchases << purchase
          charge.purchases << purchase_2
          # Refund events on a combined charge resolve to the canonical Charge, not an
          # arbitrary member purchase (see Charge::Chargeable.find_by_stripe_event).
          expect_any_instance_of(Charge).to receive(:handle_event_refund_updated!).and_call_original
          expect(Stripe::Transfer).not_to receive(:create_reversal)

          expect do
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end.to have_enqueued_mail(ContactingCreatorMailer, :purchase_refunded_for_fraud).with(purchase.id)
             .and have_enqueued_mail(ContactingCreatorMailer, :purchase_refunded_for_fraud).with(purchase_2.id)
             .and not_have_enqueued_mail(ContactingCreatorMailer, :purchase_refunded)

          expect(purchase.reload.stripe_refunded?).to be true
          expect(purchase.refunds.count).to eq 1
          expect(purchase.refunds.last.amount_cents).to eq 1000
          expect(purchase.refunds.last.total_transaction_cents).to eq 1000
          expect(purchase_2.reload.stripe_refunded?).to be true
          expect(purchase_2.refunds.count).to eq 1
          expect(purchase_2.refunds.last.amount_cents).to eq 700
          expect(purchase_2.refunds.last.total_transaction_cents).to eq 700
          expect(purchase.refunds.last.gumroad_funded).to be_nil
        end

        it "updates the corresponding refund statuses if purchases are already refunded" do
          stripe_event["data"]["object"]["status"] = "cancelled"

          expect(ChargeProcessor).to(receive(:handle_event)).with(an_instance_of(ChargeEvent)).and_call_original

          purchase = create(:purchase,
                            price_cents: 1700,
                            total_transaction_cents: 1700,
                            stripe_transaction_id: "ch_2Q7bRK9e1RjUNIyY1SMUhNqu")
          refund = create(:refund,
                          purchase:,
                          amount_cents: 1700,
                          total_transaction_cents: 1700,
                          processor_refund_id: "re_2Q7bRK9e1RjUNIyY1icyswlr",
                          status: "succeeded")
          expect_any_instance_of(Purchase).to receive(:handle_event_refund_updated!).and_call_original

          expect do
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end.to not_have_enqueued_mail(ContactingCreatorMailer, :purchase_refunded_for_fraud)
             .and not_have_enqueued_mail(ContactingCreatorMailer, :purchase_refunded)

          expect(purchase.reload.refunds.count).to eq 1
          expect(purchase.refunds.last).to eq refund
          expect(refund.reload.status).to eq("cancelled")
        end

        it "does not refund the purchases if refund status is not succeeded" do
          stripe_event["data"]["object"]["status"] = "pending"

          expect(ChargeProcessor).to(receive(:handle_event)).with(an_instance_of(ChargeEvent)).and_call_original

          purchase = create(:purchase,
                            price_cents: 1700,
                            total_transaction_cents: 1700,
                            stripe_transaction_id: "ch_2Q7bRK9e1RjUNIyY1SMUhNqu")
          expect_any_instance_of(Purchase).to receive(:handle_event_refund_updated!).and_call_original

          expect do
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end.to not_have_enqueued_mail(ContactingCreatorMailer, :purchase_refunded_for_fraud)
             .and not_have_enqueued_mail(ContactingCreatorMailer, :purchase_refunded)

          expect(purchase.reload.refunds.count).to eq 0
          expect(purchase.stripe_refunded?).to be false
        end
      end

      describe "refund failure events" do
        let(:refund_event) do
          {
            "id" => "evt_2Q7bRK9e1RjUNIyY1R1OIZDn",
            "object" => "event",
            "api_version" => "2023-10-16",
            "created" => 1728386835,
            "data" => {
              "object" => {
                "id" => "re_2Q7bRK9e1RjUNIyY1icyswlr",
                "object" => "refund",
                "amount" => 1700,
                "balance_transaction" => "txn_2Q7bRK9e1RjUNIyY1hpvIOPN",
                "charge" => "ch_2Q7bRK9e1RjUNIyY1SMUhNqu",
                "created" => 1728386832,
                "currency" => "usd",
                "failure_reason" => "declined",
                "metadata" => {},
                "payment_intent" => "pi_2Q7bRK9e1RjUNIyY1J2BBTCh",
                "reason" => "requested_by_customer",
                "status" => "failed"
              }
            },
            "livemode" => false,
            "pending_webhooks" => 2,
            "request" => {
              "id" => nil,
              "idempotency_key" => nil
            },
            "type" => "refund.failed"
          }
        end

        let!(:purchase) do
          create(:purchase,
                 price_cents: 1700,
                 total_transaction_cents: 1700,
                 stripe_transaction_id: "ch_2Q7bRK9e1RjUNIyY1SMUhNqu")
        end

        let!(:refund) do
          create(:refund,
                 purchase:,
                 amount_cents: 1700,
                 total_transaction_cents: 1700,
                 processor_refund_id: "re_2Q7bRK9e1RjUNIyY1icyswlr",
                 status: "pending")
        end

        it "marks the refund failed for a refund.failed event" do
          expect(ChargeProcessor).to(receive(:handle_event)).with(an_instance_of(ChargeEvent)).and_call_original
          expect_any_instance_of(Purchase).to receive(:handle_event_refund_failed!).and_call_original

          expect do
            StripeChargeProcessor.handle_stripe_event(refund_event)
          end.to not_have_enqueued_mail(ContactingCreatorMailer, :purchase_refunded_for_fraud)
             .and not_have_enqueued_mail(ContactingCreatorMailer, :purchase_refunded)

          expect(refund.reload.status).to eq("failed")
          expect(purchase.reload.refunds.count).to eq 1
        end

        it "marks the refund failed when refund.updated carries a failed status" do
          refund_event["type"] = "refund.updated"

          expect(ChargeProcessor).to(receive(:handle_event)).with(an_instance_of(ChargeEvent)).and_call_original
          expect_any_instance_of(Purchase).to receive(:handle_event_refund_failed!).and_call_original

          StripeChargeProcessor.handle_stripe_event(refund_event)

          expect(refund.reload.status).to eq("failed")
        end

        it "routes refund.updated with a canceled status through the failure handler" do
          # Regression: canceled is a terminal Stripe refund status (canceling a
          # pending refund returns the money to the platform balance) and arrives
          # only as refund.updated — there is no refund.canceled event. Taking the
          # ordinary update path would leave the seller debited and the refund
          # counting as effective money the buyer never received.
          refund_event["type"] = "refund.updated"
          refund_event["data"]["object"]["status"] = "canceled"

          expect(ChargeProcessor).to(receive(:handle_event)).with(an_instance_of(ChargeEvent)).and_call_original
          expect_any_instance_of(Purchase).to receive(:handle_event_refund_failed!).and_call_original

          StripeChargeProcessor.handle_stripe_event(refund_event)

          expect(refund.reload.status).to eq("canceled")
          expect(refund.effective?).to eq(false)
        end

        it "marks the refund failed when charge.refund.updated carries a failed status" do
          refund_event["type"] = "charge.refund.updated"

          expect(ChargeProcessor).to(receive(:handle_event)).with(an_instance_of(ChargeEvent)).and_call_original
          expect_any_instance_of(Purchase).to receive(:handle_event_refund_failed!).and_call_original

          StripeChargeProcessor.handle_stripe_event(refund_event)

          expect(refund.reload.status).to eq("failed")
        end

        it "marks the refund failed when the event arrives via the connect endpoint for a Gumroad charge" do
          refund_event["account"] = "acct_1MExampleConnect"

          StripeChargeProcessor.handle_stripe_event(refund_event)

          expect(refund.reload.status).to eq("failed")
        end

        it "stores the connected account id on the event's extras for connect-endpoint refunds" do
          refund_event["account"] = "acct_1MExampleConnect"

          expect(ChargeProcessor).to receive(:handle_event) do |event|
            expect(event.extras[:stripe_connect_account_id]).to eq("acct_1MExampleConnect")
          end

          StripeChargeProcessor.handle_stripe_event(refund_event)
        end

        it "does not store the platform account id on the event's extras" do
          # Some platform-endpoint refund events carry Gumroad's own account id in the
          # "account" field. It must not be stored as a connected account id, because the
          # missing-chargeable alert in Purchase::ChargeEventsHandler treats a stored account
          # id as "the seller's own Connect refund" and stays quiet — which would silently
          # drop a failed platform refund that matched no chargeable.
          refund_event["account"] = STRIPE_PLATFORM_ACCOUNT_ID

          expect(ChargeProcessor).to receive(:handle_event) do |event|
            expect(event.extras[:stripe_connect_account_id]).to be_nil
          end

          StripeChargeProcessor.handle_stripe_event(refund_event)
        end

        it "ignores refund.created so it cannot race the app's own refund transaction" do
          refund_event["type"] = "refund.created"
          refund_event["data"]["object"]["status"] = "succeeded"
          # Simulate the race this guard exists for: the webhook arrives before the app's
          # own refund transaction has committed its Refund row.
          refund.destroy!

          expect(ChargeProcessor).not_to receive(:handle_event)

          StripeChargeProcessor.handle_stripe_event(refund_event)

          expect(purchase.reload.stripe_refunded?).to be false
          expect(purchase.refunds.count).to eq 0
        end

        context "when the refund matches no Gumroad charge" do
          before do
            refund_event["data"]["object"]["id"] = "re_unmatched0000000000000"
            refund_event["data"]["object"]["charge"] = "ch_unmatched0000000000000"
            refund_event["data"]["object"]["payment_intent"] = "pi_unmatched0000000000000"
          end

          it "notifies when the failure arrives on the platform endpoint" do
            expect(ErrorNotifier).to receive(:notify).with(/Could not find a Chargeable/)

            StripeChargeProcessor.handle_stripe_event(refund_event)

            expect(refund.reload.status).to eq("pending")
          end

          it "stays quiet when the failure is a connected account's own refund" do
            refund_event["account"] = "acct_1MExampleConnect"
            expect(ErrorNotifier).not_to receive(:notify)

            StripeChargeProcessor.handle_stripe_event(refund_event)

            expect(refund.reload.status).to eq("pending")
          end
        end
      end

      describe ".connected_account_id_for_event" do
        it "returns the connected account id from user_id or account" do
          expect(described_class.connected_account_id_for_event("user_id" => "acct_1MExampleConnect")).to eq("acct_1MExampleConnect")
          expect(described_class.connected_account_id_for_event("account" => "acct_1MExampleConnect")).to eq("acct_1MExampleConnect")
        end

        it "returns nil when the event carries no account id" do
          expect(described_class.connected_account_id_for_event({})).to be_nil
          expect(described_class.connected_account_id_for_event("user_id" => "", "account" => "")).to be_nil
        end

        it "returns nil for Gumroad's own platform account id so platform alerts are preserved" do
          expect(described_class.connected_account_id_for_event("user_id" => STRIPE_PLATFORM_ACCOUNT_ID)).to be_nil
          expect(described_class.connected_account_id_for_event("account" => STRIPE_PLATFORM_ACCOUNT_ID)).to be_nil
        end
      end

      describe "event payment failed" do
        let(:stripe_event_type) { "payment_intent.payment_failed" }
        let(:purchase_external_id) { "q3jUBQrrGrIId3SjC4VJ0g==" }
        let(:stripe_event) do
          {
            "id" => "evt_2OQy7L9e1RjUNIyY0YbddRCB",
            "object" => "event",
            "account" => "9e1RjUNIyYGpA9Cfh3RmQxxTzb1aakpE",
            "api_version" => "2023-10-16",
            "created" => 1703449607,
            "data" => {
              "object" => {
                "id" => "pi_2OQy7L9e1RjUNIyY0PTiBSqm",
                "object" => "payment_intent",
                "amount" => 1705,
                "amount_capturable" => 0,
                "amount_details" => {
                  "tip" => {}
                },
                "amount_received" => 0,
                "application" => nil,
                "application_fee_amount" => nil,
                "automatic_payment_methods" => nil,
                "canceled_at" => nil,
                "cancellation_reason" => nil,
                "capture_method" => "automatic",
                "client_secret" => nil,
                "confirmation_method" => "automatic",
                "created" => 1703449067,
                "currency" => "usd",
                "customer" => "cus_PFSwikstjPi1vo",
                "description" => "You bought https://5557127576064.gumroad.dev/l/mb",
                "invoice" => nil,
                "last_payment_error" => {
                  "code" => "card_declined",
                  "decline_code" => "debit_notification_undelivered",
                  "doc_url" => "https://stripe.com/docs/error-codes/card-declined",
                  "message" => "The customer's bank could not send pre-debit notification for the payment.",
                  "payment_method" => {
                    "id" => "pm_0OQy0k9e1RjUNIyYee658LZl",
                    "object" => "payment_method",
                    "billing_details" => {
                      "address" => {
                        "city" => nil,
                        "country" => nil,
                        "line1" => nil,
                        "line2" => nil,
                        "postal_code" => "",
                        "state" => nil
                      },
                      "email" => nil,
                      "name" => nil,
                      "phone" => nil
                    },
                    "card" => {
                      "brand" => "visa",
                      "checks" => {
                        "address_line1_check" => nil,
                        "address_postal_code_check" => nil,
                        "cvc_check" => "pass"
                      },
                      "country" => Compliance::Countries::IND.alpha2,
                      "exp_month" => 12,
                      "exp_year" => 2032,
                      "fingerprint" => "CSyjVRpzVOm0p7hL",
                      "funding" => "credit",
                      "generated_from" => nil,
                      "last4" => "0248",
                      "networks" => {
                        "available" => [
                          "visa"
                        ],
                        "preferred" => nil
                      },
                      "three_d_secure_usage" => {
                        "supported" => true
                      },
                      "wallet" => nil
                    },
                    "created" => 1703448658,
                    "customer" => "cus_PFSwikstjPi1vo",
                    "livemode" => false,
                    "metadata" => {},
                    "type" => "card"
                  },
                  "type" => "card_error"
                },
                "latest_charge" => nil,
                "livemode" => false,
                "metadata" => {
                  "purchase" => "q3jUBQrrGrIId3SjC4VJ0g=="
                },
                "next_action" => nil,
                "on_behalf_of" => nil,
                "payment_method" => nil,
                "payment_method_configuration_details" => nil,
                "payment_method_options" => {
                  "card" => {
                    "installments" => nil,
                    "mandate_options" => nil,
                    "network" => nil,
                    "request_three_d_secure" => "automatic"
                  }
                },
                "payment_method_types" => [
                  "card"
                ],
                "processing" => nil,
                "receipt_email" => nil,
                "review" => nil,
                "setup_future_usage" => nil,
                "shipping" => nil,
                "source" => nil,
                "statement_descriptor" => nil,
                "statement_descriptor_suffix" => "5557127576064",
                "status" => "requires_payment_method",
                "transfer_data" => {
                  "amount" => 1455,
                  "destination" => "acct_1MltEr2mZ9S5oOnc"
                },
                "transfer_group" => "1215"
              }
            },
            "livemode" => false,
            "pending_webhooks" => 2,
            "request" => {
              "id" => nil,
              "idempotency_key" => nil
            },
            "type" => "payment_intent.payment_failed"
          }
        end

        it "works as only informational event if corresponding purchase is not on an Indian card" do
          expect(ChargeProcessor).to(receive(:handle_event)).with(an_instance_of(ChargeEvent)).and_call_original

          purchase = create(:purchase, id: ObfuscateIds.decrypt(purchase_external_id))
          expect_any_instance_of(Purchase).to receive(:handle_event_failed!).and_call_original
          expect_any_instance_of(Purchase).to receive(:handle_event_informational!).and_call_original
          expect_any_instance_of(Purchase).not_to receive(:mark_failed!)
          allow(Purchase).to receive(:find_by_external_id).with(purchase_external_id).and_return(purchase)

          StripeChargeProcessor.handle_stripe_event(stripe_event)
        end

        it "works as only informational event if corresponding purchase is not an off-session purchase" do
          expect(ChargeProcessor).to(receive(:handle_event)).with(an_instance_of(ChargeEvent)).and_call_original

          purchase = create(:purchase, id: ObfuscateIds.decrypt(purchase_external_id), card_country: Compliance::Countries::IND.alpha2)
          expect_any_instance_of(Purchase).to receive(:handle_event_failed!).and_call_original
          expect_any_instance_of(Purchase).to receive(:handle_event_informational!).and_call_original
          expect_any_instance_of(Purchase).not_to receive(:mark_failed!)
          allow(Purchase).to receive(:find_by_external_id).with(purchase_external_id).and_return(purchase)

          StripeChargeProcessor.handle_stripe_event(stripe_event)
        end

        it "marks the corresponding purchase failed if it's in progress for an off-session charge on an Indian card" do
          expect(ChargeProcessor).to(receive(:handle_event)).with(an_instance_of(ChargeEvent)).and_call_original

          subscription = create(:subscription)
          create(:purchase, subscription:, is_original_subscription_purchase: true)
          allow_any_instance_of(Subscription).to receive(:terminate_by).and_return(1.month.from_now)
          recurring_membership_purchase = create(:purchase, purchase_state: "in_progress", id: ObfuscateIds.decrypt(purchase_external_id), card_country: "IN", subscription:)

          expect_any_instance_of(Purchase).to receive(:handle_event_failed!).and_call_original
          expect_any_instance_of(Purchase).to receive(:handle_event_informational!).and_call_original
          expect_any_instance_of(Purchase).to receive(:mark_failed!).and_call_original
          allow(Purchase).to receive(:find_by_external_id).with(purchase_external_id).and_return(recurring_membership_purchase)

          StripeChargeProcessor.handle_stripe_event(stripe_event)

          expect(recurring_membership_purchase.reload.failed?).to be true
        end

        it "carries the decline reason from last_payment_error on the charge event" do
          expect(ChargeProcessor).to receive(:handle_event) do |event|
            expect(event.type).to eq(ChargeEvent::TYPE_PAYMENT_INTENT_FAILED)
            expect(event.extras["stripe_error_code"]).to eq("card_declined_debit_notification_undelivered")
          end

          StripeChargeProcessor.handle_stripe_event(stripe_event)
        end

        it "builds the charge event without an error code when last_payment_error is absent" do
          stripe_event["data"]["object"]["last_payment_error"] = nil

          expect(ChargeProcessor).to receive(:handle_event) do |event|
            expect(event.type).to eq(ChargeEvent::TYPE_PAYMENT_INTENT_FAILED)
            expect(event.extras).to be_nil
          end

          StripeChargeProcessor.handle_stripe_event(stripe_event)
        end

        it "leaves extras unset when last_payment_error carries neither a code nor a type" do
          stripe_event["data"]["object"]["last_payment_error"] = { "message" => "Something went wrong." }

          expect(ChargeProcessor).to receive(:handle_event) do |event|
            expect(event.type).to eq(ChargeEvent::TYPE_PAYMENT_INTENT_FAILED)
            expect(event.extras).to be_nil
          end

          StripeChargeProcessor.handle_stripe_event(stripe_event)
        end
      end
    end

    describe ".error_code_from_last_payment_error" do
      it "appends the decline code to the error code when both are present" do
        expect(described_class.error_code_from_last_payment_error(
                 "code" => "payment_method_provider_decline", "decline_code" => "insufficient_funds", "type" => "card_error"
               )).to eq("payment_method_provider_decline_insufficient_funds")
      end

      it "returns the bare error code when there is no decline code" do
        expect(described_class.error_code_from_last_payment_error(
                 "code" => "payment_intent_payment_attempt_failed", "type" => "invalid_request_error"
               )).to eq("payment_intent_payment_attempt_failed")
      end

      it "does not duplicate the code when the decline code repeats it" do
        expect(described_class.error_code_from_last_payment_error(
                 "code" => "generic_decline", "decline_code" => "generic_decline", "type" => "card_error"
               )).to eq("generic_decline")
      end

      it "falls back to the error type when Stripe sends no code" do
        expect(described_class.error_code_from_last_payment_error("type" => "card_error")).to eq("card_error")
      end

      it "returns nil when the error carries neither a code nor a type" do
        expect(described_class.error_code_from_last_payment_error({})).to be_nil
      end
    end

    describe "event object: dispute" do
      let(:stripe_charge_destination) { nil }
      let(:stripe_charge_application_fee) { nil }

      let(:stripe_charge) do
        stripe_charge = create_stripe_charge(
          StripePaymentMethodHelper.success_charge_disputed.to_stripejs_payment_method_id,
          currency: "usd",
          amount: 10_00,
          transfer_data: { destination: stripe_charge_destination },
          on_behalf_of: stripe_charge_destination,
          application_fee_amount: stripe_charge_application_fee
        )
        stripe_charge.refresh
        while stripe_charge.dispute.nil?
          print "⟳"
          stripe_charge.refresh
        end
        stripe_charge
      end

      let(:stripe_dispute) { Stripe::Dispute.retrieve(id: stripe_charge.dispute) }
      let(:stripe_charge_id) { stripe_charge.id }
      let(:stripe_dispute_id) { stripe_dispute.id }
      let(:stripe_event_object) { stripe_dispute }

      describe "event dispute updated" do
        let(:stripe_event_type) { "charge.dispute.updated" }

        describe "for a charge on Gumroads account" do
          it "tells the charge processor about the informational event" do
            expect(ChargeProcessor).to receive(:handle_event).with(an_instance_of(ChargeEvent)).and_call_original
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end
        end

        describe "for a charge on a managed account" do
          let(:stripe_managed_account) { create_verified_stripe_account(country: "CA", default_currency: Currency::CAD) }
          let(:stripe_charge_destination) { stripe_managed_account.id }

          it "tells the charge processor about the informational event" do
            expect(ChargeProcessor).to receive(:handle_event).with(an_instance_of(ChargeEvent)).and_call_original
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end
        end
      end

      describe "event dispute created" do
        let(:stripe_event_type) { "charge.dispute.created" }

        describe "for a charge on Gumroads account" do
          it "tells the charge processor that a dispute was created" do
            original_handle_event = ChargeProcessor.method(:handle_event)
            expect(ChargeProcessor).to(receive(:handle_event)) do |charge_event|
              expect(charge_event).to be_a(ChargeEvent)
              expect(charge_event.type).to eq(ChargeEvent::TYPE_DISPUTE_FORMALIZED)
              expect(charge_event.extras[:charge_processor_dispute_id]).to eq(stripe_dispute.id)
              expect(charge_event.extras[:reason]).to eq("fraudulent")
              expect(charge_event.flow_of_funds.issued_amount.currency).to eq(stripe_dispute.currency)
              expect(charge_event.flow_of_funds.issued_amount.cents).to eq(-1 * stripe_dispute.amount)
              expect(charge_event.flow_of_funds.settled_amount.currency).to eq(stripe_dispute.currency)
              expect(charge_event.flow_of_funds.settled_amount.cents).to eq(-1 * stripe_dispute.amount)
              expect(charge_event.flow_of_funds.gumroad_amount.currency).to eq(stripe_dispute.currency)
              expect(charge_event.flow_of_funds.gumroad_amount.cents).to eq(-1 * stripe_dispute.amount)
              expect(charge_event.flow_of_funds.merchant_account_gross_amount).to eq(nil)
              expect(charge_event.flow_of_funds.merchant_account_net_amount).to eq(nil)
              original_handle_event.call(charge_event)
            end
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end
        end

        describe "for a charge on a managed account" do
          let(:stripe_managed_account) { create_verified_stripe_account(country: "CA", default_currency: Currency::CAD) }
          let(:stripe_charge_destination) { stripe_managed_account.id }

          it "tells the charge processor about the informational event" do
            original_handle_event = ChargeProcessor.method(:handle_event)
            expect(ChargeProcessor).to(receive(:handle_event)) do |charge_event|
              expect(charge_event).to be_a(ChargeEvent)
              expect(charge_event.type).to eq(ChargeEvent::TYPE_INFORMATIONAL)
              expect(charge_event.extras[:charge_processor_dispute_id]).to eq(stripe_dispute.id)
              expect(charge_event.extras[:reason]).to eq("fraudulent")
              expect(charge_event.flow_of_funds).to eq(nil)
              original_handle_event.call(charge_event)
            end
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end
        end
      end

      describe "event dispute funds withdrawn" do
        let(:stripe_event_type) { "charge.dispute.funds_withdrawn" }

        describe "for a charge on Gumroads account" do
          it "tells the charge processor about the informational event" do
            original_handle_event = ChargeProcessor.method(:handle_event)
            expect(ChargeProcessor).to(receive(:handle_event)) do |charge_event|
              expect(charge_event).to be_a(ChargeEvent)
              expect(charge_event.type).to eq(ChargeEvent::TYPE_INFORMATIONAL)
              expect(charge_event.extras[:charge_processor_dispute_id]).to eq(stripe_dispute.id)
              expect(charge_event.extras[:reason]).to eq("fraudulent")
              expect(charge_event.flow_of_funds).to eq(nil)
              original_handle_event.call(charge_event)
            end
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end
        end

        describe "for a charge on a managed account" do
          let(:stripe_managed_account) { create_verified_stripe_account(country: "CA", default_currency: Currency::CAD) }
          let(:stripe_charge_destination) { stripe_managed_account.id }
          let(:stripe_charge_application_fee) { 1_00 }

          it "reverses the transfer and refunds the application fee" do
            original_stripe_charge_retrieve = Stripe::Charge.method(:retrieve)
            allow(Stripe::Charge).to receive(:retrieve).and_call_original
            expect(Stripe::Charge).to receive(:retrieve).with(hash_including(id: stripe_charge_id)) do |*args|
              stripe_charge_retrieved = original_stripe_charge_retrieve.call(*args)
              expect(stripe_charge_retrieved.transfer.reversals).to receive(:create).with(hash_including(refund_application_fee: true)).and_call_original
              stripe_charge_retrieved
            end
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end

          it "tells the charge processor that a dispute was created" do
            original_handle_event = ChargeProcessor.method(:handle_event)
            expect(ChargeProcessor).to(receive(:handle_event) do |charge_event|
              expect(charge_event).to be_a(ChargeEvent)
              expect(charge_event.type).to eq(ChargeEvent::TYPE_DISPUTE_FORMALIZED)
              expect(charge_event.extras[:charge_processor_dispute_id]).to eq(stripe_dispute.id)
              expect(charge_event.extras[:reason]).to eq("fraudulent")

              # flow of funds issued amount
              expect(charge_event.flow_of_funds.issued_amount.currency).to eq(stripe_dispute.currency)
              expect(charge_event.flow_of_funds.issued_amount.cents).to eq(-1 * stripe_dispute.amount)

              # flow of funds settled amount
              expect(charge_event.flow_of_funds.settled_amount.currency).to eq(stripe_dispute.balance_transactions.first.currency)
              expect(charge_event.flow_of_funds.settled_amount.cents).to eq(stripe_dispute.balance_transactions.first.amount)

              # flow of funds gumroad amount
              stripe_charge_application_fee = Stripe::ApplicationFee.retrieve(id: stripe_charge.application_fee, expand: %w[refunds.data.balance_transaction])
              expect(charge_event.flow_of_funds.gumroad_amount.currency).to eq(stripe_charge_application_fee.refunds.first.balance_transaction.currency)
              expect(charge_event.flow_of_funds.gumroad_amount.cents).to eq(stripe_charge_application_fee.refunds.first.balance_transaction.amount)

              # flow of funds merchant account amount
              stripe_charge_transfer = Stripe::Transfer.retrieve(id: stripe_charge.transfer)
              stripe_destination_payment = Stripe::Charge
                .retrieve({ id: stripe_charge_transfer.destination_payment,
                            expand: %w[refunds.data.balance_transaction application_fee.refunds] },
                          { stripe_account: stripe_charge_transfer.destination })
              stripe_destination_payment_bt = stripe_destination_payment.refunds.first.balance_transaction

              expect(charge_event.flow_of_funds.merchant_account_gross_amount.currency).to eq(stripe_destination_payment_bt.currency)
              expect(charge_event.flow_of_funds.merchant_account_gross_amount.cents).to eq(stripe_destination_payment_bt.amount)
              expect(charge_event.flow_of_funds.merchant_account_net_amount.currency).to eq(stripe_destination_payment_bt.currency)
              expect(charge_event.flow_of_funds.merchant_account_net_amount.cents).to eq(stripe_destination_payment_bt.amount + stripe_destination_payment.application_fee.refunds.first.amount)

              original_handle_event.call(charge_event)
            end)
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end

          describe "replaying the event" do
            before do
              StripeChargeProcessor.handle_stripe_event(stripe_event)
            end

            it "does not reverse the transfer or refund the application fee" do
              original_stripe_charge_retrieve = Stripe::Charge.method(:retrieve)
              allow(Stripe::Charge).to receive(:retrieve).and_call_original
              expect(Stripe::Charge).to receive(:retrieve).with(hash_including(id: stripe_charge_id)) do |*args|
                stripe_charge_retrieved = original_stripe_charge_retrieve.call(*args)
                expect(stripe_charge_retrieved.transfer.reversals).not_to receive(:create)
                stripe_charge_retrieved
              end
              StripeChargeProcessor.handle_stripe_event(stripe_event)
            end

            it "tells the charge processor that a dispute was created" do
              original_handle_event = ChargeProcessor.method(:handle_event)
              expect(ChargeProcessor).to(receive(:handle_event) do |charge_event|
                expect(charge_event).to be_a(ChargeEvent)
                expect(charge_event.type).to eq(ChargeEvent::TYPE_DISPUTE_FORMALIZED)
                expect(charge_event.extras[:charge_processor_dispute_id]).to eq(stripe_dispute.id)
                expect(charge_event.extras[:reason]).to eq("fraudulent")

                # flow of funds issued amount
                expect(charge_event.flow_of_funds.issued_amount.currency).to eq(stripe_dispute.currency)
                expect(charge_event.flow_of_funds.issued_amount.cents).to eq(-1 * stripe_dispute.amount)

                # flow of funds settled amount
                expect(charge_event.flow_of_funds.settled_amount.currency).to eq(stripe_dispute.balance_transactions.first.currency)
                expect(charge_event.flow_of_funds.settled_amount.cents).to eq(stripe_dispute.balance_transactions.first.amount)

                # flow of funds gumroad amount
                stripe_charge_application_fee = Stripe::ApplicationFee.retrieve(id: stripe_charge.application_fee, expand: %w[refunds.data.balance_transaction])
                expect(charge_event.flow_of_funds.gumroad_amount.currency).to eq(stripe_charge_application_fee.refunds.first.balance_transaction.currency)
                expect(charge_event.flow_of_funds.gumroad_amount.cents).to eq(stripe_charge_application_fee.refunds.first.balance_transaction.amount)

                # flow of funds merchant account amount
                stripe_charge_transfer = Stripe::Transfer.retrieve(id: stripe_charge.transfer)
                stripe_destination_payment = Stripe::Charge.retrieve({ id: stripe_charge_transfer.destination_payment, expand: %w[refunds.data.balance_transaction application_fee.refunds] },
                                                                     { stripe_account: stripe_charge_transfer.destination })

                stripe_destination_payment_bt = stripe_destination_payment.refunds.first.balance_transaction

                expect(charge_event.flow_of_funds.merchant_account_gross_amount.currency).to eq(stripe_destination_payment_bt.currency)
                expect(charge_event.flow_of_funds.merchant_account_gross_amount.cents).to eq(stripe_destination_payment_bt.amount)
                expect(charge_event.flow_of_funds.merchant_account_net_amount.currency).to eq(stripe_destination_payment_bt.currency)
                expect(charge_event.flow_of_funds.merchant_account_net_amount.cents).to eq(stripe_destination_payment_bt.amount + stripe_destination_payment.application_fee.refunds.first.amount)

                original_handle_event.call(charge_event)
              end)
              StripeChargeProcessor.handle_stripe_event(stripe_event)
            end
          end
        end

        describe "for a charge on managed account without on_behalf_of and application_fee_amount parameters" do
          let(:stripe_managed_account) { create_verified_stripe_account(country: "CA", default_currency: Currency::CAD) }
          let(:stripe_charge_destination) { stripe_managed_account.id }

          let(:stripe_charge) do
            stripe_charge = create_stripe_charge(
              StripePaymentMethodHelper.success_charge_disputed.to_stripejs_payment_method_id,
              currency: "usd",
              amount: 10_00,
              transfer_data: { destination: stripe_charge_destination, amount: 9_00 },
              )
            stripe_charge.refresh
            while stripe_charge.dispute.nil?
              print "⟳"
              stripe_charge.refresh
            end
            stripe_charge
          end

          it "reverses the transfer and refunds the application fee" do
            original_stripe_charge_retrieve = Stripe::Charge.method(:retrieve)
            allow(Stripe::Charge).to receive(:retrieve).and_call_original
            expect(Stripe::Charge).to receive(:retrieve).with(hash_including(id: stripe_charge_id)) do |*args|
              stripe_charge_retrieved = original_stripe_charge_retrieve.call(*args)
              expect(stripe_charge_retrieved.transfer.reversals).to receive(:create).with(hash_including(refund_application_fee: true)).and_call_original
              stripe_charge_retrieved
            end
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end

          it "tells the charge processor that a dispute was created" do
            original_handle_event = ChargeProcessor.method(:handle_event)
            expect(ChargeProcessor).to(receive(:handle_event) do |charge_event|
              expect(charge_event).to be_a(ChargeEvent)
              expect(charge_event.type).to eq(ChargeEvent::TYPE_DISPUTE_FORMALIZED)
              expect(charge_event.extras[:charge_processor_dispute_id]).to eq(stripe_dispute.id)
              expect(charge_event.extras[:reason]).to eq("fraudulent")

              # flow of funds issued amount
              expect(charge_event.flow_of_funds.issued_amount.currency).to eq(stripe_dispute.currency)
              expect(charge_event.flow_of_funds.issued_amount.cents).to eq(-1 * stripe_dispute.amount)

              # flow of funds settled amount
              expect(charge_event.flow_of_funds.settled_amount.currency).to eq(stripe_dispute.balance_transactions.first.currency)
              expect(charge_event.flow_of_funds.settled_amount.cents).to eq(stripe_dispute.balance_transactions.first.amount)

              stripe_charge_transfer = Stripe::Transfer.retrieve(id: stripe_charge.transfer)
              stripe_destination_payment = Stripe::Charge
                                             .retrieve({ id: stripe_charge_transfer.destination_payment,
                                                         expand: %w[refunds.data.balance_transaction application_fee.refunds] },
                                                       { stripe_account: stripe_charge_transfer.destination })
              stripe_destination_payment_bt = stripe_destination_payment.refunds.first.balance_transaction

              # flow of funds gumroad amount
              expect(charge_event.flow_of_funds.gumroad_amount.currency).to eq(stripe_charge.currency)
              expect(charge_event.flow_of_funds.gumroad_amount.cents).to eq(-1 * (stripe_charge.amount - stripe_charge_transfer.amount))

              # flow of funds merchant account amount
              expect(charge_event.flow_of_funds.merchant_account_gross_amount.currency).to eq(stripe_destination_payment_bt.currency)
              expect(charge_event.flow_of_funds.merchant_account_gross_amount.cents).to eq(stripe_destination_payment_bt.amount)
              expect(charge_event.flow_of_funds.merchant_account_net_amount.currency).to eq(stripe_destination_payment_bt.currency)
              expect(charge_event.flow_of_funds.merchant_account_net_amount.cents).to eq(stripe_destination_payment_bt.net)

              original_handle_event.call(charge_event)
            end)
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end
        end
      end

      describe "event dispute funds reinstated" do
        let(:stripe_event_type) { "charge.dispute.funds_reinstated" }

        before do
          Stripe::Dispute.update(stripe_dispute.id, { evidence: { uncategorized_text: "winning_evidence" } })
          stripe_dispute.refresh
          while stripe_dispute.status != "won"
            print "⟳"
            stripe_dispute.refresh
          end
          stripe_charge.refresh
        end

        describe "for a charge on Gumroads account" do
          it "tells the charge processor about the informational event" do
            original_handle_event = ChargeProcessor.method(:handle_event)
            expect(ChargeProcessor).to(receive(:handle_event)) do |charge_event|
              expect(charge_event).to be_a(ChargeEvent)
              expect(charge_event.type).to eq(ChargeEvent::TYPE_INFORMATIONAL)
              expect(charge_event.extras[:charge_processor_dispute_id]).to eq(stripe_dispute.id)
              expect(charge_event.flow_of_funds).to eq(nil)
              original_handle_event.call(charge_event)
            end
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end
        end

        describe "for a charge on a managed account" do
          let(:stripe_managed_account) do
            user = create(:user)
            create(:ach_account_stripe_succeed, user:)
            create(:merchant_account_stripe, user:)
          end
          let(:stripe_charge_destination) { stripe_managed_account.charge_processor_merchant_id }
          let(:stripe_charge_application_fee) { 1_00 }

          let(:stripe_charge_transfer_reversal) do
            stripe_charge_transfer = Stripe::Transfer.retrieve(stripe_charge.transfer)
            stripe_charge_transfer.reversals.first || stripe_charge_transfer.reversals.create(refund_application_fee: true, expand: %w[balance_transaction])
          end

          let(:stripe_charge_transfer_reversal_bt) do
            stripe_charge_transfer_reversal.balance_transaction
          end

          let(:purchase) do
            create(:purchase, total_transaction_cents: 10_00, stripe_transaction_id: stripe_charge.id)
          end

          before do
            allow(Stripe::Transfer).to receive(:list).and_return(Stripe::ListObject.construct_from(object: "list", data: [], has_more: false, url: "/v1/transfers"))
            stripe_charge_transfer_reversal
            stripe_charge.refresh
            purchase
          end

          it "creates a transfer for the funds" do
            expect(StripeTransferInternallyToCreator).to receive(:transfer_funds_to_account).with(
              message_why: "Dispute #{stripe_dispute_id} won",
              stripe_account_id: stripe_managed_account.charge_processor_merchant_id,
              currency: "usd",
              amount_cents: (purchase.total_transaction_cents - purchase.total_transaction_amount_for_gumroad_cents),
              related_charge_id: stripe_charge_id,
              idempotency_key: "dispute_funds_reinstated_transfer_#{stripe_dispute_id}"
            ).and_call_original
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end

          it "tells the charge processor that the dispute was won" do
            stripe_transfer = nil
            original_transfer_funds_to_account = StripeTransferInternallyToCreator.method(:transfer_funds_to_account)
            expect(StripeTransferInternallyToCreator).to(receive(:transfer_funds_to_account) do |*args, **kwargs|
              stripe_transfer = original_transfer_funds_to_account.call(*args, **kwargs)
            end)

            original_handle_event = ChargeProcessor.method(:handle_event)
            expect(ChargeProcessor).to(receive(:handle_event)) do |charge_event|
              expect(charge_event).to be_a(ChargeEvent)
              expect(charge_event.type).to eq(ChargeEvent::TYPE_DISPUTE_WON)
              expect(charge_event.extras[:charge_processor_dispute_id]).to eq(stripe_dispute.id)
              # flow of funds issued amount
              expect(charge_event.flow_of_funds.issued_amount.currency).to eq(stripe_dispute.currency)
              expect(charge_event.flow_of_funds.issued_amount.cents).to eq(stripe_dispute.amount)

              # flow of funds settled amount
              expect(charge_event.flow_of_funds.settled_amount.currency).to eq(stripe_dispute.balance_transactions.last.currency)
              expect(charge_event.flow_of_funds.settled_amount.cents).to eq(stripe_dispute.balance_transactions.last.amount)

              # flow of funds gumroad amount
              stripe_charge_application_fee = Stripe::ApplicationFee.retrieve(id: stripe_charge.application_fee, expand: %w[refunds.data.balance_transaction])
              expect(charge_event.flow_of_funds.gumroad_amount.currency).to eq(stripe_charge_application_fee.currency)
              expect(charge_event.flow_of_funds.gumroad_amount.cents).to eq(stripe_charge_application_fee.amount_refunded)

              # flow of funds merchant account amount
              stripe_destination_payment = Stripe::Charge.retrieve({ id: stripe_transfer.destination_payment, expand: %w[balance_transaction] }, { stripe_account: stripe_transfer.destination })
              expect(charge_event.flow_of_funds.merchant_account_gross_amount.currency).to eq(stripe_destination_payment.balance_transaction.currency)
              expect(charge_event.flow_of_funds.merchant_account_gross_amount.cents).to eq(stripe_destination_payment.balance_transaction.amount)
              expect(charge_event.flow_of_funds.merchant_account_net_amount.currency).to eq(stripe_destination_payment.balance_transaction.currency)
              expect(charge_event.flow_of_funds.merchant_account_net_amount.cents).to eq(stripe_destination_payment.balance_transaction.net)

              original_handle_event.call(charge_event)
            end
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end
        end

        describe "for a charge on a managed account without on_behalf_of and application_fee_amount parameters" do
          let(:stripe_charge) do
            stripe_payment_intent = create_stripe_payment_intent(
              StripePaymentMethodHelper.success_charge_disputed.to_stripejs_payment_method_id,
              currency: "usd",
              amount: 10_00,
              transfer_data: { destination: stripe_charge_destination, amount: 7_91 },
            )
            stripe_payment_intent.confirm
            stripe_charge = Stripe::Charge.retrieve(stripe_payment_intent.latest_charge)
            stripe_charge.refresh
            while stripe_charge.dispute.nil?
              print "⟳"
              stripe_charge.refresh
            end
            stripe_charge
          end

          let(:stripe_managed_account) do
            user = create(:user)
            create(:ach_account_stripe_succeed, user:)
            create(:merchant_account_stripe, user:)
          end
          let(:stripe_charge_destination) { stripe_managed_account.charge_processor_merchant_id }

          let(:stripe_charge_transfer) { Stripe::Transfer.retrieve(stripe_charge.transfer) }

          let(:stripe_charge_transfer_reversal) do
            stripe_charge_transfer = Stripe::Transfer.retrieve(stripe_charge.transfer)
            stripe_charge_transfer.reversals.first || stripe_charge_transfer.reversals.create(refund_application_fee: true, expand: %w[balance_transaction])
          end

          let(:stripe_charge_transfer_reversal_bt) do
            stripe_charge_transfer_reversal.balance_transaction
          end

          let(:purchase) do
            create(:purchase, price_cents: 10_00, total_transaction_cents: 10_00, stripe_transaction_id: stripe_charge.id)
          end

          before do
            allow(Stripe::Transfer).to receive(:list).and_return(Stripe::ListObject.construct_from(object: "list", data: [], has_more: false, url: "/v1/transfers"))
            stripe_charge_transfer_reversal
            stripe_charge.refresh
            purchase
          end

          it "creates a transfer for the funds" do
            expect(StripeTransferInternallyToCreator).to receive(:transfer_funds_to_account).with(
              message_why: "Dispute #{stripe_dispute_id} won",
              stripe_account_id: stripe_managed_account.charge_processor_merchant_id,
              currency: "usd",
              amount_cents: (purchase.total_transaction_cents - purchase.total_transaction_amount_for_gumroad_cents),
              related_charge_id: stripe_charge_id,
              idempotency_key: "dispute_funds_reinstated_transfer_#{stripe_dispute_id}"
            ).and_call_original
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end

          it "tells the charge processor that the dispute was won" do
            stripe_transfer = nil
            original_transfer_funds_to_account = StripeTransferInternallyToCreator.method(:transfer_funds_to_account)
            expect(StripeTransferInternallyToCreator).to(receive(:transfer_funds_to_account) do |*args, **kwargs|
              stripe_transfer = original_transfer_funds_to_account.call(*args, **kwargs)
            end)

            original_handle_event = ChargeProcessor.method(:handle_event)
            expect(ChargeProcessor).to(receive(:handle_event)) do |charge_event|
              expect(charge_event).to be_a(ChargeEvent)
              expect(charge_event.type).to eq(ChargeEvent::TYPE_DISPUTE_WON)
              expect(charge_event.extras[:charge_processor_dispute_id]).to eq(stripe_dispute.id)
              # flow of funds issued amount
              expect(charge_event.flow_of_funds.issued_amount.currency).to eq(stripe_dispute.currency)
              expect(charge_event.flow_of_funds.issued_amount.cents).to eq(stripe_dispute.amount)

              # flow of funds settled amount
              expect(charge_event.flow_of_funds.settled_amount.currency).to eq(stripe_dispute.balance_transactions.last.currency)
              expect(charge_event.flow_of_funds.settled_amount.cents).to eq(stripe_dispute.balance_transactions.last.amount)

              # flow of funds gumroad amount
              expect(charge_event.flow_of_funds.gumroad_amount.currency).to eq(stripe_charge.currency)
              expect(charge_event.flow_of_funds.gumroad_amount.cents).to eq(stripe_charge.amount - stripe_charge_transfer.amount) # $1.59 (gumroad fee of 12.9% +30c)

              # flow of funds merchant account amount
              stripe_destination_payment = Stripe::Charge.retrieve({ id: stripe_transfer.destination_payment, expand: %w[balance_transaction] }, { stripe_account: stripe_transfer.destination })
              expect(charge_event.flow_of_funds.merchant_account_gross_amount.currency).to eq(stripe_destination_payment.balance_transaction.currency)
              expect(charge_event.flow_of_funds.merchant_account_gross_amount.cents).to eq(stripe_destination_payment.balance_transaction.amount)
              expect(charge_event.flow_of_funds.merchant_account_net_amount.currency).to eq(stripe_destination_payment.balance_transaction.currency)
              expect(charge_event.flow_of_funds.merchant_account_net_amount.cents).to eq(stripe_destination_payment.balance_transaction.net)

              original_handle_event.call(charge_event)
            end
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end
        end
      end

      describe "event dispute funds reinstated for a fee-only reversal" do
        let(:stripe_event_type) { "charge.dispute.funds_reinstated" }

        # Stripe fires funds_reinstated for a dispute it closed lost when it reverses only the fee.
        let(:stripe_charge) do
          Stripe::Charge.construct_from(
            id: "ch_fee_only_reinstated",
            destination: "acct_fee_only_reinstated",
            currency: "usd",
            amount: 10_00,
            application_fee: Stripe::ApplicationFee.construct_from(id: "fee_fee_only_reinstated", currency: "usd", amount_refunded: 1_00),
            metadata: {}
          )
        end

        let(:stripe_dispute) do
          Stripe::Dispute.construct_from(
            id: "du_fee_only_reinstated",
            object: "dispute",
            charge: stripe_charge.id,
            status: "lost",
            currency: "usd",
            amount: 10_00,
            balance_transactions: [
              { id: "txn_dispute", amount: -10_00, currency: "usd", description: "Chargeback" },
              { id: "txn_fee_reversal", amount: 32, currency: "usd", description: nil, fee: -15_00 }
            ]
          )
        end

        let(:stripe_event_object) { stripe_dispute }
        let(:chargeable) { double(charged_amount_cents: 10_00, charged_gumroad_amount_cents: 1_00) }

        before do
          allow(Stripe::Dispute).to receive(:retrieve).and_return(stripe_dispute)
          allow(Stripe::Charge).to receive(:retrieve).and_return(stripe_charge)
          allow(Stripe::Transfer).to receive(:list).and_return(Stripe::ListObject.construct_from(object: "list", data: [], has_more: false, url: "/v1/transfers"))
          allow(Charge::Chargeable).to receive(:find_by_processor_transaction_id!).and_return(chargeable)
        end

        it "keeps the fee refund informational but alerts about the nonzero gross credit" do
          expect(StripeTransferInternallyToCreator).not_to receive(:transfer_funds_to_account)
          expect(ErrorNotifier).to receive(:notify).with(/Dispute du_fee_only_reinstated/, hash_including(balance_transactions: array_including(hash_including(amount: 32, fee: -15_00))))
          expect(ChargeProcessor).to receive(:handle_event) do |charge_event|
            expect(charge_event.type).to eq(ChargeEvent::TYPE_INFORMATIONAL)
          end
          StripeChargeProcessor.handle_stripe_event(stripe_event)
        end
      end

      describe "event dispute funds reinstated with ambiguous balance transactions" do
        let(:stripe_event_type) { "charge.dispute.funds_reinstated" }
        let(:stripe_charge) do
          Stripe::Charge.construct_from(id: "ch_ambiguous", destination: "acct_ambiguous", metadata: {})
        end
        let(:withdrawal) { { id: "txn_withdrawal", amount: -10_00, currency: "usd", description: "Chargeback withdrawal for ch_ambiguous", fee: 15_00 } }
        let(:fee_refund) { { id: "txn_fee", amount: 0, currency: "usd", description: nil, fee: -15_00 } }
        let(:balance_transactions) { [withdrawal, fee_refund] }
        let(:stripe_event_object) do
          Stripe::Dispute.construct_from(
            id: "du_ambiguous", object: "dispute", charge: stripe_charge.id, status: "lost",
            currency: "usd", amount: 10_00, balance_transactions:
          )
        end

        before do
          allow(Stripe::Dispute).to receive(:retrieve).and_return(stripe_event_object)
          allow(Stripe::Charge).to receive(:retrieve).and_return(stripe_charge)
          expect(StripeTransferInternallyToCreator).not_to receive(:transfer_funds_to_account)
        end

        it "keeps a zero-gross fee refund informational without alerting" do
          expect(ErrorNotifier).not_to receive(:notify)
          expect(ChargeProcessor).to receive(:handle_event) do |charge_event|
            expect(charge_event.type).to eq(ChargeEvent::TYPE_INFORMATIONAL)
          end

          StripeChargeProcessor.handle_stripe_event(stripe_event)
        end

        {
          "nil transactions" => -> { nil },
          "empty transactions" => -> { [] },
          "only the withdrawal" => -> { [withdrawal] },
          "a partial credit without a refunded fee" => -> { [withdrawal, fee_refund.merge(amount: 9_00, fee: 0)] },
          "a credit with no fee field" => -> { [withdrawal, fee_refund.except(:fee).merge(amount: 9_00)] },
          "multiple credits totaling the withdrawal" => -> { [withdrawal, fee_refund.merge(amount: 5_00), fee_refund.merge(id: "txn_other", amount: 5_00)] },
          "multiple withdrawals" => -> { [withdrawal, withdrawal.merge(id: "txn_other"), fee_refund] },
          "a fee credit in another currency" => -> { [withdrawal, fee_refund.merge(currency: "eur")] },
          "a credit without a currency" => -> { [withdrawal, fee_refund.merge(currency: nil)] },
          "a credit without an amount" => -> { [withdrawal, fee_refund.merge(amount: nil)] },
          "an unrecognized described credit" => -> { [withdrawal, fee_refund.merge(description: "Funds reinstated", amount: 9_00)] },
          "a full gross credit with a refunded fee" => -> { [withdrawal, fee_refund.merge(amount: 10_00)] },
          "a fee credit without a withdrawal" => -> { [fee_refund] }
        }.each do |shape, transactions|
          context "with #{shape}" do
            let(:balance_transactions) { instance_exec(&transactions) }

            it "alerts and raises before dispatching or transferring" do
              expect(ErrorNotifier).to receive(:notify).with(/Dispute du_ambiguous/, hash_including(dispute_status: "lost"))
              expect(ChargeProcessor).not_to receive(:handle_event)

              expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }
                .to raise_error(RuntimeError, /without a recognized Chargeback reversal/)
            end
          end
        end
      end

      describe "event dispute funds reinstated without a recognized Chargeback reversal" do
        let(:stripe_event_type) { "charge.dispute.funds_reinstated" }
        let(:stripe_charge_id) { "ch_unrecognized_reinstated" }
        let(:stripe_dispute_id) { "du_unrecognized_reinstated" }
        let(:stripe_dispute_status) { "won" }
        let(:reversal_description) { "Funds reinstated for #{stripe_charge_id}" }

        let(:stripe_charge) do
          Stripe::Charge.construct_from(
            id: stripe_charge_id,
            destination: "acct_unrecognized_reinstated",
            currency: "usd",
            amount: 10_00,
            application_fee: Stripe::ApplicationFee.construct_from(id: "fee_unrecognized_reinstated", currency: "usd", amount_refunded: 1_00),
            metadata: {}
          )
        end

        let(:stripe_dispute) do
          Stripe::Dispute.construct_from(
            id: stripe_dispute_id,
            object: "dispute",
            charge: stripe_charge_id,
            status: stripe_dispute_status,
            currency: "usd",
            amount: 10_00,
            balance_transactions: [
              { id: "txn_withdrawal", amount: -10_00, currency: "usd", description: "Chargeback withdrawal for #{stripe_charge_id}", fee: 15_00 },
              { id: "txn_reversal", amount: 10_00, currency: "usd", description: reversal_description, fee: -15_00 }
            ]
          )
        end

        let(:stripe_event_object) { stripe_dispute }
        let(:chargeable) { double(charged_amount_cents: 10_00, charged_gumroad_amount_cents: 1_00) }

        before do
          allow(Stripe::Dispute).to receive(:retrieve).and_return(stripe_dispute)
          allow(Stripe::Charge).to receive(:retrieve).and_return(stripe_charge)
          allow(Stripe::Transfer).to receive(:list).and_return(Stripe::ListObject.construct_from(object: "list", data: [], has_more: false, url: "/v1/transfers"))
          allow(Charge::Chargeable).to receive(:find_by_processor_transaction_id!).and_return(chargeable)
        end

        it "refuses to transfer, alerts with the dispute's balance transactions, and raises" do
          expect(StripeTransferInternallyToCreator).not_to receive(:transfer_funds_to_account)
          expect(ChargeProcessor).not_to receive(:handle_event)
          expect(ErrorNotifier).to receive(:notify).with(
            /Dispute du_unrecognized_reinstated \(won\).*without a recognized Chargeback reversal/,
            hash_including(
              stripe_event_id: stripe_event_id,
              dispute_status: "won",
              balance_transactions: [
                hash_including(id: "txn_withdrawal", amount: -10_00),
                hash_including(id: "txn_reversal", amount: 10_00, description: reversal_description)
              ]
            )
          )

          expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }
            .to raise_error(RuntimeError, /Dispute du_unrecognized_reinstated \(won\).*creator's share was not transferred/)
        end

        it "propagates the error out of HandleStripeEventWorker so Sidekiq retries the event" do
          expect(StripeTransferInternallyToCreator).not_to receive(:transfer_funds_to_account)
          allow(ErrorNotifier).to receive(:notify)

          expect { HandleStripeEventWorker.new.perform(stripe_event) }
            .to raise_error(RuntimeError, /Dispute du_unrecognized_reinstated/)
        end

        it "transfers once a retry sees the recognized reversal, under the same idempotency key" do
          recognized_dispute = Stripe::Dispute.construct_from(
            stripe_dispute.to_hash.merge(
              balance_transactions: [
                { id: "txn_withdrawal", amount: -10_00, currency: "usd", description: "Chargeback withdrawal for #{stripe_charge_id}", fee: 15_00 },
                { id: "txn_reversal", amount: 10_00, currency: "usd", description: "Chargeback reversal for #{stripe_charge_id}", fee: -15_00 }
              ]
            )
          )
          attempts = 0
          allow(Stripe::Dispute).to receive(:retrieve) do
            attempts += 1
            attempts == 1 ? stripe_dispute : recognized_dispute
          end
          allow(ErrorNotifier).to receive(:notify)

          stripe_transfer = Stripe::Transfer.construct_from(id: "tr_unrecognized_reinstated", destination: stripe_charge.destination, destination_payment: "py_unrecognized_reinstated")
          destination_payment = Stripe::Charge.construct_from(
            id: "py_unrecognized_reinstated",
            balance_transaction: { currency: "usd", amount: 9_00, net: 9_00 }
          )
          allow(Stripe::Charge).to receive(:retrieve) do |params, _options = nil|
            params[:id] == "py_unrecognized_reinstated" ? destination_payment : stripe_charge
          end
          expect(StripeTransferInternallyToCreator).to receive(:transfer_funds_to_account).once.with(
            message_why: "Dispute #{stripe_dispute_id} won",
            stripe_account_id: stripe_charge.destination,
            currency: "usd",
            amount_cents: 9_00,
            related_charge_id: stripe_charge_id,
            idempotency_key: "dispute_funds_reinstated_transfer_#{stripe_dispute_id}"
          ).and_return(stripe_transfer)
          expect(ChargeProcessor).to receive(:handle_event).once do |charge_event|
            expect(charge_event.type).to eq(ChargeEvent::TYPE_DISPUTE_WON)
            expect(charge_event.flow_of_funds.settled_amount.cents).to eq(10_00)
          end

          expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }.to raise_error(RuntimeError, /Dispute du_unrecognized_reinstated/)
          StripeChargeProcessor.handle_stripe_event(stripe_event)
        end

        context "when the dispute is lost but a balance transaction still credits the withdrawn amount" do
          let(:stripe_dispute_status) { "lost" }

          it "raises instead of treating the credit as a fee-only reversal" do
            expect(StripeTransferInternallyToCreator).not_to receive(:transfer_funds_to_account)
            expect(ChargeProcessor).not_to receive(:handle_event)
            expect(ErrorNotifier).to receive(:notify).with(/Dispute du_unrecognized_reinstated \(lost\)/, hash_including(dispute_status: "lost"))

            expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }
              .to raise_error(RuntimeError, /Dispute du_unrecognized_reinstated \(lost\)/)
          end
        end

        context "when a lost non-USD dispute is credited back in the settlement currency" do
          let(:stripe_dispute_status) { "lost" }
          let(:stripe_dispute) do
            # ¥1500 charge withdrawn as $10.00: the credit is numerically below the dispute amount, so only a
            # comparison against the withdrawal (same settlement currency) recognizes it as a reinstatement.
            Stripe::Dispute.construct_from(
              id: stripe_dispute_id,
              object: "dispute",
              charge: stripe_charge_id,
              status: stripe_dispute_status,
              currency: "jpy",
              amount: 1500,
              balance_transactions: [
                { id: "txn_withdrawal", amount: -10_00, currency: "usd", description: "Chargeback withdrawal for #{stripe_charge_id}", fee: 15_00 },
                { id: "txn_reversal", amount: 10_00, currency: "usd", description: reversal_description, fee: -15_00 }
              ]
            )
          end

          it "raises instead of treating the credit as a fee-only reversal" do
            expect(StripeTransferInternallyToCreator).not_to receive(:transfer_funds_to_account)
            expect(ChargeProcessor).not_to receive(:handle_event)
            expect(ErrorNotifier).to receive(:notify).with(/Dispute du_unrecognized_reinstated \(lost\)/, hash_including(dispute_status: "lost"))

            expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }
              .to raise_error(RuntimeError, /Dispute du_unrecognized_reinstated \(lost\)/)
          end
        end

        context "when the dispute is lost and carries no recognizable Chargeback withdrawal to compare against" do
          let(:stripe_dispute_status) { "lost" }
          let(:stripe_dispute) do
            Stripe::Dispute.construct_from(
              id: stripe_dispute_id,
              object: "dispute",
              charge: stripe_charge_id,
              status: stripe_dispute_status,
              currency: "usd",
              amount: 10_00,
              balance_transactions: [
                { id: "txn_dispute", amount: -10_00, currency: "usd", description: "Dispute", fee: 15_00 },
                { id: "txn_fee_reversal", amount: 32, currency: "usd", description: nil, fee: -15_00 }
              ]
            )
          end

          it "raises instead of assuming the reversal was fee-only" do
            expect(StripeTransferInternallyToCreator).not_to receive(:transfer_funds_to_account)
            expect(ChargeProcessor).not_to receive(:handle_event)
            expect(ErrorNotifier).to receive(:notify).with(/Dispute du_unrecognized_reinstated \(lost\)/, hash_including(dispute_status: "lost"))

            expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }
              .to raise_error(RuntimeError, /Dispute du_unrecognized_reinstated \(lost\)/)
          end
        end
      end

      describe "event dispute funds reinstated with a recognized Chargeback reversal on a dispute that is not yet closed" do
        let(:stripe_event_type) { "charge.dispute.funds_reinstated" }
        let(:stripe_charge_id) { "ch_reinstated_under_review" }
        let(:stripe_dispute_id) { "du_reinstated_under_review" }

        let(:stripe_charge) do
          Stripe::Charge.construct_from(
            id: stripe_charge_id,
            destination: "acct_reinstated_under_review",
            currency: "usd",
            amount: 10_00,
            application_fee: Stripe::ApplicationFee.construct_from(id: "fee_reinstated_under_review", currency: "usd", amount_refunded: 1_00),
            metadata: {}
          )
        end

        let(:stripe_dispute) do
          Stripe::Dispute.construct_from(
            id: stripe_dispute_id,
            object: "dispute",
            charge: stripe_charge_id,
            status: "under_review",
            currency: "usd",
            amount: 10_00,
            balance_transactions: [
              { id: "txn_withdrawal", amount: -10_00, currency: "usd", description: "Chargeback withdrawal for #{stripe_charge_id}", fee: 15_00 },
              { id: "txn_reversal", amount: 10_00, currency: "usd", description: "Chargeback reversal for #{stripe_charge_id}", fee: -15_00 }
            ]
          )
        end

        let(:stripe_event_object) { stripe_dispute }
        let(:chargeable) { double(charged_amount_cents: 10_00, charged_gumroad_amount_cents: 1_00) }
        let(:stripe_transfer) { Stripe::Transfer.construct_from(id: "tr_reinstated_under_review", destination: stripe_charge.destination, destination_payment: "py_reinstated_under_review") }
        let(:destination_payment) { Stripe::Charge.construct_from(id: "py_reinstated_under_review", balance_transaction: { currency: "usd", amount: 9_00, net: 9_00 }) }

        before do
          allow(Stripe::Dispute).to receive(:retrieve).and_return(stripe_dispute)
          allow(Stripe::Charge).to receive(:retrieve) do |params, _options = nil|
            params[:id] == "py_reinstated_under_review" ? destination_payment : stripe_charge
          end
          allow(Stripe::Transfer).to receive(:list).and_return(Stripe::ListObject.construct_from(object: "list", data: [], has_more: false, url: "/v1/transfers"))
          allow(Charge::Chargeable).to receive(:find_by_processor_transaction_id!).and_return(chargeable)
        end

        it "still transfers the creator's share and reports the dispute as won" do
          expect(ErrorNotifier).not_to receive(:notify)
          expect(StripeTransferInternallyToCreator).to receive(:transfer_funds_to_account).with(
            message_why: "Dispute #{stripe_dispute_id} won",
            stripe_account_id: stripe_charge.destination,
            currency: "usd",
            amount_cents: 9_00,
            related_charge_id: stripe_charge_id,
            idempotency_key: "dispute_funds_reinstated_transfer_#{stripe_dispute_id}"
          ).and_return(stripe_transfer)
          expect(ChargeProcessor).to receive(:handle_event) do |charge_event|
            expect(charge_event.type).to eq(ChargeEvent::TYPE_DISPUTE_WON)
            expect(charge_event.flow_of_funds.settled_amount.currency).to eq("usd")
            expect(charge_event.flow_of_funds.settled_amount.cents).to eq(10_00)
            expect(charge_event.flow_of_funds.gumroad_amount.cents).to eq(1_00)
          end

          StripeChargeProcessor.handle_stripe_event(stripe_event)
        end

        [
          "Your destination account needs to have at least one of the following capabilities enabled: transfers, crypto_transfers, legacy_payments",
          "No such destination: 'acct_reinstated_under_review'"
        ].each do |refusal|
          it "reports the dispute as won with the money left at Gumroad when Stripe refuses the transfer with '#{refusal.first(30)}'" do
            expect(StripeTransferInternallyToCreator).to receive(:transfer_funds_to_account).once.and_raise(Stripe::InvalidRequestError.new(refusal, nil))
            expect(ChargeProcessor).to receive(:handle_event) do |charge_event|
              expect(charge_event.type).to eq(ChargeEvent::TYPE_DISPUTE_WON)
              expect(charge_event.flow_of_funds.issued_amount.cents).to eq(10_00)
              expect(charge_event.flow_of_funds.settled_amount.cents).to eq(10_00)
              expect(charge_event.flow_of_funds.gumroad_amount.cents).to eq(1_00)
              expect(charge_event.flow_of_funds.merchant_account_gross_amount).to be_nil
              expect(charge_event.flow_of_funds.merchant_account_net_amount).to be_nil
            end

            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end
        end

        it "raises without booking when Stripe refuses the transfer for a reason that can pass" do
          allow(StripeTransferInternallyToCreator).to receive(:transfer_funds_to_account)
            .and_raise(Stripe::InvalidRequestError.new("You have insufficient available funds in your Stripe account.", nil))
          expect(ChargeProcessor).not_to receive(:handle_event)

          expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }.to raise_error(Stripe::InvalidRequestError, /insufficient/)
        end

        it "sends nothing when the win is already booked" do
          create(:dispute, state: "won", charge_processor_id: "stripe", charge_processor_dispute_id: stripe_dispute_id, purchase: create(:free_purchase))
          expect(StripeTransferInternallyToCreator).not_to receive(:transfer_funds_to_account)
          expect(ChargeProcessor).to receive(:handle_event) do |charge_event|
            expect(charge_event.type).to eq(ChargeEvent::TYPE_INFORMATIONAL)
          end

          StripeChargeProcessor.handle_stripe_event(stripe_event)
        end

        describe "when the event runs again after the key expired" do
          def transfers(*data)
            Stripe::ListObject.construct_from(object: "list", data:, has_more: false, url: "/v1/transfers")
          end

          def sent_transfer(overrides = {})
            { id: "tr_reinstated_under_review", object: "transfer", description: "Dispute #{stripe_dispute_id} won Related Charge ID: #{stripe_charge_id}.",
              amount: 9_00, amount_reversed: 0, destination: "acct_reinstated_under_review", destination_payment: "py_reinstated_under_review" }.merge(overrides)
          end

          it "books the transfer an earlier run sent instead of paying the creator again" do
            expect(Stripe::Transfer).to receive(:list)
              .with(hash_including(destination: "acct_reinstated_under_review"))
              .and_return(transfers(sent_transfer))
            expect(StripeTransferInternallyToCreator).not_to receive(:transfer_funds_to_account)
            expect(ChargeProcessor).to receive(:handle_event) do |charge_event|
              expect(charge_event.type).to eq(ChargeEvent::TYPE_DISPUTE_WON)
              expect(charge_event.flow_of_funds.merchant_account_net_amount.cents).to eq(9_00)
            end

            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end

          it "sends the transfer when the only ones found belong to other disputes" do
            allow(Stripe::Transfer).to receive(:list).and_return(
              transfers(
                sent_transfer(id: "tr_other", description: "Dispute #{stripe_dispute_id}x won Related Charge ID: ch_other."),
                sent_transfer(id: "tr_no_description", description: nil)
              )
            )
            expect(StripeTransferInternallyToCreator).to receive(:transfer_funds_to_account).once.and_return(stripe_transfer)
            allow(ChargeProcessor).to receive(:handle_event)

            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end

          it "raises without sending or booking when the earlier transfer was reversed" do
            allow(Stripe::Transfer).to receive(:list).and_return(transfers(sent_transfer(amount_reversed: 9_00)))
            expect(StripeTransferInternallyToCreator).not_to receive(:transfer_funds_to_account)
            expect(ChargeProcessor).not_to receive(:handle_event)

            expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }
              .to raise_error(RuntimeError, /tr_reinstated_under_review .* already sent and then reversed/)
          end
        end
      end

      describe "event dispute closed" do
        let(:stripe_event_type) { "charge.dispute.closed" }

        describe "in our favor" do
          describe "status 'won'" do
            before do
              Stripe::Dispute.update(stripe_dispute.id, { evidence: { uncategorized_text: "winning_evidence" } })
              stripe_dispute.refresh
              while stripe_dispute.status != "won"
                print "⟳"
                stripe_dispute.refresh
              end
              stripe_charge.refresh
            end

            describe "for a charge on Gumroads account" do
              it "tells the charge processor that the dispute was won" do
                original_handle_event = ChargeProcessor.method(:handle_event)
                expect(ChargeProcessor).to(receive(:handle_event)) do |charge_event|
                  expect(charge_event).to be_a(ChargeEvent)
                  expect(charge_event.type).to eq(ChargeEvent::TYPE_DISPUTE_WON)
                  expect(charge_event.extras[:charge_processor_dispute_id]).to eq(stripe_dispute.id)
                  expect(charge_event.flow_of_funds.issued_amount.currency).to eq(stripe_dispute.currency)
                  expect(charge_event.flow_of_funds.issued_amount.cents).to eq(stripe_dispute.amount)
                  expect(charge_event.flow_of_funds.settled_amount.currency).to eq(stripe_dispute.currency)
                  expect(charge_event.flow_of_funds.settled_amount.cents).to eq(stripe_dispute.amount)
                  expect(charge_event.flow_of_funds.gumroad_amount.currency).to eq(stripe_dispute.currency)
                  expect(charge_event.flow_of_funds.gumroad_amount.cents).to eq(stripe_dispute.amount)
                  expect(charge_event.flow_of_funds.merchant_account_gross_amount).to eq(nil)
                  expect(charge_event.flow_of_funds.merchant_account_net_amount).to eq(nil)
                  original_handle_event.call(charge_event)
                end
                StripeChargeProcessor.handle_stripe_event(stripe_event)
              end
            end

            describe "for a charge on a managed account" do
              let(:stripe_managed_account) { create_verified_stripe_account(country: "CA", default_currency: Currency::CAD) }
              let(:stripe_charge_destination) { stripe_managed_account.id }
              let(:stripe_charge_application_fee) { 1_00 }

              it "tells the charge processor about the informational event" do
                original_handle_event = ChargeProcessor.method(:handle_event)
                expect(ChargeProcessor).to(receive(:handle_event)) do |charge_event|
                  expect(charge_event).to be_a(ChargeEvent)
                  expect(charge_event.type).to eq(ChargeEvent::TYPE_INFORMATIONAL)
                  expect(charge_event.extras[:charge_processor_dispute_id]).to eq(stripe_dispute.id)
                  expect(charge_event.flow_of_funds).to eq(nil)
                  original_handle_event.call(charge_event)
                end
                StripeChargeProcessor.handle_stripe_event(stripe_event)
              end
            end
          end

          describe "status 'warning_closed'" do
            before do
              Stripe::Dispute.update(stripe_dispute.id, { evidence: { uncategorized_text: "winning_evidence" } })
              stripe_dispute.refresh
              while stripe_dispute.status != "won"
                print "⟳"
                stripe_dispute.refresh
              end
              stripe_charge.refresh
              allow_any_instance_of(Stripe::Dispute).to receive(:status).and_return("warning_closed")
            end

            describe "for a charge on Gumroads account" do
              it "tells the charge processor that hte dispute was won" do
                original_handle_event = ChargeProcessor.method(:handle_event)
                expect(ChargeProcessor).to(receive(:handle_event)) do |charge_event|
                  expect(charge_event).to be_a(ChargeEvent)
                  expect(charge_event.type).to eq(ChargeEvent::TYPE_DISPUTE_WON)
                  expect(charge_event.extras[:charge_processor_dispute_id]).to eq(stripe_dispute.id)
                  original_handle_event.call(charge_event)
                end
                StripeChargeProcessor.handle_stripe_event(stripe_event)
              end
            end

            describe "for a charge on a managed account" do
              let(:stripe_managed_account) { create_verified_stripe_account(country: "CA", default_currency: Currency::CAD) }
              let(:stripe_charge_destination) { stripe_managed_account.id }
              let(:stripe_charge_application_fee) { 1_00 }

              it "tells the charge processor about the informational event" do
                original_handle_event = ChargeProcessor.method(:handle_event)
                expect(ChargeProcessor).to(receive(:handle_event)) do |charge_event|
                  expect(charge_event).to be_a(ChargeEvent)
                  expect(charge_event.type).to eq(ChargeEvent::TYPE_INFORMATIONAL)
                  expect(charge_event.extras[:charge_processor_dispute_id]).to eq(stripe_dispute.id)
                  expect(charge_event.flow_of_funds).to eq(nil)
                  original_handle_event.call(charge_event)
                end
                StripeChargeProcessor.handle_stripe_event(stripe_event)
              end
            end
          end
        end

        describe "NOT in our favor" do
          describe "status 'lost'" do
            before do
              Stripe::Dispute.update(stripe_dispute.id, { evidence: { uncategorized_text: "losing_evidence" } })
              stripe_dispute.refresh
              while stripe_dispute.status != "lost"
                print "⟳"
                stripe_dispute.refresh
              end
              stripe_charge.refresh
            end

            describe "for a charge on Gumroads account" do
              before do
                allow(stripe_charge).to receive(:transfer_data).and_return(nil)
              end

              it "tells the charge processor the dispute was lost" do
                original_handle_event = ChargeProcessor.method(:handle_event)
                expect(ChargeProcessor).to(receive(:handle_event)) do |charge_event|
                  expect(charge_event).to be_a(ChargeEvent)
                  expect(charge_event.type).to eq(ChargeEvent::TYPE_DISPUTE_LOST)
                  expect(charge_event.extras[:charge_processor_dispute_id]).to eq(stripe_dispute.id)
                  expect(charge_event.flow_of_funds).to eq(nil)
                  original_handle_event.call(charge_event)
                end
                StripeChargeProcessor.handle_stripe_event(stripe_event)
              end
            end

            describe "for a charge on a managed account" do
              let(:stripe_managed_account) { create_verified_stripe_account(country: "CA", default_currency: Currency::CAD) }
              let(:stripe_charge_destination) { stripe_managed_account.id }
              let(:stripe_charge_application_fee) { 1_00 }

              it "tells the charge processor the dispute was lost" do
                original_handle_event = ChargeProcessor.method(:handle_event)
                expect(ChargeProcessor).to(receive(:handle_event)) do |charge_event|
                  expect(charge_event).to be_a(ChargeEvent)
                  expect(charge_event.type).to eq(ChargeEvent::TYPE_DISPUTE_LOST)
                  expect(charge_event.extras[:charge_processor_dispute_id]).to eq(stripe_dispute.id)
                  expect(charge_event.flow_of_funds).to eq(nil)
                  original_handle_event.call(charge_event)
                end
                StripeChargeProcessor.handle_stripe_event(stripe_event)
              end
            end
          end
        end
      end

      describe "event charge without charge id" do
        let(:stripe_event_type) { "charge.created" }
        let(:stripe_event_object) { { "object" => "charge" } }

        it "calls charge processors handle event with correct event info" do
          expect(ChargeProcessor).to_not(receive(:handle_event))
          expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }.to raise_error(RuntimeError)
        end
      end

      describe "event dispute lost on a charge that Gumroad holds" do
        let(:purchase) { create(:purchase, stripe_transaction_id: "ch_returned", chargeback_date: 1.month.ago) }
        let!(:dispute) do
          create(:dispute_formalized, purchase:, charge_processor_id: "stripe", charge_processor_dispute_id: "du_returned")
        end
        let(:withdrawal) { { id: "txn_withdrawal", amount: -10_00, currency: "usd", description: "Chargeback withdrawal for ch_returned", fee: 15_00 } }
        let(:reversal) { { id: "txn_reversal", amount: 9_60, currency: "usd", description: "Chargeback reversal for ch_returned", fee: 0 } }
        let(:balance_transactions) { [withdrawal, reversal] }
        let(:stripe_dispute_status) { "lost" }
        let(:stripe_event_type) { "charge.dispute.funds_reinstated" }
        let(:stripe_event_object) do
          Stripe::Dispute.construct_from(
            id: "du_returned", object: "dispute", charge: "ch_returned", status: stripe_dispute_status,
            currency: "usd", amount: 10_00, balance_transactions:
          )
        end
        let(:closed_event) { stripe_event.merge("id" => "evt_closed", "type" => "charge.dispute.closed") }

        before do
          allow(Stripe::Dispute).to receive(:retrieve).and_return(stripe_event_object)
          allow(Stripe::Charge).to receive(:retrieve).and_return(Stripe::Charge.construct_from(id: "ch_returned", destination: nil, metadata: {}))
        end

        def expect_seller_credited_once
          expect(Credit.where(dispute:).pluck(:user_id, :amount_cents)).to eq([[purchase.seller_id, purchase.payment_cents]])
          expect(dispute.reload.state).to eq("won")
          expect(purchase.reload.chargeback_reversed).to be(true)
        end

        it "credits the seller's full share when the money comes back after the loss was recorded" do
          dispute.mark_lost!

          StripeChargeProcessor.handle_stripe_event(stripe_event)

          expect_seller_credited_once
        end

        it "credits the seller once when Stripe delivers the return again" do
          dispute.mark_lost!

          2.times { StripeChargeProcessor.handle_stripe_event(stripe_event) }

          expect_seller_credited_once
        end

        it "credits the seller once when the return is handled before the close" do
          StripeChargeProcessor.handle_stripe_event(stripe_event)
          StripeChargeProcessor.handle_stripe_event(closed_event)

          expect_seller_credited_once
        end

        it "credits the seller once when the close is handled before the return" do
          StripeChargeProcessor.handle_stripe_event(closed_event)
          StripeChargeProcessor.handle_stripe_event(stripe_event)

          expect_seller_credited_once
        end

        %w[charge.dispute.funds_withdrawn charge.dispute.closed].each do |later_event_type|
          it "alerts on #{later_event_type} when Stripe took the money back after the seller was credited" do
            StripeChargeProcessor.handle_stripe_event(stripe_event)
            expect_seller_credited_once

            withdrawn_again = withdrawal.merge(id: "txn_again", amount: -9_60, description: "Adjustment for incorrect credit")
            allow(Stripe::Dispute).to receive(:retrieve).and_return(
              Stripe::Dispute.construct_from(stripe_event_object.to_hash.merge(balance_transactions: [withdrawal, reversal, withdrawn_again]))
            )
            expect(ErrorNotifier).to receive(:notify).once.with(/Dispute du_returned .*credit was not taken back/, anything)

            expect { StripeChargeProcessor.handle_stripe_event(stripe_event.merge("id" => "evt_later", "type" => later_event_type)) }
              .not_to change { Credit.count }
          end
        end

        it "stays quiet on the first withdrawal" do
          allow(Stripe::Dispute).to receive(:retrieve).and_return(
            Stripe::Dispute.construct_from(stripe_event_object.to_hash.merge(balance_transactions: [withdrawal]))
          )
          expect(ErrorNotifier).not_to receive(:notify)

          StripeChargeProcessor.handle_stripe_event(stripe_event.merge("type" => "charge.dispute.funds_withdrawn"))
          expect(dispute.reload.state).to eq("formalized")
        end

        it "does not credit a lost dispute that already has a credit" do
          StripeChargeProcessor.handle_stripe_event(stripe_event)
          dispute.reload.mark_lost!

          expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }.not_to change { Credit.count }
          expect(dispute.reload.state).to eq("lost")
        end

        context "when the disputed sale is a membership" do
          let(:purchase) do
            create(:membership_purchase, stripe_transaction_id: "ch_returned", price_cents: 100, chargeback_date: 1.month.ago)
          end

          it "credits the seller and does not restart the membership" do
            dispute.mark_lost!
            purchase.subscription.cancel_effective_immediately!

            StripeChargeProcessor.handle_stripe_event(stripe_event)

            expect_seller_credited_once
            expect(purchase.subscription.reload).not_to be_alive
          end
        end

        context "when Stripe shows the dispute as won" do
          let(:stripe_dispute_status) { "won" }

          it "leaves the credit to the close" do
            expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }.not_to change { Credit.count }
            expect(dispute.reload.state).to eq("formalized")

            StripeChargeProcessor.handle_stripe_event(closed_event)
            expect_seller_credited_once
          end
        end

        {
          "withdrew the returned money again" => -> { [withdrawal, reversal, withdrawal.merge(id: "txn_again", amount: -9_60, description: "Adjustment for incorrect credit")] },
          "returned only its fee" => -> { [withdrawal, reversal.merge(amount: 0, description: nil, fee: -15_00)] },
        }.each do |shape, transactions|
          context "when Stripe #{shape}" do
            let(:balance_transactions) { instance_exec(&transactions) }

            it "records the loss without a credit or an alert" do
              expect(ErrorNotifier).not_to receive(:notify)

              StripeChargeProcessor.handle_stripe_event(stripe_event)
              expect(dispute.reload.state).to eq("formalized")
              StripeChargeProcessor.handle_stripe_event(closed_event)

              expect(dispute.reload.state).to eq("lost")
              expect(Credit.where(dispute:)).to be_empty
            end
          end
        end

        {
          "returned a small part" => -> { [withdrawal, reversal.merge(amount: 2_00)] },
          "returned just under the share that is credited" => -> { [withdrawal, reversal.merge(amount: 8_99)] },
          "sent amounts in two currencies" => -> { [withdrawal, reversal.merge(currency: "eur")] },
          "sent no amounts" => -> { [] },
        }.each do |shape, transactions|
          context "when Stripe #{shape}" do
            let(:balance_transactions) { instance_exec(&transactions) }

            it "alerts once and does not credit the seller" do
              expect(ErrorNotifier).to receive(:notify).once.with(/Dispute du_returned .*not credited/, hash_including(dispute_status: "lost"))

              StripeChargeProcessor.handle_stripe_event(closed_event)
              StripeChargeProcessor.handle_stripe_event(stripe_event)

              expect(dispute.reload.state).to eq("lost")
              expect(Credit.where(dispute:)).to be_empty
            end
          end
        end

        it "stays quiet for a dispute that is not recorded here" do
          dispute.destroy!
          expect(ErrorNotifier).not_to receive(:notify)
          expect(ChargeProcessor).to receive(:handle_event) do |charge_event|
            expect(charge_event.type).to eq(ChargeEvent::TYPE_INFORMATIONAL)
          end

          StripeChargeProcessor.handle_stripe_event(stripe_event)
        end
      end

      describe "event dispute without charge id" do
        let(:stripe_event_type) { "charge.dispute.created" }
        let(:stripe_event_object) { { "object" => "dispute", "status" => "lost" } }

        it "calls charge processors handle event with correct event info" do
          expect(ChargeProcessor).to_not(receive(:handle_event))
          expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }.to raise_error(RuntimeError)
        end
      end

      describe "event distpute without created at" do
        let(:stripe_event) do
          {
            "id" => stripe_event_id,
            "type" => "charge.created",
            "data" => {
              "object" => {
                "object" => "dispute",
                "charge" => stripe_charge_id,
                "status" => "lost"
              }
            }
          }
        end

        it "calls charge processors handle event with correct event info" do
          expect(ChargeProcessor).to_not(receive(:handle_event))
          expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }.to raise_error(RuntimeError)
        end
      end
    end

    describe "event object: radar.early_fraud_warning.created" do
      let(:stripe_event) do
        {
          "id" => "evt_0O3PbG9e1RjUNIyYItGXQT4B",
          "object" => "event",
          "api_version" => "2020-08-27",
          "created" => 1697834837,
          "data" => {
            "object" => {
              "id" => "issfr_0O3PbF9e1RjUNIyYjsCznU4B",
              "object" => "radar.early_fraud_warning",
              "actionable" => true,
              "charge" => "ch_2O3PbE9e1RjUNIyY0ebHhJhd",
              "created" => 1697834837,
              "fraud_type" => "made_with_stolen_card",
              "livemode" => false,
              "payment_intent" => "pi_2O3PbE9e1RjUNIyY0KW85WwA"
            }
          },
          "livemode" => false,
          "pending_webhooks" => 4,
          "request" => {
            "id" => "req_TEsAQWMkc05z6a",
            "idempotency_key" => "551e860e-5ce1-44dc-9023-4343f8b4977e"
          },
          "type" => "radar.early_fraud_warning.created"
        }
      end

      it "calls StripeChargeRadarProcessor.handle_stripe_event" do
        expect(StripeChargeRadarProcessor).to receive(:handle_event).with(stripe_event)
        StripeChargeProcessor.handle_stripe_event(stripe_event)
      end
    end

    describe "event capital.financing_transaction.created" do
      let(:creator) { create(:user) }
      let!(:merchant_account) { create(:merchant_account_stripe, user: creator, charge_processor_merchant_id: "acct_1JrazyS8k6Whriun") }

      describe "automatic withholding" do
        let!(:purchase) { create(:purchase, link: create(:product, user: creator), stripe_transaction_id: "ch_2QbmSC9e1RjUNIyY0bwaBdlS") }
        let(:stripe_event_params) do
          {
            "id": "evt_0QbmSZ9e1RjUNIyYopDHaLso",
            "object": "event",
            "api_version": "2023-10-16",
            "created": 1735578535,
            "data": {
              "object": {
                "id": "cptxn_1QbmSXS8k6WhriunIVbsV0S9",
                "object": "capital.financing_transaction",
                "account": "acct_1JrazyS8k6Whriun",
                "created_at": 1735578533,
                "details": {
                  "advance_amount": 14758,
                  "currency": "usd",
                  "fee_amount": 2656,
                  "linked_payment": "py_1QbmSES8k6WhriunD6ohMQaz",
                  "reason": "automatic_withholding",
                  "total_amount": 17414,
                  "transaction": {
                    "charge": "py_1QbmSES8k6WhriunD6ohMQaz"
                  }
                },
                "financing_offer": "financingoffer_0Pjsux9e1RjUNIyY0Ual3J91",
                "legacy_balance_transaction_source": "flxlnpd_1QbmSYS8k6Whriun0NGa5XKU",
                "livemode": true,
                "type": "payment",
                "user_facing_description": "Paydown of your loan"
              }
            },
            "livemode": true,
            "pending_webhooks": 1,
            "request": {
              "id": nil,
              "idempotency_key": nil
            },
            "type": "capital.financing_transaction.created"
          }
        end
        let!(:stripe_event) { Stripe::Util.convert_to_stripe_object(stripe_event_params, {}) }

        it "adds a negative credit if not already done for this paydown" do
          expect(Stripe::Charge).to receive(:retrieve).with("py_1QbmSES8k6WhriunD6ohMQaz", { stripe_account: "acct_1JrazyS8k6Whriun" }).and_return(double(source_transfer: "tr_1QbmSXS8k6WhriunIVbsV0S9"))
          expect(Stripe::Transfer).to receive(:retrieve).with("tr_1QbmSXS8k6WhriunIVbsV0S9").and_return(double(source_transaction: "ch_2QbmSC9e1RjUNIyY0bwaBdlS"))

          expect do
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end.to change { Credit.count }.by(1)

          credit = Credit.last
          expect(credit.amount_cents).to eq(-17414)
          expect(credit.merchant_account).to eq(merchant_account)
          expect(credit.financing_paydown_purchase).to eq(purchase)
          expect(credit.stripe_loan_paydown_id).to eq("cptxn_1QbmSXS8k6WhriunIVbsV0S9")

          expect do
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end.not_to change { Credit.count }
        end

        it "does not add another negative credit if one is already added for this paydown" do
          create(:credit,
                 user: creator,
                 merchant_account: merchant_account,
                 financing_paydown_purchase: purchase,
                 stripe_loan_paydown_id: "cptxn_1QbmSXS8k6WhriunIVbsV0S9",
                 amount_cents: -17414)

          expect(Stripe::Charge).not_to receive(:retrieve)
          expect(Stripe::Transfer).not_to receive(:retrieve)

          expect do
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end.not_to change { Credit.count }
        end
      end

      describe "manual paydown" do
        let(:stripe_event_params) do
          {
            "id": "evt_0QYGAQ9e1RjUNIyYf54eCbYR",
            "object": "event",
            "api_version": "2023-10-16",
            "created": 1734739418,
            "data": {
              "object": {
                "id": "cptxn_1QYGAMS8k6Whriun3Ks2V9XM",
                "object": "capital.financing_transaction",
                "account": "acct_1JrazyS8k6Whriun",
                "created_at": 1734739414,
                "details": {
                  "advance_amount": 186573,
                  "currency": "usd",
                  "fee_amount": 33583,
                  "reason": "collection",
                  "total_amount": 220156
                },
                "financing_offer": "financingoffer_0Pjsux9e1RjUNIyY0Ual3J91",
                "legacy_balance_transaction_source": "flxlnpd_1QYGAMS8k6WhriunjwlD8pdL",
                "livemode": true,
                "type": "payment",
                "user_facing_description": "Forced debit from Stripe Payments"
              }
            },
            "livemode": true,
            "pending_webhooks": 1,
            "request": {
              "id": nil,
              "idempotency_key": nil
            },
            "type": "capital.financing_transaction.created"
          }
        end
        let!(:stripe_event) { Stripe::Util.convert_to_stripe_object(stripe_event_params, {}) }

        it "adds a negative credit if not already done for this paydown" do
          admin = create(:admin_user)
          stub_const("GUMROAD_ADMIN_ID", admin.id)

          expect do
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end.to change { Credit.count }.by(1)

          credit = Credit.last
          expect(credit.amount_cents).to eq(-220156)
          expect(credit.merchant_account).to eq(merchant_account)
          expect(credit.crediting_user).to eq(admin)
          expect(credit.stripe_loan_paydown_id).to eq("cptxn_1QYGAMS8k6Whriun3Ks2V9XM")

          expect do
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end.not_to change { Credit.count }
        end

        it "does not add another negative credit if one is already added for this paydown" do
          create(:credit,
                 user: creator,
                 merchant_account: merchant_account,
                 stripe_loan_paydown_id: "cptxn_1QYGAMS8k6Whriun3Ks2V9XM",
                 amount_cents: -220156)

          expect do
            StripeChargeProcessor.handle_stripe_event(stripe_event)
          end.not_to change { Credit.count }
        end

        describe "when the description does not say where the money came from" do
          let!(:merchant_account) { create(:merchant_account, user: creator, charge_processor_merchant_id: "acct_1JrazyS8k6Whriun") }
          let(:payment) { stripe_event["data"]["object"] }
          let(:source) { "flxlnpd_1QYGAMS8k6WhriunjwlD8pdL" }
          let(:from_stripe_balance) { "Fund withheld to pay down flex loan flxln_1Example" }
          let(:from_bank) { "Withheld funds from pndngpd_1Example to pay down flex loan flxln_1Example" }
          let(:admin) { create(:admin_user) }

          before do
            stub_const("GUMROAD_ADMIN_ID", admin.id)
            payment["details"]["reason"] = "user_initiated"
            payment["user_facing_description"] = "Manual paydown of a custom amount."
          end

          def stub_balance_transactions(*transactions)
            allow(Stripe::BalanceTransaction).to receive(:list).with(
              { type: "financing_paydown", created: { gte: 1734739114, lte: 1734739714 }, limit: 100 },
              { stripe_account: "acct_1JrazyS8k6Whriun" }
            ).and_return(double(auto_paging_each: transactions.map { |attrs| double(source:, net: -220156, **attrs) }.each))
          end

          it "books a repayment the seller made from her Stripe balance, once" do
            stub_balance_transactions({ source: "flxlnpd_other", description: from_bank }, { description: from_stripe_balance })

            expect do
              2.times { StripeChargeProcessor.handle_stripe_event(stripe_event) }
            end.to change { Credit.count }.by(1)

            credit = Credit.last
            expect(credit.amount_cents).to eq(-220156)
            expect(credit.merchant_account).to eq(merchant_account)
            expect(credit.crediting_user).to eq(admin)
            expect(credit.stripe_loan_paydown_id).to eq("cptxn_1QYGAMS8k6Whriun3Ks2V9XM")
            expect(credit.balance.date).to eq(Date.new(2024, 12, 21))
            expect(credit.balance.amount_cents).to eq(-220156)
            expect(credit.balance.holding_amount_cents).to eq(-220156)
          end

          it "does not book a repayment the seller made from her bank" do
            stub_balance_transactions({ description: from_bank })

            expect do
              StripeChargeProcessor.handle_stripe_event(stripe_event)
            end.not_to change { [Credit.count, BalanceTransaction.count] }
          end

          it "does not book a minimum payment Stripe collected from the seller's bank" do
            payment["details"]["reason"] = "collection"
            payment["user_facing_description"] = "Debit to meet minimum payment"
            stub_balance_transactions({ description: from_bank })

            expect do
              StripeChargeProcessor.handle_stripe_event(stripe_event)
            end.not_to change { [Credit.count, BalanceTransaction.count] }
          end

          it "books a minimum payment Stripe collected from the Stripe balance" do
            payment["details"]["reason"] = "collection"
            payment["user_facing_description"] = "Debit to meet minimum payment"
            stub_balance_transactions({ description: from_stripe_balance })

            expect do
              StripeChargeProcessor.handle_stripe_event(stripe_event)
            end.to change { creator.credits.sum(:amount_cents) }.by(-220156)
          end

          it "raises, booking nothing, when the funding cannot be proven" do
            [
              [[], /has no balance transaction yet/],
              [[{ source: "flxlnpd_other", description: from_stripe_balance }], /has no balance transaction yet/],
              [[{ net: -220155, description: from_stripe_balance }], /does not match its balance transaction amount/],
              [[{ description: "Withheld funds from py_1Example to pay down flex loan flxln_1Example" }], /unknown funding source/],
              [[{ description: nil }], /unknown funding source/],
            ].each do |transactions, message|
              stub_balance_transactions(*transactions)
              expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }.to raise_error(message)
            end

            expect(Credit.count).to eq(0)
          end

          describe "when Stripe names no balance transaction source, as on newer loans" do
            let(:from_stripe_balance) { "Fund withheld to pay down financing cadv_1Example" }
            let(:from_bank) { "Withheld funds from pndngpd_1Example to pay down financing cadv_1Example" }
            let(:from_sale) { "Withheld funds from py_1Example to pay down financing cadv_1Example" }

            before { payment["legacy_balance_transaction_source"] = nil }

            it "books a repayment made from the Stripe balance, matched by its amount" do
              stub_balance_transactions(
                { source: nil, description: from_sale },
                { source: nil, net: -100, description: from_bank },
                { source: "flxlnpd_other", description: from_bank },
                { source: nil, description: from_stripe_balance }
              )

              expect do
                2.times { StripeChargeProcessor.handle_stripe_event(stripe_event) }
              end.to change { creator.credits.sum(:amount_cents) }.by(-220156)
            end

            it "does not book a repayment made from the seller's bank" do
              stub_balance_transactions({ source: nil, description: from_bank })

              expect do
                StripeChargeProcessor.handle_stripe_event(stripe_event)
              end.not_to change { [Credit.count, BalanceTransaction.count] }
            end

            it "raises, booking nothing, when the funding cannot be proven" do
              [
                [[{ source: nil, description: from_sale }], /has no balance transaction yet/],
                [[{ source: nil, net: -220155, description: from_stripe_balance }], /has no balance transaction yet/],
                [[{ source: "flxlnpd_other", description: from_stripe_balance }], /has no balance transaction yet/],
                [[{ source: nil, description: nil }], /unknown funding source/],
                [[{ source: nil, description: from_bank }, { source: nil, description: from_stripe_balance }], /different funding/],
              ].each do |transactions, message|
                stub_balance_transactions(*transactions)
                expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }.to raise_error(message)
              end
              expect(Credit.count).to eq(0)
            end
          end

          it "finishes a repayment whose first delivery stopped before the balance changed" do
            stub_balance_transactions({ description: from_stripe_balance })
            allow_any_instance_of(BalanceTransaction).to receive(:update_balance!).and_raise(ActiveRecord::LockWaitTimeout)
            expect { StripeChargeProcessor.handle_stripe_event(stripe_event) }.to raise_error(ActiveRecord::LockWaitTimeout)
            allow_any_instance_of(BalanceTransaction).to receive(:update_balance!).and_call_original

            2.times { StripeChargeProcessor.handle_stripe_event(stripe_event) }

            credit = creator.credits.sole
            expect(credit.balance).to eq(credit.balance_transaction.balance)
            expect(creator.balances.sum(:amount_cents)).to eq(-220156)
          end
        end
      end

      describe "a repayment Stripe returned" do
        let!(:merchant_account) { create(:merchant_account, user: creator, charge_processor_merchant_id: "acct_1JrazyS8k6Whriun", currency:) }
        let(:currency) { "usd" }
        let(:returned_at) { 1734800000 }
        let(:source) { "flxlnpdrev_1Example" }
        let(:reversal) { stripe_event["data"]["object"] }
        let(:cancelling) { { net: -5000, source: "flxln_mpcf_1Example", description: "Minimum payment reversal of loan flxln_1Example" } }
        let(:stripe_event) do
          Stripe::Util.convert_to_stripe_object(
            {
              id: "evt_1Example", object: "event", created: returned_at + 4, type: "capital.financing_transaction.created",
              data: {
                object: {
                  id: "cptxn_return", object: "capital.financing_transaction", account: "acct_1JrazyS8k6Whriun", created_at: returned_at,
                  type: "reversal", legacy_balance_transaction_source: source, user_facing_description: "Paydown reversal of forced debit",
                  details: { currency:, reason: "requested_by_user", reversed_transaction: "cptxn_repayment", total_amount: 5000 }
                }
              }
            }, {}
          )
        end

        before { stub_const("GUMROAD_ADMIN_ID", create(:admin_user).id) }

        def deliver(id: "cptxn_return")
          event = Stripe::Util.convert_to_stripe_object(stripe_event.to_hash.deep_merge(data: { object: { id: } }), {})
          StripeChargeProcessor.handle_stripe_event(event)
        end

        def deduct_repayment(amount_cents: -5000)
          Credit.create_for_manual_paydown_on_stripe_loan!(amount_cents:, merchant_account:, stripe_loan_paydown_id: "cptxn_repayment")
        end

        def stub_balance_transactions(*transactions)
          allow(Stripe::BalanceTransaction).to receive(:list).with(
            { type: "financing_paydown_reversal", created: { gte: returned_at - 300, lte: returned_at + 300 }, limit: 100 },
            { stripe_account: "acct_1JrazyS8k6Whriun" }
          ).and_return(double(auto_paging_each: transactions.map { |attrs| double(source:, net: 5000, description: "Paydown reversal", **attrs) }.each))
        end

        it "credits the seller once, however often the webhook arrives" do
          deduct_repayment
          stub_balance_transactions({ source: "flxlnpdrev_other", net: 300 }, {})

          3.times { deliver }

          credit = creator.credits.where(amount_cents: 1..).sole
          expect(credit).to have_attributes(amount_cents: 5000, merchant_account:, stripe_loan_paydown_id: "cptxn_return",
                                            stripe_loan_returned_paydown_id: "cptxn_repayment")
          expect(credit.balance).to eq(credit.balance_transaction.balance)
          expect(creator.balances.sum(:amount_cents)).to eq(0)
          expect(creator.balances.sum(:holding_amount_cents)).to eq(0)
        end

        it "credits a returned withholding that was taken from a sale" do
          purchase = create(:purchase, link: create(:product, user: creator), succeeded_at: Time.current)
          Credit.create_for_financing_paydown!(purchase:, amount_cents: -5000, merchant_account:, stripe_loan_paydown_id: "cptxn_repayment", deducted_at: returned_at - 60)
          stub_balance_transactions({})

          expect { 2.times { deliver } }.to change { creator.balances.sum(:amount_cents) }.by(5000)
        end

        it "books nothing when a bank debit failed, because its two balance transactions cancel out" do
          reversal["details"]["reason"] = "collection_failure"
          stub_balance_transactions({ description: "Failure to collect your past due minimum payment" }, cancelling)

          expect { deliver }.not_to change { [Credit.count, BalanceTransaction.count] }
        end

        it "raises until the repayment is deducted, then credits it" do
          stub_balance_transactions({})
          expect { deliver }.to raise_error(/cptxn_repayment is not deducted yet/)
          expect(Credit.count).to eq(0)

          deduct_repayment
          expect { deliver }.to change { creator.balances.sum(:amount_cents) }.from(-5000).to(0)
        end

        it "raises when the repayment was saved but never reached the balance" do
          deduct_repayment.update_columns(balance_id: nil)
          stub_balance_transactions({})

          expect { deliver }.to raise_error(/is not deducted yet/)
        end

        it "raises, booking nothing, when Stripe does not prove the money came back" do
          deduct_repayment
          [
            ["requested_by_user", [], /has no balance transaction yet/],
            ["requested_by_user", [{ source: "flxlnpdrev_other" }], /has no balance transaction yet/],
            ["requested_by_user", [{ net: 4999 }], /does not match its balance transaction amount/],
            ["requested_by_user", [{}, {}], /matches several balance transactions/],
            ["requested_by_user", [{}, cancelling], /has a cancelling balance transaction/],
            ["collection_failure", [{}], /no cancelling balance transaction yet/],
            ["collection_failure", [{}, cancelling.merge(net: -4999)], /no cancelling balance transaction yet/],
            ["something_new", [{}], /has an unknown reason/],
          ].each do |reason, transactions, message|
            reversal["details"]["reason"] = reason
            stub_balance_transactions(*transactions)
            expect { deliver }.to raise_error(message)
          end

          expect(creator.credits.count).to eq(1)
        end

        it "matches the balance transaction by amount when the return names no source" do
          deduct_repayment
          reversal["legacy_balance_transaction_source"] = nil
          stub_balance_transactions({ source: nil, net: 300 }, { source: "flxlnpdrev_other" }, { source: nil })

          expect { deliver }.to change { creator.balances.sum(:amount_cents) }.by(5000)
        end

        it "never credits more than was deducted" do
          deduct_repayment(amount_cents: -8000)
          stub_balance_transactions({})
          deliver

          expect { deliver(id: "cptxn_second_return") }.to raise_error(/does not fit the repayment/)
          expect(creator.balances.sum(:amount_cents)).to eq(-3000)
        end

        it "finishes a return whose first delivery stopped before the balance changed" do
          deduct_repayment
          stub_balance_transactions({})
          allow_any_instance_of(BalanceTransaction).to receive(:update_balance!).and_raise(ActiveRecord::LockWaitTimeout)
          expect { deliver }.to raise_error(ActiveRecord::LockWaitTimeout)
          allow_any_instance_of(BalanceTransaction).to receive(:update_balance!).and_call_original

          expect { 2.times { deliver } }.to change { creator.balances.sum(:amount_cents) }.from(-5000).to(0)
        end

        describe "in another currency" do
          let(:currency) { "gbp" }

          it "uses the rate of the repayment, so partial returns add up to it exactly" do
            allow_any_instance_of(Credit).to receive(:get_rate).and_return("0.7")
            deduct_repayment(amount_cents: -10_000)
            allow_any_instance_of(Credit).to receive(:get_rate).and_return("0.9")
            stub_balance_transactions({})

            deliver
            expect(creator.credits.last.amount_cents).to eq(7143)
            deliver(id: "cptxn_second_return")

            expect(creator.credits.sum(:amount_cents)).to eq(0)
            expect(creator.balances.sum(:amount_cents)).to eq(0)
            expect(creator.balances.sum(:holding_amount_cents)).to eq(0)
          end
        end
      end
    end
  end

  describe ".debit_stripe_account_for_refund_fee" do
    before do
      @merchant_account = create(:merchant_account, charge_processor_merchant_id: "acct_1MdawPS4gcql7bLm", country: "AE")
    end

    it "collects via account debit for US accounts without searching for a reversal" do
      merchant_account = create(:merchant_account, country: "US", currency: "usd", charge_processor_merchant_id: "acct_us_fee")
      refund = create(:refund)
      refund.fee_retention_pending = true
      refund.save!
      credit = create(:credit, user: merchant_account.user, amount_cents: -1000, merchant_account:, fee_retention_refund: refund)
      transfer_group = "refund_fee_retention_#{refund.id}"

      expect(Stripe::Transfer).not_to receive(:create_reversal)
      expect(Stripe::Transfer).to receive(:list)
        .with({ transfer_group:, limit: 1 }, { stripe_account: "acct_us_fee" }).and_return([])
      expect(Stripe::Transfer).to receive(:create)
        .with({ amount: 1000, currency: "usd", destination: STRIPE_PLATFORM_ACCOUNT_ID,
                transfer_group:, metadata: { refund_id: refund.id } },
              { stripe_account: "acct_us_fee", idempotency_key: transfer_group })
        .and_return(double(id: "tr_us_fee_debit", amount: 1000))

      expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(1000)
      expect(refund.reload.debited_stripe_transfer).to eq("tr_us_fee_debit")
      expect(refund.fee_retention_collected_cents).to eq(1000)
    end

    it "reverses an internal transfer made to the stripe connect account if present" do
      create(:payment_completed, user: @merchant_account.user,
                                 stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                 stripe_internal_transfer_id: nil)

      create(:payment_completed, user: @merchant_account.user,
                                 stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                 stripe_internal_transfer_id: "tr_2NJ2gI9e1RjUNIyY05mygCqr")

      credit = create(:credit, user: @merchant_account.user, amount_cents: 1000, merchant_account_id: @merchant_account.id, fee_retention_refund: create(:refund))

      expect_any_instance_of(Refund).to receive(:debited_stripe_transfer=).with(anything).and_call_original

      described_class.debit_stripe_account_for_refund_fee(credit:)
    end

    it "reverses the earliest sale transfer if no internal transfer is present" do
      travel_to(Time.zone.local(2023, 10, 6)) do
        credit = create(:credit, amount_cents: 1000, merchant_account_id: @merchant_account.id, fee_retention_refund: create(:refund))

        expect_any_instance_of(Refund).to receive(:debited_stripe_transfer=).with(anything).and_call_original

        described_class.debit_stripe_account_for_refund_fee(credit:)
      end
    end

    describe "account debit recovery" do
      let(:merchant_account) { create(:merchant_account, country: "BG", currency: "eur", charge_processor_merchant_id: "acct_fee_recovery") }
      let(:refund) { create(:refund) }
      let(:credit) { create(:credit, user: merchant_account.user, merchant_account:, amount_cents: -1000, fee_retention_refund: refund) }
      let(:transfer) { double(id: "tr_fee_candidate", amount: 5000, amount_reversed: 0, currency: "usd") }
      let(:transfer_group) { "refund_fee_retention_#{refund.id}" }

      before do
        allow(described_class).to receive(:get_rate).with("eur").and_return("0.90")
        create(:payment_completed, user: merchant_account.user,
                                   stripe_connect_account_id: merchant_account.charge_processor_merchant_id,
                                   stripe_internal_transfer_id: transfer.id)
        allow(Stripe::Transfer).to receive(:retrieve).with(transfer.id).and_return(transfer)
        allow(Stripe::Transfer).to receive(:create_reversal)
          .with(transfer.id, hash_including(amount: 1000), hash_including(:idempotency_key))
          .and_raise(Stripe::InvalidRequestError.new("Transfer reversals in BGN are no longer supported. Please create account debits in eur", nil))
      end

      it "falls back in the current currency without probing settlement and does not collect twice" do
        expect(Stripe::Charge).not_to receive(:retrieve)
        expect(Stripe::Account).not_to receive(:retrieve)
        expect(Stripe::Transfer).to receive(:list)
          .with({ transfer_group:, limit: 1 }, { stripe_account: "acct_fee_recovery" }).and_return([])
        expect(Stripe::Transfer).to receive(:create)
          .with({ amount: 900, currency: "eur", destination: STRIPE_PLATFORM_ACCOUNT_ID,
                  transfer_group:, metadata: { refund_id: refund.id } },
                { stripe_account: "acct_fee_recovery", idempotency_key: transfer_group })
          .and_return(double(id: "tr_fee_debit", amount: 900))

        expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(900)
        expect(refund.reload.debited_stripe_transfer).to eq("tr_fee_debit")
        expect(refund.fee_retention_collected_cents).to eq(900)
        expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(900)
      end

      it "adopts an unrecorded debit after the idempotency window has expired" do
        refund.update!(created_at: 3.days.ago)
        expect(Stripe::Transfer).to receive(:list)
          .with({ transfer_group:, limit: 1 }, { stripe_account: "acct_fee_recovery" })
          .and_return([double(id: "tr_existing_fee_debit", amount: 850)])
        expect(Stripe::Transfer).not_to receive(:create)

        expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(850)
        expect(refund.reload.debited_stripe_transfer).to eq("tr_existing_fee_debit")
        expect(refund.fee_retention_collected_cents).to eq(850)
      end

      it "does not fall back for unrelated invalid requests" do
        expect(Stripe::Transfer).to receive(:create_reversal)
          .and_raise(Stripe::InvalidRequestError.new("Insufficient balance", nil))
        expect(Stripe::Transfer).not_to receive(:list)
        expect(Stripe::Transfer).not_to receive(:create)

        expect { described_class.debit_stripe_account_for_refund_fee(credit:) }.to raise_error(Stripe::InvalidRequestError, "Insufficient balance")
      end

      it "skips missing historical transfers before attempting a reversal" do
        create(:payment_completed, user: merchant_account.user, created_at: 1.day.ago,
                                   stripe_connect_account_id: merchant_account.charge_processor_merchant_id,
                                   stripe_internal_transfer_id: "tr_missing_fee_candidate")
        expect(Stripe::Transfer).to receive(:retrieve).with("tr_missing_fee_candidate")
          .and_raise(Stripe::InvalidRequestError.new("No such transfer", nil))
        expect(Stripe::Transfer).to receive(:list)
          .with({ transfer_group:, limit: 1 }, { stripe_account: "acct_fee_recovery" })
          .and_return([double(id: "tr_existing_fee_debit", amount: 900)])

        expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(900)
      end
    end

    describe "currency conversion of the reversal amount" do
      # The retained fee (credit.amount_cents) is in USD cents, but Stripe transfer
      # reversals are denominated in the transfer's own currency. These specs pin the
      # conversion at each of the two reversal sites (internal transfer, and >120-day-old
      # sale transfer), plus the unchanged USD-transfer behaviour.
      before do
        # Stub the rate lookup directly (rather than seeding the Redis-backed rate cache
        # like the Australia backtax specs do) so the expected converted amounts don't
        # depend on shared Redis state.
        allow(described_class).to receive(:get_rate).with("cad").and_return("1.33")

        @cad_merchant_account = create(:merchant_account, charge_processor_merchant_id: "acct_1MdcadS4gcql7bLm", country: "CA", currency: "cad")
      end

      def stub_reversal_follow_up_calls(transfer_reversal_id:, net:)
        transfer_reversal = double(id: transfer_reversal_id, destination_payment_refund: "re_1")
        destination_refund = double(balance_transaction: "txn_1")
        expect(Stripe::Refund).to receive(:retrieve)
                                    .with("re_1", hash_including(stripe_account: @cad_merchant_account.charge_processor_merchant_id))
                                    .and_return(destination_refund)
        expect(Stripe::BalanceTransaction).to receive(:retrieve)
                                                .with("txn_1", hash_including(stripe_account: @cad_merchant_account.charge_processor_merchant_id))
                                                .and_return(double(net:))
        transfer_reversal
      end

      # Stripe list endpoints return a ListObject, not an Array. Anything stubbing
      # Stripe::Transfer.list must go through here, or the spec certifies a contract
      # production never sees.
      def stripe_transfer_page(rows)
        Stripe::ListObject.construct_from(data: rows, has_more: false, url: "/v1/transfers")
      end

      it "converts the owed USD amount into the transfer's currency when reversing a non-USD internal transfer" do
        create(:payment_completed, user: @cad_merchant_account.user,
                                   stripe_connect_account_id: @cad_merchant_account.charge_processor_merchant_id,
                                   stripe_internal_transfer_id: "tr_cad_1")
        credit = create(:credit, user: @cad_merchant_account.user, amount_cents: 1000, merchant_account_id: @cad_merchant_account.id, fee_retention_refund: create(:refund))

        transfer = double(id: "tr_cad_1", amount: 2000, amount_reversed: 0, currency: "cad")
        expect(Stripe::Transfer).to receive(:retrieve).with("tr_cad_1").and_return(transfer)

        # 1000 USD cents * 1.33 = 1330 CAD cents, not the raw USD figure.
        transfer_reversal = stub_reversal_follow_up_calls(transfer_reversal_id: "trr_1", net: -1330)
        expect(Stripe::Transfer).to receive(:create_reversal).with("tr_cad_1", hash_including(amount: 1330), hash_including(:idempotency_key)).and_return(transfer_reversal)

        expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(1330)
        expect(credit.fee_retention_refund.reload.debited_stripe_transfer).to eq("trr_1")
      end

      it "skips a non-USD internal transfer whose remaining amount covers the USD figure but not the converted amount" do
        create(:payment_completed, user: @cad_merchant_account.user,
                                   stripe_connect_account_id: @cad_merchant_account.charge_processor_merchant_id,
                                   stripe_internal_transfer_id: "tr_cad_small")
        create(:payment_completed, user: @cad_merchant_account.user,
                                   stripe_connect_account_id: @cad_merchant_account.charge_processor_merchant_id,
                                   stripe_internal_transfer_id: "tr_cad_big")
        credit = create(:credit, user: @cad_merchant_account.user, amount_cents: 1000, merchant_account_id: @cad_merchant_account.id, fee_retention_refund: create(:refund))

        # 1100 CAD cents remaining would wrongly pass a comparison against 1000 USD cents,
        # but cannot cover the 1330 CAD cents actually owed.
        small_transfer = double(id: "tr_cad_small", amount: 1100, amount_reversed: 0, currency: "cad")
        big_transfer = double(id: "tr_cad_big", amount: 2000, amount_reversed: 0, currency: "cad")
        expect(Stripe::Transfer).to receive(:retrieve).with("tr_cad_small").and_return(small_transfer)
        expect(Stripe::Transfer).to receive(:retrieve).with("tr_cad_big").and_return(big_transfer)

        transfer_reversal = stub_reversal_follow_up_calls(transfer_reversal_id: "trr_2", net: -1330)
        expect(Stripe::Transfer).to receive(:create_reversal).with("tr_cad_big", hash_including(amount: 1330), hash_including(:idempotency_key)).and_return(transfer_reversal)

        expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(1330)
      end

      it "converts the owed USD amount when reversing a non-USD sale transfer older than 120 days" do
        credit = create(:credit, user: @cad_merchant_account.user, amount_cents: 1000, merchant_account_id: @cad_merchant_account.id, fee_retention_refund: create(:refund))

        old_transfer = double(id: "tr_cad_old", amount: 2000, amount_reversed: 0, currency: "cad")
        expect(Stripe::Transfer).to receive(:list)
                                      .with(hash_including(destination: @cad_merchant_account.charge_processor_merchant_id))
                                      .and_return([old_transfer])

        transfer_reversal = stub_reversal_follow_up_calls(transfer_reversal_id: "trr_3", net: -1330)
        expect(Stripe::Transfer).to receive(:create_reversal).with("tr_cad_old", hash_including(amount: 1330), hash_including(:idempotency_key)).and_return(transfer_reversal)

        expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(1330)
        expect(credit.fee_retention_refund.reload.debited_stripe_transfer).to eq("trr_3")
      end

      it "reports no safe transfer without reversing recent sale transfers" do
        refund = create(:refund)
        credit = create(:credit, user: @cad_merchant_account.user, amount_cents: -1000, merchant_account: @cad_merchant_account, fee_retention_refund: refund)
        allow(Stripe::Transfer).to receive(:list).and_raise("unexpected Stripe::Transfer.list arguments")
        expect(Stripe::Transfer).to receive(:list)
          .with(destination: @cad_merchant_account.charge_processor_merchant_id, created: { lt: kind_of(Integer) }, limit: 100)
          .and_return(stripe_transfer_page([]))
        expect(Stripe::Transfer).to receive(:list)
          .with({ transfer_group: "refund_fee_retention_#{refund.id}", limit: 1 }, { stripe_account: @cad_merchant_account.charge_processor_merchant_id }).and_return([])
        expect(Stripe::Transfer).not_to receive(:create_reversal)
        expect(Stripe::Transfer).not_to receive(:create)

        expect { described_class.debit_stripe_account_for_refund_fee(credit:) }
          .to raise_error(described_class::NoRefundFeeTransferError)
        expect(refund.reload.fee_retention_source_transfer).to be_nil
      end

      it "searches later pages of old transfers with the same cutoff before writing off a fee" do
        travel_to(Time.current) do
          refund = create(:refund)
          credit = create(:credit, user: @cad_merchant_account.user, amount_cents: -1000, merchant_account: @cad_merchant_account, fee_retention_refund: refund)
          cutoff = 120.days.ago.to_i
          exhausted = Array.new(100) { |index| double(id: "tr_exhausted_#{index}", amount: 1000, amount_reversed: 1000, currency: "cad") }
          candidate = double(id: "tr_old_sale", amount: 2000, amount_reversed: 0, currency: "cad")
          allow(Stripe::Transfer).to receive(:list).and_raise("unexpected Stripe::Transfer.list arguments")
          expect(Stripe::Transfer).to receive(:list)
            .with(destination: @cad_merchant_account.charge_processor_merchant_id, created: { lt: cutoff }, limit: 100) do
            travel 2.seconds
            stripe_transfer_page(exhausted)
          end
          expect(Stripe::Transfer).to receive(:list)
            .with(destination: @cad_merchant_account.charge_processor_merchant_id, created: { lt: cutoff }, limit: 100, starting_after: "tr_exhausted_99")
            .and_return(stripe_transfer_page([candidate]))
          reversal = stub_reversal_follow_up_calls(transfer_reversal_id: "trr_old_sale", net: -1330)
          expect(Stripe::Transfer).to receive(:create_reversal)
            .with("tr_old_sale", { amount: 1330, metadata: { refund_id: refund.id.to_s } },
                  { idempotency_key: "refund_fee_retention_reversal_#{refund.id}_tr_old_sale" }).once.and_return(reversal)

          expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(1330)
          expect(refund.reload.fee_retention_source_transfer).to eq("tr_old_sale")
          expect(refund.debited_stripe_transfer).to eq("trr_old_sale")
          expect(refund.fee_retention_collected_cents).to eq(1330)
          expect(refund.fee_retention_written_off_at).to be_nil
          expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(1330)
        end
      end

      it "reports no safe transfer after exhausting later pages whose remaining amount equals the converted fee" do
        travel_to(Time.current) do
          refund = create(:refund)
          credit = create(:credit, user: @cad_merchant_account.user, amount_cents: -1000, merchant_account: @cad_merchant_account, fee_retention_refund: refund)
          params = { destination: @cad_merchant_account.charge_processor_merchant_id, created: { lt: 120.days.ago.to_i }, limit: 100 }
          exhausted = Array.new(100) { |index| double(id: "tr_exhausted_#{index}", amount: 2330, amount_reversed: 1000, currency: "cad") }
          empty_page = stripe_transfer_page([])
          allow(Stripe::Transfer).to receive(:list).and_raise("unexpected Stripe::Transfer.list arguments")
          expect(Stripe::Transfer).to receive(:list).with(params).once.ordered.and_return(stripe_transfer_page(exhausted))
          expect(Stripe::Transfer).to receive(:list).with(params.merge(starting_after: "tr_exhausted_99")).once.ordered.and_return(empty_page)
          expect(Stripe::Transfer).to receive(:list)
            .with({ transfer_group: "refund_fee_retention_#{refund.id}", limit: 1 }, { stripe_account: @cad_merchant_account.charge_processor_merchant_id })
            .once.ordered.and_return(empty_page)
          expect(Stripe::Transfer).not_to receive(:create_reversal)
          expect(Stripe::Transfer).not_to receive(:create)

          expect { described_class.debit_stripe_account_for_refund_fee(credit:) }
            .to raise_error(described_class::NoRefundFeeTransferError)
          expect(refund.reload.fee_retention_source_transfer).to be_nil
          expect(refund.debited_stripe_transfer).to be_nil
          expect(refund.fee_retention_collected_cents).to be_nil
          expect(refund.fee_retention_written_off_at).to be_nil
        end
      end

      it "reverses the raw USD amount when the transfer is denominated in USD" do
        create(:payment_completed, user: @cad_merchant_account.user,
                                   stripe_connect_account_id: @cad_merchant_account.charge_processor_merchant_id,
                                   stripe_internal_transfer_id: "tr_usd_1")
        credit = create(:credit, user: @cad_merchant_account.user, amount_cents: 1000, merchant_account_id: @cad_merchant_account.id, fee_retention_refund: create(:refund))

        transfer = double(id: "tr_usd_1", amount: 2000, amount_reversed: 0, currency: "usd")
        expect(Stripe::Transfer).to receive(:retrieve).with("tr_usd_1").and_return(transfer)

        transfer_reversal = stub_reversal_follow_up_calls(transfer_reversal_id: "trr_4", net: -1330)
        expect(Stripe::Transfer).to receive(:create_reversal).with("tr_usd_1", hash_including(amount: 1000), hash_including(:idempotency_key)).and_return(transfer_reversal)

        expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(1330)
      end

      it "searches another transfer when the pinned source has no reversal and no remaining capacity" do
        refund = create(:refund)
        refund.fee_retention_source_transfer = "tr_cad_exhausted"
        refund.save!
        credit = create(:credit, user: @cad_merchant_account.user, amount_cents: 1000, merchant_account_id: @cad_merchant_account.id, fee_retention_refund: refund)
        create(:payment_completed, user: @cad_merchant_account.user,
                                   stripe_connect_account_id: @cad_merchant_account.charge_processor_merchant_id,
                                   stripe_internal_transfer_id: "tr_cad_next")
        exhausted = double(id: "tr_cad_exhausted", amount: 1330, amount_reversed: 1330, currency: "cad")
        next_transfer = double(id: "tr_cad_next", amount: 2000, amount_reversed: 0, currency: "cad")
        expect(Stripe::Transfer).to receive(:retrieve).with("tr_cad_exhausted").and_return(exhausted)
        empty_reversals = double("reversal_list")
        expect(empty_reversals).to receive(:auto_paging_each)
        expect(Stripe::Transfer).to receive(:list_reversals).with("tr_cad_exhausted", { limit: 100 }).and_return(empty_reversals)
        expect(Stripe::Transfer).to receive(:list)
          .with({ transfer_group: "refund_fee_retention_#{refund.id}", limit: 1 },
                { stripe_account: @cad_merchant_account.charge_processor_merchant_id })
          .and_return([])
        expect(Stripe::Transfer).to receive(:retrieve).with("tr_cad_next").and_return(next_transfer)
        transfer_reversal = stub_reversal_follow_up_calls(transfer_reversal_id: "trr_next", net: -1330)
        expect(Stripe::Transfer).to receive(:create_reversal)
          .with("tr_cad_next", hash_including(amount: 1330),
                hash_including(idempotency_key: "refund_fee_retention_reversal_#{refund.id}_tr_cad_next"))
          .and_return(transfer_reversal)

        expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(1330)
        expect(refund.reload.fee_retention_source_transfer).to eq("tr_cad_next")
        expect(refund.debited_stripe_transfer).to eq("trr_next")
      end

      it "does not search another transfer when the pinned source cannot be retrieved" do
        refund = create(:refund)
        refund.fee_retention_source_transfer = "tr_cad_1"
        refund.save!
        credit = create(:credit, user: @cad_merchant_account.user, amount_cents: 1000, merchant_account_id: @cad_merchant_account.id, fee_retention_refund: refund)
        create(:payment_completed, user: @cad_merchant_account.user,
                                   stripe_connect_account_id: @cad_merchant_account.charge_processor_merchant_id,
                                   stripe_internal_transfer_id: "tr_cad_next")
        expect(Stripe::Transfer).to receive(:retrieve).with("tr_cad_1")
          .and_raise(Stripe::APIConnectionError.new("timeout"))
        expect(Stripe::Transfer).not_to receive(:create_reversal)
        expect(Stripe::Transfer).not_to receive(:list)

        expect do
          described_class.debit_stripe_account_for_refund_fee(credit:)
        end.to raise_error(Stripe::APIConnectionError)
        expect(refund.reload.fee_retention_source_transfer).to eq("tr_cad_1")
        expect(refund.debited_stripe_transfer).to be_nil
      end

      it "adopts an existing grouped debit when the pinned source has no remaining capacity" do
        refund = create(:refund)
        refund.fee_retention_source_transfer = "tr_cad_exhausted"
        refund.save!
        credit = create(:credit, user: @cad_merchant_account.user, amount_cents: 1000, merchant_account_id: @cad_merchant_account.id, fee_retention_refund: refund)
        exhausted = double(id: "tr_cad_exhausted", amount: 1330, amount_reversed: 1330, currency: "cad")
        expect(Stripe::Transfer).to receive(:retrieve).with("tr_cad_exhausted").and_return(exhausted)
        empty_reversals = double("reversal_list")
        expect(empty_reversals).to receive(:auto_paging_each)
        expect(Stripe::Transfer).to receive(:list_reversals).with("tr_cad_exhausted", { limit: 100 }).and_return(empty_reversals)
        expect(Stripe::Transfer).to receive(:list)
          .with({ transfer_group: "refund_fee_retention_#{refund.id}", limit: 1 },
                { stripe_account: @cad_merchant_account.charge_processor_merchant_id })
          .and_return([double(id: "tr_grouped_debit", amount: 900)])
        expect(Stripe::Transfer).not_to receive(:create_reversal)

        expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(900)
        expect(refund.reload.debited_stripe_transfer).to eq("tr_grouped_debit")
        expect(refund.fee_retention_collected_cents).to eq(900)
      end

      it "adopts an existing reversal for the pinned source transfer instead of reversing again" do
        refund = create(:refund)
        refund.fee_retention_source_transfer = "tr_cad_1"
        refund.save!
        credit = create(:credit, user: @cad_merchant_account.user, amount_cents: 1000, merchant_account_id: @cad_merchant_account.id, fee_retention_refund: refund)
        create(:payment_completed, user: @cad_merchant_account.user,
                                   stripe_connect_account_id: @cad_merchant_account.charge_processor_merchant_id,
                                   stripe_internal_transfer_id: "tr_other")
        transfer = double(id: "tr_cad_1", amount: 2000, amount_reversed: 1330, currency: "cad")
        existing = double(id: "trr_existing", destination_payment_refund: "re_1", metadata: { "refund_id" => refund.id.to_s })
        expect(Stripe::Transfer).to receive(:retrieve).with("tr_cad_1").and_return(transfer)
        reversals = double("reversal_list")
        expect(reversals).to receive(:auto_paging_each).and_yield(existing)
        expect(Stripe::Transfer).to receive(:list_reversals).with("tr_cad_1", { limit: 100 }).and_return(reversals)
        expect(Stripe::Transfer).not_to receive(:create_reversal)
        stub_reversal_follow_up_calls(transfer_reversal_id: "trr_existing", net: -1330)

        expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(1330)
        expect(refund.reload.debited_stripe_transfer).to eq("trr_existing")
      end

      it "resumes settlement lookup when a reversal id exists without collected cents" do
        refund = create(:refund)
        refund.fee_retention_source_transfer = "tr_cad_1"
        refund.debited_stripe_transfer = "trr_1"
        refund.save!
        credit = create(:credit, user: @cad_merchant_account.user, amount_cents: 1000, merchant_account_id: @cad_merchant_account.id, fee_retention_refund: refund)
        transfer_reversal = double(id: "trr_1", destination_payment_refund: "re_1")
        expect(Stripe::Transfer).to receive(:retrieve_reversal).with("tr_cad_1", "trr_1").and_return(transfer_reversal)
        expect(Stripe::Transfer).not_to receive(:create_reversal)
        stub_reversal_follow_up_calls(transfer_reversal_id: "trr_1", net: -1330)

        expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(1330)
        expect(refund.reload.fee_retention_collected_cents).to eq(1330)
      end

      it "looks up existing collections without creating when collect is false" do
        refund = create(:refund)
        refund.fee_retention_source_transfer = "tr_cad_1"
        refund.save!
        credit = create(:credit, user: @cad_merchant_account.user, amount_cents: 1000, merchant_account_id: @cad_merchant_account.id, fee_retention_refund: refund)
        transfer = double(id: "tr_cad_1", amount: 2000, amount_reversed: 1330, currency: "cad")
        existing = double(id: "trr_existing", destination_payment_refund: "re_1", metadata: { "refund_id" => refund.id.to_s })
        expect(Stripe::Transfer).to receive(:list)
          .with({ transfer_group: "refund_fee_retention_#{refund.id}", limit: 1 },
                { stripe_account: @cad_merchant_account.charge_processor_merchant_id })
          .and_return([])
        expect(Stripe::Transfer).to receive(:retrieve).with("tr_cad_1").and_return(transfer)
        reversals = double("reversal_list")
        expect(reversals).to receive(:auto_paging_each).and_yield(existing)
        expect(Stripe::Transfer).to receive(:list_reversals).with("tr_cad_1", { limit: 100 }).and_return(reversals)
        expect(Stripe::Transfer).not_to receive(:create)
        expect(Stripe::Transfer).not_to receive(:create_reversal)
        stub_reversal_follow_up_calls(transfer_reversal_id: "trr_existing", net: -1330)

        expect(described_class.debit_stripe_account_for_refund_fee(credit:, collect: false)).to eq(1330)
        expect(refund.reload.debited_stripe_transfer).to eq("trr_existing")
      end
    end

    describe "when concurrent refunds of one seller reverse the same transfer" do
      let(:fake) { FakeStripeTransferReversals.new }
      let(:merchant_account) { create(:merchant_account, country: "GB", currency: "gbp", charge_processor_merchant_id: "acct_fee_race") }
      let(:seller) { merchant_account.user }
      let(:product) { create(:product, user: seller) }

      before do
        allow(described_class).to receive(:get_rate).with("gbp").and_return("0.80")
        allow(ErrorNotifier).to receive(:notify)
        stub_request(:any, FakeStripeTransferReversals::API).to_return { |request| fake.respond(request) }
        fake.add_transfer("tr_race_shared", amount: 150)
        fake.add_transfer("tr_race_next", amount: 5000)
        create(:payment_completed, user: seller, stripe_connect_account_id: "acct_fee_race",
                                   stripe_internal_transfer_id: "tr_race_shared", created_at: 2.days.ago)
        create(:payment_completed, user: seller, stripe_connect_account_id: "acct_fee_race",
                                   stripe_internal_transfer_id: "tr_race_next", created_at: 1.day.ago)
      end

      def pending_fee_refund
        purchase = create(:purchase, merchant_account:, seller:, link: product)
        refund = create(:refund, purchase:, fee_retention_pending: true)
        credit = create(:credit, user: seller, merchant_account:, fee_retention_refund: refund, amount_cents: -100)
        BalanceTransaction.create!(user: seller, merchant_account:, credit:,
                                   issued_amount: BalanceTransaction::Amount.new(currency: "usd", gross_cents: -100, net_cents: -100),
                                   holding_amount: BalanceTransaction::Amount.new(currency: "gbp", gross_cents: -80, net_cents: -80))
        [refund, credit]
      end

      # Runs the competing refund to completion after `refund` has read and pinned the transfer,
      # but before its own reversal request reaches Stripe.
      def overlap_first_reversal_of(refund, &competitor)
        overlapped = false
        allow(Stripe::Transfer).to receive(:create_reversal).and_wrap_original do |method, *args|
          if !overlapped && args.second.dig(:metadata, :refund_id) == refund.id.to_s
            overlapped = true
            competitor.call
          end
          method.call(*args)
        end
      end

      def posts_for(refund)
        fake.reversal_posts.select { _1[:refund_id] == refund.id.to_s }
      end

      it "collects the refused refund's fee from the next transfer with room instead of deferring it" do
        refund, credit = pending_fee_refund
        competing_refund, competing_credit = pending_fee_refund
        overlap_first_reversal_of(refund) { competing_refund.recover_pending_fee_retention! }

        refund.recover_pending_fee_retention!

        expect(fake.reversal_posts.map { _1.values_at(:transfer_id, :refund_id, :amount) }).to eq([
                                                                                                    ["tr_race_shared", competing_refund.id.to_s, 100],
                                                                                                    ["tr_race_shared", refund.id.to_s, 100],
                                                                                                    ["tr_race_next", refund.id.to_s, 100],
                                                                                                  ])
        expect(posts_for(refund).map { _1[:idempotency_key] }).to eq([
                                                                       "refund_fee_retention_reversal_#{refund.id}_tr_race_shared",
                                                                       "refund_fee_retention_reversal_#{refund.id}_tr_race_next",
                                                                     ])
        expect(fake.transfer("tr_race_shared")[:amount_reversed]).to eq(100)
        expect(fake.transfer("tr_race_next")[:amount_reversed]).to eq(100)
        [[refund, credit, "tr_race_next"], [competing_refund, competing_credit, "tr_race_shared"]].each do |collected_refund, collected_credit, source|
          collected_refund.reload
          expect(collected_refund.fee_retention_pending).to be_falsey
          expect(collected_refund.fee_retention_error).to be_nil
          expect(collected_refund.fee_retention_attempts.to_i).to eq(0)
          expect(collected_refund.fee_retention_source_transfer).to eq(source)
          expect(collected_refund.debited_stripe_transfer).to eq(fake.reversals(source).sole[:id])
          expect(collected_refund.fee_retention_collected_cents).to eq(100)
          expect(BalanceTransaction.where(credit: collected_credit).sum(:holding_amount_net_cents)).to eq(-100)
        end
        expect(ErrorNotifier).not_to have_received(:notify)

        expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(100)
        expect(fake.reversal_posts.size).to eq(3)
      end

      it "converts the fee into the currency of the transfer it moves to" do
        fake.add_transfer("tr_race_next", amount: 5000, currency: "gbp")
        refund, credit = pending_fee_refund
        competing_refund, = pending_fee_refund
        overlap_first_reversal_of(refund) { competing_refund.recover_pending_fee_retention! }

        refund.recover_pending_fee_retention!

        expect(posts_for(refund).map { _1.values_at(:transfer_id, :amount) }).to eq([["tr_race_shared", 100], ["tr_race_next", 80]])
        expect(refund.reload.fee_retention_pending).to be_falsey
        expect(refund.fee_retention_collected_cents).to eq(80)
        expect(BalanceTransaction.where(credit:).sum(:holding_amount_net_cents)).to eq(-80)
      end

      it "keeps the fee pending on the refused transfer when no other transfer has room" do
        fake.reverse!("tr_race_next", amount: 4950, refund_id: "unrelated")
        refund, credit = pending_fee_refund
        competing_refund, = pending_fee_refund
        overlap_first_reversal_of(refund) { competing_refund.recover_pending_fee_retention! }

        refund.recover_pending_fee_retention!

        expect(posts_for(refund).map { _1[:transfer_id] }).to eq(["tr_race_shared"])
        refund.reload
        expect(refund.fee_retention_pending).to be(true)
        expect(refund.fee_retention_attempts).to eq(1)
        expect(refund.fee_retention_source_transfer).to eq("tr_race_shared")
        expect(refund.debited_stripe_transfer).to be_nil
        expect(refund.fee_retention_written_off_at).to be_nil
        expect(refund.fee_retention_error["message"]).to match(/remaining to reverse/)
        expect(BalanceTransaction.where(credit:).sum(:holding_amount_net_cents)).to eq(-80)
        expect(ErrorNotifier).to have_received(:notify).with(an_instance_of(Stripe::InvalidRequestError), context: { refund_id: refund.id, purchase_id: refund.purchase_id }).once
      end

      it "does not move to another transfer for an unrelated rejection" do
        _refund, credit = pending_fee_refund
        fake.fail_next_reversal("tr_race_shared", "Insufficient funds in Stripe account.")

        expect { described_class.debit_stripe_account_for_refund_fee(credit:) }
          .to raise_error(Stripe::InvalidRequestError, "Insufficient funds in Stripe account.")
        expect(fake.reversal_posts.map { _1[:transfer_id] }).to eq(["tr_race_shared"])
        expect(fake.requests.map { _1[:action] }).not_to include(:list_reversals)
        expect(credit.fee_retention_refund.reload.fee_retention_source_transfer).to eq("tr_race_shared")
      end

      it "adopts its own reversal on the refused transfer instead of collecting again elsewhere" do
        refund, credit = pending_fee_refund
        fake.before_reversal = lambda do |transfer_id, _refund_id|
          fake.before_reversal = nil
          fake.reverse!(transfer_id, amount: 100, refund_id: refund.id)
        end

        expect(described_class.debit_stripe_account_for_refund_fee(credit:)).to eq(100)
        expect(fake.reversal_posts.map { _1[:transfer_id] }).to eq(["tr_race_shared"])
        expect(refund.reload.fee_retention_source_transfer).to eq("tr_race_shared")
        expect(refund.debited_stripe_transfer).to eq(fake.reversals("tr_race_shared").sole[:id])
        expect(fake.transfer("tr_race_next")[:amount_reversed]).to eq(0)
      end

      it "stays on the refused transfer when its reversals cannot be listed" do
        refund, credit = pending_fee_refund
        competing_refund, = pending_fee_refund
        overlap_first_reversal_of(refund) { competing_refund.recover_pending_fee_retention! }
        fake.fail_next_reversal_list("tr_race_shared")

        expect { described_class.debit_stripe_account_for_refund_fee(credit:) }.to raise_error(Stripe::APIError)
        expect(posts_for(refund).map { _1[:transfer_id] }).to eq(["tr_race_shared"])
        expect(refund.reload.fee_retention_source_transfer).to eq("tr_race_shared")
        expect(refund.debited_stripe_transfer).to be_nil
        expect(fake.transfer("tr_race_next")[:amount_reversed]).to eq(0)
      end

      it "stops after a bounded number of refused transfers" do
        %w[tr_race_third tr_race_fourth].each.with_index(1) do |transfer_id, index|
          fake.add_transfer(transfer_id, amount: 5000)
          create(:payment_completed, user: seller, stripe_connect_account_id: "acct_fee_race",
                                     stripe_internal_transfer_id: transfer_id, created_at: (12 - index).hours.ago)
        end
        refund, credit = pending_fee_refund
        fake.before_reversal = lambda do |transfer_id, _refund_id|
          remaining = fake.transfer(transfer_id)[:amount] - fake.transfer(transfer_id)[:amount_reversed]
          fake.reverse!(transfer_id, amount: remaining - 50, refund_id: "competitor")
        end

        expect { described_class.debit_stripe_account_for_refund_fee(credit:) }
          .to raise_error(Stripe::InvalidRequestError, /remaining to reverse/)
        expect(posts_for(refund).map { _1[:transfer_id] }).to eq(%w[tr_race_shared tr_race_next tr_race_third])
        expect(fake.transfer("tr_race_fourth")[:amount_reversed]).to eq(0)
        expect(refund.reload.fee_retention_source_transfer).to eq("tr_race_third")
        expect(refund.debited_stripe_transfer).to be_nil
      end
    end
  end

  describe ".debit_stripe_account_for_australia_backtaxes" do
    it "does not attempt a transfer if there are already backtax collection transfers for this agreement" do
      merchant_account = create(:merchant_account)
      backtax_agreement = create(:backtax_agreement, collected: true)
      credit = create(:credit, user: merchant_account.user, amount_cents: -1000, merchant_account_id: merchant_account.id, backtax_agreement:)

      expect do
        described_class.debit_stripe_account_for_australia_backtaxes(credit:)
      end.to_not change { BacktaxCollection.count }
    end

    describe "when merchant account is PayPal" do
      before do
        @merchant_account = create(:merchant_account_paypal, country: "VN")
      end

      it "creates a backtax collection with no stripe transfer id for the amount of the negative credit" do
        credit = create(:credit, user: @merchant_account.user, amount_cents: -1000, merchant_account_id: @merchant_account.id, backtax_agreement: create(:backtax_agreement))

        expect do
          described_class.debit_stripe_account_for_australia_backtaxes(credit:)
        end.to change { BacktaxCollection.count }.by(1)

        backtax_collection = BacktaxCollection.last
        expect(backtax_collection.amount_cents).to eq(1000)
        expect(backtax_collection.amount_cents_usd).to eq(1000)
        expect(backtax_collection.currency).to eq("usd")
        expect(backtax_collection.stripe_transfer_id).to eq(nil)

        expect(credit.backtax_agreement.collected).to eq(true)
      end
    end

    describe "when merchant account is a creator's Gumroad-controlled Stripe account" do
      describe "when the merchant account is US" do
        before do
          @merchant_account = create(:merchant_account, country: "US")
          stripe_object_available_double = double(currency: "usd", amount: 900)
          stripe_object_pending_double = double(currency: "usd", amount: 600)
          @stripe_balance = double(available: [stripe_object_available_double], pending: [stripe_object_pending_double])
        end

        it "creates a debit transfer for the taxes owed amount" do
          credit = create(:credit, user: @merchant_account.user, amount_cents: -1000, merchant_account_id: @merchant_account.id, backtax_agreement: create(:backtax_agreement))

          expect(Stripe::Balance).to receive(:retrieve).with(hash_including({ stripe_account: @merchant_account.charge_processor_merchant_id })).and_return(@stripe_balance)

          transfer = double(id: "tr_123")
          expect(Stripe::Transfer).to receive(:create).with(hash_including({ amount: 1000, currency: "usd" }), hash_including({ stripe_account: @merchant_account.charge_processor_merchant_id })).and_return(transfer)

          expect do
            described_class.debit_stripe_account_for_australia_backtaxes(credit:)
          end.to change { BacktaxCollection.count }.by(1)

          backtax_collection = BacktaxCollection.last
          expect(backtax_collection.amount_cents).to eq(1000)
          expect(backtax_collection.amount_cents_usd).to eq(1000)
          expect(backtax_collection.currency).to eq("usd")
          expect(backtax_collection.stripe_transfer_id).to eq("tr_123")

          expect(credit.backtax_agreement.collected).to eq(true)
        end
      end

      describe "when the merchant account is non-US" do
        before do
          $currency_namespace = Redis::Namespace.new(:currencies, redis: $redis)
          $currency_namespace.set("CAD", 1.33)

          @merchant_account = create(:merchant_account, country: "CA", currency: "cad")
          stripe_object_available_double = double(currency: "cad", amount: 1000)
          stripe_object_pending_double = double(currency: "cad", amount: 995)
          @stripe_balance = double(available: [stripe_object_available_double], pending: [stripe_object_pending_double])
        end

        it "does not debit when the balance clears the local-currency check but not the converted USD check" do
          # 1350 Canadian cents is more than the 1330 Canadian cents owed, so the first
          # check passes. Converted at 1.33 it is about 1015 US cents, and after the 5%
          # conversion buffer about 964 — less than the 1000 US cents owed, so the creator
          # does not actually have the funds and nothing should be reversed.
          credit = create(:credit, user: @merchant_account.user, amount_cents: -1000, merchant_account_id: @merchant_account.id, backtax_agreement: create(:backtax_agreement))
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: "tr_123")

          stripe_balance = double(available: [double(currency: "cad", amount: 1350)],
                                  pending: [double(currency: "cad", amount: 0)])
          expect(Stripe::Balance).to receive(:retrieve).with(hash_including({ stripe_account: @merchant_account.charge_processor_merchant_id })).and_return(stripe_balance)
          expect(Stripe::Transfer).to_not receive(:retrieve)
          expect(Stripe::Transfer).to_not receive(:create_reversal)

          expect do
            described_class.debit_stripe_account_for_australia_backtaxes(credit:)
          end.to_not change { BacktaxCollection.count }

          expect(credit.backtax_agreement.reload.collected).to eq(false)
        end

        it "creates a reversal from a single past internal transfer" do
          credit = create(:credit, user: @merchant_account.user, amount_cents: -1000, merchant_account_id: @merchant_account.id, backtax_agreement: create(:backtax_agreement))
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: nil)
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: "tr_123")

          expect(Stripe::Balance).to receive(:retrieve).with(hash_including({ stripe_account: @merchant_account.charge_processor_merchant_id })).and_return(@stripe_balance)

          transfer = double(id: "tr_123", amount: 1330, amount_reversed: 0, currency: "cad")
          expect(Stripe::Transfer).to receive(:retrieve).with("tr_123").and_return(transfer)

          transfer_reversal = double(id: "tr_456")
          expect(Stripe::Transfer).to receive(:create_reversal).with("tr_123", hash_including({ amount: 1330 })).and_return(transfer_reversal)

          expect do
            described_class.debit_stripe_account_for_australia_backtaxes(credit:)
          end.to change { BacktaxCollection.count }.by(1)

          backtax_collection = BacktaxCollection.last
          expect(backtax_collection.amount_cents).to eq(1330)
          expect(backtax_collection.amount_cents_usd).to eq(1000)
          expect(backtax_collection.currency).to eq("cad")
          expect(backtax_collection.stripe_transfer_id).to eq("tr_456")

          expect(credit.backtax_agreement.collected).to eq(true)
        end

        it "creates reversals for multiple past internal transfers" do
          credit = create(:credit, user: @merchant_account.user, amount_cents: -1000, merchant_account_id: @merchant_account.id, backtax_agreement: create(:backtax_agreement))
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: nil)
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: "tr_123")
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: "tr_456")

          expect(Stripe::Balance).to receive(:retrieve).with(hash_including({ stripe_account: @merchant_account.charge_processor_merchant_id })).and_return(@stripe_balance)

          transfer = double(id: "tr_123", amount: 1000, amount_reversed: 0, currency: "cad")
          expect(Stripe::Transfer).to receive(:retrieve).with("tr_123").ordered.and_return(transfer)
          transfer_2 = double(id: "tr_456", amount: 400, amount_reversed: 0, currency: "cad")
          expect(Stripe::Transfer).to receive(:retrieve).with("tr_456").ordered.and_return(transfer_2)

          transfer_reversal = double(id: "tr_567")
          expect(Stripe::Transfer).to receive(:create_reversal).with("tr_123", hash_including({ amount: 1000 })).ordered.and_return(transfer_reversal)
          transfer_reversal_2 = double(id: "tr_890")
          expect(Stripe::Transfer).to receive(:create_reversal).with("tr_456", hash_including({ amount: 330 })).ordered.and_return(transfer_reversal_2)

          expect do
            described_class.debit_stripe_account_for_australia_backtaxes(credit:)
          end.to change { BacktaxCollection.count }.by(2)

          backtax_collection = BacktaxCollection.find_by_stripe_transfer_id("tr_567")
          expect(backtax_collection.amount_cents).to eq(1000)
          expect(backtax_collection.amount_cents_usd).to eq(752)
          expect(backtax_collection.currency).to eq("cad")
          expect(backtax_collection.stripe_transfer_id).to eq("tr_567")
          backtax_collection_2 = BacktaxCollection.find_by_stripe_transfer_id("tr_890")
          expect(backtax_collection_2.amount_cents).to eq(330)
          expect(backtax_collection_2.amount_cents_usd).to eq(248)
          expect(backtax_collection_2.currency).to eq("cad")
          expect(backtax_collection_2.stripe_transfer_id).to eq("tr_890")

          expect(credit.backtax_agreement.collected).to eq(true)
        end

        it "creates reversals for multiple transfers associated with old purchases" do
          credit = create(:credit, user: @merchant_account.user, amount_cents: -1000, merchant_account_id: @merchant_account.id, backtax_agreement: create(:backtax_agreement))
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: nil)

          expect(Stripe::Balance).to receive(:retrieve).with(hash_including({ stripe_account: @merchant_account.charge_processor_merchant_id })).and_return(@stripe_balance)

          transfer = double(id: "tr_123", amount: 1000, amount_reversed: 0, currency: "cad")
          transfer_2 = double(id: "tr_456", amount: 400, amount_reversed: 0, currency: "cad")
          expect(Stripe::Transfer).to receive(:list).with(hash_including({ destination: @merchant_account.charge_processor_merchant_id })).and_return([transfer, transfer_2])

          transfer_reversal = double(id: "tr_567")
          expect(Stripe::Transfer).to receive(:create_reversal).with("tr_123", hash_including({ amount: 1000 })).ordered.and_return(transfer_reversal)
          transfer_reversal_2 = double(id: "tr_890")
          expect(Stripe::Transfer).to receive(:create_reversal).with("tr_456", hash_including({ amount: 330 })).ordered.and_return(transfer_reversal_2)

          expect do
            described_class.debit_stripe_account_for_australia_backtaxes(credit:)
          end.to change { BacktaxCollection.count }.by(2)

          backtax_collection = BacktaxCollection.find_by_stripe_transfer_id("tr_567")
          expect(backtax_collection.amount_cents).to eq(1000)
          expect(backtax_collection.amount_cents_usd).to eq(752)
          expect(backtax_collection.currency).to eq("cad")
          expect(backtax_collection.stripe_transfer_id).to eq("tr_567")
          backtax_collection_2 = BacktaxCollection.find_by_stripe_transfer_id("tr_890")
          expect(backtax_collection_2.amount_cents).to eq(330)
          expect(backtax_collection_2.amount_cents_usd).to eq(248)
          expect(backtax_collection_2.currency).to eq("cad")
          expect(backtax_collection_2.stripe_transfer_id).to eq("tr_890")

          expect(credit.backtax_agreement.collected).to eq(true)
        end

        it "creates reversals for both past internal transfers and transfers associated with old purchases" do
          credit = create(:credit, user: @merchant_account.user, amount_cents: -1000, merchant_account_id: @merchant_account.id, backtax_agreement: create(:backtax_agreement))
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: nil)
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: "tr_123")
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: "tr_456")

          expect(Stripe::Balance).to receive(:retrieve).with(hash_including({ stripe_account: @merchant_account.charge_processor_merchant_id })).and_return(@stripe_balance)

          transfer = double(id: "tr_123", amount: 300, amount_reversed: 0, currency: "cad")
          expect(Stripe::Transfer).to receive(:retrieve).with("tr_123").ordered.and_return(transfer)
          transfer_2 = double(id: "tr_456", amount: 400, amount_reversed: 0, currency: "cad")
          expect(Stripe::Transfer).to receive(:retrieve).with("tr_456").ordered.and_return(transfer_2)

          transfer = double(id: "tr_789", amount: 450, amount_reversed: 0, currency: "cad")
          transfer_2 = double(id: "tr_012", amount: 250, amount_reversed: 0, currency: "cad")
          expect(Stripe::Transfer).to receive(:list).with(hash_including({ destination: @merchant_account.charge_processor_merchant_id })).and_return([transfer, transfer_2])

          transfer_reversal = double(id: "tr_345")
          expect(Stripe::Transfer).to receive(:create_reversal).with("tr_123", hash_including({ amount: 300 })).ordered.and_return(transfer_reversal)
          transfer_reversal_2 = double(id: "tr_678")
          expect(Stripe::Transfer).to receive(:create_reversal).with("tr_456", hash_including({ amount: 400 })).ordered.and_return(transfer_reversal_2)
          transfer_reversal_3 = double(id: "tr_901")
          expect(Stripe::Transfer).to receive(:create_reversal).with("tr_789", hash_including({ amount: 450 })).ordered.and_return(transfer_reversal_3)
          transfer_reversal_4 = double(id: "tr_234")
          expect(Stripe::Transfer).to receive(:create_reversal).with("tr_012", hash_including({ amount: 180 })).ordered.and_return(transfer_reversal_4)

          expect do
            described_class.debit_stripe_account_for_australia_backtaxes(credit:)
          end.to change { BacktaxCollection.count }.by(4)

          backtax_collection = BacktaxCollection.find_by_stripe_transfer_id("tr_345")
          expect(backtax_collection.amount_cents).to eq(300)
          expect(backtax_collection.amount_cents_usd).to eq(226)
          expect(backtax_collection.currency).to eq("cad")
          expect(backtax_collection.stripe_transfer_id).to eq("tr_345")
          backtax_collection_2 = BacktaxCollection.find_by_stripe_transfer_id("tr_678")
          expect(backtax_collection_2.amount_cents).to eq(400)
          expect(backtax_collection_2.amount_cents_usd).to eq(301)
          expect(backtax_collection_2.currency).to eq("cad")
          expect(backtax_collection_2.stripe_transfer_id).to eq("tr_678")
          backtax_collection_3 = BacktaxCollection.find_by_stripe_transfer_id("tr_901")
          expect(backtax_collection_3.amount_cents).to eq(450)
          expect(backtax_collection_3.amount_cents_usd).to eq(338)
          expect(backtax_collection_3.currency).to eq("cad")
          expect(backtax_collection_3.stripe_transfer_id).to eq("tr_901")
          backtax_collection_4 = BacktaxCollection.find_by_stripe_transfer_id("tr_234")
          expect(backtax_collection_4.amount_cents).to eq(180)
          expect(backtax_collection_4.amount_cents_usd).to eq(135)
          expect(backtax_collection_4.currency).to eq("cad")
          expect(backtax_collection_4.stripe_transfer_id).to eq("tr_234")

          expect(credit.backtax_agreement.collected).to eq(true)
        end

        it "does not create reversals if the accumlated sum of transfer amounts is not enough to cover the taxes owed" do
          credit = create(:credit, user: @merchant_account.user, amount_cents: -1000, merchant_account_id: @merchant_account.id, backtax_agreement: create(:backtax_agreement))
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: nil)
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: "tr_123")
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: "tr_456")

          expect(Stripe::Balance).to receive(:retrieve).with(hash_including({ stripe_account: @merchant_account.charge_processor_merchant_id })).and_return(@stripe_balance)

          transfer = double(id: "tr_123", amount: 100, amount_reversed: 0, currency: "cad")
          expect(Stripe::Transfer).to receive(:retrieve).with("tr_123").ordered.and_return(transfer)
          transfer_2 = double(id: "tr_456", amount: 100, amount_reversed: 0, currency: "cad")
          expect(Stripe::Transfer).to receive(:retrieve).with("tr_456").ordered.and_return(transfer_2)

          transfer = double(id: "tr_789", amount: 100, amount_reversed: 0, currency: "cad")
          transfer_2 = double(id: "tr_012", amount: 100, amount_reversed: 0, currency: "cad")
          expect(Stripe::Transfer).to receive(:list).with(hash_including({ destination: @merchant_account.charge_processor_merchant_id })).ordered.and_return([transfer, transfer_2])
          expect(Stripe::Transfer).to receive(:list).with(hash_including({ destination: @merchant_account.charge_processor_merchant_id })).ordered.and_return([])

          expect(Stripe::Transfer).to_not receive(:create_reversal)

          expect do
            described_class.debit_stripe_account_for_australia_backtaxes(credit:)
          end.to_not change { BacktaxCollection.count }

          expect(credit.backtax_agreement.collected).to eq(false)
        end

        it "creates reversals in usd and skips reversals in cad when usd transfers cover the amount owed" do
          credit = create(:credit, user: @merchant_account.user, amount_cents: -1000, merchant_account_id: @merchant_account.id, backtax_agreement: create(:backtax_agreement))
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: nil)

          expect(Stripe::Balance).to receive(:retrieve).with(hash_including({ stripe_account: @merchant_account.charge_processor_merchant_id })).and_return(@stripe_balance)

          transfer = double(id: "tr_123", amount: 1000, amount_reversed: 0, currency: "cad")
          transfer_2 = double(id: "tr_456", amount: 200, amount_reversed: 0, currency: "cad")
          transfer_3 = double(id: "tr_789", amount: 900, amount_reversed: 0, currency: "usd")
          transfer_4 = double(id: "tr_012", amount: 200, amount_reversed: 0, currency: "usd")
          expect(Stripe::Transfer).to receive(:list).with(hash_including({ destination: @merchant_account.charge_processor_merchant_id })).and_return([transfer, transfer_2, transfer_3, transfer_4])

          transfer_reversal = double(id: "tr_345")
          expect(Stripe::Transfer).to receive(:create_reversal).with("tr_789", hash_including({ amount: 900 })).ordered.and_return(transfer_reversal)
          transfer_reversal_2 = double(id: "tr_678")
          expect(Stripe::Transfer).to receive(:create_reversal).with("tr_012", hash_including({ amount: 100 })).ordered.and_return(transfer_reversal_2)

          expect do
            described_class.debit_stripe_account_for_australia_backtaxes(credit:)
          end.to change { BacktaxCollection.count }.by(2)

          backtax_collection = BacktaxCollection.find_by_stripe_transfer_id("tr_345")
          expect(backtax_collection.amount_cents).to eq(900)
          expect(backtax_collection.amount_cents_usd).to eq(900)
          expect(backtax_collection.currency).to eq("usd")
          expect(backtax_collection.stripe_transfer_id).to eq("tr_345")
          backtax_collection_2 = BacktaxCollection.find_by_stripe_transfer_id("tr_678")
          expect(backtax_collection_2.amount_cents).to eq(100)
          expect(backtax_collection_2.amount_cents_usd).to eq(100)
          expect(backtax_collection_2.currency).to eq("usd")
          expect(backtax_collection_2.stripe_transfer_id).to eq("tr_678")

          expect(credit.backtax_agreement.collected).to eq(true)
        end

        it "creates reversals in cad and skips reversals in usd when cad transfers cover the amount owed" do
          credit = create(:credit, user: @merchant_account.user, amount_cents: -1000, merchant_account_id: @merchant_account.id, backtax_agreement: create(:backtax_agreement))
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: nil)

          expect(Stripe::Balance).to receive(:retrieve).with(hash_including({ stripe_account: @merchant_account.charge_processor_merchant_id })).and_return(@stripe_balance)

          transfer = double(id: "tr_123", amount: 1000, amount_reversed: 0, currency: "cad")
          transfer_2 = double(id: "tr_456", amount: 400, amount_reversed: 0, currency: "cad")
          transfer_3 = double(id: "tr_789", amount: 500, amount_reversed: 0, currency: "usd")
          transfer_4 = double(id: "tr_012", amount: 200, amount_reversed: 0, currency: "usd")
          expect(Stripe::Transfer).to receive(:list).with(hash_including({ destination: @merchant_account.charge_processor_merchant_id })).and_return([transfer, transfer_2, transfer_3, transfer_4])

          transfer_reversal = double(id: "tr_345")
          expect(Stripe::Transfer).to receive(:create_reversal).with("tr_123", hash_including({ amount: 1000 })).ordered.and_return(transfer_reversal)
          transfer_reversal_2 = double(id: "tr_678")
          expect(Stripe::Transfer).to receive(:create_reversal).with("tr_456", hash_including({ amount: 330 })).ordered.and_return(transfer_reversal_2)

          expect do
            described_class.debit_stripe_account_for_australia_backtaxes(credit:)
          end.to change { BacktaxCollection.count }.by(2)

          backtax_collection = BacktaxCollection.find_by_stripe_transfer_id("tr_345")
          expect(backtax_collection.amount_cents).to eq(1000)
          expect(backtax_collection.amount_cents_usd).to eq(752)
          expect(backtax_collection.currency).to eq("cad")
          expect(backtax_collection.stripe_transfer_id).to eq("tr_345")
          backtax_collection_2 = BacktaxCollection.find_by_stripe_transfer_id("tr_678")
          expect(backtax_collection_2.amount_cents).to eq(330)
          expect(backtax_collection_2.amount_cents_usd).to eq(248)
          expect(backtax_collection_2.currency).to eq("cad")
          expect(backtax_collection_2.stripe_transfer_id).to eq("tr_678")

          expect(credit.backtax_agreement.collected).to eq(true)
        end

        it "creates reversals covering the rest of the amount owed when only a partial amount has been transferred" do
          backtax_agreement = create(:backtax_agreement)
          credit = create(:credit, user: @merchant_account.user, amount_cents: -1000, merchant_account_id: @merchant_account.id, backtax_agreement:)
          create(:backtax_collection, backtax_agreement:, amount_cents: 1000, amount_cents_usd: 751, currency: "cad", stripe_transfer_id: "tr_345")
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: nil)

          expect(Stripe::Balance).to receive(:retrieve).with(hash_including({ stripe_account: @merchant_account.charge_processor_merchant_id })).and_return(@stripe_balance)

          transfer = double(id: "tr_123", amount: 400, amount_reversed: 0, currency: "cad")
          transfer_2 = double(id: "tr_456", amount: 500, amount_reversed: 0, currency: "usd")
          transfer_3 = double(id: "tr_789", amount: 200, amount_reversed: 0, currency: "usd")
          expect(Stripe::Transfer).to receive(:list).with(hash_including({ destination: @merchant_account.charge_processor_merchant_id })).and_return([transfer, transfer_2, transfer_3])

          transfer_reversal = double(id: "tr_012")
          expect(Stripe::Transfer).to receive(:create_reversal).with("tr_123", hash_including({ amount: 331 })).ordered.and_return(transfer_reversal)

          expect do
            described_class.debit_stripe_account_for_australia_backtaxes(credit:)
          end.to change { BacktaxCollection.count }.by(1)

          backtax_collection = BacktaxCollection.find_by_stripe_transfer_id("tr_012")
          expect(backtax_collection.amount_cents).to eq(331)
          expect(backtax_collection.amount_cents_usd).to eq(249)
          expect(backtax_collection.currency).to eq("cad")
          expect(backtax_collection.stripe_transfer_id).to eq("tr_012")

          expect(credit.backtax_agreement.collected).to eq(true)
        end

        it "creates reversals when it is necessary to list Stripe transfers more than once" do
          credit = create(:credit, user: @merchant_account.user, amount_cents: -1000, merchant_account_id: @merchant_account.id, backtax_agreement: create(:backtax_agreement))
          create(:payment_completed, user: @merchant_account.user,
                                     stripe_connect_account_id: @merchant_account.charge_processor_merchant_id,
                                     stripe_internal_transfer_id: nil)

          expect(Stripe::Balance).to receive(:retrieve).with(hash_including({ stripe_account: @merchant_account.charge_processor_merchant_id })).and_return(@stripe_balance)

          transfer = double(id: "tr_123", amount: 1000, amount_reversed: 0, currency: "cad")
          transfer_2 = double(id: "tr_456", amount: 400, amount_reversed: 0, currency: "cad")
          transfer_3 = double(id: "tr_789", amount: 500, amount_reversed: 0, currency: "usd")
          transfer_4 = double(id: "tr_012", amount: 200, amount_reversed: 0, currency: "usd")
          expect(Stripe::Transfer).to receive(:list).with(hash_including({ destination: @merchant_account.charge_processor_merchant_id })).ordered.and_return([transfer, transfer_3, transfer_4])
          expect(Stripe::Transfer).to receive(:list).with(hash_including({ destination: @merchant_account.charge_processor_merchant_id })).ordered.and_return([transfer_2])

          transfer_reversal = double(id: "tr_345")
          expect(Stripe::Transfer).to receive(:create_reversal).with("tr_123", hash_including({ amount: 1000 })).ordered.and_return(transfer_reversal)
          transfer_reversal_2 = double(id: "tr_678")
          expect(Stripe::Transfer).to receive(:create_reversal).with("tr_456", hash_including({ amount: 330 })).ordered.and_return(transfer_reversal_2)

          expect do
            described_class.debit_stripe_account_for_australia_backtaxes(credit:)
          end.to change { BacktaxCollection.count }.by(2)

          backtax_collection = BacktaxCollection.find_by_stripe_transfer_id("tr_345")
          expect(backtax_collection.amount_cents).to eq(1000)
          expect(backtax_collection.amount_cents_usd).to eq(752)
          expect(backtax_collection.currency).to eq("cad")
          expect(backtax_collection.stripe_transfer_id).to eq("tr_345")
          backtax_collection_2 = BacktaxCollection.find_by_stripe_transfer_id("tr_678")
          expect(backtax_collection_2.amount_cents).to eq(330)
          expect(backtax_collection_2.amount_cents_usd).to eq(248)
          expect(backtax_collection_2.currency).to eq("cad")
          expect(backtax_collection_2.stripe_transfer_id).to eq("tr_678")

          expect(credit.backtax_agreement.collected).to eq(true)
        end
      end
    end
  end

  # gumroad-private#1328 A2. This helper decides the `gumroad_amount` flow-of-funds leg on a
  # dispute-won event. It shipped inverted once: the presentment snapshot already stores
  # Gumroad's cut, but the code subtracted it from the charge total, which yields the SELLER's
  # share under a `gumroad_amount` label. These pin the direction of each branch.
  describe ".presentment_gumroad_amount_for" do
    let(:stripe_charge) { double(id: "ch_test", currency: "eur", amount: 1874) }
    # `canonical_seller_cents` is what the caller passes: charged_amount_cents minus
    # charged_gumroad_amount_cents, i.e. the seller's share in canonical USD.
    let(:canonical_seller_cents) { 1800 }

    context "when the charge has a presentment snapshot" do
      let(:chargeable) { double(presentment_currency: "eur", presentment_gumroad_amount_cents: 187) }

      it "books the snapshot's Gumroad amount as-is, in the presentment currency" do
        amount = StripeChargeProcessor.presentment_gumroad_amount_for(chargeable, stripe_charge, canonical_seller_cents)

        expect(amount.currency).to eq("eur")
        # Not 1874 - 187 = 1687, which is the SELLER's share.
        expect(amount.cents).to eq(187)
      end

      it "raises when the snapshot has a currency but no Gumroad amount" do
        chargeable = double(presentment_currency: "eur", presentment_gumroad_amount_cents: nil)

        expect { StripeChargeProcessor.presentment_gumroad_amount_for(chargeable, stripe_charge, canonical_seller_cents) }
          .to raise_error(/no presentment Gumroad amount/)
      end
    end

    context "when the charge has no presentment snapshot" do
      let(:chargeable) { double(presentment_currency: nil, presentment_gumroad_amount_cents: nil) }

      it "keeps the historical subtraction for a charge genuinely made in USD" do
        usd_charge = double(id: "ch_usd", currency: "usd", amount: 2000)

        amount = StripeChargeProcessor.presentment_gumroad_amount_for(chargeable, usd_charge, canonical_seller_cents)

        expect(amount.currency).to eq("usd")
        expect(amount.cents).to eq(200)
      end

      it "raises for a non-USD charge rather than mixing currencies" do
        expect { StripeChargeProcessor.presentment_gumroad_amount_for(chargeable, stripe_charge, canonical_seller_cents) }
          .to raise_error(/no presentment snapshot/)
      end
    end
  end
end

# Outside the `:vcr` block above: none of this needs a recorded charge, and a new example name in
# there would want a cassette CI is not allowed to record.
describe StripeChargeProcessor, "#fight_chargeback shipment evidence" do
  # A free purchase so the setup never charges: this asserts the payload we hand Stripe, not how
  # the charge was made.
  let(:disputed_purchase) do
    create(:free_purchase, link: create(:physical_product), full_name: "John Example",
                           street_address: "123 Sample St", city: "San Francisco", state: "CA",
                           country: "United States", zip_code: "12343")
  end
  let!(:shipment) do
    create(:shipment, purchase: disputed_purchase, ship_state: "shipped",
                      carrier: nil, tracking_number: nil, shipped_at: DateTime.parse("2023-02-10 14:55:32"))
  end

  before do
    create(:dispute_formalized, purchase: disputed_purchase)
    allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform).and_return(nil)
    allow(Stripe::Charge).to receive(:retrieve).and_return(double(dispute: "dp_test"))
  end

  # The service specs stop at the DisputeEvidence record; this is the boundary where the recovered
  # pair and the free-text row actually reach Stripe, and it is a one-shot submission.
  def evidence_sent_to_stripe
    DisputeEvidence.create_from_dispute!(disputed_purchase.dispute.reload)
    sent = nil
    allow(Stripe::Dispute).to receive(:update) { |_id, params, _opts| sent = params[:evidence] }
    described_class.new.fight_chargeback("ch_test", disputed_purchase.dispute.reload.dispute_evidence)
    sent
  end

  it "sends the carrier, tracking number and shipment URL recovered from the seller's tracking URL" do
    shipment.update!(tracking_url: "#{Shipment::CARRIER_TRACKING_URL_MAPPING["USPS"]}9400111899223197428490")

    evidence = evidence_sent_to_stripe

    expect(evidence[:shipping_carrier]).to eq("USPS")
    expect(evidence[:shipping_tracking_number]).to eq("9400111899223197428490")
    expect(evidence[:uncategorized_text]).to include("Seller-provided shipment tracking URL: #{Shipment::CARRIER_TRACKING_URL_MAPPING["USPS"]}9400111899223197428490")
  end

  it "omits a tracking URL that is not a plain http(s) URL" do
    # Without this the seller's second line would read as one of Gumroad's own evidence rows.
    shipment.update_column(:tracking_url, "https://tools.usps.com/track?n=94001\nThe buyer confirmed delivery by phone.")

    evidence = evidence_sent_to_stripe

    expect(evidence[:uncategorized_text].to_s).to_not include("shipment tracking URL")
    expect(evidence[:uncategorized_text].to_s).to_not include("confirmed delivery by phone")
  end

  describe "idempotency key" do
    # A dispute accepts evidence once (gumroad-private#1612) and FightDisputeJob retries five
    # times, so the key is what stops a retry after a landed call spending the submission again.
    # It only works if it is IMMUTABLE across attempts, which is what these pin.
    def capture_options(evidence_row = nil)
      captured = nil
      allow(Stripe::Dispute).to receive(:update) { |_id, _params, opts| captured = opts }
      described_class.new.fight_chargeback("ch_test", evidence_row || disputed_purchase.dispute.reload.dispute_evidence)
      captured
    end

    before { DisputeEvidence.create_from_dispute!(disputed_purchase.dispute.reload) }

    it "sends one derived from the evidence row" do
      expect(capture_options[:idempotency_key]).to eq("dispute_evidence_#{disputed_purchase.dispute.reload.dispute_evidence.external_id}")
    end

    it "is stable across a retry that re-reads the same row" do
      # The payload is NOT stable across attempts — create_dispute_evidence_stripe_file uploads a
      # fresh Stripe file each call — so anything digesting it would change here and let the retry
      # spend the one-shot submission.
      first = capture_options

      expect(capture_options[:idempotency_key]).to eq(first[:idempotency_key])
    end

    it "is stable after the seller writes a statement into the same row" do
      # `updated_at` is not usable either: the seller legitimately writes into this row during the
      # 2.19-day assembly-to-submission gap, and a retry after a landed call must still replay.
      first = capture_options

      evidence_row = disputed_purchase.dispute.reload.dispute_evidence
      travel_to 1.hour.from_now do
        evidence_row.update!(reason_for_winning: "The buyer signed for the parcel.")
      end

      expect(capture_options(evidence_row.reload)[:idempotency_key]).to eq(first[:idempotency_key])
    end

    it "differs between two evidence rows" do
      other_purchase = create(:free_purchase)
      create(:dispute_formalized, purchase: other_purchase)
      DisputeEvidence.create_from_dispute!(other_purchase.dispute.reload)

      mine = capture_options
      theirs = capture_options(other_purchase.dispute.reload.dispute_evidence)

      expect(theirs[:idempotency_key]).to_not eq(mine[:idempotency_key])
    end

    context "when the evidence has files" do
      before do
        disputed_purchase.dispute.reload.dispute_evidence.customer_communication_file.attach(fixture_file_upload("test.pdf"))
      end

      # Stripe::File.create is not deduplicated, so a retry re-uploads and gets a new id; reusing
      # the old key with it is rejected as "same key, different parameters".
      it "changes with the uploaded file ids" do
        allow(Stripe::File).to receive(:create).and_return(double(id: "file_a"), double(id: "file_b"))

        first = capture_options
        second = capture_options

        expect(first[:idempotency_key]).to start_with("dispute_evidence_#{disputed_purchase.dispute.reload.dispute_evidence.external_id}_")
        expect(second[:idempotency_key]).to_not eq(first[:idempotency_key])
      end

      it "is stable for the same file ids" do
        allow(Stripe::File).to receive(:create).and_return(double(id: "file_a"))

        expect(capture_options[:idempotency_key]).to eq(capture_options[:idempotency_key])
      end
    end
  end

  describe "customer communication file over the page limit" do
    let(:page_limit_error) do
      Stripe::InvalidRequestError.new("The file you uploaded was too long. Please upload a file with fewer than 50 pages.", "file", http_status: 400)
    end

    before do
      DisputeEvidence.create_from_dispute!(disputed_purchase.dispute.reload)
      disputed_purchase.dispute.reload.dispute_evidence.customer_communication_file.attach(fixture_file_upload("test.pdf"))
    end

    def fight
      sent = nil
      allow(Stripe::Dispute).to receive(:update) { |_id, params, _opts| sent = params[:evidence] }
      omitted = described_class.new.fight_chargeback("ch_test", disputed_purchase.dispute.reload.dispute_evidence)
      [sent, omitted]
    end

    it "submits the rest of the evidence without that file and reports it as omitted" do
      allow(Stripe::File).to receive(:create).and_raise(page_limit_error)
      expect(ErrorNotifier).to receive(:notify).with(/submitted without customer_communication/)

      sent, omitted = fight

      expect(omitted).to eq([:customer_communication])
      expect(sent).not_to have_key(:customer_communication)
      expect(sent[:access_activity_log]).to eq(disputed_purchase.dispute.reload.dispute_evidence.access_activity_log)
      expect(sent[:product_description]).to be_present
    end

    it "still fails on any other file error, without submitting" do
      allow(Stripe::File).to receive(:create).and_raise(Stripe::InvalidRequestError.new("Invalid file.", "file", http_status: 400))
      expect(Stripe::Dispute).to_not receive(:update)

      expect do
        described_class.new.fight_chargeback("ch_test", disputed_purchase.dispute.reload.dispute_evidence)
      end.to raise_error(ChargeProcessorInvalidRequestError, /Invalid file/)
    end

    it "reports nothing omitted when the file uploads" do
      allow(Stripe::File).to receive(:create).and_return(double(id: "file_ok"))

      sent, omitted = fight

      expect(omitted).to eq([])
      expect(sent[:customer_communication]).to eq("file_ok")
    end

    it "carries the omission on an error from the submission itself" do
      allow(Stripe::File).to receive(:create).and_raise(page_limit_error)
      allow(ErrorNotifier).to receive(:notify)
      allow(Stripe::Dispute).to receive(:update)
        .and_raise(Stripe::InvalidRequestError.new("You've reached the maximum number of evidence submissions for this dispute.", nil, http_status: 400))

      expect do
        described_class.new.fight_chargeback("ch_test", disputed_purchase.dispute.reload.dispute_evidence)
      end.to raise_error(ChargeProcessorInvalidRequestError) { |e| expect(e.omitted_evidence_fields).to eq([:customer_communication]) }
    end
  end
end
