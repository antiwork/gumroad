# frozen_string_literal: true

require "spec_helper"

describe Subscription::CancellationOffer do
  let(:seller) { create(:user) }
  let(:product) { create(:membership_product_with_preset_tiered_pricing, user: seller, recurrence_price_values: [{ "monthly": { enabled: true, price_cents: 10_00 } }, { "monthly": { enabled: true, price_cents: 20_00 } }]) }
  let(:tier) { product.tiers.first }
  let(:card) { create(:indian_stripe_credit_card, card_country: Compliance::Countries::USA.alpha2) }
  let(:subscription) { create(:subscription, link: product, credit_card: card) }
  let!(:purchase) { create(:membership_purchase, subscription:, link: product, tier:, price_cents: 10_00, credit_card: card) }
  let!(:offer_code) { create(:percentage_cancellation_discount_offer_code, user: seller, products: [product], amount_percentage: 25) }

  before { Feature.activate_user(described_class::FEATURE, seller) }

  def offer = described_class.new(Subscription.find(subscription.id))

  it "lowers the next payments of a member who pays the regular price" do
    expect(offer).to be_available
    expect(offer).to have_attributes(price_cents: 7_50, regular_price_cents: 10_00, payments: 3)
  end

  it "has no number of payments when the discount has no end" do
    offer_code.update!(duration_in_billing_cycles: nil)

    expect(offer).to be_available
    expect(offer.payments).to be_nil
  end

  it "lowers the price the member has, not the tier's price today" do
    tier.prices.alive.is_buy.sole.update!(price_cents: 16_00)

    expect(offer).to be_available
    expect(offer).to have_attributes(price_cents: 7_50, regular_price_cents: 10_00)
  end

  it "takes an amount off every seat" do
    offer_code.update!(amount_percentage: nil, amount_cents: 1_50)
    purchase.update!(quantity: 3, displayed_price_cents: 30_00)

    expect(offer).to be_available
    expect(offer).to have_attributes(price_cents: 25_50, regular_price_cents: 30_00)
  end

  it "waits for the feature to be on for the seller" do
    Feature.deactivate_user(described_class::FEATURE, seller)

    expect(offer).not_to be_available
  end

  it "needs a discount that the seller still has" do
    offer_code.mark_deleted!

    expect(offer).not_to be_available
  end

  describe "a membership that doesn't simply renew" do
    it "has no offer once it is cancelled" do
      subscription.cancel!

      expect(offer).not_to be_available
    end

    it "has no offer when it ends after a number of payments" do
      subscription.update!(charge_occurrence_count: 12)

      expect(offer).not_to be_available
    end

    it "has no offer in a free trial" do
      subscription.update!(free_trial_ends_at: 3.days.from_now)

      expect(offer).not_to be_available
    end

    it "has no offer while a payment is late" do
      travel_to(subscription.end_time_of_subscription + 1.day)

      expect(offer).not_to be_available
    end

    it "has no offer while a payment is being made" do
      create(:purchase_in_progress, subscription:, link: product)

      expect(offer).not_to be_available
    end

    it "has no offer without a card, like a gift" do
      subscription.update!(credit_card: nil)

      expect(offer).not_to be_available
    end

    it "has no offer while a plan or price change waits" do
      create(:subscription_plan_change, subscription:, tier:, recurrence: "monthly", perceived_price_cents: 9_00)

      expect(offer).not_to be_available
    end
  end

  describe "a member who has a discount already" do
    let(:other_code) { create(:percentage_offer_code, user: seller, code: "ten", products: [product], amount_percentage: 10) }

    def give_discount(duration_in_billing_cycles:)
      purchase.update!(offer_code: other_code, displayed_price_cents: 9_00)
      purchase.create_purchase_offer_code_discount!(offer_code: other_code, offer_code_amount: 10, offer_code_is_percent: true, pre_discount_minimum_price_cents: 10_00, duration_in_billing_cycles:)
    end

    it "keeps that discount, even when the offer is lower" do
      give_discount(duration_in_billing_cycles: nil)

      expect(offer).not_to be_available
    end

    it "has the offer once that discount has ended" do
      give_discount(duration_in_billing_cycles: 1)

      expect(offer).to be_available
      expect(offer).to have_attributes(price_cents: 7_50, regular_price_cents: 10_00)
    end

    it "has no offer when the seller's discount for members lowers every renewal" do
      purchase.update!(purchaser: subscription.user)
      create(:percentage_offer_code, :for_existing_customers, user: seller, code: "members", products: [product], amount_percentage: 10)

      expect(Subscription.find(subscription.id).next_charge_price_cents).to eq(9_00)
      expect(offer).not_to be_available
    end
  end

  describe "a member whose own price is lower than the tier's" do
    before { purchase.update!(price_cents: 1_20, displayed_price_cents: 1_20) }

    it "has no offer below the lowest price of the currency" do
      expect(offer.price_cents).to eq(90)
      expect(offer).not_to be_available
    end

    it "has no free payments that end, because a free payment is never counted" do
      offer_code.update!(amount_percentage: nil, amount_cents: 2_00)

      expect(offer.price_cents).to eq(0)
      expect(offer).not_to be_available
    end

    it "can be free for good" do
      offer_code.update!(amount_percentage: nil, amount_cents: 2_00, duration_in_billing_cycles: nil)

      expect(offer).to be_available
      expect(offer.price_cents).to eq(0)
    end
  end

  it "is there once for each membership" do
    offer_code.update!(duration_in_billing_cycles: 1)
    expect(Subscription::AcceptCancellationOfferService.new(subscription:, price_cents: 7_50, payments: 1, plan_revision: offer.plan_revision).perform).to eq(success: true)
    create(:purchase, subscription:, link: product, price_cents: 7_50)

    expect(Subscription.find(subscription.id).next_charge_price_cents).to eq(10_00)
    expect(offer).not_to be_available
  end
end
