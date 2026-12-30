# frozen_string_literal: true

require "spec_helper"

describe "Checkout link that lists several products", type: :request do
  let(:seller) { create(:user) }
  let(:products) { create_list(:product, 3, user: seller) }
  let(:permalinks) { products.map(&:unique_permalink) }

  def added_products
    page = JSON.parse(CGI.unescapeHTML(response.body[/data-page="([^"]+)"/, 1]))
    page.dig("props", "checkout", "add_products")
  end

  def added_permalinks = added_products.map { _1.dig("product", "permalink") }

  def added_quantities = added_products.map { _1["quantity"] }

  def visit_link(query) = get("#{checkout_url(host: DOMAIN, protocol: PROTOCOL)}?#{query}")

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

  describe "a quantity for each product" do
    let(:plain) { permalinks.map { "product=#{_1}" }.join("&") }

    context "when the feature is on" do
      before { Feature.activate(CheckoutPresenter::PRODUCT_LIST_LINES_FEATURE) }

      it "reads the list with or without brackets" do
        visit_link("#{plain}&quantity=2&quantity=&quantity=3")
        expect(added_quantities).to eq([2, nil, 3])

        visit_link(permalinks.zip([2, nil, 3]).map { |permalink, quantity| "product[]=#{permalink}&quantity[]=#{quantity}" }.join("&"))
        expect(added_quantities).to eq([2, nil, 3])
      end

      it "keeps the position of an entry with no equals sign" do
        visit_link("#{plain}&quantity[]&quantity[]=2&quantity[]=3")

        expect(added_quantities).to eq([nil, 2, 3])
      end

      it "still ignores one quantity for several products, and applies it to a list of one" do
        visit_link("#{plain}&quantity=2")
        expect(added_quantities).to eq([nil, nil, nil])

        visit_link("product[]=#{permalinks.first}&quantity=2")
        expect(added_quantities).to eq([2])
      end
    end

    it "adds each product at its defaults while the feature is off" do
      visit_link("#{plain}&quantity=2&quantity=2&quantity=3")
      expect(added_quantities).to eq([nil, nil, nil])

      visit_link("#{plain}&quantity[]=2&quantity[]=2&quantity[]=3")
      expect(added_quantities).to eq([nil, nil, nil])
    end
  end
end
