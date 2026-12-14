# frozen_string_literal: true

require "spec_helper"

describe Subscription, "#discount_applies_to_next_charge?" do
  let(:buyer) { create(:user) }
  let(:product) { create(:membership_product, price_cents: 10_00) }
  let(:offer_code) { create(:percentage_offer_code, user: product.user, products: [product], amount_percentage: 50, duration_in_billing_cycles: 1) }
  let!(:subscription) { create(:subscription, link: product, user: buyer) }
  let!(:first_original) { create_original(purchase_state: "successful") }

  def create_original(**attrs)
    create(:purchase, link: product, purchaser: buyer, email: buyer.email, subscription:, is_original_subscription_purchase: true,
                      price_cents: 10_00, variant_attributes: product.tiers.to_a, **attrs)
  end

  def create_charge
    create(:purchase, link: product, purchaser: buyer, email: buyer.email, subscription:, is_original_subscription_purchase: false,
                      price_cents: 10_00, variant_attributes: product.tiers.to_a, purchase_state: "successful")
  end

  def add_discount(purchase, duration_in_billing_cycles:)
    purchase.update!(offer_code:)
    purchase.create_purchase_offer_code_discount!(offer_code:, offer_code_amount: 50, offer_code_is_percent: true,
                                                  pre_discount_minimum_price_cents: 10_00, duration_in_billing_cycles:)
  end

  # Mirrors Subscription#update_current_plan!: the old original is archived and a new one is not charged.
  def change_plan(discount_duration_start:)
    subscription.original_purchase.update!(is_archived_original_subscription_purchase: true)
    create_original(purchase_state: "not_charged", is_discount_duration_start: discount_duration_start).tap do
      subscription.reload
    end
  end

  context "when the code came with the first purchase" do
    before { add_discount(first_original, duration_in_billing_cycles: 2) }

    it "counts every charge of the membership" do
      expect(subscription.reload.discount_applies_to_next_charge?).to be(true)

      create_charge
      expect(subscription.reload.discount_applies_to_next_charge?).to be(false)
    end

    it "keeps counting from the first purchase when a plan change carries the code over" do
      create_charge
      new_original = change_plan(discount_duration_start: false)
      add_discount(new_original, duration_in_billing_cycles: 2)

      expect(subscription.discount_applies_to_next_charge?).to be(false)
    end
  end

  context "when a plan change or restart applies a code" do
    before do
      create_charge
      create_charge
    end

    it "counts the code's billing cycles from that plan change" do
      new_original = change_plan(discount_duration_start: true)
      add_discount(new_original, duration_in_billing_cycles: 1)

      expect(subscription.discount_applies_to_next_charge?).to be(true)

      create_charge
      expect(subscription.reload.discount_applies_to_next_charge?).to be(false)
    end

    it "keeps that start when a later plan change carries the code over" do
      restarted_original = change_plan(discount_duration_start: true)
      add_discount(restarted_original, duration_in_billing_cycles: 2)
      create_charge

      carried_original = change_plan(discount_duration_start: false)
      add_discount(carried_original, duration_in_billing_cycles: 2)
      expect(subscription.discount_applies_to_next_charge?).to be(true)

      create_charge
      expect(subscription.reload.discount_applies_to_next_charge?).to be(false)
    end
  end

  it "applies a code with no duration on every charge" do
    create_charge
    create_charge
    add_discount(first_original, duration_in_billing_cycles: nil)

    expect(subscription.reload.discount_applies_to_next_charge?).to be(true)
  end
end
