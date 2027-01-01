# frozen_string_literal: true

require "spec_helper"

describe BlockFraudBuyerJob do
  let(:admin_user) { create(:admin_user) }
  let(:user) { create(:compliant_user, user_risk_state: "suspended_for_fraud") }
  let(:product) { create(:product, user:) }
  let(:purchase) { create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test", email: "ring@example.com") }
  let(:refund_job_id) { SecureRandom.hex(12) }

  before do
    allow_any_instance_of(described_class).to receive(:sleep)
  end

  it "retries the whole block after a deadlock and still blocks the buyer" do
    calls = 0
    allow(PlatformBlock).to receive(:add!).and_wrap_original do |original, **kwargs|
      calls += 1
      raise ActiveRecord::Deadlocked if calls == 1
      original.call(**kwargs)
    end

    described_class.new.perform(purchase.id, admin_user.id, refund_job_id)

    expect(calls).to be > 2
    expect(purchase.reload.blocked_by_email?).to be(true)
    note = purchase.comments.find_by!(idempotency_key: "fraud-refund-block-#{refund_job_id}")
    expect(note.radar_block_ids).to include(PlatformBlock.active.email.find_by!(object_value: purchase.email).id)
  end

  it "raises after the deadlock retries run out so Sidekiq retries the job" do
    allow(PlatformBlock).to receive(:add!).and_raise(ActiveRecord::Deadlocked)

    expect { described_class.new.perform(purchase.id, admin_user.id, refund_job_id) }.to raise_error(ActiveRecord::Deadlocked)
    expect(PlatformBlock).to have_received(:add!).exactly(described_class::DEADLOCK_RETRIES + 1).times
    expect(purchase.reload.blocked_by_email?).to be(false)
  end

  it "does not retry inside a caller's transaction, where the deadlock rolled that transaction back" do
    calls = 0
    allow(PlatformBlock).to receive(:add!) do
      calls += 1
      raise ActiveRecord::Deadlocked
    end

    expect do
      Purchase.transaction { described_class.new.perform(purchase.id, admin_user.id, refund_job_id) }
    end.to raise_error(ActiveRecord::Deadlocked)
    expect(calls).to eq(1)
  end

  it "does not block or note again on a replay" do
    described_class.new.perform(purchase.id, admin_user.id, refund_job_id)
    purchase.reload.unblock_buyer!

    expect { described_class.new.perform(purchase.id, admin_user.id, refund_job_id) }
      .to not_change { PlatformBlock.count }
      .and not_change { purchase.comments.with_type_note.count }
    expect(purchase.reload.blocked_by_email?).to be(false)
  end
end
