# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"

# Exercise the real channel ordering without changing flags or holdout assignments.
describe Products::MarketingActionsController do
  let(:seller) { create(:named_seller) }
  let(:product) { create(:product, user: seller) }

  include_context "with user signed in as admin for seller"

  before do
    allow(Marketing::Eligibility).to receive(:enabled_for?).with(seller).and_return(true)
    allow(Marketing::Channel).to receive(:live?).and_call_original
    allow(Marketing::Channel).to receive(:live?).with("instagram", seller).and_return(false)
    create(:payment_completed, user: seller)
    allow_any_instance_of(User).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE)
  end

  it "prepares and reuses channel actions and an email draft for a product with legacy JSON formatting" do
    # Serialized JSON can predate the current encoder's compact formatting.
    legacy_json = JSON.pretty_generate("sections" => [], "main_section_index" => 0)
    Link.where(id: product.id).update_all("json_data = #{Link.connection.quote(legacy_json)}")
    product.reload

    get :index, params: { product_id: product.unique_permalink }, as: :json

    expect(response).to have_http_status(:ok)
    channels = response.parsed_body.fetch("channels")
    expect(channels.map { _1.fetch("channel") }).to eq(%w[x instagram youtube tiktok email])
    email = channels.find { _1["channel"] == "email" }
    expect(email).to include("eligible" => true)
    expect(email.fetch("draft")).to include("state" => "draft")

    expect do
      get :index, params: { product_id: product.unique_permalink }, as: :json
    end.not_to change { [Marketing::Action.count, UtmLink.count, Installment.count] }
    expect(response).to have_http_status(:ok)
    expect(Marketing::Action.open.where(link: product).group(:channel).count).to eq("x" => 1, "email" => 1)
  end
end
