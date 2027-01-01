# frozen_string_literal: true

require "spec_helper"

describe ReconcileStripePayoutsPausesJob do
  def pause_by_stripe!(user)
    user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)
    user.comments.create!(
      content: "Payouts automatically paused by Stripe (disabled reason: requirements.past_due).",
      comment_type: Comment::COMMENT_TYPE_PAYOUTS_PAUSED,
      author_name: StripeMerchantAccountManager::STRIPE_PAYOUTS_SYNC_COMMENT_AUTHOR
    )
  end

  def queued_seller_ids
    ReconcileStripePayoutsPauseForSellerJob.jobs.map { |job| job["args"].first }
  end

  it "queues a per-seller re-check for a seller Stripe paused" do
    user = create(:user)
    pause_by_stripe!(user)

    described_class.new.perform

    expect(ReconcileStripePayoutsPauseForSellerJob).to have_enqueued_sidekiq_job(user.id)
  end

  it "enqueues each seller only once even with several historical pause comments" do
    user = create(:user)
    pause_by_stripe!(user)
    pause_by_stripe!(user)

    described_class.new.perform

    expect(ReconcileStripePayoutsPauseForSellerJob.jobs.size).to eq(1)
  end

  it "ignores payout pauses written by any other author" do
    user = create(:user)
    user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
    user.comments.create!(
      content: "Payouts paused automatically after 3 consecutive failed payouts.",
      comment_type: Comment::COMMENT_TYPE_PAYOUTS_PAUSED,
      author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:repeated_failed_payouts]
    )

    described_class.new.perform

    expect(ReconcileStripePayoutsPauseForSellerJob.jobs).to be_empty
  end

  it "leaves out a seller whose payouts Stripe does not hold anymore" do
    resumed = create(:user)
    pause_by_stripe!(resumed)
    resumed.update!(payouts_paused_internally: false, payouts_paused_by: nil)
    paused_by_admin = create(:user)
    pause_by_stripe!(paused_by_admin)
    paused_by_admin.update!(payouts_paused_by: create(:admin_user).id)

    described_class.new.perform

    expect(ReconcileStripePayoutsPauseForSellerJob.jobs).to be_empty
  end

  it "checks sellers with a balance first, then the newest pauses" do
    stub_const("#{described_class}::BATCH_SIZE", 2)
    old_with_balance, old, new_with_balance, in_debt, paused_twice = create_list(:user, 5)
    [paused_twice, old_with_balance, old, new_with_balance, in_debt, paused_twice].each { pause_by_stripe!(_1) }
    create(:balance, user: old_with_balance, amount_cents: 10_00)
    create(:balance, user: new_with_balance, amount_cents: 10_00)
    create(:balance, user: in_debt, amount_cents: -10_00)

    described_class.new.perform

    expect(queued_seller_ids).to eq([new_with_balance, old_with_balance, paused_twice, in_debt, old].map(&:id))
  end

  it "spreads the checks out" do
    create_list(:user, 3).each { pause_by_stripe!(_1) }

    freeze_time do
      described_class.new.perform

      gap = 1.0 / described_class::CHECKS_PER_SECOND
      expected_times = Array.new(3) { be_within(0.001).of(Time.current.to_f + _1 * gap) }
      expect(ReconcileStripePayoutsPauseForSellerJob.jobs.map { |job| job["at"] }).to match(expected_times)
    end
  end
end
