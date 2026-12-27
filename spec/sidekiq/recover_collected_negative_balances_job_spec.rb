# frozen_string_literal: true

require "spec_helper"

describe RecoverCollectedNegativeBalancesJob do
  let(:account_id) { "acct_collected#{SecureRandom.hex(6)}" }
  let(:seller) { create(:user) }
  let!(:merchant_account) do
    create(:merchant_account, user: seller, charge_processor_merchant_id: account_id, currency: Currency::USD, country: "US")
  end
  # What Stripe holds, by its own rules: a transfer takes money from the account and is listed later.
  let(:stripe) { { available: 0, pending: 0, transfers: [] } }

  before do
    allow(InternalNotificationWorker).to receive(:perform_async)
    allow(Stripe::Balance).to receive(:retrieve).with({}, { stripe_account: account_id }) do
      Stripe::Balance.construct_from(available: [{ currency: "usd", amount: stripe[:available] }],
                                     pending: [{ currency: "usd", amount: stripe[:pending] }])
    end
    allow(Stripe::Transfer).to receive(:list) do |params, options|
      expect(options).to eq(stripe_account: account_id)
      double(auto_paging_each: stripe[:transfers].select { |transfer| transfer.transfer_group == params[:transfer_group] }.each)
    end
    allow(Stripe::Transfer).to receive(:create) do |params, options|
      expect(options[:stripe_account]).to eq(account_id)
      stripe[:available] -= params[:amount]
      stripe[:transfers] << Stripe::Transfer.construct_from(amount_reversed: 0, **params)
    end
  end

  def collected(*amounts, currency: "usd", description: "Collection for #{account_id}")
    transactions = amounts.map { |amount| Stripe::BalanceTransaction.construct_from(amount: -amount, currency:, description:) }
    allow(Stripe::BalanceTransaction).to receive(:list).with(hash_including(type: "connect_collection_transfer")) do
      double(auto_paging_each: transactions.each)
    end
  end

  def ledger_row(cents, state: "unpaid", date: 10.days.ago.to_date)
    create(:balance, user: seller, merchant_account:, date:, state:, amount_cents: cents, holding_amount_cents: cents)
  end

  def moved
    stripe[:transfers].map(&:amount)
  end

  context "with the flag on" do
    before { Feature.activate(described_class::FLAG) }

    it "moves what Stripe collected to Gumroad and writes no ledger entry" do
      collected(30_00, 20_00)
      stripe[:available] = 80_00
      ledger_row(10_00)

      expect { described_class.new.perform }.not_to change { [Credit.count, BalanceTransaction.count, seller.unpaid_balance_cents] }

      expect(moved).to eq([50_00])
      expect(Stripe::Transfer).to have_received(:create).with(
        hash_including(amount: 50_00, currency: "usd", destination: STRIPE_PLATFORM_ACCOUNT_ID),
        { stripe_account: account_id, idempotency_key: "negative_balance_recovery_#{account_id}_after_0" }
      )
      expect(InternalNotificationWorker).to have_received(:perform_async)
        .with("payouts", anything, a_string_including("Moved 5000 USD cents from 1 seller Stripe account", seller.email))
    end

    it "moves only what the account holds above the ledger, and the rest after later sales" do
      collected(50_00)
      stripe[:available] = 30_00
      ledger_row(10_00)

      2.times { described_class.new.perform }
      expect(moved).to eq([20_00])

      stripe[:available] += 90_00
      2.times { described_class.new.perform }
      expect(moved).to eq([20_00, 30_00])
      expect(Stripe::Transfer).to have_received(:create)
        .with(anything, hash_including(idempotency_key: "negative_balance_recovery_#{account_id}_after_2000"))
    end

    it "does not count pending money as money it can move" do
      collected(50_00)
      stripe.update(available: 5_00, pending: 95_00)

      described_class.new.perform

      expect(moved).to eq([5_00])
    end

    it "moves nothing while a balance row is negative or a payout is under way" do
      collected(50_00)
      stripe[:available] = 100_00
      row = ledger_row(-10_00)
      ledger_row(20_00, date: 9.days.ago.to_date)
      described_class.new.perform

      row.update_columns(state: "processing", holding_amount_cents: 10_00)
      described_class.new.perform

      expect(moved).to be_empty
      expect(InternalNotificationWorker).not_to have_received(:perform_async)
    end

    it "moves nothing when a payout starts between the scan and the transfer" do
      collected(50_00)
      stripe[:available] = 100_00
      row = ledger_row(10_00)
      reads = 0
      allow(Stripe::Balance).to receive(:retrieve) do
        reads += 1
        row.update_columns(state: "processing") if reads == 2
        Stripe::Balance.construct_from(available: [{ currency: "usd", amount: 100_00 }], pending: [])
      end

      described_class.new.perform

      expect(reads).to eq(2)
      expect(moved).to be_empty
    end

    it "leaves accounts outside the United States and collections in another currency alone" do
      stripe[:available] = 100_00
      collected(50_00, currency: "eur")
      described_class.new.perform

      collected(50_00)
      merchant_account.update!(country: "GB")
      described_class.new.perform

      expect(moved).to be_empty
    end

    it "reports an account that failed at Stripe and goes on with the others" do
      other = create(:merchant_account, user: create(:user), charge_processor_merchant_id: "acct_closed#{SecureRandom.hex(6)}", currency: Currency::USD, country: "US")
      transactions = [other.charge_processor_merchant_id, account_id].map do |id|
        Stripe::BalanceTransaction.construct_from(amount: -50_00, currency: "usd", description: "Collection for #{id}")
      end
      allow(Stripe::BalanceTransaction).to receive(:list).and_return(double(auto_paging_each: transactions.each))
      allow(Stripe::Balance).to receive(:retrieve).with({}, { stripe_account: other.charge_processor_merchant_id })
                                                  .and_raise(Stripe::PermissionError.new("no access"))
      stripe[:available] = 60_00

      described_class.new.perform

      expect(moved).to eq([50_00])
      expect(InternalNotificationWorker).to have_received(:perform_async).with("payouts", anything, a_string_including("1 account failed at Stripe"))
    end

    it "takes money from a limited number of accounts in one run" do
      stub_const("#{described_class}::MAX_RECOVERIES_PER_RUN", 0)
      collected(50_00)
      stripe[:available] = 100_00

      described_class.new.perform

      expect(moved).to be_empty
    end
  end

  it "only reports what it would move while the flag is off" do
    collected(50_00)
    stripe[:available] = 100_00

    described_class.new.perform

    expect(moved).to be_empty
    expect(InternalNotificationWorker).to have_received(:perform_async)
      .with("payouts", anything, a_string_including("Would move 5000 USD cents", "Nothing was moved"))
  end
end
