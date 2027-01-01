# frozen_string_literal: true

require "spec_helper"

describe EarlyPayoutsService do
  let(:service) { described_class.new(seller.reload) }
  let(:settled_date) { Date.current - 10 }

  def add_balance(amount_cents, date: settled_date, **attributes)
    create(:balance, user: seller, amount_cents:, holding_amount_cents: amount_cents, date:, **attributes)
  end

  describe ".fee_cents" do
    it "charges 3%, rounded up, and at least $2.25 for a bank payout" do
      expect(described_class.fee_cents(90_01, PayoutProcessorType::STRIPE)).to eq(2_71)
      expect(described_class.fee_cents(75_00, PayoutProcessorType::STRIPE)).to eq(2_25)
      expect(described_class.fee_cents(20_00, PayoutProcessorType::STRIPE)).to eq(2_25)
    end

    it "charges 3%, rounded up, with no minimum for a PayPal payout" do
      expect(described_class.fee_cents(20_00, PayoutProcessorType::PAYPAL)).to eq(60)
      expect(described_class.fee_cents(20_01, PayoutProcessorType::PAYPAL)).to eq(61)
    end
  end

  context "with a seller paid by PayPal" do
    let(:seller) { create(:compliant_user, payment_address: "seller@example.com") }

    before do
      Feature.activate_user(:early_payouts, seller)
      create(:user_compliance_info, user: seller)
    end

    describe "#quote" do
      it "offers the settled balance and leaves out sales in the holding period" do
        add_balance(40_00)
        add_balance(15_00, date: Date.current)

        expect(service.quote).to have_attributes(amount_cents: 40_00, fee_cents: 1_20, received_cents: 38_80, processor_type: PayoutProcessorType::PAYPAL)
      end

      it "is nil while the feature is off for the seller" do
        add_balance(40_00)
        Feature.deactivate_user(:early_payouts, seller)

        expect(service.quote).to be_nil
      end

      it "is nil without a settled balance" do
        expect(service.quote).to be_nil

        add_balance(40_00, date: Date.current)
        expect(described_class.new(seller.reload).quote).to be_nil
      end

      it "is nil once the whole balance reaches the minimum, since that goes out without a fee" do
        add_balance(40_00)
        add_balance(60_00, date: Date.current)

        expect(service.quote).to be_nil
      end

      it "is nil when newer refunds leave less than the settled balance" do
        add_balance(40_00)
        add_balance(-5_00, date: Date.current)

        expect(service.quote).to be_nil
      end

      it "is nil when less than $1 would be left after the fee" do
        add_balance(1_02)

        expect(service.quote).to be_nil
      end

      it "is nil for a week after another payout, and not after a failed one" do
        add_balance(40_00)
        payment = create(:payment_completed, user: seller, created_at: 6.days.ago)
        expect(described_class.new(seller.reload).quote).to be_nil

        payment.update_column(:created_at, 8.days.ago)
        create(:payment_failed, user: seller, created_at: 1.day.ago)
        expect(described_class.new(seller.reload).quote).to be_present
      end

      it "is nil when payouts are paused" do
        add_balance(40_00)
        seller.update!(payouts_paused_internally: true)

        expect(service.quote).to be_nil
      end

      it "hides the offer when Redis cannot load the early payout flag" do
        add_balance(40_00)
        allow(Feature).to receive(:active?).and_call_original
        allow(Feature).to receive(:active?).with(:early_payouts, seller).and_raise(Redis::CannotConnectError)

        expect(service.quote).to be_nil
      end

      it "hides the early payout offer when Redis cannot report a PayPal shortage" do
        add_balance(40_00)
        allow($redis).to receive(:hmget).and_call_original
        allow($redis).to receive(:hmget).with(RedisKey.paypal_payout_balance_short, "payment_id", "blocked_until").and_raise(Redis::CannotConnectError)

        expect(ErrorNotifier).to receive(:notify).with(an_instance_of(Redis::CannotConnectError))
        expect(service.quote).to be_nil
      end

      it "hides the offer when the fallback Redis is unavailable" do
        add_balance(40_00)
        allow(Sidekiq).to receive(:redis).and_raise(RedisClient::CannotConnectError)
        expect(ErrorNotifier).to receive(:notify).with(an_instance_of(RedisClient::CannotConnectError))

        expect(service.quote).to be_nil
      end

      it "is nil while PayPal refuses payouts because our own balance is short" do
        add_balance(40_00)
        allow(PaypalPayoutBalance).to receive(:early_payouts_blocked?).and_return(true)

        expect(service.quote).to be_nil
      end

      it "is nil while a chargeback reserve applies" do
        add_balance(40_00)
        seller.update!(payouts_paused_internally: true)
        allow_any_instance_of(User).to receive(:chargeback_rate_payout_reserve_active?).and_return(true)

        expect(service.quote).to be_nil
      end

      it "is nil when part of the balance sits on the seller's own Stripe account" do
        add_balance(40_00)
        add_balance(10_00, merchant_account: create(:merchant_account, user: seller))

        expect(service.quote).to be_nil
      end
    end

    describe "#perform" do
      before { allow(PaypalPayoutProcessor).to receive(:process_payments) { |payments| payments.each(&:mark_processing!) } }

      it "pays the settled balance less the fee" do
        balance = add_balance(40_00)
        newer = add_balance(15_00, date: Date.current)

        expect(service.perform(expected_amount_cents: 40_00)).to eq(success: true)

        payment = seller.payments.sole
        expect(payment).to have_attributes(payout_type: "early", processor: PayoutProcessorType::PAYPAL, amount_cents: 38_80, gumroad_fee_cents: 1_20, currency: "usd")
        expect(payment.balances).to eq([balance])
        expect(balance.reload.state).to eq("processing")
        expect(newer.reload.state).to eq("unpaid")
      end

      it "sends one payout when asked twice" do
        add_balance(40_00)
        service.perform(expected_amount_cents: 40_00)

        expect(described_class.new(User.find(seller.id)).perform(expected_amount_cents: 40_00)).to eq(success: false, error: described_class::UNAVAILABLE_MESSAGE)
        expect(seller.payments.count).to eq(1)
      end

      it "sends nothing when the balance is not the one the seller confirmed" do
        balance = add_balance(40_00)

        [39_99, nil].each do |expected_amount_cents|
          expect(described_class.new(seller.reload).perform(expected_amount_cents:)).to eq(success: false, error: described_class::AMOUNT_CHANGED_MESSAGE)
        end
        expect(seller.payments).to be_empty
        expect(balance.reload.state).to eq("unpaid")
      end

      it "says the problem is ours when our own PayPal balance is short, and stops offering it" do
        balance = add_balance(40_00)
        allow(PaypalPayoutProcessor).to receive(:process_payments).and_call_original
        WebMock.stub_request(:post, PAYPAL_ENDPOINT)
          .to_return(body: "ACK=Failure&CORRELATIONID=c51c5e0cecbce&L_ERRORCODE0=10321&L_SHORTMESSAGE0=Insufficient%20funds")

        expect(service.perform(expected_amount_cents: 40_00)).to eq(success: false, error: described_class::OUR_PROBLEM_MESSAGE)
        expect(balance.reload.state).to eq("unpaid")
        expect(described_class.new(User.find(seller.id)).quote).to be_nil
      ensure
        $redis.del(RedisKey.paypal_payout_balance_short)
      end

      it "releases the balances when the claimed ones don't qualify" do
        balance = add_balance(40_00)
        allow(described_class).to receive(:verify_claim!).and_raise(described_class::UnavailableError)

        expect(service.perform(expected_amount_cents: 40_00)).to eq(success: false, error: described_class::FAILED_MESSAGE)
        expect(seller.payments).to be_empty
        expect(balance.reload.state).to eq("unpaid")
      end
    end
  end

  context "with a seller paid to a bank account in the Philippines" do
    let(:seller) { create(:compliant_user) }
    let!(:bank_account) { create(:philippines_bank_account, user: seller, stripe_connect_account_id: "acct_ph", stripe_bank_account_id: "ba_ph") }
    let!(:merchant_account) { create(:merchant_account, user: seller, country: "PH", currency: "php", charge_processor_merchant_id: "acct_ph") }

    before do
      Feature.activate_user(:early_payouts, seller)
      create(:user_compliance_info, user: seller, country: "Philippines")
      create(:tos_agreement, user: seller)
      create(:payment_completed, user: seller, created_at: 2.months.ago)
    end

    it "keeps the fee back from the transfer and pays out the rest" do
      balance = add_balance(40_00)
      expect(service.quote).to have_attributes(amount_cents: 40_00, fee_cents: 2_25, received_cents: 37_75, processor_type: PayoutProcessorType::STRIPE)

      transfer = Stripe::Transfer.construct_from(id: "tr_1", destination_payment: "py_1")
      charge = Stripe::Charge.construct_from(id: "py_1", balance_transaction: { id: "txn_1", amount: 2_200_00, net: 2_200_00, currency: "php" })
      allow(Stripe::Charge).to receive(:retrieve).and_return(charge)
      expect(StripeTransferInternallyToCreator).to receive(:transfer_funds_to_account).with(hash_including(amount_cents: 37_75)).once.and_return(transfer)

      expect(service.perform(expected_amount_cents: 40_00)).to eq(success: true)

      payment = seller.payments.last
      expect(payment).to have_attributes(payout_type: "early", gumroad_fee_cents: 2_25, gumroad_fee_usd_cents: 2_25, currency: "php", amount_cents: 2_200_00)
      expect(payment.balances).to eq([balance])

      # A cross-border payout is created a day after its transfer.
      expect(Stripe::Payout).to receive(:create).with(hash_including(amount: 2_200_00, currency: "php", method: "standard"), anything).once.and_return(Stripe::Payout.construct_from(id: "po_1", status: "pending", arrival_date: 2.days.from_now.to_i))
      ProcessPaymentWorker.new.perform(payment.id)
    end

    it "is nil when the rest would be under what Stripe can pay out in the country" do
      allow_any_instance_of(Country).to receive(:min_cross_border_payout_amount_usd_cents).and_return(10_00)
      balance = add_balance(13_25)
      expect(service.quote).to be_present

      balance.update_columns(amount_cents: 13_24, holding_amount_cents: 13_24)
      expect(described_class.new(seller.reload).quote).to be_nil
    end
  end

  context "with a seller paid through their own Stripe Connect account" do
    let(:seller) { create(:compliant_user, payment_address: "seller@example.com") }

    it "has no quote" do
      Feature.activate_user(:early_payouts, seller)
      add_balance(40_00)
      allow(StripePayoutProcessor).to receive(:pays_user_via_stripe_connect?).and_return(true)

      expect(service.quote).to be_nil
    end
  end
end
