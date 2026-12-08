# frozen_string_literal: true

require "spec_helper"

describe Product::SkuCapCarryOver do
  let(:seller) { create(:named_seller) }
  let(:product) { create(:physical_product, user: seller, skus_enabled: true) }
  let(:colour) { create(:variant_category, title: "Colour", link: product) }
  let!(:blue) { create(:variant, variant_category: colour, name: "Blue") }
  let!(:red) { create(:variant, variant_category: colour, name: "Red") }
  let!(:blue_sku) { create(:sku, link: product, name: "Blue", max_purchase_count: 7, sales_count_for_inventory_cache: 3, variants: [blue]) }
  let!(:red_sku) { create(:sku, link: product, name: "Red", max_purchase_count: 4, sales_count_for_inventory_cache: 1, variants: [red]) }

  describe ".pairs_by_variant_id" do
    it "pairs each capped one-to-one SKU with the single Variant it covers" do
      pairs = described_class.pairs_by_variant_id(product.reload)

      expect(pairs).to eq(blue.id => blue_sku, red.id => red_sku)
    end

    it "is empty for a product that is not on the SKU path" do
      product.update!(skus_enabled: false)

      expect(described_class.pairs_by_variant_id(product.reload)).to eq({})
    end

    it "leaves out a SKU with no cap of its own" do
      blue_sku.update!(max_purchase_count: nil)

      expect(described_class.pairs_by_variant_id(product.reload)).to eq(red.id => red_sku)
    end

    it "leaves out a combination SKU covering more than one Variant" do
      size = create(:variant_category, title: "Size", link: product)
      small = create(:variant, variant_category: size, name: "Small")
      blue_sku.update!(variants: [blue, small])

      expect(described_class.pairs_by_variant_id(product.reload)).to eq(red.id => red_sku)
    end

    it "leaves out a SKU whose single Variant belongs to another product" do
      other = create(:physical_product, user: seller, skus_enabled: true)
      create(:sku, link: other, name: "Borrowed", max_purchase_count: 5, variants: [blue])

      expect(described_class.pairs_by_variant_id(other.reload)).to eq({})
    end
  end

  describe ".restore_cap!" do
    it "puts the SKU's cap on a Variant that had none before the save" do
      pairs = described_class.pairs_by_variant_id(product.reload)

      changed = described_class.restore_cap!(pairs, [blue.id])

      expect(changed.map(&:id)).to eq([blue.id])
      expect(blue.reload.max_purchase_count).to eq(7)
    end

    it "never lowers a cap the save already wrote" do
      pairs = described_class.pairs_by_variant_id(product.reload)
      blue.update!(max_purchase_count: 2)

      described_class.restore_cap!(pairs, [blue.id])

      expect(blue.reload.max_purchase_count).to eq(2)
    end

    it "does nothing for a Variant the save left capped" do
      pairs = described_class.pairs_by_variant_id(product.reload)

      expect(described_class.restore_cap!(pairs, [])).to eq([])
    end
  end

  describe ".carry_sold_counts!" do
    it "raises the Variant's sold counter to the SKU's" do
      pairs = described_class.pairs_by_variant_id(product.reload)

      described_class.carry_sold_counts!(pairs)

      expect(blue.reload.sales_count_for_inventory_cache).to eq(3)
      expect(red.reload.sales_count_for_inventory_cache).to eq(1)
    end

    it "never lowers a counter the Variant already has" do
      pairs = described_class.pairs_by_variant_id(product.reload)
      blue.update!(sales_count_for_inventory_cache: 9)

      described_class.carry_sold_counts!(pairs)

      expect(blue.reload.sales_count_for_inventory_cache).to eq(9)
    end

    it "does nothing when there is no pair to carry" do
      expect(described_class.carry_sold_counts!({})).to eq([])
    end
  end
end
