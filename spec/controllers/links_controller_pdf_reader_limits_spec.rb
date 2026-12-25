# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }
  let(:file) { create(:readable_document, link: product, stream_only: true) }

  before { sign_in seller }

  def save_file(**attributes)
    post :update, params: {
      id: product.unique_permalink,
      name: product.name,
      description: "A description",
      price_currency_type: "usd",
      price_cents: product.price_cents,
      customizable_price: false,
      covers: [],
      files: [{ id: file.external_id, url: file.url, display_name: "Guide", stream_only: true, modified: true, **attributes }],
      rich_content: [],
      variants: [],
    }, as: :json
  end

  it "saves the PDF reader limits, keeps them when a save leaves them out, and clears them" do
    save_file(copy_word_limit: 200, print_limit: "current_page")
    expect(response).to be_successful
    expect(file.reload).to have_attributes(copy_word_limit: 200, print_limit: "current_page")

    save_file
    expect(file.reload).to have_attributes(copy_word_limit: 200, print_limit: "current_page")

    save_file(copy_word_limit: nil, print_limit: nil)
    expect(response).to be_successful
    expect(file.reload).to have_attributes(copy_word_limit: nil, print_limit: nil)
  end

  it "tells the seller when a limit is out of range" do
    save_file(copy_word_limit: 0)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["error_message"]).to include("Enter a whole number from 1 to 100,000 for words buyers can copy at a time.")
    expect(file.reload.copy_word_limit).to be_nil
  end
end
