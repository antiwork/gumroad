# frozen_string_literal: true

require "spec_helper"

describe Onetime::BackfillStripePayoutPauseComments do
  describe ".process" do
    def stripe_paused_user
      create(:user).tap do |user|
        user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)
      end
    end

    it "writes a payouts_paused comment with the stored Stripe reason for a Stripe-paused user that has none" do
      user = stripe_paused_user
      create(:merchant_account, user:, charge_processor_merchant_id: "acct_one", stripe_disabled_reason: "listed")

      expect do
        described_class.process
      end.to change { user.comments.with_type_payouts_paused.count }.from(0).to(1)

      comment = user.comments.with_type_payouts_paused.last
      expect(comment.content).to include("listed")
      expect(comment.author_name).to eq("Stripe payouts sync")
      expect(user.reload.payouts_paused_for_reason).to include("listed")
    end

    it "is idempotent across runs" do
      user = stripe_paused_user
      create(:merchant_account, user:, charge_processor_merchant_id: "acct_two", stripe_disabled_reason: "listed")

      expect do
        2.times { described_class.process }
      end.to change { user.comments.with_type_payouts_paused.count }.from(0).to(1)
    end

    it "only covers the merchant accounts in the given id range" do
      users = Array.new(3) { stripe_paused_user }
      accounts = users.map.with_index do |user, index|
        create(:merchant_account, user:, charge_processor_merchant_id: "acct_range_#{index}", stripe_disabled_reason: "listed")
      end

      described_class.process(start_id: accounts[1].id, finish_id: accounts[1].id)

      expect(users.map { |user| user.comments.with_type_payouts_paused.count }).to eq([0, 1, 0])
    end

    it "leaves a user alone when a pause comment with different text already exists" do
      user = stripe_paused_user
      create(:merchant_account, user:, charge_processor_merchant_id: "acct_six", stripe_disabled_reason: nil)
      user.comments.create!(
        author_name: "Stripe payouts sync",
        comment_type: Comment::COMMENT_TYPE_PAYOUTS_PAUSED,
        content: "Payouts paused by Stripe (disabled reason: requirements.past_due)."
      )

      expect do
        described_class.process
      end.not_to change { user.comments.with_type_payouts_paused.pluck(:id, :content) }
    end

    it "skips users whose payouts are paused by the system, not Stripe" do
      user = create(:user)
      user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
      create(:merchant_account, user:, charge_processor_merchant_id: "acct_three", stripe_disabled_reason: "listed")

      expect { described_class.process }.not_to change { Comment.with_type_payouts_paused.count }
    end

    it "skips users whose payouts are not paused" do
      user = create(:user)
      create(:merchant_account, user:, charge_processor_merchant_id: "acct_four", stripe_disabled_reason: "listed")

      expect { described_class.process }.not_to change { Comment.with_type_payouts_paused.count }
    end

    it "skips Stripe Connect accounts" do
      user = stripe_paused_user
      merchant_account = create(:merchant_account, user:, charge_processor_merchant_id: "acct_five", stripe_disabled_reason: "listed")
      merchant_account.update!(json_data: merchant_account.json_data.deep_merge("meta" => { "stripe_connect" => "true" }))

      expect { described_class.process }.not_to change { user.comments.with_type_payouts_paused.count }
    end

    it "writes one comment from the canonical account and stays idempotent when a user has multiple Stripe accounts" do
      user = stripe_paused_user
      create(:merchant_account, user:, charge_processor_merchant_id: "acct_a", stripe_disabled_reason: "requirements.past_due")
      create(:merchant_account, user:, charge_processor_merchant_id: "acct_b", stripe_disabled_reason: "listed")
      canonical_reason = user.stripe_account.stripe_payouts_paused_comment

      expect do
        described_class.process
        described_class.process
      end.to change { user.comments.with_type_payouts_paused.count }.from(0).to(1)

      expect(user.reload.payouts_paused_for_reason).to eq(canonical_reason)
    end
  end
end
