# frozen_string_literal: true

require "spec_helper"

describe Price do
  it "belongs to a link" do
    price = create(:price)
    expect(price.link).to be_a Link
  end

  it "validates presence of the link" do
    invalid_price = create(:price)
    invalid_price.link = nil
    expect(invalid_price).not_to be_valid
    expect(invalid_price.errors.full_messages).to include "Link can't be blank"
  end

  describe "recurrence validation" do
    context "for a product without recurring billing" do
      it "does not require recurrence to be set" do
        product = create(:product)
        price = build(:price, link: product, recurrence: nil)
        expect(price).to be_valid
      end
    end

    context "for a product with recurring billing " do
      before :each do
        @product = create(:subscription_product)
      end

      it "must set recurrence" do
        price = build(:price, link: @product, recurrence: nil)
        expect(price).not_to be_valid
      end

      it "must be one of the permitted recurrences" do
        BasePrice::Recurrence.all.each do |recurrence|
          price = build(:price, link: @product, recurrence:)
          expect(price).to be_valid
        end

        invalid_price = build(:price, link: @product, recurrence: "whenever")
        expect(invalid_price).not_to be_valid
        expect(invalid_price.errors.full_messages).to include "Invalid recurrence"
      end
    end
  end

  describe ".alive" do
    it "excludes deleted prices" do
      product = create(:product)
      live_price = product.default_price
      deleted_price = create(:price, link: product, deleted_at: Time.current)

      # Scope the assertion to this product's prices: other specs that skip
      # transactional rollback (e.g. concurrency specs) can leave stray live
      # Price rows behind, and a bare Price.alive check flakes on them.
      alive_prices = Price.alive.where(link: product)
      expect(alive_prices).to match_array([live_price])
      expect(alive_prices).not_to include(deleted_price)
    end
  end

  describe "#alive?" do
    it "returns true if not deleted" do
      price = create(:price)

      expect(price.alive?).to eq true
    end

    it "returns false if price is deleted" do
      price = create(:price, deleted_at: Time.current)

      expect(price.alive?).to eq false
    end
  end

  describe "as_json" do
    before do
      @product = create(:subscription_product, price_cents: 10_00)
      @price_monthly = @product.default_price
    end

    it "has the proper json" do
      expect(@price_monthly.as_json).to eq(id: @price_monthly.external_id,
                                           price_cents: 10_00,
                                           recurrence: "monthly",
                                           recurrence_formatted: " a month")
    end

    it "includes product duration if it exists" do
      @product.update_attribute(:duration_in_months, 6)
      expect(@price_monthly.as_json).to eq(id: @price_monthly.external_id,
                                           price_cents: 10_00,
                                           recurrence: "monthly",
                                           recurrence_formatted: " a month x 6")
    end

    it "leaves the duration out when the seller preselects renewing" do
      @product.update!(duration_in_months: 6, membership_length_choice_enabled: true, membership_renews_by_default: true)
      Feature.activate_user(:membership_length_choice, @product.user)

      expect(@price_monthly.reload.as_json).to include(recurrence_formatted: " a month")
    end
  end
end
