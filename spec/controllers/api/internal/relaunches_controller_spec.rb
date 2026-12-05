# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"

describe Api::Internal::RelaunchesController do
  let(:seller) { create(:user) }
  let!(:product) { create(:product, user: seller, price_cents: 20_00) }

  include_context "with user signed in as admin for seller"

  before do
    create(:payment_completed, user: seller)
    create(:audience_member, seller:)
    allow_any_instance_of(User).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE)
  end

  describe "POST create" do
    context "when the relaunch feature is off" do
      it "responds with 404 and creates nothing" do
        post :create, as: :json

        expect(response).to have_http_status(:not_found)
        expect(seller.offer_codes.count).to eq(0)
        expect(seller.installments.count).to eq(0)
      end
    end

    context "when the relaunch feature is on for the seller" do
      before { Feature.activate_user(RelaunchDraftService::FEATURE, seller) }

      it "responds with 404 when signed out" do
        sign_out :user

        post :create, as: :json

        expect(response).to have_http_status(:not_found)
        expect(seller.installments.count).to eq(0)
      end

      it_behaves_like "authorize called for action", :post, :create do
        let(:record) { Installment }
        let(:request_format) { :json }
      end

      it_behaves_like "authorize called for action", :post, :create do
        let(:record) { OfferCode }
        let(:policy_klass) { Checkout::OfferCodePolicy }
        let(:request_format) { :json }
      end

      it "creates the offer code and a draft, and sends nothing" do
        post :create, as: :json

        expect(response).to have_http_status(:created)
        offer_code = seller.offer_codes.sole
        installment = seller.installments.sole
        expect(response.parsed_body).to eq(
          "success" => true,
          "installment" => { "id" => installment.external_id, "subject" => installment.name, "state" => "draft" },
          "offer_code" => {
            "id" => offer_code.external_id,
            "code" => "comeback25",
            "amount_percentage" => 25,
            "expires_at" => offer_code.expires_at.iso8601,
          },
          "suggested_send_at" => (offer_code.expires_at - 72.hours).in_time_zone(seller.timezone).iso8601
        )
        expect(installment.published_at).to be_nil
        expect(installment.installment_rule).to be_nil
        expect(PublishScheduledPostJob.jobs.size).to eq(0)
        expect(SendPostBlastEmailsJob.jobs.size).to eq(0)
        expect(PostEmailBlast.count).to eq(0)
      end

      it "passes the seller's choices through" do
        post :create, params: { discount_percent: 0, expires_in_hours: 96, not_purchased_since: "2026-01-01" }, as: :json

        expect(response).to have_http_status(:created)
        expect(response.parsed_body["offer_code"]).to be_nil
        expect(seller.offer_codes.count).to eq(0)
        expect(seller.installments.sole.json_filters[:not_purchased_since]).to eq(Date.new(2026, 1, 1))
      end

      it "responds with 422 and the reason when the seller is not eligible" do
        seller.audience_members.delete_all

        post :create, as: :json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to eq(
          "success" => false,
          "error" => "You don't have any customers or followers to email yet.",
          "error_code" => "no_audience"
        )
      end

      it "responds with 422 for a discount outside the allowed set" do
        post :create, params: { discount_percent: 90 }, as: :json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error_code"]).to eq("invalid_discount")
        expect(seller.offer_codes.count).to eq(0)
      end
    end
  end
end
