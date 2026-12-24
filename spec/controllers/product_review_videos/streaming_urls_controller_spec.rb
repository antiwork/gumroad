# frozen_string_literal: true

require "spec_helper"

RSpec.describe ProductReviewVideos::StreamingUrlsController, type: :controller do
  let(:seller) { create(:user) }
  let(:purchaser) { create(:user) }

  let(:link) { create(:product, user: seller) }
  let(:purchase) { create(:purchase, seller:, purchaser:, link:) }

  let(:product_review) { create(:product_review, purchase:) }
  let(:product_review_video) { create(:product_review_video, product_review:) }
  let(:signed_download_url) { "https://cdn.example.com/review-video.mp4" }

  describe "GET #index" do
    before { allow_any_instance_of(VideoFile).to receive(:signed_download_url).and_return(signed_download_url) }

    context "when the product review video is approved" do
      before { product_review_video.approved! }

      it "returns the correct media URLs" do
        freeze_time do
          get :index, params: {
            product_review_video_id: product_review_video.external_id
          }, format: :json

          expect(response).to have_http_status(:ok)
          expect(response.parsed_body[:streaming_urls]).to eq(
            [
              product_review_video_stream_path(
                product_review_video.external_id,
                format: :smil
              ),
              signed_download_url
            ]
          )
        end
      end
    end

    context "when the product review video is not approved" do
      before { product_review_video.pending_review! }

      context "when the user is not logged in" do
        it "returns unauthorized status" do
          get :index, params: {
            product_review_video_id: product_review_video.external_id
          }, format: :json

          expect(response).to have_http_status(:unauthorized)
        end
      end

      context "when a valid purchase email digest is provided" do
        it "returns a successful response and carries the digest into the SMIL stream URL" do
          get :index, params: {
            product_review_video_id: product_review_video.external_id,
            purchase_email_digest: purchase.email_digest
          }, format: :json

          expect(response).to have_http_status(:ok)
          expect(response.parsed_body[:streaming_urls].first).to eq(
            product_review_video_stream_path(
              product_review_video.external_id,
              format: :smil,
              purchase_email_digest: purchase.email_digest
            )
          )
        end
      end

      context "when the user is the seller" do
        before { sign_in(seller) }

        it "returns a successful response" do
          get :index, params: {
            product_review_video_id: product_review_video.external_id,
          }, format: :json

          expect(response).to have_http_status(:ok)
        end
      end

      context "when the user is the purchaser" do
        before { sign_in(purchaser) }

        it "returns a successful response" do
          get :index, params: {
            product_review_video_id: product_review_video.external_id,
          }, format: :json

          expect(response).to have_http_status(:ok)
        end
      end
    end

    context "when the video object is missing from storage" do
      before do
        product_review_video.approved!
        allow_any_instance_of(VideoFile).to receive(:signed_download_url)
          .and_raise(Aws::S3::Errors::NotFound.new(nil, "Not Found"))
      end

      it "returns 404 instead of raising" do
        get :index, params: {
          product_review_video_id: product_review_video.external_id
        }, format: :json

        expect(response).to have_http_status(:not_found)
        expect(response.parsed_body).to eq("success" => false, "error" => "Not found")
      end
    end

    context "when the product review video is not found" do
      it "raises a RecordNotFound error" do
        expect do
          get :index, params: {
            product_review_video_id: "nonexistent_id"
          }, format: :json
        end.to raise_error(ActiveRecord::RecordNotFound)
      end
    end
  end
end
