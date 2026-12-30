# frozen_string_literal: true

require "spec_helper"

describe Link do
  let(:seller) { create(:user, :eligible_for_service_products) }
  let(:product) { create(:product, user: seller) }

  describe "#product_layout" do
    it "is classic until the seller picks another one" do
      expect(product.product_layout).to eq("classic")
      product.update!(product_layout: "side")
      expect(described_class.find(product.id).product_layout).to eq("side")
    end

    it "refuses a layout that does not exist" do
      product.product_layout = "masonry"
      expect(product).not_to be_valid
    end
  end

  describe "#layouts_enabled?" do
    it "follows the seller's flag" do
      expect(product.layouts_enabled?).to be(false)
      Feature.activate_user(:product_layouts, seller)
      expect(product.layouts_enabled?).to be(true)
      expect(create(:product).layouts_enabled?).to be(false)
    end

    it "leaves out coffee products, which have a page of their own" do
      Feature.activate_user(:product_layouts, seller)
      coffee = create(:product, user: seller, native_type: Link::NATIVE_TYPE_COFFEE)
      expect(coffee.layouts_enabled?).to be(false)
    end
  end
end
