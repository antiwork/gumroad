# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"

describe("Product page layouts", type: :system, js: true) do
  include ProductEditPageHelpers

  let(:seller) { create(:named_seller) }
  let(:product) { create(:product, user: seller) }

  include_context "with switching account to user as admin for seller"

  # Classic puts the buy button in a column to the right of the title, Centered puts it below the title.
  def buy_button_offset
    article = page.first("article")
    article.first(:link, "I want this!").rect.x - article.find("h1").rect.x
  end

  it "shows a layout in the preview, saves it, and serves it on the public page" do
    Feature.activate_user(:product_layouts, seller)
    visit edit_link_path(product.unique_permalink)

    expect(page).to have_radio_button("Classic", checked: true)
    expect(buy_button_offset).to be > 100

    choose "Centered"
    expect(page).to have_radio_button("Centered", checked: true)
    expect(buy_button_offset).to be_within(10).of(0)
    save_change

    expect(product.reload.product_layout).to eq("centered")

    visit product.long_url
    expect(page).to have_link("I want this!")
    expect(buy_button_offset).to be_within(10).of(0)
  end

  it "does not offer layouts while the feature is off" do
    visit edit_link_path(product.unique_permalink)

    expect(page).to have_field("Name", with: product.name)
    expect(page).not_to have_radio_button("Centered")
  end
end
