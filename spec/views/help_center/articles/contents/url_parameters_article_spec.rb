# frozen_string_literal: true

require "spec_helper"

describe "help center article about URL parameters", type: :view do
  let(:partial) { "help_center/articles/contents/270-url-parameters" }

  it "explains clear_cart only once the feature is on for everyone" do
    render(partial:)
    expect(rendered).not_to include("clear_cart")

    Feature.activate(CheckoutPresenter::CLEAR_CART_LINK_FEATURE)
    render(partial:)
    expect(rendered).to include("Start with an empty cart", "clear_cart=true")
  end

  it "explains links to several products only once the feature is on for everyone" do
    render(partial:)
    expect(rendered).not_to include("Add several products with one link")

    Feature.activate(CheckoutPresenter::PRODUCT_LIST_LINES_FEATURE)
    render(partial:)
    expect(rendered).to include("Add several products with one link", "quantity[]=2")
  end
end
