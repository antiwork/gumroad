# frozen_string_literal: true

require "spec_helper"

describe Subscription, ".pending_failure_ids_for" do
  let(:seller) { create(:user) }
  let(:product) { create(:membership_product, user: seller) }
  let(:buyer) { create(:user) }

  def membership(purchaser: buyer, **attributes)
    create(:membership_purchase, link: product, seller:, purchaser:, **attributes).subscription
  end

  def renewal(subscription, state, **attributes)
    create(:membership_purchase, link: product, seller:, subscription:, purchaser: buyer, is_original_subscription_purchase: false, purchase_state: state, **attributes)
  end

  it "includes a live membership whose newest purchase failed" do
    failing = membership
    travel(1.minute) { renewal(failing, "failed") }

    expect(described_class.pending_failure_ids_for(seller)).to eq([failing.id])
  end

  it "excludes a membership whose failed renewal was followed by a successful one" do
    recovered = membership
    travel(1.minute) { renewal(recovered, "failed") }
    travel(2.minutes) { renewal(recovered, "successful") }

    expect(described_class.pending_failure_ids_for(seller)).to be_empty
  end

  it "uses the newest purchase by creation time, as `status` does" do
    subscription = membership
    renewal(subscription, "successful", created_at: 1.minute.from_now)
    renewal(subscription, "failed", created_at: 1.minute.ago)

    expect(subscription.reload.status).to eq("alive")
    expect(described_class.pending_failure_ids_for(seller)).to be_empty
  end

  it "excludes a membership that already ran out of retries" do
    ended = membership
    travel(1.minute) { renewal(ended, "failed") }
    ended.update!(failed_at: 1.minute.ago, deactivated_at: 1.minute.ago)

    expect(described_class.pending_failure_ids_for(seller)).to be_empty
  end

  it "excludes installment plans" do
    installment_plan = membership
    travel(1.minute) { renewal(installment_plan, "failed") }
    installment_plan.update!(is_installment_plan: true)

    expect(installment_plan.reload.status).to eq("pending_failure")
    expect(described_class.pending_failure_ids_for(seller)).to be_empty
  end

  it "excludes healthy memberships and other sellers' memberships" do
    membership
    other_product = create(:membership_product)
    other = create(:membership_purchase, link: other_product, seller: other_product.user).subscription
    travel(1.minute) { create(:membership_purchase, link: other_product, seller: other_product.user, subscription: other, is_original_subscription_purchase: false, purchase_state: "failed") }

    expect(described_class.pending_failure_ids_for(seller)).to be_empty
  end

  it "only counts the given product's memberships when one is passed" do
    failing = membership
    travel(1.minute) { renewal(failing, "failed") }
    other_product = create(:membership_product, user: seller)

    expect(described_class.pending_failure_ids_for(seller, product:)).to eq([failing.id])
    expect(described_class.pending_failure_ids_for(seller, product: other_product)).to be_empty
  end

  it "answers in a single query however many memberships are failing" do
    failing = Array.new(3) { membership(purchaser: create(:user)) }
    travel(1.minute) { failing.each { renewal(_1, "failed") } }

    ids = nil
    expect(count_queries { ids = described_class.pending_failure_ids_for(seller) }).to eq(1)
    expect(ids).to match_array(failing.map(&:id))
  end

  describe "Indian card mandate stops" do
    let(:card) { create(:indian_stripe_credit_card) }

    before { Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller) }
    after { Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, seller) }

    def stopped_membership(**failure)
      membership(credit_card: card).tap do |subscription|
        travel(1.minute) { renewal(subscription, "failed", credit_card: card, **failure) }
        subscription.update!(renewal_disabled_due_to_indian_card_mandate: true)
      end
    end

    it "excludes a stopped renewal whose newest failure was the mandate itself" do
      stopped = stopped_membership(error_code: PurchaseErrorCode::INDIA_CARD_MANDATE_MISSING)

      expect(stopped.reload.status).not_to eq("pending_failure")
      expect(described_class.pending_failure_ids_for(seller)).to be_empty
    end

    it "includes a stopped renewal whose newest failure was an ordinary decline" do
      declined = stopped_membership(stripe_error_code: "card_declined")

      expect(declined.reload.status).to eq("pending_failure")
      expect(described_class.pending_failure_ids_for(seller)).to eq([declined.id])
    end
  end
end
