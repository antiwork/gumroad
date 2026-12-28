# frozen_string_literal: true

require "spec_helper"

describe FindProductByUrlService do
  let(:seller) { create(:user, username: "examplestudio") }
  let!(:product) { create(:product, user: seller, custom_permalink: "posters") }

  def find(url)
    described_class.new(url).perform
  end

  it "finds a product by the URLs its page is served on" do
    create(:custom_domain, user: seller, domain: "shop.example.com")
    create(:custom_domain, :with_product, product:, domain: "posters.example.com")

    [
      product.long_url,
      "  #{product.long_url}?layout=profile&code=abc  ",
      "#{product.long_url}/half-price",
      product.long_url.delete_prefix("#{PROTOCOL}://"),
      "#{PROTOCOL}://#{ROOT_DOMAIN}/l/#{product.unique_permalink}",
      "#{PROTOCOL}://#{SHORT_DOMAIN}/#{product.unique_permalink}",
      "https://shop.example.com/l/posters",
      "https://posters.example.com/",
    ].each { |url| expect(find(url)).to eq(product), "did not find #{url}" }
  end

  it "does not find another seller's permalink on a seller's domain" do
    other_product = create(:product)

    expect(find("#{seller.subdomain_with_protocol}/l/#{other_product.unique_permalink}")).to be_nil
  end

  it "finds nothing for anything else" do
    ["", nil, "posters", "not a url", "javascript:alert(1)", "https://example.org/l/posters", seller.subdomain_with_protocol, "http://[bad", "#{product.long_url}x", "#{seller.subdomain_with_protocol}/l/%ff"].each do |url|
      expect(find(url)).to be_nil, "found a product for #{url.inspect}"
    end
  end

  it "does not find a deleted product" do
    product.mark_deleted!

    expect(find(product.long_url)).to be_nil
  end
end
