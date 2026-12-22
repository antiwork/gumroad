# frozen_string_literal: true

require "spec_helper"

describe Link, "#inventory_limited?" do
  let(:product) { create(:product) }

  it "is false for a product with no sales cap" do
    expect(product.inventory_limited?).to be(false)
  end

  it "is true when the product has a sales cap" do
    product.update!(max_purchase_count: 5)

    expect(product.inventory_limited?).to be(true)
  end

  it "is true when a live variant has a sales cap" do
    category = create(:variant_category, link: product)
    create(:variant, variant_category: category, max_purchase_count: 3)

    expect(product.inventory_limited?).to be(true)
  end

  it "counts a SKU cap only while the SKU is available" do
    sku = create(:sku, link: product, max_purchase_count: 1)

    expect(product.inventory_limited?).to be(false)
    product.update!(skus_enabled: true)
    expect(product.inventory_limited?).to be(true)
    sku.update!(deleted_at: Time.current)
    expect(product.inventory_limited?).to be(false)
  end

  it "ignores a capped variant that was deleted" do
    category = create(:variant_category, link: product)
    create(:variant, variant_category: category, max_purchase_count: 3, deleted_at: Time.current)

    expect(product.inventory_limited?).to be(false)
  end

  it "is true when a product inside a bundle has a sales cap" do
    bundle_product = create(:bundle_product)
    bundle_product.product.update!(max_purchase_count: 2)

    expect(bundle_product.bundle.reload.inventory_limited?).to be(true)
  end

  it "is false for a bundle whose products have no caps" do
    bundle_product = create(:bundle_product)

    expect(bundle_product.bundle.reload.inventory_limited?).to be(false)
  end
end
