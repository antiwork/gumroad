# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"

describe "Product sold only with other products", type: :system, js: true do
  include ProductEditPageHelpers

  let(:seller) { create(:named_seller) }
  let(:main_product) { create(:product, user: seller, name: "Photo course") }
  let(:add_on) { create(:product, user: seller, name: "Workbook", add_on_only: true) }

  before do
    Feature.activate_user(:add_on_only_products, seller)
    create(:upsell, text: "Add the workbook", seller:, product: add_on, selected_products: [main_product], cross_sell: true)
  end

  it "sends the buyer to the product it is sold with, whose checkout offers it" do
    visit add_on.long_url
    expect(page).to have_text("This product isn't sold on its own. Buy Photo course, then add this one at checkout.")
    expect(page).to_not have_link("I want this!")
    click_on "View Photo course"

    add_to_cart(main_product)
    fill_checkout_form(main_product)
    click_on "Pay"
    within_modal "Add the workbook" do
      click_on "Add to cart"
    end

    expect(page).to have_alert(text: "Your purchase was successful! We sent a receipt to test@gumroad.com.")
    expect(Purchase.successful.map(&:link)).to match_array([main_product, add_on])
  end

  it "leaves the cart with the last product it is sold with" do
    cart = create(:cart, :guest)
    [main_product, add_on, create(:product, user: seller, name: "Print set")].each { |product| create(:cart_product, cart:, product:) }

    visit checkout_path(cart_id: cart.secure_external_id(scope: "cart_login"))
    within_cart_item("Photo course") { click_on "Remove" }

    expect(page).to have_alert(text: "We also removed Workbook. It's only sold with Photo course.")
    expect(page).to have_link("Workbook", href: add_on.long_url)
    expect(page).to have_cart_item("Print set")
    expect(page).to_not have_cart_item("Workbook")
  end

  context "when the seller edits the product" do
    let(:add_on) { create(:product, user: seller, name: "Workbook") }

    include_context "with switching account to user as admin for seller"

    it "saves the switch and shows the notice in the preview" do
      visit edit_link_path(add_on)
      check "Sell only with other products"

      expect(page).to have_text("Offered at checkout with Photo course.")
      expect(page).to have_text("This product isn't sold on its own.")
      save_change

      expect(add_on.reload.add_on_only?).to be(true)
    end
  end
end
