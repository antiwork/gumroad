# frozen_string_literal: true

require "spec_helper"

describe RefundPurchaseForFraudWorker do
  let!(:gumroad_merchant_account) { create(:merchant_account, user: nil) }
  let(:admin_user) { create(:admin_user) }
  let(:user) { create(:compliant_user, user_risk_state: "suspended_for_fraud") }
  let(:product) { create(:product, user:) }

  it "retries per purchase" do
    expect(described_class.sidekiq_options["retry"]).to eq(5)
  end

  it "refunds without blocking the buyer by default" do
    purchase = create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test")

    expect_any_instance_of(Purchase).to receive(:refund_for_fraud!).with(admin_user.id, skip_already_refunded: true).and_return(true)
    expect_any_instance_of(Purchase).not_to receive(:block_buyer!)

    described_class.new.perform(purchase.id, admin_user.id, false)
  end

  it "refunds and blocks the buyer when block_buyers is true" do
    purchase = create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test")

    expect_any_instance_of(Purchase).to receive(:refund_for_fraud!).with(admin_user.id, skip_already_refunded: true, block_job_id: kind_of(String)).and_return(true)

    expect { described_class.new.perform(purchase.id, admin_user.id, true) }.to change { purchase.reload.blocked_by_email? }.from(false).to(true)
  end

  context "when this job completes the refund" do
    let(:worker) { described_class.new.tap { |job| job.jid = SecureRandom.hex(12) } }
    let(:purchase) { create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test") }

    before do
      flow = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, -purchase.total_transaction_cents)
      expect(ChargeProcessor).to receive(:refund!).once.and_return(double(id: "refund", flow_of_funds: flow, refund: nil))
    end

    it "retries just the block when blocking fails" do
      allow(PlatformBlock).to receive(:add!).and_raise(ActiveRecord::Deadlocked)
      expect { worker.perform(purchase.id, admin_user.id, true) }.to raise_error(ActiveRecord::Deadlocked)
      expect(purchase.reload.stripe_refunded?).to be(true)

      allow(PlatformBlock).to receive(:add!).and_call_original
      expect { worker.perform(purchase.id, admin_user.id, true) }.to change { purchase.reload.blocked_by_email? }.from(false).to(true)
    end

    it "still blocks if a license update fails after the final refund commits" do
      allow_any_instance_of(Purchase).to receive(:disable_attached_license_if_fully_refunded!).and_raise(ActiveRecord::Deadlocked)
      expect { worker.perform(purchase.id, admin_user.id, true) }.to raise_error(ActiveRecord::Deadlocked)
      expect(purchase.reload.stripe_refunded?).to be(true)

      expect do
        described_class.sidekiq_retries_exhausted_block.call({ "args" => [purchase.id, admin_user.id, true], "jid" => worker.jid }, ActiveRecord::Deadlocked.new)
      end.to change { purchase.reload.blocked_by_email? }.from(false).to(true)
    end
  end

  it "retries the remaining amount if a block fails after a capped refund" do
    worker = described_class.new
    worker.jid = SecureRandom.hex(12)
    purchase = create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test")
    flow = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, -(purchase.total_transaction_cents / 2))
    expect(ChargeProcessor).to receive(:refund!).once.and_return(double(id: "refund", flow_of_funds: flow, refund: nil))
    allow(PlatformBlock).to receive(:add!).and_raise(ActiveRecord::Deadlocked)
    expect { worker.perform(purchase.id, admin_user.id, true) }.to raise_error(ActiveRecord::Deadlocked)
    expect(purchase.reload.amount_refundable_cents).to be_positive

    allow(PlatformBlock).to receive(:add!).and_call_original
    expect(ChargeProcessor).to receive(:refund!).once.and_raise(ChargeProcessorUnavailableError)
    expect { worker.perform(purchase.id, admin_user.id, true) }.to raise_error(/Bulk fraud refund failed/)
  end

  it "remembers both jobs if one refunds the remainder after a capped refund" do
    purchase = create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test", price_cents: 100)
    flow = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, -50)
    expect(ChargeProcessor).to receive(:refund!).twice.and_return(double(id: "refund", flow_of_funds: flow, refund: nil))

    %w[first second].each do |job_id|
      expect(purchase.reload.refund_for_fraud!(admin_user.id, skip_already_refunded: true, block_job_id: job_id)).to be(true)
    end

    expect(purchase.reload.stripe_refunded?).to be(true)
    expect(purchase.refunded_by_fraud_job?("first")).to be(true)
    expect(purchase.refunded_by_fraud_job?("second")).to be(true)
    expect(purchase.refunded_by_fraud_job?("another")).to be(false)
  end

  # Deliberately unstubbed: exercises the real refund primitives against an
  # already-refunded purchase (the race where a concurrent refund won). The nil
  # return from refund_and_save! must be treated as a clean skip — no exception,
  # no buyer blocking, no subscription side effects.
  it "treats an already-refunded purchase as a clean skip without blocking the buyer" do
    purchase = create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test", stripe_refunded: true)

    expect(ErrorNotifier).not_to receive(:notify)
    expect do
      described_class.new.perform(purchase.id, admin_user.id, true)
    end.not_to change { PlatformBlock.count }
  end

  it "notifies and re-raises when the refund fails so Sidekiq retries" do
    purchase = create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test")

    allow_any_instance_of(Purchase).to receive(:refund_for_fraud!) do |instance|
      instance.errors.add :base, "Refund amount cannot be greater than the purchase price."
      false
    end

    expect(ErrorNotifier).to receive(:notify).and_call_original

    expect do
      described_class.new.perform(purchase.id, admin_user.id, false)
    end.to raise_error(/Refund amount cannot be greater than the purchase price/)
  end

  it "notifies and re-raises on unexpected exceptions" do
    purchase = create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test")

    allow_any_instance_of(Purchase).to receive(:refund_for_fraud!).and_raise(StandardError, "Stripe is unavailable")

    expect(ErrorNotifier).to receive(:notify).and_call_original

    expect do
      described_class.new.perform(purchase.id, admin_user.id, false)
    end.to raise_error(StandardError, "Stripe is unavailable")
  end

  describe "when the retries run out" do
    let(:purchase) { create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test", email: "ring@example.com") }

    let(:refund_job_id) { SecureRandom.hex(12) }

    def exhaust_retries(*args)
      described_class.sidekiq_retries_exhausted_block.call({ "args" => args, "jid" => refund_job_id }, RuntimeError.new("Refund refused"))
    end

    it "blocks the buyer although the refund never succeeded when block_buyers is true" do
      expect { exhaust_retries(purchase.id, admin_user.id, true) }.to change { purchase.reload.blocked_by_email? }.from(false).to(true)
      expect(BlockFraudBuyerJob).not_to have_enqueued_sidekiq_job
      expect(purchase.is_buyer_blocked_by_admin?).to be(true)
      expect(purchase.stripe_refunded?).to be_falsey
    end

    it "skips a purchase that another worker has already refunded" do
      purchase.update!(stripe_refunded: true)

      expect { exhaust_retries(purchase.id, admin_user.id, true) }.not_to change { PlatformBlock.count }
      expect(purchase.reload.is_buyer_blocked_by_admin?).to be(false)
    end

    it "reports the original failure even when the retry queue is unavailable" do
      purchase
      failure = ActiveRecord::Deadlocked.new
      allow_any_instance_of(BlockFraudBuyerJob).to receive(:perform).and_raise(failure)
      allow(BlockFraudBuyerJob).to receive(:perform_async).and_raise(Redis::CannotConnectError)
      expect(ErrorNotifier).to receive(:notify).with(failure)

      expect { exhaust_retries(purchase.id, admin_user.id, true) }.to raise_error(Redis::CannotConnectError)
    end

    it "rolls back a partial block and retries without refunding again" do
      expect(ChargeProcessor).not_to receive(:refund!)
      allow(PlatformBlock).to receive(:add!).and_call_original
      allow(PlatformBlock).to receive(:add!).with(hash_including(object_type: :email)).and_raise(ActiveRecord::Deadlocked)

      exhaust_retries(purchase.id, admin_user.id, true)
      expect(PlatformBlock.count).to eq(0)
      expect(BlockFraudBuyerJob).to have_enqueued_sidekiq_job(purchase.id, admin_user.id, refund_job_id)

      allow(PlatformBlock).to receive(:add!).with(hash_including(object_type: :email)).and_call_original
      expect { BlockFraudBuyerJob.drain }.to change { purchase.reload.blocked_by_email? }.from(false).to(true)
    end

    it "requeues an active block when the Radar enqueue fails after commit" do
      purchase
      allow(Radar::AddValueListItemJob).to receive(:perform_async).and_raise(Redis::CannotConnectError)
      exhaust_retries(purchase.id, admin_user.id, true)
      block = PlatformBlock.active.email.find_by!(object_value: purchase.email)
      purchase.reload.update!(email: "changed@example.com")

      allow(Radar::AddValueListItemJob).to receive(:perform_async).and_call_original
      expect(Radar::AddValueListItemJob).to receive(:perform_async).with(block.id).once.and_call_original
      expect { BlockFraudBuyerJob.drain }.not_to change { purchase.comments.with_type_note.count }
    end

    it "keeps the committed block for daily sync if Redis rejects both enqueues" do
      purchase
      allow(Radar::AddValueListItemJob).to receive(:perform_async).and_raise(Redis::CannotConnectError)
      allow(BlockFraudBuyerJob).to receive(:perform_async).and_raise(Redis::CannotConnectError)
      expect { exhaust_retries(purchase.id, admin_user.id, true) }.to raise_error(Redis::CannotConnectError)

      allow(Radar::ValueListSyncService).to receive(:enabled?).and_return(true)
      allow(Stripe::Radar::ValueList).to receive(:list).and_return(double(data: [double(id: "rsl_123")]))
      allow(Stripe::Radar::ValueListItem).to receive(:list).and_return(double(data: []))
      expect(Stripe::Radar::ValueListItem).to receive(:create).with(value_list: "rsl_123", value: purchase.email)

      travel 24.hours do
        Radar::ValueListSyncService.new.sync_blocked_emails
      end
    end

    it "restores a cleared block even if this purchase still has its admin flag" do
      purchase.update!(is_buyer_blocked_by_admin: true)

      expect { exhaust_retries(purchase.id, admin_user.id, true) }.to change { purchase.reload.blocked_by_email? }.from(false).to(true)
    end

    it "does not undo a support unblock if the exhausted job is delivered twice" do
      exhaust_retries(purchase.id, admin_user.id, true)
      purchase.reload.unblock_buyer!

      expect(Radar::AddValueListItemJob).not_to receive(:perform_async)
      expect { exhaust_retries(purchase.id, admin_user.id, true) }.not_to change { purchase.comments.with_type_note.count }
      expect(purchase.reload.blocked_by_email?).to be(false)
    end

    it "does not repeat the note on a duplicate delivery" do
      expect { 2.times { exhaust_retries(purchase.id, admin_user.id, true) } }.to change { purchase.comments.with_type_note.count }.by(1)
    end

    it "does not block the buyer when block_buyers is false or absent" do
      expect do
        exhaust_retries(purchase.id, admin_user.id, false)
        exhaust_retries(purchase.id, admin_user.id)
      end.not_to change { PlatformBlock.count }
      expect(BlockFraudBuyerJob).not_to have_enqueued_sidekiq_job
    end
  end
end
