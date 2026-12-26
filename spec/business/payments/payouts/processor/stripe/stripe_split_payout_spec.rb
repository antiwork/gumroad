# frozen_string_literal: true

require "spec_helper"

describe StripeSplitPayout do
  let(:seller) { create(:user) }
  let!(:merchant_account) do
    create(:merchant_account, user: seller, currency: Currency::AUD, charge_processor_merchant_id: "acct_split")
  end
  let(:bank_account) do
    create(:ach_account, user: seller, stripe_connect_account_id: "acct_split",
                         stripe_external_account_id: "ba_split", stripe_bank_account_id: "ba_split")
  end
  let!(:balance) do
    create(:balance, user: seller, merchant_account:, state: "processing", date: 2.days.ago.to_date,
                     amount_cents: 1_700_00, holding_currency: Currency::AUD, holding_amount_cents: 2_550_00)
  end
  let(:payment) do
    create(:payment, user: seller, bank_account:, processor: PayoutProcessorType::STRIPE, state: "processing",
                     stripe_connect_account_id: "acct_split", currency: Currency::AUD, amount_cents: 2_550_00,
                     balances: [balance], stripe_transfer_id: nil, txn_id: nil, processor_fee_cents: 0)
  end
  let(:over_maximum) { Stripe::InvalidRequestError.new("Amount must be no more than A$1,000.00", "amount") }
  let(:requested_amounts) { [] }

  before { Feature.activate_user(StripeSplitPayout::FEATURE, seller) }

  def payout(id, status: "pending", **attributes)
    Stripe::Payout.construct_from({ id:, status:, arrival_date: 1.day.from_now.to_i, failure_code: nil,
                                    currency: "aud", automatic: false, metadata: { "payment" => payment.external_id } }.merge(attributes))
  end

  # The full amount is refused; each later request is answered by the next of `answers`.
  def stub_payout_create(*answers)
    allow(Stripe::Payout).to receive(:create) do |params, _options|
      requested_amounts << params[:amount]
      answer = requested_amounts.one? ? over_maximum : answers.shift
      raise answer if answer.is_a?(Exception)

      answer
    end
  end

  def send_split
    stub_payout_create(payout("po_1"), payout("po_2"), payout("po_3"))
    StripePayoutProcessor.perform_payment(payment)
  end

  def stub_statuses(*statuses)
    statuses.each.with_index(1) do |status, number|
      allow(Stripe::Payout).to receive(:retrieve).with("po_#{number}", { stripe_account: "acct_split" })
        .and_return(payout("po_#{number}", status:, failure_code: ("account_closed" if status == "failed")))
    end
  end

  def deliver_event(type, payout_id)
    StripePayoutProcessor.handle_stripe_event(
      { "id" => "evt_1", "type" => type, "data" => { "object" => { "object" => "payout", "id" => payout_id } } },
      stripe_connect_account_id: "acct_split"
    )
  end

  def part_states = payment.reload.split_payments_info.map { _1["state"] }

  describe "sending" do
    it "sends equal parts under the maximum Stripe named, after trying the full amount" do
      expect(send_split).to eq([])

      expect(requested_amounts).to eq([2_550_00, 850_00, 850_00, 850_00])
      expect(payment.reload).to be_processing
      expect(payment.was_created_in_split_mode?).to be(true)
      expect(payment.stripe_transfer_id).to eq("po_1")
      expect(payment.split_payments_info.map { _1["stripe_payout_id"] }).to eq(%w[po_1 po_2 po_3])
    end

    it "sends nothing again when the payout is performed a second time" do
      send_split

      expect(Stripe::Payout).not_to receive(:create)
      expect(StripePayoutProcessor.perform_payment(Payment.find(payment.id))).to eq([])
    end

    it "fails the payout as before when the flag is off" do
      Feature.deactivate_user(StripeSplitPayout::FEATURE, seller)
      send_split

      expect(requested_amounts).to eq([2_550_00])
      expect(payment.reload.failure_reason).to eq(Payment::FailureReason::ABOVE_STRIPE_PAYOUT_MAXIMUM)
      expect(balance.reload.state).to eq("unpaid")
    end

    it "fails the payout as before when the first part is refused" do
      stub_payout_create(over_maximum)
      StripePayoutProcessor.perform_payment(payment)

      expect(requested_amounts).to eq([2_550_00, 850_00])
      expect(payment.reload).to be_failed
      expect(payment.was_created_in_split_mode?).to be(false)
      expect(balance.reload.state).to eq("unpaid")
    end

    it "fails the payout as retryable when the first part is rate limited" do
      stub_payout_create(Stripe::RateLimitError.new("Too many requests"))
      StripePayoutProcessor.perform_payment(payment)

      expect(payment.reload).to be_failed
      expect(payment.failure_reason).to eq(Payment::FailureReason::PROCESSOR_RATE_LIMITED)
      expect(payment.split_payments_info).to be_nil
      expect(balance.reload.state).to eq("unpaid")
    end

    {
      "refused" => [Stripe::InvalidRequestError.new("Nope", "amount"), %w[sent not_sent not_sent]],
      "of unknown outcome" => [Stripe::APIConnectionError.new("reset"), %w[sent sending not_sent]],
    }.each do |label, (error, states)|
      it "keeps the payout and its balances when a later part is #{label}" do
        stub_payout_create(payout("po_1"), error)
        expect(ErrorNotifier).to receive(:notify).with(a_string_including("part 2 of 3"), anything)

        expect(StripePayoutProcessor.perform_payment(payment)).to eq([error.message])

        expect(payment.reload).to be_processing
        expect(balance.reload.state).to eq("processing")
        expect(part_states).to eq(states)
      end
    end

    it "keeps the payout when the first part's outcome is unknown, and a sync never fails it" do
      stub_payout_create(Stripe::APIConnectionError.new("reset"))
      StripePayoutProcessor.perform_payment(payment)

      payment.sync_with_payout_processor

      expect(payment.reload).to be_processing
      expect(balance.reload.state).to eq("processing")
      expect(payment.errors.full_messages.join).to include("incomplete")
    end
  end

  describe ".part_amounts" do
    it "reads the maximum in the payout's own units" do
      {
        [Currency::AUD, 1_000_01, "Amount must be no more than A$1,000.00"] => [500_01, 500_00],
        ["bdt", 255_231_46, "Amount must be no more than ৳100,000.00"] => [85_077_16, 85_077_15, 85_077_15],
        ["jpy", 150_000, "Amount must be no more than ¥100,000"] => [75_000, 75_000],
        [Currency::HUF, 1_500_00, "Amount must be no more than Ft1,000.00"] => [750_00, 750_00],
        [Currency::AUD, 900_00, "Amount must be no more than A$1,000.00"] => nil,
        [Currency::AUD, 20_000_00, "Amount must be no more than A$1,000.00"] => nil,
        [Currency::AUD, 2_000_00, "Amount must be no more than your balance"] => nil,
        [Currency::AUD, 2_000_00, "Amount must be no more than A$1.000,00"] => nil,
      }.each do |(currency, amount, message), parts|
        payment.currency = currency
        error = Stripe::InvalidRequestError.new(message, "amount")
        expect(described_class.part_amounts(payment, amount, error)).to eq(parts), "#{currency} #{amount} #{message}"
      end
    end

    it "does not split an instant payout" do
      payment.payout_type = Payouts::PAYOUT_TYPE_INSTANT

      expect(described_class.part_amounts(payment, 2_550_00, over_maximum)).to be_nil
    end
  end

  describe "settling" do
    before { send_split }

    it "waits until every part is paid, including for events of later parts" do
      stub_statuses("paid", "paid", "in_transit")
      deliver_event("payout.paid", "po_2")
      expect(payment.reload).to be_processing

      stub_statuses("paid", "paid", "paid")
      deliver_event("payout.paid", "po_3")
      expect(payment.reload).to be_completed
      expect(balance.reload.state).to eq("paid")
    end

    it "keeps the balances when one part fails and another was delivered" do
      stub_statuses("paid", "failed", "paid")
      expect(Stripe::Transfer).not_to receive(:retrieve)
      expect(ErrorNotifier).to receive(:notify).with(a_string_including("paid, failed, paid"), anything)

      deliver_event("payout.failed", "po_2")

      expect(payment.reload).to be_processing
      expect(balance.reload.state).to eq("processing")
    end

    it "keeps a completed payout completed when one part fails later" do
      stub_statuses("paid", "paid", "paid")
      deliver_event("payout.paid", "po_1")
      stub_statuses("paid", "paid", "failed")

      deliver_event("payout.failed", "po_3")

      expect(payment.reload).to be_completed
      expect(balance.reload.state).to eq("paid")
    end

    it "fails the payout once when every part failed" do
      stub_statuses("failed", "failed", "failed")

      2.times { deliver_event("payout.failed", "po_1") }

      expect(payment.reload).to be_failed
      expect(payment.failure_reason).to eq("account_closed")
      expect(balance.reload.state).to eq("unpaid")
    end

    it "does not fail the payout while a part is still on its way" do
      stub_statuses("failed", "failed", "pending")

      payment.sync_with_payout_processor

      expect(payment.reload).to be_processing
      expect(balance.reload.state).to eq("processing")
    end

    it "cancels the payout and reverses its transfer when every part was canceled" do
      stub_statuses("canceled", "canceled", "canceled")
      expect(StripePayoutProcessor).to receive(:reverse_internal_transfer_or_defer!).with(payment).once

      2.times { deliver_event("payout.canceled", "po_2") }

      expect(payment.reload).to be_cancelled
      expect(balance.reload.state).to eq("unpaid")
    end

    { "payout.paid" => "po_r1", "payout.failed" => "po_r2" }.each do |event_type, reversing_id|
      it "leaves a reversal reported as #{event_type} to a person" do
        stub_statuses("paid", "paid", "paid")
        expect(HandlePayoutReversedWorker).not_to receive(:perform_in)
        expect(ErrorNotifier).to receive(:notify)
          .with(a_string_including(event_type, reversing_id, "reversal of part po_2"), anything)

        StripePayoutProcessor.handle_stripe_event(
          { "id" => "evt_2", "type" => event_type,
            "data" => { "object" => { "object" => "payout", "id" => reversing_id, "original_payout" => "po_2" } } },
          stripe_connect_account_id: "acct_split"
        )

        expect(payment.reload).to be_processing
      end
    end
  end
end
