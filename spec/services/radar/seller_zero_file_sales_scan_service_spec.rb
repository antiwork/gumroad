# frozen_string_literal: true

require "spec_helper"

describe Radar::SellerZeroFileSalesScanService do
  def sell(product, count)
    create_list(:purchase, count, link: product)
  end

  let(:seller) { create(:user, created_at: 60.days.ago) }

  it "reports a seller with enough paid sales on a listing with no files" do
    product = create(:product, user: seller, price_cents: 1399)
    sell(product, 30)

    result = described_class.call[:sellers]
    expect(result.map { |s| s[:seller_id] }).to eq([seller.id])
    expect(result.first).to include(paid_sales: 30, listings: 1, email: seller.email)
  end

  it "skips a seller below the paid-sales floor" do
    sell(create(:product, user: seller, price_cents: 1399), 29)

    expect(described_class.call[:sellers]).to be_empty
  end

  it "skips a listing priced under the minimum" do
    sell(create(:product, user: seller, price_cents: 999), 30)

    expect(described_class.call[:sellers]).to be_empty
  end

  it "skips a listing that has a file" do
    product = create(:product_with_pdf_file, user: seller, price_cents: 1399)
    sell(product, 30)

    expect(described_class.call[:sellers]).to be_empty
  end

  it "skips a listing with rich content" do
    product = create(:product, user: seller, price_cents: 1399)
    create(:rich_content, entity: product, description: [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Hello" }] }])
    sell(product, 30)

    expect(described_class.call[:sellers]).to be_empty
  end

  it "skips licensed, physical and excluded native types" do
    sell(create(:product, user: seller, price_cents: 1399, is_licensed: true), 30)
    create_list(:physical_purchase, 30, link: create(:physical_product, user: seller, price_cents: 1399))
    sell(create(:product, user: seller, price_cents: 1399, native_type: Link::NATIVE_TYPE_COFFEE), 30)

    expect(described_class.call[:sellers]).to be_empty
  end

  it "skips a bundle that has items" do
    bundle = create(:product, :bundle, user: seller, price_cents: 1399)
    sell(bundle, 30)

    expect(described_class.call[:sellers]).to be_empty
  end

  it "ignores sales older than the lookback window" do
    sell(create(:product, user: seller, price_cents: 1399), 29)
    create(:purchase, link: Link.last, created_at: 31.days.ago)
    create_list(:purchase, 5, link: Link.last, created_at: 40.days.ago)

    expect(described_class.call[:sellers]).to be_empty
  end
end
