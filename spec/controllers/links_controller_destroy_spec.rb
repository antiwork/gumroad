# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:seller) { create(:user) }

  before { sign_in seller }

  it "deletes a product whose stored price is below the current currency minimum" do
    product = create(:product, user: seller, price_cents: 9_900)
    product.update_columns(price_currency_type: "inr")
    Price.where(link_id: product.id).update_all(currency: "inr", price_cents: 100)

    delete :destroy, params: { id: product.unique_permalink }, format: :json

    expect(response).to be_successful
    expect(response.parsed_body["success"]).to eq(true)
    expect(product.reload).to be_deleted
  end

  it "deletes a product whose stored price is above the $5,000 cap for an unverified seller" do
    product = create(:product, user: seller, price_cents: 9_900)
    Price.where(link_id: product.id).update_all(price_cents: 500_001)
    product.reload

    delete :destroy, params: { id: product.unique_permalink }, format: :json

    expect(response).to be_successful
    expect(response.parsed_body["success"]).to eq(true)
    expect(product.reload).to be_deleted
  end

  it "unpublishes a product whose stored price is above the $5,000 cap for an unverified seller" do
    product = create(:product, user: seller, price_cents: 9_900)
    Price.where(link_id: product.id).update_all(price_cents: 500_001)
    product.reload

    post :unpublish, params: { id: product.unique_permalink }, format: :json

    expect(response).to be_successful
    expect(response.parsed_body["success"]).to eq(true)
    expect(product.reload.purchase_disabled_at).to be_present
  end
end
