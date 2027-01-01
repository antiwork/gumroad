# frozen_string_literal: true

require "spec_helper"

describe "Going back to the checkout after a purchase", type: :system, js: true do
  let(:seller) { create(:named_user, name: "Example Studio") }
  let(:product) { create(:product_with_pdf_file, user: seller, name: "Watercolor basics", price_cents: 0, customizable_price: true) }

  def buy_and_go_back
    visit product.long_url
    add_to_cart(product, pwyw_price: 0)
    fill_in "Email address", with: "buyer@example.com"
    click_on "Get", exact: true
    expect(page).to have_current_path(%r{\A/d/})
    page.go_back
  end

  it "shows the purchase and its seller" do
    Feature.activate(:checkout_completed_purchase_notice)
    buy_and_go_back

    expect(page).to have_text("You signed up with Example Studio for free")
    expect(page).to have_link("Visit store", href: seller.profile_url)
    expect(page).not_to have_link("Discover products")
    expect(page).not_to have_link("Continue shopping")

    click_on "View content"
    expect(page).to have_current_path(%r{\A/d/})
  end

  it "shows the general empty checkout while the feature is off" do
    buy_and_go_back

    expect(page).to have_link("Discover products")
  end
end
