# frozen_string_literal: true

require "spec_helper"

describe LinksController, "product sold only with other products", type: :controller do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller, name: "Before") }

  before { sign_in seller }

  def save_switch(value)
    post :update, as: :json, params: {
      id: product.unique_permalink,
      name: "After",
      price_cents: product.price_cents,
      price_currency_type: product.price_currency_type,
      covers: [],
      files: [],
      rich_content: [],
      variants: [],
      confirmed_removed_variant_ids: [],
      confirmed_removed_rich_content_ids: [],
      preserved_rich_content_ids: [],
      add_on_only: value,
    }
  end

  it "saves the switch" do
    Feature.activate_user(:add_on_only_products, seller)

    save_switch(true)
    expect(response).to be_successful
    expect(product.reload.add_on_only?).to be(true)

    save_switch(false)
    expect(product.reload.add_on_only?).to be(false)
  end

  it "ignores the switch and saves the rest when the seller may not use it" do
    save_switch(true)

    expect(response).to be_successful
    expect(product.reload).to have_attributes(name: "After", add_on_only: false)
  end
end
