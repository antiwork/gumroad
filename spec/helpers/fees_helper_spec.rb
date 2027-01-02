# frozen_string_literal: true

require "spec_helper"

describe FeesHelper do
  describe "fee labels" do
    it "states today's rates" do
      expect(helper.direct_fee).to eq("10% + $0.50")
      expect(helper.high_volume_fee).to eq("5% + $0.50")
      expect(helper.card_processing_fee).to eq("2.9% + $0.30")
      expect(helper.discover_fee).to eq("30%")
      expect(helper.high_volume_monthly_threshold).to eq("$20,000")
      expect(helper.high_volume_yearly_threshold).to eq("$100,000")
    end

    it "follows the constants that billing uses" do
      stub_const("Purchase::GUMROAD_FLAT_FEE_PER_THOUSAND", 125)
      stub_const("Purchase::GUMROAD_FIXED_FEE_CENTS", 60)
      stub_const("Purchase::GUMROAD_DISCOVER_FEE_PER_THOUSAND", 255)
      stub_const("Purchase::PROCESSOR_FEE_PER_THOUSAND", 31)
      stub_const("Purchase::PROCESSOR_FIXED_FEE_CENTS", 40)
      stub_const("User::HIGH_VOLUME_FEE_PER_THOUSAND", 70)
      stub_const("User::HIGH_VOLUME_FEE_THRESHOLD_CENTS", 30_000_00)
      stub_const("User::ANNUAL_HIGH_VOLUME_FEE_THRESHOLD_CENTS", 150_000_00)

      expect(helper.direct_fee).to eq("12.5% + $0.60")
      expect(helper.high_volume_fee).to eq("7% + $0.60")
      expect(helper.card_processing_fee).to eq("3.1% + $0.40")
      expect(helper.discover_fee).to eq("25.5%")
      expect(helper.high_volume_monthly_threshold).to eq("$30,000")
      expect(helper.high_volume_yearly_threshold).to eq("$150,000")
    end
  end

  describe "#yearly_high_volume_fee_offered?" do
    it "follows the flag that gives sellers the yearly rate" do
      expect(helper.yearly_high_volume_fee_offered?).to be(false)

      Feature.activate(:annual_high_volume_seller_fee)

      expect(helper.yearly_high_volume_fee_offered?).to be(true)
    end
  end

  describe "amounts a creator keeps" do
    def billed(price_cents, **attributes)
      purchase = build(:purchase, price_cents:, **attributes)
      purchase.send(:calculate_fees)
      helper.formatted_dollar_amount(purchase.payment_cents)
    end

    [4_99, 9_99, 14_99, 19_99, 20_00, 24_99, 49_00].each do |price_cents|
      it "matches what billing leaves on a sale of #{price_cents} cents" do
        allow_any_instance_of(Link).to receive(:recommendable?).and_return(true)

        expect(helper.kept_from_direct_sale(price_cents)).to eq(billed(price_cents))
        expect(helper.kept_from_discover_sale(price_cents)).to eq(billed(price_cents, was_product_recommended: true))
      end
    end

    it "keeps $16.62 of a $20 direct sale and $14 of a $20 Discover sale" do
      expect(helper.kept_from_direct_sale(20_00)).to eq("$16.62")
      expect(helper.kept_from_discover_sale(20_00)).to eq("$14")
    end

    it "gives the same amounts in cents" do
      expect(helper.cents_kept_from_direct_sale(20_00)).to eq(16_62)
      expect(helper.cents_kept_from_discover_sale(20_00)).to eq(14_00)
    end
  end
end
