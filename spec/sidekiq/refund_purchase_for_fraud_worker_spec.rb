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

    expect_any_instance_of(Purchase).to receive(:refund_for_fraud_and_block_buyer!).with(admin_user.id, skip_already_refunded: true).and_return(true)

    described_class.new.perform(purchase.id, admin_user.id, true)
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

    def exhaust_retries(*args)
      described_class.sidekiq_retries_exhausted_block.call({ "args" => args }, RuntimeError.new("Refund refused"))
    end

    it "blocks the buyer although the refund never succeeded when block_buyers is true" do
      expect { exhaust_retries(purchase.id, admin_user.id, true) }
        .to change { purchase.reload.blocked_by_email? }.from(false).to(true)

      expect(purchase.is_buyer_blocked_by_admin?).to be(true)
      expect(purchase.stripe_refunded?).to be_falsey
    end

    it "does not block the buyer when block_buyers is false or absent" do
      expect do
        exhaust_retries(purchase.id, admin_user.id, false)
        exhaust_retries(purchase.id, admin_user.id)
      end.not_to change { PlatformBlock.count }
    end
  end
end
