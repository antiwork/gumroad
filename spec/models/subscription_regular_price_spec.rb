# frozen_string_literal: true

require "spec_helper"

describe Subscription, "#regular_price_cents" do
  let(:product) { create(:membership_product_with_preset_tiered_pricing) }
  let(:purchase) { create(:membership_purchase, link: product, tier: product.tiers.find_by!(name: "Second Tier"), price_cents: 5_00) }
  let(:subscription) { purchase.subscription }

  # The listed price is $5 a month.
  def give_discount(offer_code, price_cents:)
    purchase.update!(offer_code:, displayed_price_cents: price_cents)
    purchase.create_purchase_offer_code_discount!(
      offer_code:,
      offer_code_amount: offer_code.amount,
      offer_code_is_percent: true,
      pre_discount_minimum_price_cents: 5_00,
      duration_in_billing_cycles: offer_code.duration_in_billing_cycles
    )
    subscription.reload
  end

  def half_off(**code) = create(:percentage_offer_code, user: product.user, products: [product], **code)

  def yearly_steps(*percentages)
    tiers = percentages.each_with_index.map { |amount_percentage, year| { "months" => 12 * year, "amount_percentage" => amount_percentage } }
    create(:tiered_offer_code, user: product.user, products: [product], amount_percentage: percentages.first, ownership_duration_tiers: tiers)
  end

  it "is the listed price while a limited code lasts" do
    give_discount(half_off(duration_in_billing_cycles: 3), price_cents: 2_50)
    expect(subscription).to have_attributes(current_subscription_price_cents: 2_50, regular_price_cents: 5_00)
  end

  it "is the price at the last tier of a code that takes off less over time" do
    give_discount(yearly_steps(100, 50, 20), price_cents: 0)
    expect(subscription).to have_attributes(current_subscription_price_cents: 0, regular_price_cents: 4_00)
  end

  it "is today's price with a code that takes off more over time" do
    give_discount(yearly_steps(20, 50), price_cents: 4_00)
    expect(subscription).to have_attributes(current_subscription_price_cents: 4_00, regular_price_cents: 4_00)
  end

  it "is today's price with a code that has no end" do
    give_discount(half_off, price_cents: 2_50)
    expect(subscription).to have_attributes(current_subscription_price_cents: 2_50, regular_price_cents: 2_50)
  end

  it "is today's price without a code" do
    expect(subscription).to have_attributes(current_subscription_price_cents: 5_00, regular_price_cents: 5_00)
  end

  context "with a fixed length" do
    it "is the listed price only when a payment comes after a limited code" do
      give_discount(half_off(duration_in_billing_cycles: 3), price_cents: 2_50)

      subscription.update!(charge_occurrence_count: 3)
      expect(subscription.regular_price_cents).to eq(2_50)

      subscription.update!(charge_occurrence_count: 4)
      expect(subscription.regular_price_cents).to eq(5_00)
    end

    it "is the price of the last payment with a code that takes off less over time" do
      give_discount(yearly_steps(50, 20), price_cents: 2_50)

      subscription.update!(charge_occurrence_count: 12)
      expect(subscription.regular_price_cents).to eq(2_50)

      subscription.update!(charge_occurrence_count: 24)
      expect(subscription.regular_price_cents).to eq(4_00)
    end
  end

  it "is the payment of an installment plan" do
    installments = create(:installment_plan_purchase).subscription
    expect(installments.regular_price_cents).to eq(installments.current_subscription_price_cents).and be_positive
  end
end
