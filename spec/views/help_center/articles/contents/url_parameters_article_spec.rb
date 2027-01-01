# frozen_string_literal: true

require "spec_helper"

describe "help center article about URL parameters", type: :view do
  let(:partial) { "help_center/articles/contents/270-url-parameters" }

  it "points to the API that builds checkout links" do
    render(partial:)
    expect(rendered).to have_link("checkout links API", href: "https://gumroad.com/api#checkout-links")
  end

  it "explains clear_cart only once the feature is on for everyone" do
    render(partial:)
    expect(rendered).not_to include("clear_cart")

    Feature.activate(CheckoutPresenter::CLEAR_CART_LINK_FEATURE)
    render(partial:)
    expect(rendered).to include("Start with an empty cart", "clear_cart=true")
  end

  it "lists the full name and country parameters only once the feature is on for everyone" do
    render(partial:)
    expect(rendered).not_to include("full_name", "?country=")

    Feature.activate(CheckoutPresenter::BUYER_PREFILL_LINK_FEATURE)
    render(partial:)
    expect(rendered).to include("?full_name=", "?country=")
  end

  it "explains a quantity and version per product only once the feature is on for everyone" do
    render(partial:)
    expect(rendered).to include("ignores parameters for quantity")
    expect(rendered).not_to include("quantity=2")

    Feature.activate(CheckoutPresenter::PRODUCT_LIST_LINES_FEATURE)
    render(partial:)
    expect(rendered).to include("quantity=2&amp;variant=&amp;product=product2&amp;quantity=&amp;variant=Pro")
    expect(rendered).not_to include("ignores parameters for quantity")
  end

  it "explains several discount codes only once the feature is on for everyone" do
    render(partial:)
    expect(rendered).not_to include("code=CODE2")

    Feature.activate(CheckoutPresenter::SEVERAL_LINK_CODES_FEATURE)
    render(partial:)
    expect(rendered).to include("code=CODE1&amp;code=CODE2")
  end
end
