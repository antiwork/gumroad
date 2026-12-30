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

  it "explains several discount codes only once the feature is on for everyone" do
    render(partial:)
    expect(rendered).not_to include("code=CODE2")

    Feature.activate(CheckoutPresenter::SEVERAL_LINK_CODES_FEATURE)
    render(partial:)
    expect(rendered).to include("code=CODE1&amp;code=CODE2")
  end
end
