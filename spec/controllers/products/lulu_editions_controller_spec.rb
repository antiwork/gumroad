# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"

describe Products::LuluEditionsController do
  it_behaves_like "inherits from Sellers::BaseController"

  let(:seller) { create(:named_seller) }
  let(:product) { create(:product, user: seller) }
  let(:version) { create(:variant, variant_category: create(:variant_category, link: product), is_printed_edition: true) }
  let(:request_params) { { link_id: product.unique_permalink, variant_id: version.external_id } }
  let(:book_format) { { size: "0600X0900", ink: "BW", binding: "PB" } }
  let(:pages_url) { "#{S3_BASE_URL}attachments/#{seller.external_id}/guid/original/My pages.pdf" }

  include_context "with user signed in as admin for seller"

  before do
    Feature.activate_user(:printed_editions, seller)
    Feature.activate_user(:lulu_printing, seller)
  end

  { get: :show, put: :update, delete: :destroy }.each do |verb, action|
    it_behaves_like "authorize called for action", verb, action do
      let(:policy_klass) { LinkPolicy }
      let(:policy_method) { :update? }
      let(:record) { product }
      let(:request_format) { :json }
    end
  end

  it "shows no edition, and what the seller can choose" do
    get :show, params: request_params, as: :json

    expect(response.parsed_body).to include("edition" => nil, "stripe_account_connected" => false)
    expect(response.parsed_body["options"]["bindings"]).to eq([{ "id" => "PB", "label" => "Paperback" }, { "id" => "CW", "label" => "Hardcover" }])
  end

  it "requires a saved printed edition before it accepts a Lulu setup", :aggregate_failures do
    version.update!(is_printed_edition: false)
    get :show, params: request_params, as: :json
    expect(response.parsed_body["is_printed_edition"]).to eq(false)

    put :update, params: { **request_params, **book_format, interior_url: pages_url }, as: :json

    expect(response).to have_http_status(:unprocessable_entity)
    expect(version.reload.lulu_edition).to be_nil
  end

  context "when the seller's sales go to their own Stripe account" do
    before { allow_any_instance_of(User).to receive(:has_stripe_account_connected?) { |user| user == seller } }

    it "refuses a setup, and tells the editor why" do
      put :update, params: { **request_params, **book_format, interior_url: pages_url }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]).to include("go straight to a connected Stripe account")
      expect(version.reload.lulu_edition).to be_nil

      get :show, params: request_params, as: :json
      expect(response.parsed_body["stripe_account_connected"]).to eq(true)
    end

    it "tells a collaborator about the seller's account, not about their own" do
      collaborator = create(:collaborator, seller:, affiliate_user: create(:user), products: [product])
      sign_in collaborator.affiliate_user

      get :show, params: request_params, as: :json

      expect(response.parsed_body["stripe_account_connected"]).to eq(true)
    end
  end

  it "shows no minimum if the fees consume all the proceeds" do
    seller.update!(custom_fee_per_thousand: 971)
    create(:lulu_edition, :passed, base_variant: version)
    get :show, params: request_params, as: :json

    expect(response.parsed_body["edition"]).to include("page_count" => 200, "lowest_price_cents" => nil)
  end

  it "rounds up when the nearest price in the product currency leaves less than the cost" do
    product.update_column(:price_currency_type, "gbp")
    create(:lulu_edition, :passed, base_variant: version, cost_cents_by_country: { "US" => 848 }, shipping_cents_by_destination: { "US" => [629] })
    allow_any_instance_of(LuluEditionPresenter).to receive(:get_rate).with("gbp").and_return("0.76")

    get :show, params: request_params, as: :json
    expect(response.parsed_body["edition"]).to include("lowest_price_cents" => 1133)
  end

  it "makes an edition, and then changes its files" do
    put :update, params: { **request_params, **book_format }, as: :json
    expect(response.parsed_body["edition"]).to include("size" => "0600X0900", "interior" => nil, "cover" => nil, "lowest_price_cents" => nil)

    expect { put :update, params: { **request_params, **book_format, interior_url: pages_url }, as: :json }.not_to change { LuluEdition.count }
    expect(response.parsed_body["edition"]["interior"]).to eq("name" => "My pages.pdf", "status" => "checking", "error" => nil)
    expect(version.reload.lulu_edition.interior_url).to eq(pages_url)
  end

  it "shows what Lulu said, with the price in the currency of the product" do
    product.update_column(:price_currency_type, "gbp")
    create(:lulu_edition, :passed, base_variant: version)
    allow_any_instance_of(LuluEditionPresenter).to receive(:get_rate).with("gbp").and_return("0.5")

    get :show, params: request_params, as: :json

    expect(response.parsed_body["edition"]).to include(
      "page_count" => 200, "cover" => { "name" => "cover.pdf", "status" => "passed", "error" => nil },
      "cover_size" => { "width" => 12.764, "height" => 9.25 }, "lowest_price_cents" => 864, "currency_type" => "gbp",
      "shipping_cents" => { "US" => 629, "US_REMOTE" => 823, "CA" => 1302, "GB" => 522 }
    )
  end

  it "tells the seller about a check that got lost" do
    create(:lulu_edition, :passed, base_variant: version, cover_status: "checking", check_started_at: 1.hour.ago)

    get :show, params: request_params, as: :json

    expect(response.parsed_body["edition"]["cover"]).to include("status" => "failed", "error" => LuluEdition::CHECK_TOOK_TOO_LONG)
  end

  it "lets a collaborator change the setup, but only the seller turn it on" do
    collaborator = create(:collaborator, seller:, affiliate_user: create(:user), products: [product])
    sign_in collaborator.affiliate_user

    put :update, params: { **request_params, **book_format }, as: :json
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["error"]).to eq("Only the seller can turn on printing with Lulu.")
    expect(version.reload.lulu_edition).to be_nil

    create(:lulu_edition, base_variant: version)
    put :update, params: { **request_params, **book_format, binding: "CW" }, as: :json
    expect(response.parsed_body["edition"]).to include("binding" => "CW")
  end

  it "refuses a format that we do not offer" do
    put :update, params: { **request_params, **book_format, ink: "GOLD" }, as: :json

    expect(response).to have_http_status(:unprocessable_entity)
    expect(LuluEdition.count).to eq(0)
  end

  it "refuses a file that is not a PDF from the seller's own uploads" do
    [
      nil, 5, "https://example.com/pages.pdf", pages_url.sub(".pdf", ".zip"), pages_url.sub("guid", ".."), pages_url.sub("/original", "%2F.."),
      pages_url.sub(seller.external_id, create(:user).external_id),
    ].each do |interior_url|
      put :update, params: { **request_params, **book_format, interior_url: }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
    end
    expect(LuluEdition.count).to eq(0)
  end

  it "removes the edition" do
    create(:lulu_edition, :passed, base_variant: version)

    delete :destroy, params: request_params, as: :json

    expect(response.parsed_body["edition"]).to be_nil
    expect(LuluEdition.count).to eq(0)
  end

  it "answers 404 without the flag, for a version of another product, and for a product of another seller" do
    other_version = create(:variant)
    expect { get :show, params: { **request_params, variant_id: other_version.external_id }, as: :json }.to raise_error(ActionController::RoutingError)
    Feature.activate_user(:printed_editions, other_version.link.user)
    Feature.activate_user(:lulu_printing, other_version.link.user)
    expect { get :show, params: { link_id: other_version.link.unique_permalink, variant_id: other_version.external_id }, as: :json }.to raise_error(ActionController::RoutingError)

    Feature.deactivate_user(:lulu_printing, seller)
    expect { get :show, params: request_params, as: :json }.to raise_error(ActionController::RoutingError)
  end
end
