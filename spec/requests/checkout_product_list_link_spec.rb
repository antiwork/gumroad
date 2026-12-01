# frozen_string_literal: true

require "spec_helper"

describe "Checkout link that lists several products", type: :request do
  let(:seller) { create(:user) }
  let(:products) { create_list(:product, 3, user: seller) }
  let(:permalinks) { products.map(&:unique_permalink) }

  def added_permalinks
    page = JSON.parse(CGI.unescapeHTML(response.body[/data-page="([^"]+)"/, 1]))
    page.dig("props", "checkout", "add_products").map { _1.dig("product", "permalink") }
  end

  it "adds every product of a repeated product param" do
    get "#{checkout_url(host: DOMAIN, protocol: PROTOCOL)}?#{permalinks.map { "product=#{_1}" }.join("&")}&wanted=true&code=pack"

    expect(added_permalinks).to eq(permalinks)
  end

  it "adds every product of a bracketed product param" do
    get checkout_url(host: DOMAIN, protocol: PROTOCOL, product: permalinks)

    expect(added_permalinks).to eq(permalinks)
  end

  it "still adds the one product of a single product param" do
    get checkout_url(host: DOMAIN, protocol: PROTOCOL, product: permalinks.first)

    expect(added_permalinks).to eq([permalinks.first])
  end
end
