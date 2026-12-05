# frozen_string_literal: true

require "spec_helper"

describe CreatorAnalytics::CheckoutFunnel do
  let(:seller) { create(:user) }
  let(:other_seller) { create(:user) }
  let(:product) { create(:product, user: seller) }
  let(:other_product) { create(:product, user: other_seller) }
  let(:today) { Time.current.utc.to_date }

  before do
    CheckoutFunnelDaily.create!(seller_id: seller.id, product_id: product.id, date: today - 5, visitors: 10, abandoned: 4, computed_at: Time.current)
    CheckoutFunnelDaily.create!(seller_id: other_seller.id, product_id: other_product.id, date: today - 5, visitors: 99, abandoned: 98, computed_at: Time.current)
  end

  subject(:funnel) { described_class.new(user: seller, dates: (today - 10)..today) }

  it "returns only the seller's own products" do
    expect(funnel.as_json[:rows]).to eq([
                                          { date: (today - 5).iso8601, product_permalink: product.unique_permalink, product_name: product.name, visitors: 10, abandoned: 4, provisional: false },
                                        ])
    expect(funnel.as_json[:since]).to eq(today - 5)
  end

  it "flags the last two days as provisional" do
    CheckoutFunnelDaily.create!(seller_id: seller.id, product_id: product.id, date: today, visitors: 1, abandoned: 1, computed_at: Time.current)

    expect(funnel.as_json[:rows].map { _1[:provisional] }).to eq([false, true])
  end

  it "renders a CSV of the same rows" do
    expect(CSV.parse(funnel.to_csv)).to eq([
                                             CreatorAnalytics::CheckoutFunnel::CSV_HEADERS,
                                             [(today - 5).iso8601, product.name, "10", "4", "false", "6", "40.0%"],
                                           ])
  end
end
