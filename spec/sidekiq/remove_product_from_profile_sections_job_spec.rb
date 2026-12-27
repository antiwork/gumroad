# frozen_string_literal: true

require "spec_helper"

describe RemoveProductFromProfileSectionsJob do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }
  let(:other_product) { create(:product, user: seller) }
  let!(:section) { create(:seller_profile_products_section, seller:, shown_products: [product.id, other_product.id]) }

  it "strips a deleted product and keeps the others" do
    product.update_column(:deleted_at, Time.current)

    2.times { described_class.new.perform(product.id) }

    expect(section.reload.shown_products).to eq([other_product.id])
  end

  it "leaves a product restored since the delete in its sections" do
    described_class.new.perform(product.id)

    expect(section.reload.shown_products).to eq([product.id, other_product.id])
  end

  it "ignores a product that no longer exists" do
    expect { described_class.new.perform(0) }.not_to raise_error
  end
end
