# frozen_string_literal: true

require "spec_helper"

describe Purchase do
  it "requires a trial for a first-time buyer of a trial product" do
    product = create(:membership_product, free_trial_enabled: true,
                                          free_trial_duration_amount: 1, free_trial_duration_unit: :week)
    buyer = create(:user)
    purchase = build(:membership_purchase, link: product, purchaser: buyer, email: buyer.email,
                                           is_original_subscription_purchase: true, is_free_trial_purchase: false)

    purchase.send(:free_trial_purchase_set_correctly)

    expect(purchase.errors[:base]).to include("purchase should be marked as a free trial purchase")
  end

  it "accepts a non-trial purchase for a lapsed member using a new email" do
    product = create(:membership_product, free_trial_enabled: true,
                                          free_trial_duration_amount: 1, free_trial_duration_unit: :week)
    buyer = create(:user)
    subscription = create(:subscription, link: product, user: buyer)
    create(:purchase, link: product, purchaser: buyer, email: "old@example.com", subscription:,
                      is_original_subscription_purchase: true, is_free_trial_purchase: true,
                      price_cents: product.price_cents, variant_attributes: product.tiers.to_a)
    subscription.update!(cancelled_at: 1.day.ago, deactivated_at: 1.day.ago, cancelled_by_buyer: true)

    purchase = build(:membership_purchase, link: product, purchaser: buyer, email: "new@example.com",
                                           is_original_subscription_purchase: true, is_free_trial_purchase: false)
    purchase.send(:free_trial_purchase_set_correctly)

    expect(purchase.errors[:base]).not_to include("purchase should be marked as a free trial purchase")
  end
end
