# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"

describe Checkout::FlashSalesController do
  let(:seller) { create(:named_seller) }

  include_context "with user signed in as admin for seller"

  before { create(:marketing_holdout_assignment, user: seller) }

  it "404s while the flag is off" do
    expect { post :preview, params: { tier: "light" } }.to raise_error(ActionController::RoutingError)
  end

  context "with the flag on" do
    before { Feature.activate_user(:flash_sale, seller) }

    it "previews without saving" do
      post :preview, params: { tier: "big" }, as: :json
      expect(response).to be_successful
      expect(response.parsed_body).to include("percent_off" => 30, "code" => "FLASH30")
      expect(OfferCode.count).to eq(0)
    end

    it "creates the sale" do
      allow_any_instance_of(User).to receive(:eligible_to_send_emails?).and_return(true)
      starts_at = 3.hours.from_now.iso8601
      expect { post :create, params: { tier: "light", starts_at: }, as: :json }.to change(OfferCode, :count).by(1)
      expect(response.parsed_body["success"]).to eq(true)
    end

    it "returns an error for a bad start" do
      post :create, params: { tier: "light", starts_at: "nope" }, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      expect(OfferCode.count).to eq(0)
    end
  end
end
