# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:seller) { create(:user) }
  let!(:product) { create(:product, user: seller, price_cents: 10_000) }

  before { sign_in seller }

  def editor_save_params(overrides = {})
    {
      id: product.unique_permalink,
      name: product.name,
      description: "A description",
      price_currency_type: "usd",
      price_cents: product.price_cents,
      customizable_price: false,
      covers: [],
      files: [],
      has_same_rich_content_for_all_variants: false,
      rich_content: [],
      variants: [],
      confirmed_removed_variant_ids: [],
      confirmed_removed_rich_content_ids: [],
      preserved_rich_content_ids: [],
      rich_content_provenance_version: 1,
    }.merge(overrides)
  end

  it "names the exception class behind the catch-all 422" do
    allow(Rails.logger).to receive(:error).and_call_original
    allow(ErrorNotifier).to receive(:notify)
    allow(Product::StaleContentWriteGuard).to receive(:ensure_fresh!).and_raise(StandardError.new("unexpected failure"))

    post :update, params: editor_save_params, as: :json

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["error_message"]).to eq(
      "Something went wrong while saving your changes. Please refresh the page and try again — if the problem continues, contact support."
    )
    expect(Rails.logger).to have_received(:error).with(
      a_string_including(
        "[product_editor_save_unhandled]",
        "exception_class=StandardError",
        "message=\"unexpected failure\"",
        "product_id=#{product.id}",
        "seller_id=#{seller.id}",
      )
    )
    expect(ErrorNotifier).to have_received(:notify).with(an_instance_of(StandardError))
  end
end
