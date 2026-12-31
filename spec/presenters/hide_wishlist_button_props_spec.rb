# frozen_string_literal: true

require "spec_helper"

describe "hide_wishlist_button props" do
  let(:seller) { create(:named_user) }
  let(:product) { create(:product, user: seller) }
  let(:bundle) { create(:product, :bundle, user: seller) }
  let(:request) { ActionDispatch::TestRequest.create }
  let(:pundit_user) { SellerContext.new(user: seller, seller:) }

  def all_props
    [
      ProductPresenter.new(product:, request:, pundit_user:).product_props(seller_custom_domain_url: nil)[:product],
      ProductPresenter.new(product:, request:, pundit_user:).edit_props,
      BundlePresenter.new(bundle:).edit_product_props,
      BundlePresenter.new(bundle:).edit_share_props,
    ]
  end

  it "tells the product page and the edit previews to hide the button" do
    Feature.activate_user(:wishlist_button_setting, seller)
    seller.update!(hide_wishlist_button: true)

    expect(all_props).to all(include(hide_wishlist_button: true))
  end

  it "leaves the key out while the seller shows the button" do
    Feature.activate_user(:wishlist_button_setting, seller)

    all_props.each { expect(_1).not_to have_key(:hide_wishlist_button) }
  end

  it "leaves the key out while the feature is off" do
    seller.update!(hide_wishlist_button: true)

    all_props.each { expect(_1).not_to have_key(:hide_wishlist_button) }
  end
end
