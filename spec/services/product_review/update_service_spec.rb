# frozen_string_literal: true

require "spec_helper"

RSpec.describe ProductReview::UpdateService do
  let(:purchaser) { create(:user) }
  let(:purchase) { create(:purchase, purchaser:) }
  let(:product_review) do
    create(:product_review, purchase:, rating: 3, message: "Original message")
  end

  describe "#update" do
    it "returns the product review" do
      returned_product_review = described_class
        .new(product_review, rating: 5, message: "Updated message")
        .update

      expect(returned_product_review).to eq(product_review)
    end

    it "updates the product review with the new rating and message" do
      expect do
        described_class.new(product_review, rating: 5, message: "Updated message").update
      end.to change { product_review.rating }.from(3).to(5)
        .and change { product_review.message }.from("Original message").to("Updated message")
    end

    it "leaves the anonymity choice alone when the caller did not make one" do
      product_review.update!(anonymous: true)

      described_class.new(product_review, rating: 5, message: "Updated message").update

      expect(product_review.reload.anonymous).to eq(true)
    end

    it "writes the anonymity choice the caller made" do
      described_class.new(product_review, rating: 5, message: "Updated message", anonymous: true).update

      expect(product_review.reload.anonymous).to eq(true)

      described_class.new(product_review, rating: 5, message: "Updated message", anonymous: false).update

      expect(product_review.reload.anonymous).to eq(false)
    end

    context "with video_options" do
      let(:video_url) { "#{S3_BASE_URL}attachments/#{purchaser.external_id}/abc/original/video.mp4" }
      let(:blob) do
        ActiveStorage::Blob.create_and_upload!(
          io: fixture_file_upload("test-small.jpg"),
          filename: "test-small.jpg",
          content_type: "image/jpeg"
        )
      end

      context "when create option with url is provided" do
        let!(:existing_pending_video) do
          create(
            :product_review_video,
            :pending_review,
            product_review: product_review
          )
        end

        it "creates a new video associated with the product review" do
          expect do
            described_class.new(
              product_review,
              rating: 4,
              message: "With video",
              video_options: {
                create: { url: video_url, thumbnail_signed_id: blob.signed_id }
              }
            ).update
          end.to change { product_review.videos.count }.by(1)
            .and change { existing_pending_video.reload.deleted? }.from(false).to(true)

          new_video = product_review.videos.last
          expect(new_video.approval_status).to eq("pending_review")
          expect(new_video.video_file.url).to eq(video_url)
          expect(new_video.video_file.thumbnail.signed_id).to eq(blob.signed_id)
        end
      end

      describe "video storage URL ownership" do
        let(:other_user) { create(:user) }
        let(:other_folder_url) { "#{S3_BASE_URL}attachments/#{other_user.external_id}/abc/original/theirs.mp4" }

        def update_with_video_url(url)
          described_class.new(
            product_review,
            rating: 4,
            message: "With video",
            video_options: { create: { url: } }
          ).update
        end

        it "rejects a video URL under another account's storage folder" do
          expect { update_with_video_url(other_folder_url) }
            .to raise_error(ActiveRecord::RecordInvalid, /Please provide a valid file URL/)
          expect(ProductReviewVideo.where(product_review:)).to be_empty
          expect(VideoFile.where(url: other_folder_url)).to be_empty
        end

        it "rejects a video URL outside the attachments folders or one that climbs out of the buyer's folder" do
          own = "#{S3_BASE_URL}attachments/#{purchaser.external_id}"

          expect { update_with_video_url("#{S3_BASE_URL}exports/video.mp4") }.to raise_error(ActiveRecord::RecordInvalid)
          expect { update_with_video_url("#{own}/../#{other_user.external_id}/abc/original/theirs.mp4") }.to raise_error(ActiveRecord::RecordInvalid)
          expect { update_with_video_url("#{own}/%2e%2e/#{other_user.external_id}/abc/original/theirs.mp4") }.to raise_error(ActiveRecord::RecordInvalid)
          expect { update_with_video_url("#{own}/abc%2foriginal/theirs.mp4") }.to raise_error(ActiveRecord::RecordInvalid)
          expect(ProductReviewVideo.where(product_review:)).to be_empty
        end

        it "leaves the review and its existing videos untouched when the URL is rejected" do
          existing_video = create(:product_review_video, :pending_review, product_review:)
          product_review.update!(rating: 3, message: "Original message")

          expect { update_with_video_url(other_folder_url) }.to raise_error(ActiveRecord::RecordInvalid)

          expect(product_review.reload).to have_attributes(rating: 3, message: "Original message")
          expect(existing_video.reload).not_to be_deleted
        end

        it "rejects a video URL when the purchase has no buyer account" do
          guest_purchase = create(:purchase, purchaser: nil)
          guest_review = create(:product_review, purchase: guest_purchase, rating: 3, message: "Original message")

          expect do
            described_class.new(
              guest_review,
              rating: 4,
              message: "With video",
              video_options: { create: { url: video_url } }
            ).update
          end.to raise_error(ActiveRecord::RecordInvalid, /Please provide a valid file URL/)
        end
      end

      context "when destroy option with id is provided" do
        let!(:video) { create(:product_review_video, product_review:) }

        it "marks the video as deleted" do
          expect do
            described_class.new(
              product_review,
              rating: 4,
              message: "Remove video",
              video_options: { destroy: { id: video.external_id } }
            ).update
          end.to change { video.reload.deleted? }.from(false).to(true)
        end
      end
    end
  end
end
