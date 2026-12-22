# frozen_string_literal: true

require "spec_helper"
require "business/payments/charging/charge_shared_examples"

describe StripeCharge, :vcr do
  include StripeMerchantAccountHelper
  include StripeChargesHelper

  let(:currency) { Currency::USD }

  let(:amount_cents) { 1_00 }

  let(:stripe_charge) do
    stripe_charge = create_stripe_charge(StripePaymentMethodHelper.success.to_stripejs_payment_method_id,
                                         amount: amount_cents,
                                         currency:
    )
    Stripe::Charge.retrieve(id: stripe_charge.id, expand: %w[balance_transaction])
  end

  let(:subject) { described_class.new(stripe_charge, stripe_charge.balance_transaction, nil, nil, nil) }

  it_behaves_like "a base processor charge"

  describe "#initialize" do
    describe "with a stripe charge" do
      it "has a charge_processor_id set to 'stripe'" do
        expect(subject.charge_processor_id).to eq "stripe"
      end

      it "has the correct #id" do
        expect(subject.id).to eq stripe_charge.id
      end

      it "has the correct #refunded" do
        expect(subject.refunded).to be(false)
      end

      it "has the correct #fee" do
        expect(subject.fee).to eq stripe_charge.balance_transaction.fee
      end

      it "has the correct #fee_currency" do
        expect(subject.fee_currency).to eq stripe_charge.balance_transaction.currency
      end

      it "has the correct #card_fingerprint" do
        expect(subject.card_fingerprint).to eq stripe_charge.payment_method_details.card.fingerprint
      end

      it "has the correct #card_instance_id" do
        expect(subject.card_instance_id).to eq stripe_charge.payment_method
      end

      it "has the correct #card_last4" do
        expect(subject.card_last4).to eq stripe_charge.payment_method_details.card.last4
      end

      it "has the correct #card_number_length" do
        expect(subject.card_number_length).to eq 16
      end

      it "has the correct #card_expiry_month" do
        expect(subject.card_expiry_month).to eq stripe_charge.payment_method_details.card.exp_month
      end

      it "has the correct #card_expiry_year" do
        expect(subject.card_expiry_year).to eq stripe_charge.payment_method_details.card.exp_year
      end

      it "has the correct #card_zip_code" do
        expect(subject.card_zip_code).to eq stripe_charge.billing_details.address.postal_code
      end

      it "has the correct #card_type" do
        expect(subject.card_type).to eq "visa"
      end

      it "has the correct #card_zip_code" do
        expect(subject.card_country).to eq stripe_charge.payment_method_details.card.country
      end

      it "has the correct #zip_check_result" do
        expect(subject.zip_check_result).to be(nil)
      end

      it "has a simple flow of funds" do
        expect(subject.flow_of_funds.issued_amount.currency).to eq(Currency::USD)
        expect(subject.flow_of_funds.issued_amount.cents).to eq(amount_cents)
        expect(subject.flow_of_funds.settled_amount.currency).to eq(Currency::USD)
        expect(subject.flow_of_funds.settled_amount.cents).to eq(amount_cents)
        expect(subject.flow_of_funds.gumroad_amount.currency).to eq(Currency::USD)
        expect(subject.flow_of_funds.gumroad_amount.cents).to eq(amount_cents)
        expect(subject.flow_of_funds.merchant_account_gross_amount).to be_nil
        expect(subject.flow_of_funds.merchant_account_net_amount).to be_nil
      end

      it "sets the correct risk_level" do
        expect(subject.risk_level).to eq stripe_charge.outcome.risk_level
      end

      it "initializes correctly without the stripe fee info" do
        stripe_charge.balance_transaction.fee_details = []

        expect(subject.fee).to be(nil)
        expect(subject.fee_currency).to be(nil)
      end
    end

    describe "with a stripe charge with pass zip check" do
      let(:stripe_charge) do
        stripe_charge = create_stripe_charge(StripePaymentMethodHelper.success.with_zip_code.to_stripejs_payment_method_id,
                                             amount: amount_cents,
                                             currency:
        )
        Stripe::Charge.retrieve(id: stripe_charge.id, expand: %w[balance_transaction])
      end

      let(:subject) { described_class.new(stripe_charge, stripe_charge.balance_transaction, nil, nil, nil) }

      it "has the correct #zip_check_result" do
        expect(subject.zip_check_result).to be(true)
      end
    end

    # NOTE: There is no test for failed zip check because Gumroad has Stripe configured to raise an error if we
    # attempt to process with an incorrect zip. This means that under the current Stripe configuration the
    # zip_check_result will never be false since we do not create Charge object when an error is raised.
    # If the Stripe configuration changes in the future then a test should be added for this scenario.

    describe "with a stripe charge paid with an inline non-card method (Link)" do
      let(:stripe_charge_hash) do
        {
          id: "ch_test_link",
          status: "succeeded",
          refunded: false,
          dispute: nil,
          currency: Currency::USD,
          amount: 1_00,
          payment_method_details: { type: "link", link: { country: "US" } },
          billing_details: { address: { postal_code: "94117" } },
          payment_method: "pm_test_link",
          outcome: { risk_level: "normal" },
        }
      end

      let(:stripe_charge_balance_transaction) do
        {
          currency: Currency::USD,
          amount: 1_00,
          fee_details: [{ type: "stripe_fee", currency: Currency::USD, amount: 30 }],
        }
      end

      let(:subject) { described_class.new(Stripe::Charge.construct_from(stripe_charge_hash), stripe_charge_balance_transaction, nil, nil, nil) }

      it "records the method type and country without dereferencing a nil card block" do
        expect(subject.card_type).to eq(CardType::LINK)
        expect(subject.card_country).to eq("US")
        expect(subject.card_instance_id).to eq("pm_test_link")
        expect(subject.card_zip_code).to eq("94117")
        expect(subject.card_last4).to be_nil
        # Falls back to the PaymentMethod id so paid Link purchases satisfy the
        # financial-transaction validation that requires a stable processor identifier.
        expect(subject.card_fingerprint).to eq("pm_test_link")
      end
    end

    describe "with a stripe charge paid with a local bank-transfer method (UPI)" do
      let(:stripe_charge_hash) do
        {
          id: "ch_test_upi",
          status: "succeeded",
          refunded: false,
          dispute: nil,
          currency: "inr",
          amount: 100_00,
          payment_method_details: { type: "upi", upi: { vpa: "buyer@upi" } },
          billing_details: { address: { postal_code: nil } },
          payment_method: "pm_test_upi",
          outcome: { risk_level: "normal" },
        }
      end

      let(:stripe_charge_balance_transaction) do
        {
          currency: "inr",
          amount: 100_00,
          fee_details: [{ type: "stripe_fee", currency: "inr", amount: 3_00 }],
        }
      end

      let(:subject) { described_class.new(Stripe::Charge.construct_from(stripe_charge_hash), stripe_charge_balance_transaction, nil, nil, nil) }

      it "records the real method type instead of a generic card" do
        expect(subject.card_type).to eq(CardType::UPI)
        expect(subject.payment_method_type).to eq("upi")
        expect(subject.card_instance_id).to eq("pm_test_upi")
        expect(subject.card_last4).to be_nil
        expect(subject.card_fingerprint).to eq("pm_test_upi")
      end
    end

    describe "with a stripe charge paid with iDEAL" do
      let(:stripe_charge_hash) do
        {
          id: "ch_test_ideal",
          status: "succeeded",
          refunded: false,
          dispute: nil,
          currency: "eur",
          amount: 10_00,
          payment_method_details: { type: "ideal", ideal: { bank: "ing" } },
          billing_details: { address: { postal_code: "1011" } },
          payment_method: "pm_test_ideal",
          outcome: { risk_level: "normal" },
        }
      end

      let(:stripe_charge_balance_transaction) do
        {
          currency: "eur",
          amount: 10_00,
          fee_details: [{ type: "stripe_fee", currency: "eur", amount: 30 }],
        }
      end

      let(:subject) { described_class.new(Stripe::Charge.construct_from(stripe_charge_hash), stripe_charge_balance_transaction, nil, nil, nil) }

      it "records the real method type instead of a generic card" do
        expect(subject.card_type).to eq(CardType::IDEAL)
        expect(subject.payment_method_type).to eq("ideal")
      end
    end

    describe "with a stripe charge paid with Multibanco" do
      let(:stripe_charge_hash) do
        {
          id: "ch_test_multibanco",
          status: "succeeded",
          refunded: false,
          dispute: nil,
          currency: "eur",
          amount: 34_30,
          payment_method_details: { type: "multibanco" },
          billing_details: { address: { postal_code: nil } },
          payment_method: "pm_test_multibanco",
          outcome: { risk_level: "normal" },
        }
      end
      let(:stripe_charge_balance_transaction) do
        { currency: "eur", amount: 34_30, fee_details: [{ type: "stripe_fee", currency: "eur", amount: 1_00 }] }
      end
      let(:subject) { described_class.new(Stripe::Charge.construct_from(stripe_charge_hash), stripe_charge_balance_transaction, nil, nil, nil) }

      it "records the voucher method instead of a generic card" do
        expect(subject.card_type).to eq(CardType::MULTIBANCO)
        expect(subject.payment_method_type).to eq("multibanco")
      end
    end

    describe "with a stripe charge paid with MB WAY" do
      let(:stripe_charge_hash) do
        {
          id: "ch_test_mb_way",
          status: "succeeded",
          refunded: false,
          dispute: nil,
          currency: "eur",
          amount: 34_30,
          payment_method_details: { type: "mb_way" },
          billing_details: { address: { postal_code: nil } },
          payment_method: "pm_test_mb_way",
          outcome: { risk_level: "normal" },
        }
      end
      let(:stripe_charge_balance_transaction) do
        { currency: "eur", amount: 34_30, fee_details: [{ type: "stripe_fee", currency: "eur", amount: 1_00 }] }
      end
      let(:subject) { described_class.new(Stripe::Charge.construct_from(stripe_charge_hash), stripe_charge_balance_transaction, nil, nil, nil) }

      it "records the wallet instead of a generic card" do
        expect(subject.card_type).to eq(CardType::MB_WAY)
        expect(subject.payment_method_type).to eq("mb_way")
      end
    end

    describe "with a stripe charge paid with Bancontact" do
      let(:stripe_charge_hash) do
        {
          id: "ch_test_bancontact",
          status: "succeeded",
          refunded: false,
          dispute: nil,
          currency: "eur",
          amount: 15_00,
          payment_method_details: { type: "bancontact", bancontact: { bank_code: "GKCC", bank_name: "Belfius" } },
          billing_details: { address: { postal_code: "1000" } },
          payment_method: "pm_test_bancontact",
          outcome: { risk_level: "normal" },
        }
      end

      let(:stripe_charge_balance_transaction) do
        {
          currency: "eur",
          amount: 15_00,
          fee_details: [{ type: "stripe_fee", currency: "eur", amount: 35 }],
        }
      end

      let(:subject) { described_class.new(Stripe::Charge.construct_from(stripe_charge_hash), stripe_charge_balance_transaction, nil, nil, nil) }

      it "records the real method type instead of a generic card" do
        expect(subject.card_type).to eq(CardType::BANCONTACT)
        expect(subject.payment_method_type).to eq("bancontact")
      end
    end

    describe "with a stripe charge paid with Klarna" do
      let(:stripe_charge_hash) do
        {
          id: "ch_test_klarna",
          status: "succeeded",
          refunded: false,
          dispute: nil,
          currency: Currency::USD,
          amount: 25_00,
          payment_method_details: { type: "klarna", klarna: { payment_method_category: "pay_in_full" } },
          billing_details: { address: { postal_code: "94103" } },
          payment_method: "pm_test_klarna",
          outcome: { risk_level: "normal" },
        }
      end

      let(:stripe_charge_balance_transaction) do
        {
          currency: Currency::USD,
          amount: 25_00,
          fee_details: [{ type: "stripe_fee", currency: Currency::USD, amount: 1_00 }],
        }
      end

      let(:subject) { described_class.new(Stripe::Charge.construct_from(stripe_charge_hash), stripe_charge_balance_transaction, nil, nil, nil) }

      it "records the real method type instead of a generic card" do
        expect(subject.card_type).to eq(CardType::KLARNA)
        expect(subject.payment_method_type).to eq("klarna")
      end
    end

    describe "with a stripe charge paid with Alipay" do
      let(:stripe_charge_hash) do
        {
          id: "ch_test_alipay",
          status: "succeeded",
          refunded: false,
          dispute: nil,
          currency: Currency::USD,
          amount: 25_00,
          payment_method_details: { type: "alipay" },
          billing_details: { address: { postal_code: nil } },
          payment_method: "pm_test_alipay",
          outcome: { risk_level: "normal" },
        }
      end

      let(:stripe_charge_balance_transaction) do
        {
          currency: Currency::USD,
          amount: 25_00,
          fee_details: [{ type: "stripe_fee", currency: Currency::USD, amount: 1_00 }],
        }
      end

      let(:subject) { described_class.new(Stripe::Charge.construct_from(stripe_charge_hash), stripe_charge_balance_transaction, nil, nil, nil) }

      it "records the real method type instead of a generic card" do
        expect(subject.card_type).to eq(CardType::ALIPAY)
        expect(subject.payment_method_type).to eq("alipay")
      end
    end

    describe "with a destination charge but nil destination payment balance transaction" do
      let(:stripe_charge_hash) do
        {
          id: "ch_test_123",
          status: "succeeded",
          refunded: false,
          dispute: nil,
          currency: Currency::USD,
          amount: 1_00,
          destination: "acct_test_456",
          payment_method_details: { card: { fingerprint: "fp_test", last4: "4242", brand: "visa", exp_month: 12, exp_year: 2030, country: "US", checks: { address_postal_code_check: nil } } },
          billing_details: { address: { postal_code: nil } },
          payment_method: "pm_test",
          outcome: { risk_level: "normal" },
        }
      end

      let(:stripe_charge_balance_transaction) do
        {
          currency: Currency::USD,
          amount: 1_00,
          fee_details: [{ type: "stripe_fee", currency: Currency::USD, amount: 30 }],
        }
      end

      let(:stripe_destination_transfer) { { amount: 50 } }

      it "returns nil flow_of_funds instead of raising NoMethodError" do
        charge = described_class.new(
          stripe_charge_hash,
          stripe_charge_balance_transaction,
          nil,
          nil,
          stripe_destination_transfer
        )
        expect(charge.flow_of_funds).to be_nil
      end
    end

    describe "with a destination payment Stripe never credited" do
      # Reproduces gumroad-private#1608: the seller's cut is our one-subunit floor in the charge's
      # currency, which rounds below one subunit of the destination account's currency, so Stripe
      # accepts the destination payment and never produces a balance transaction for it.
      let(:charge_amount_cents) { 93 }
      let(:seller_transfer_cents) { 1 }
      let(:merchant_account_currency) { Currency::EUR }

      let(:stripe_charge_hash) do
        {
          id: "ch_test_1608",
          status: "succeeded",
          refunded: false,
          dispute: nil,
          currency: Currency::USD,
          amount: charge_amount_cents,
          destination: "acct_test_1608",
          payment_method_details: { card: { fingerprint: "fp_test", last4: "4242", brand: "visa", exp_month: 12, exp_year: 2030, country: "US", checks: { address_postal_code_check: nil } } },
          billing_details: { address: { postal_code: nil } },
          payment_method: "pm_test",
          outcome: { risk_level: "normal" },
        }
      end

      let(:stripe_charge_balance_transaction) do
        {
          currency: Currency::USD,
          amount: charge_amount_cents,
          net: charge_amount_cents - 30,
          fee_details: [{ type: "stripe_fee", currency: Currency::USD, amount: 30 }],
        }
      end

      let(:stripe_destination_transfer) { { amount: seller_transfer_cents, currency: Currency::USD } }

      let(:destination_payment_age) { 48.hours }

      let(:stripe_destination_payment) do
        {
          id: "py_test_1608",
          status: "succeeded",
          captured: true,
          currency: Currency::USD,
          amount: seller_transfer_cents,
          balance_transaction: nil,
          created: destination_payment_age.ago.to_i,
        }
      end

      let(:charge) do
        described_class.new(
          stripe_charge_hash,
          stripe_charge_balance_transaction,
          nil,
          nil,
          stripe_destination_transfer,
          stripe_destination_payment:,
          merchant_account_currency:
        )
      end

      it "builds a flow of funds instead of waiting forever" do
        expect(charge.flow_of_funds).to be_present
      end

      it "records the amount the destination account actually received: nothing" do
        expect(charge.flow_of_funds.merchant_account_gross_amount.cents).to eq(0)
        expect(charge.flow_of_funds.merchant_account_net_amount.cents).to eq(0)
      end

      it "labels the merchant account amounts in that account's own currency, not the charge's" do
        expect(charge.flow_of_funds.merchant_account_gross_amount.currency).to eq(Currency::EUR)
        expect(charge.flow_of_funds.merchant_account_net_amount.currency).to eq(Currency::EUR)
        # Relabelling the transfer's own USD cents as this account's would block the seller's whole
        # payout, because payouts require a balance's holding currency to match its account's.
        expect(charge.flow_of_funds.merchant_account_gross_amount.currency).not_to eq(stripe_destination_payment[:currency])
      end

      it "leaves the issued, settled and gumroad amounts derived from the platform charge" do
        expect(charge.flow_of_funds.issued_amount.cents).to eq(charge_amount_cents)
        expect(charge.flow_of_funds.settled_amount.cents).to eq(charge_amount_cents)
        expect(charge.flow_of_funds.gumroad_amount.cents).to eq(charge_amount_cents - seller_transfer_cents)
      end

      context "when the destination payment is still inside the settlement grace window" do
        let(:destination_payment_age) { 1.hour }

        it "keeps waiting, because Stripe may still credit it" do
          expect(charge.flow_of_funds).to be_nil
        end
      end

      # Pin the boundary itself, so the constant cannot drift without a red test.
      context "just inside the grace window" do
        let(:destination_payment_age) { described_class::DESTINATION_PAYMENT_SETTLEMENT_GRACE - 1.minute }

        it "keeps waiting" do
          expect(charge.flow_of_funds).to be_nil
        end
      end

      context "just past the grace window" do
        let(:destination_payment_age) { described_class::DESTINATION_PAYMENT_SETTLEMENT_GRACE + 1.minute }

        it "builds the flow of funds" do
          expect(charge.flow_of_funds).to be_present
        end
      end

      context "when the destination payment has not been captured" do
        let(:stripe_destination_payment) do
          {
            id: "py_test_1608",
            status: "pending",
            captured: false,
            currency: Currency::USD,
            amount: seller_transfer_cents,
            balance_transaction: nil,
            created: 48.hours.ago.to_i,
          }
        end

        it "keeps waiting rather than booking a zero credit for an unsettled payment" do
          expect(charge.flow_of_funds).to be_nil
        end
      end

      context "when the destination account's currency is unknown" do
        let(:merchant_account_currency) { nil }

        it "keeps waiting, because there is no correct currency to label zero with" do
          expect(charge.flow_of_funds).to be_nil
        end
      end

      context "when the destination payment object was not fetched" do
        let(:charge) do
          described_class.new(
            stripe_charge_hash,
            stripe_charge_balance_transaction,
            nil,
            nil,
            stripe_destination_transfer,
            merchant_account_currency:
          )
        end

        it "keeps the pre-existing wait behaviour" do
          expect(charge.flow_of_funds).to be_nil
        end
      end

      context "when there is no application fee and no destination transfer" do
        let(:charge) do
          described_class.new(
            stripe_charge_hash,
            stripe_charge_balance_transaction,
            nil,
            nil,
            nil,
            stripe_destination_payment:,
            merchant_account_currency:
          )
        end

        it "still returns nil, since the gumroad amount cannot be derived" do
          expect(charge.flow_of_funds).to be_nil
        end
      end
    end

    describe "with a stripe charge destined for a managed account" do
      let(:application_fee) { 50 }

      let(:destination_currency) { Currency::CAD }

      let(:stripe_managed_account) { create_verified_stripe_account(country: "CA", default_currency: destination_currency) }

      let(:stripe_charge) do
        stripe_charge = create_stripe_charge(StripePaymentMethodHelper.success.to_stripejs_payment_method_id,
                                             amount: amount_cents,
                                             currency:,
                                             transfer_data: { destination: stripe_managed_account.id, amount: amount_cents - application_fee },
        )
        Stripe::Charge.retrieve(id: stripe_charge.id, expand: %w[balance_transaction application_fee.balance_transaction])
      end

      let(:stripe_destination_transfer) do
        Stripe::Transfer.retrieve(id: stripe_charge.transfer)
      end

      let(:stripe_destination_payment) do
        destination_transfer = Stripe::Transfer.retrieve(id: stripe_charge.transfer)
        Stripe::Charge.retrieve({ id: destination_transfer.destination_payment,
                                  expand: %w[balance_transaction refunds.data.balance_transaction application_fee.refunds] },
                                { stripe_account: destination_transfer.destination })
      end

      let(:subject) do
        described_class.new(stripe_charge, stripe_charge.balance_transaction,
                            stripe_charge.application_fee.try(:balance_transaction),
                            stripe_destination_payment.balance_transaction, stripe_destination_transfer)
      end

      describe "#flow_of_funds" do
        let(:flow_of_funds) { subject.flow_of_funds }

        describe "#issued_amount" do
          let(:issued_amount) { flow_of_funds.issued_amount }

          it "matches the currency the buyer was charged in" do
            expect(issued_amount.currency).to eq(currency)
          end

          it "matches the amount the buyer was charged" do
            expect(issued_amount.cents).to eq(amount_cents)
          end
        end

        describe "#settled_amount" do
          let(:settled_amount) { flow_of_funds.settled_amount }

          it "matches the currency the destinations default currency" do
            expect(settled_amount.currency).to eq(stripe_charge.balance_transaction.currency)
          end

          it "does not match the currency the destination received in" do
            expect(settled_amount.currency).not_to eq(stripe_destination_payment.balance_transaction.currency)
          end

          it "matches the amount the destination received" do
            expect(settled_amount.cents).to eq(stripe_charge.balance_transaction.amount)
          end
        end

        describe "#gumroad_amount" do
          let(:gumroad_amount) { flow_of_funds.gumroad_amount }

          it "matches the currency of gumroads account (usd)" do
            expect(gumroad_amount.currency).to eq(Currency::USD)
          end

          it "matches the currency that gumroad received the application fee in" do
            expect(gumroad_amount.currency).to eq(stripe_charge.currency)
          end

          it "matches the amount of the application fee received in gumroads account" do
            expect(gumroad_amount.cents).to eq(stripe_charge.amount - stripe_destination_transfer.amount)
          end
        end

        describe "#merchant_account_gross_amount" do
          let(:merchant_account_gross_amount) { flow_of_funds.merchant_account_gross_amount }

          it "matches the currency the destinations default currency" do
            expect(merchant_account_gross_amount.currency).to eq(destination_currency)
          end

          it "matches the currency the destination received in" do
            expect(merchant_account_gross_amount.currency).to eq(stripe_destination_payment.balance_transaction.currency)
          end

          it "matches the amount the destination received" do
            expect(merchant_account_gross_amount.cents).to eq(stripe_destination_payment.balance_transaction.amount)
          end
        end

        describe "#merchant_account_net_amount" do
          let(:merchant_account_net_amount) { flow_of_funds.merchant_account_net_amount }

          it "matches the currency the destinations default currency" do
            expect(merchant_account_net_amount.currency).to eq(destination_currency)
          end

          it "matches the currency the destination received in" do
            expect(merchant_account_net_amount.currency).to eq(stripe_destination_payment.balance_transaction.currency)
          end

          it "matches the amount the destination received after taking out gumroads application fee" do
            expect(merchant_account_net_amount.cents).to eq(stripe_destination_payment.balance_transaction.net)
          end
        end
      end
    end
  end
end
