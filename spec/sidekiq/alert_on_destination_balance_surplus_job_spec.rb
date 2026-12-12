# frozen_string_literal: true

require "spec_helper"

describe AlertOnDestinationBalanceSurplusJob do
  let(:seller) { create(:user) }
  let!(:merchant_account) do
    create(:merchant_account, user: seller, charge_processor_merchant_id: "acct_surplus_#{SecureRandom.hex(6)}",
                              currency: Currency::USD, country: "US")
  end

  def returned_payout(at: 200.days.ago)
    create(:payment_returned, user: seller, processor: PayoutProcessorType::STRIPE, created_at: at,
                              stripe_connect_account_id: merchant_account.charge_processor_merchant_id, stripe_transfer_id: "tr_returned")
  end

  def skip_notes(count, newest_at: 3.days.ago)
    count.times do |i|
      travel_to(newest_at - (i * 7).days) do
        # The note the payout run writes, so the scan's LIKE shape is tested against the real text.
        Payouts.send(:add_below_minimum_payout_note, seller, Time.current.to_date.to_s, 77)
      end
    end
  end

  def ledger_row(holding_cents, currency: Currency::USD)
    create(:balance, user: seller, merchant_account:, date: 10.days.ago.to_date,
                     amount_cents: holding_cents, holding_currency: currency, holding_amount_cents: holding_cents)
  end

  def stripe_holds(available:, pending: 0, currency: "usd")
    allow(Stripe::Balance).to receive(:retrieve)
      .with({}, { stripe_account: merchant_account.charge_processor_merchant_id })
      .and_return(double(available: [double(currency:, amount: available)],
                         pending: [double(currency:, amount: pending)]))
  end

  before do
    allow(InternalNotificationWorker).to receive(:perform_async)
    create(:ach_account, user: seller)
    returned_payout
  end

  it "reports a stuck seller whose Connect account holds more than the ledger" do
    skip_notes(10)
    ledger_row(77)
    stripe_holds(available: 44_41)

    described_class.new.perform

    expect(InternalNotificationWorker).to have_received(:perform_async) do |room, subject, message|
      expect(room).to eq("payouts")
      expect(subject).to eq("Destination balances above the ledger")
      expect(message).to include("1 Gumroad-managed Stripe account balance holds more than the ledger records.")
      expect(message).to include(seller.email)
      expect(message).to include(merchant_account.charge_processor_merchant_id)
      expect(message).to include("holds 4441 usd minor units, ledger 77: gap 4364 (~4364 USD cents)")
      expect(message).to include("last payout never")
    end
  end

  it "counts pending funds as held, so settling money is not a gap on its own" do
    skip_notes(10)
    ledger_row(30_00)
    stripe_holds(available: 10_00, pending: 20_00)

    described_class.new.perform

    expect(InternalNotificationWorker).not_to have_received(:perform_async)
  end

  it "counts a three-decimal currency in thousandths" do
    skip_notes(10)
    # 9.000 OMR is about 23 USD; read as hundredths it would be about 234 USD.
    allow_any_instance_of(described_class).to receive(:get_rate).with("omr").and_return(0.385)
    stripe_holds(available: 9_000, currency: "omr")

    described_class.new.perform

    expect(InternalNotificationWorker).to have_received(:perform_async) do |_room, _subject, message|
      expect(message).to include("gap 9000 (~2337 USD cents)")
    end
  end

  it "ignores a gap of a few dollars" do
    skip_notes(10)
    ledger_row(77)
    stripe_holds(available: 15_00)

    described_class.new.perform

    expect(InternalNotificationWorker).not_to have_received(:perform_async)
  end

  it "does not call Stripe for a skipping seller who never had a Stripe payout returned" do
    skip_notes(10)
    Payment.where(user: seller).update_all(state: "completed")
    expect(Stripe::Balance).not_to receive(:retrieve)

    described_class.new.perform

    expect(InternalNotificationWorker).not_to have_received(:perform_async)
  end

  it "does not call Stripe for a seller whose only return is older than the lookback" do
    skip_notes(10)
    Payment.where(user: seller).update_all(created_at: (described_class::RETURNED_LOOKBACK + 1.day).ago)
    expect(Stripe::Balance).not_to receive(:retrieve)

    described_class.new.perform
  end

  it "does not call Stripe for a return on PayPal" do
    skip_notes(10)
    Payment.where(user: seller).update_all(processor: PayoutProcessorType::PAYPAL)
    expect(Stripe::Balance).not_to receive(:retrieve)

    described_class.new.perform
  end

  it "does not call Stripe for a seller who stopped skipping" do
    skip_notes(10, newest_at: 30.days.ago)
    expect(Stripe::Balance).not_to receive(:retrieve)

    described_class.new.perform
  end

  it "does not call Stripe for a paused seller" do
    skip_notes(10)
    seller.update!(payouts_paused_internally: true)
    expect(Stripe::Balance).not_to receive(:retrieve)

    described_class.new.perform
  end

  it "does not call Stripe for a seller without a bank account" do
    skip_notes(10)
    seller.active_bank_account.mark_deleted!
    expect(Stripe::Balance).not_to receive(:retrieve)

    described_class.new.perform
  end

  it "skips a seller with balances mid-payout" do
    skip_notes(10)
    ledger_row(77).update_columns(state: "processing")
    expect(Stripe::Balance).not_to receive(:retrieve)

    described_class.new.perform
  end

  it "does not read a Stripe Connect (seller-owned) account" do
    skip_notes(10)
    merchant_account.update!(json_data: { "meta" => { "stripe_connect" => "true" } })
    expect(Stripe::Balance).not_to receive(:retrieve)

    described_class.new.perform
  end

  it "says a Stripe read failed instead of reporting that nothing was found" do
    skip_notes(10)
    allow(Stripe::Balance).to receive(:retrieve).and_raise(Stripe::APIConnectionError.new("down"))

    described_class.new.perform

    expect(InternalNotificationWorker).to have_received(:perform_async) do |_room, _subject, message|
      expect(message).to include("No checked account holds more than the ledger.")
      expect(message).to include("1 Stripe balance read failed")
    end
  end
end
