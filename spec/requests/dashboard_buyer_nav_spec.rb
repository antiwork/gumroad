# frozen_string_literal: true

require "spec_helper"

describe "Dashboard nav for an account that only buys", type: :system, js: true do
  let(:buyer) { create(:user) }

  before do
    create(:purchase, purchaser: buyer, email: buyer.email)
    Feature.activate_user(:buyer_nav, buyer)
    login_as buyer
  end

  def nav
    find("nav[aria-label='Main']")
  end

  it "leads with Library and Discover, and searches Discover" do
    visit library_path

    within(nav) do
      expect(page).to have_link("Library")
      expect(page).to have_link("Discover")
      expect(page).to have_link("Start selling")
      expect(page).not_to have_link("Sales")

      click_on "Everything else"
      expect(page).to have_link("Sales")

      click_on "Search"
    end

    fill_in "Search products to buy", with: "brush"
    find("[role=option]", text: "Search Discover for “brush”").click

    expect(page).to have_current_path(/query=brush/, url: true)
  end

  it "leads with Library and Discover when the account's only product is deleted" do
    create(:product, user: buyer).mark_deleted!
    visit library_path

    within(nav) do
      expect(page).to have_link("Library")
      expect(page).to have_link("Discover")
      expect(page).not_to have_link("Sales")
    end
  end

  it "returns to the seller nav once the account has a product" do
    create(:product, user: buyer)
    visit library_path

    within(nav) do
      expect(page).to have_link("Sales")
      expect(page).not_to have_link("Start selling")
    end
  end
end
