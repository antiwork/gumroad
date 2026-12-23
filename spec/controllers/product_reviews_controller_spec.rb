# frozen_string_literal: true

require "spec_helper"

describe ProductReviewsController do
  let(:product) { create(:product) }
  let(:purchaser) { create(:user) }
  let(:purchase) { create(:purchase, link: product, purchaser: purchaser, created_at: 2.years.ago) }
  let(:valid_params) do
    {
      link_id: product.unique_permalink,
      purchase_id: purchase.external_id,
      purchase_email_digest: purchase.email_digest,
      rating: 4,
      message: "This is my review"
    }
  end

  describe "#set" do
    context "with valid params" do
      it "creates a product review" do
        put :set, params: valid_params

        expect(response.parsed_body["success"]).to eq(true)
        purchase.reload
        expect(purchase.product_review.rating).to eq(4)
        expect(purchase.product_review.message).to eq("This is my review")
      end

      it "updates an existing review" do
        review = create(:product_review, purchase: purchase, rating: 3)
        put :set, params: valid_params.merge(rating: 2)

        expect(response.parsed_body["success"]).to eq(true)
        review.reload
        expect(review.rating).to eq(2)
      end

      it "saves the buyer's choice to review anonymously and lets them undo it" do
        purchaser.update!(name: nil, username: "yacobyte")

        put :set, params: valid_params.merge(anonymous: true)
        expect(response.parsed_body["success"]).to eq(true)
        expect(response.parsed_body["review"]["anonymous"]).to eq(true)
        review = purchase.reload.product_review
        expect(review.anonymous).to eq(true)
        expect(review.rater_name).to eq("Anonymous")

        put :set, params: valid_params.merge(anonymous: false)
        expect(response.parsed_body["success"]).to eq(true)
        expect(review.reload.anonymous).to eq(false)
        expect(review.rater_name).to eq("yacobyte")
      end

      it "publishes the account identity when the buyer sends no choice" do
        purchaser.update!(name: nil, username: "yacobyte")

        put :set, params: valid_params

        expect(response.parsed_body["success"]).to eq(true)
        expect(purchase.reload.product_review.rater_name).to eq("yacobyte")
      end

      it "leaves the checkout name untouched when the buyer reviews anonymously" do
        purchase.update!(full_name: "Checkout Name")

        put :set, params: valid_params.merge(anonymous: true)

        expect(purchase.reload.full_name).to eq("Checkout Name")
        expect(purchase.rater_identity_name).to eq(purchaser.name.presence || "Checkout Name")
      end

      # A review stays public after its purchase becomes ineligible, so the buyer must still be able
      # to take their name off it. `before_update` on ProductReview only guards a rating change, so
      # an identity-only edit gets through.
      it "lets a buyer go Anonymous after the purchase becomes ineligible" do
        purchaser.update!(name: nil, username: "yacobyte")
        put :set, params: valid_params
        review = purchase.reload.product_review
        expect(review.rater_name).to eq("yacobyte")

        purchase.update!(stripe_refunded: true)
        expect(purchase.reload.allows_review_to_be_counted?).to be(false)

        put :set, params: valid_params.merge(anonymous: true)

        expect(response.parsed_body["success"]).to eq(true)
        expect(review.reload.anonymous).to eq(true)
        expect(review.rater_name).to eq("Anonymous")
      end

      it "freezes the message once the purchase is ineligible" do
        put :set, params: valid_params
        review = purchase.reload.product_review
        purchase.update!(stripe_refunded: true)

        put :set, params: valid_params.merge(message: "Rewritten after the refund")

        expect(response.parsed_body).to include(
          "success" => false,
          "message" => "You can no longer change this review, but you can still show it as Anonymous."
        )
        expect(review.reload.message).to eq("This is my review")
      end

      it "keeps a hidden name hidden when a client omits the anonymity choice" do
        purchaser.update!(name: nil, username: "yacobyte")
        put :set, params: valid_params.merge(anonymous: true)
        review = purchase.reload.product_review
        expect(review.rater_name).to eq("Anonymous")

        purchase.update!(stripe_refunded: true)

        put :set, params: valid_params

        expect(response.parsed_body["success"]).to eq(true)
        expect(review.reload.anonymous).to eq(true)
        expect(review.rater_name).to eq("Anonymous")
      end

      it "lets a buyer show their name again after the purchase becomes ineligible" do
        purchaser.update!(name: nil, username: "yacobyte")
        put :set, params: valid_params.merge(anonymous: true)
        review = purchase.reload.product_review
        expect(review.rater_name).to eq("Anonymous")

        purchase.update!(stripe_refunded: true)

        put :set, params: valid_params.merge(anonymous: false)

        expect(response.parsed_body["success"]).to eq(true)
        expect(review.reload.anonymous).to eq(false)
        expect(review.rater_name).to eq("yacobyte")
      end

      # A client deployed before the identity choice existed omits the parameter. Casting that to
      # false would republish the name of a buyer who had chosen Anonymous — on any purchase, not
      # only an ineligible one.
      it "keeps the buyer Anonymous when an eligible purchase's request omits the choice" do
        purchaser.update!(name: nil, username: "yacobyte")
        put :set, params: valid_params.merge(anonymous: true)
        review = purchase.reload.product_review
        expect(review.anonymous).to eq(true)
        expect(review.rater_name).to eq("Anonymous")

        put :set, params: valid_params

        expect(review.reload.anonymous).to eq(true)
        expect(review.rater_name).to eq("Anonymous")
      end

      it "allows saving the same rating" do
        put :set, params: valid_params
        expect(response.parsed_body["success"]).to eq(true)
        expect(purchase.reload.product_review.rating).to eq(4)

        put :set, params: valid_params
        expect(response.parsed_body["success"]).to eq(true)
        expect(purchase.reload.product_review.rating).to eq(4)
      end

      context "video review" do
        let(:video_url) { "#{S3_BASE_URL}attachments/#{purchaser.external_id}/abc/original/video.mp4" }
        let(:other_user) { create(:user) }
        let(:blob) do
          ActiveStorage::Blob.create_and_upload!(
            io: fixture_file_upload("test-small.jpg"),
            filename: "test-small.jpg",
            content_type: "image/jpeg"
          )
        end

        it "allows creating and destroying a video review" do
          put :set, params: valid_params.merge(
            video_options: {
              create: {
                url: video_url,
                thumbnail_signed_id: blob.signed_id
              }
            }
          )

          expect(response.parsed_body["success"]).to eq(true)
          review = purchase.reload.product_review
          expect(review.videos.count).to eq(1)

          video = review.videos.first
          expect(video.video_file.url).to eq(video_url)
          expect(video.video_file.thumbnail.signed_id).to eq(blob.signed_id)

          put :set, params: valid_params.merge(
            video_options: {
              destroy: { id: video.external_id }
            }
          )

          expect(response.parsed_body["success"]).to eq(true)
          expect(video.reload.deleted?).to eq(true)
        end

        it "rejects a video URL under another account's storage folder" do
          foreign_url = "#{S3_BASE_URL}attachments/#{other_user.external_id}/abc/original/theirs.mp4"

          expect do
            put :set, params: valid_params.merge(
              video_options: { create: { url: foreign_url, thumbnail_signed_id: blob.signed_id } }
            )
          end.not_to change { ProductReviewVideo.count }

          expect(response.parsed_body["success"]).to eq(false)
          expect(response.parsed_body["message"]).to include("Please provide a valid file URL.")
          expect(purchase.reload.product_review).to be_nil
        end
      end
    end

    context "with invalid params" do
      it "rejects invalid email digest" do
        put :set, params: valid_params.merge(purchase_email_digest: "invalid_digest")

        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["message"]).to eq("Sorry, you are not authorized to review this product.")
        expect(purchase.reload.product_review).to be_nil
      end

      it "rejects missing email digest" do
        put :set, params: valid_params.except(:purchase_email_digest)

        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["message"]).to eq("Sorry, you are not authorized to review this product.")
        expect(purchase.reload.product_review).to be_nil
      end

      it "rejects invalid rating" do
        put :set, params: valid_params.merge(rating: 6)

        expect(response.parsed_body["success"]).to eq(false)
        expect(purchase.reload.product_review).to be_nil
      end

      it "rejects mismatched purchase and product" do
        other_purchase = create(:purchase, purchaser: purchaser)
        put :set, params: valid_params.merge(purchase_id: other_purchase.external_id)

        expect(response.parsed_body["success"]).to eq(false)
        expect(purchase.reload.product_review).to be_nil
      end

      it "rejects ineligible purchases" do
        purchase.update!(stripe_refunded: true)
        put :set, params: valid_params

        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["message"]).to eq("This purchase is no longer eligible for a review.")
        expect(purchase.reload.product_review).to be_nil
      end
    end

    context "when purchaser is suspended" do
      it "rejects review creation from a suspended user" do
        purchaser.update!(user_risk_state: "suspended_for_fraud")
        put :set, params: valid_params

        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["message"]).to eq("Sorry, you are not authorized to review this product.")
        expect(purchase.reload.product_review).to be_nil
      end

      it "rejects review edits from a suspended user" do
        review = create(:product_review, purchase: purchase, rating: 3)
        purchaser.update!(user_risk_state: "suspended_for_tos_violation")
        put :set, params: valid_params.merge(rating: 1)

        expect(response.parsed_body["success"]).to eq(false)
        expect(review.reload.rating).to eq(3)
      end

      it "allows review creation after user is unsuspended" do
        purchaser.update!(user_risk_state: "suspended_for_fraud")
        purchaser.update!(user_risk_state: "compliant")
        put :set, params: valid_params

        expect(response.parsed_body["success"]).to eq(true)
        expect(purchase.reload.product_review.rating).to eq(4)
      end

      it "allows reviews from guest purchases with no linked user" do
        guest_purchase = create(:purchase, link: product, purchaser: nil, created_at: 2.years.ago)
        put :set, params: {
          link_id: product.unique_permalink,
          purchase_id: guest_purchase.external_id,
          purchase_email_digest: guest_purchase.email_digest,
          rating: 5,
          message: "Guest review"
        }

        expect(response.parsed_body["success"]).to eq(true)
        expect(guest_purchase.reload.product_review.rating).to eq(5)
      end
    end

    context "when seller has reviews disabled after 1 year" do
      before { product.user.update!(disable_reviews_after_year: true) }

      it "rejects reviews for old purchases" do
        put :set, params: valid_params

        expect(response.parsed_body["success"]).to eq(false)
        expect(purchase.reload.product_review).to be_nil
      end

      it "rejects updates to old reviews" do
        review = create(:product_review, purchase: purchase, rating: 2)
        put :set, params: valid_params

        expect(response.parsed_body["success"]).to eq(false)
        expect(review.reload.rating).to eq(2)
      end
    end

    context "when the product has been deleted" do
      before { product.update!(deleted_at: 1.day.ago) }

      it "rejects updating an existing review with a JSON error" do
        review = create(:product_review, purchase: purchase, rating: 2)
        put :set, params: valid_params

        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["message"]).to eq("Sorry, this product was removed by the seller.")
        expect(review.reload.rating).to eq(2)
      end

      it "rejects creating a new review with a JSON error" do
        put :set, params: valid_params

        expect(response.parsed_body["success"]).to eq(false)
        expect(response.parsed_body["message"]).to eq("Sorry, this product was removed by the seller.")
        expect(purchase.reload.product_review).to be_nil
      end
    end

    %i[banned_at purchase_disabled_at].each do |attribute|
      context "when the product has #{attribute} set but is not deleted" do
        before { product.update!(attribute => 1.day.ago) }

        it "still allows updating an existing review — only deleted products are blocked" do
          review = create(:product_review, purchase: purchase, rating: 2)
          put :set, params: valid_params.merge(rating: 5)

          expect(response.parsed_body["success"]).to eq(true)
          expect(review.reload.rating).to eq(5)
        end
      end
    end
  end

  describe "#index" do
    let(:product) { create(:product, display_product_reviews: true) }
    let!(:reviews) do
      build_list(:product_review, 3, purchase: nil) do |review, i|
        review.update!(purchase: create(:purchase, link: product), link: product, rating: i + 1)
        review.reload
      end
    end
    let!(:deleted_review) { create(:product_review, purchase: create(:purchase, link: product), deleted_at: Time.current) }
    let!(:non_written_review) { create(:product_review, message: nil, purchase: create(:purchase, link: product)) }

    before do
      stub_const("ProductReviewsController::PER_PAGE", 2)
    end

    context "when product doesn't exist" do
      it "returns not found" do
        get :index, params: { product_id: "" }
        expect(response).to have_http_status(:not_found)
      end
    end

    context "when product reviews are hidden" do
      before { product.update!(display_product_reviews: false) }

      it "returns forbidden" do
        get :index, params: { product_id: product.external_id }
        expect(response).to have_http_status(:forbidden)
      end

      it "allows product owner to view reviews" do
        sign_in product.user
        get :index, params: { product_id: product.external_id }
        expect(response).to be_successful
      end
    end

    it "returns paginated product reviews" do
      get :index, params: { product_id: product.external_id }

      expect(response).to be_successful
      expect(response.parsed_body["pagination"]).to eq({ "page" => 1, "pages" => 2 })
      expect(response.parsed_body["reviews"].map(&:deep_symbolize_keys)).to eq(
        reviews.reverse.first(2).map { ProductReviewPresenter.new(_1).product_review_props }
      )
    end

    it "returns an empty page instead of raising when the requested page exceeds the total pages" do
      get :index, params: { product_id: product.external_id, page: 99 }

      expect(response).to be_successful
      expect(response.parsed_body["reviews"]).to eq([])
      expect(response.parsed_body["pagination"]).to include("pages" => 2, "page" => 99)
    end

    it "omits purchase external ids from the public payload" do
      get :index, params: { product_id: product.external_id }

      expect(response.parsed_body["reviews"].map { _1["purchase_id"] }).to all(be_nil)
    end

    it "does not query the reviewers' avatars once per review" do
      reviewed_product = create(:product, display_product_reviews: true)
      3.times do |i|
        create(:product_review, link: reviewed_product, rating: i + 1,
                                purchase: create(:purchase, link: reviewed_product, purchaser: create(:user)))
      end

      avatar_queries_for = lambda do |per_page|
        stub_const("ProductReviewsController::PER_PAGE", per_page)
        count = 0
        counter = lambda do |_name, _start, _finish, _id, payload|
          count += 1 if payload[:sql].include?("active_storage_attachments")
        end
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
          get :index, params: { product_id: reviewed_product.external_id }
        end
        expect(response.parsed_body["reviews"].size).to eq(per_page)
        count
      end

      # The page renders three reviews; avatar loading must not scale with them.
      expect(avatar_queries_for.call(3)).to eq(avatar_queries_for.call(1))
    end

    it "includes purchase external ids for the product's seller" do
      sign_in product.user
      get :index, params: { product_id: product.external_id }

      expect(response.parsed_body["reviews"].map { _1["purchase_id"] })
        .to eq(reviews.reverse.first(2).map { _1.purchase.external_id })
    end

    it "includes purchase external id only for the buyer's own review" do
      buyer = create(:user)
      # rating-desc page 1 is the two highest ratings; reviews.last (rating 3) is on it
      own = reviews.last
      own.purchase.update!(purchaser: buyer)
      sign_in buyer
      get :index, params: { product_id: product.external_id }

      returned = response.parsed_body["reviews"]
      own_review = returned.find { _1["id"] == own.external_id }
      other_reviews = returned.reject { _1["id"] == own.external_id }

      expect(own_review["purchase_id"]).to eq(own.purchase.external_id)
      expect(other_reviews.map { _1["purchase_id"] }).to all(be_nil)
    end

    it "does not expose purchase external id for another buyer" do
      buyer = create(:user)
      other_buyer = create(:user)
      reviews.last.purchase.update!(purchaser: buyer)
      sign_in other_buyer
      get :index, params: { product_id: product.external_id }

      expect(response.parsed_body["reviews"].map { _1["purchase_id"] }).to all(be_nil)
    end
  end

  describe "#show" do
    let(:product) { create(:product, display_product_reviews: true) }
    let(:review) { create(:product_review, purchase: create(:purchase, link: product), link: product, rating: 5, message: "Great product!") }
    let(:deleted_review) { create(:product_review, deleted_at: Time.current, purchase: create(:purchase, link: product), link: product) }
    let(:empty_message_review) { create(:product_review, message: nil, purchase: create(:purchase, link: product), link: product) }

    context "when review doesn't exist" do
      it "returns not found" do
        expect { get :show, params: { id: "nonexistent-id" } }
          .to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    context "when review is deleted" do
      it "returns not found" do
        expect { get :show, params: { id: deleted_review.external_id } }
          .to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    context "when the review has no message nor approved videos" do
      let!(:pending_video) do
        create(:product_review_video, :pending_review, product_review: empty_message_review)
      end

      it "returns not found" do
        expect { get :show, params: { id: empty_message_review.external_id } }
          .to raise_error(ActiveRecord::RecordNotFound)
      end
    end

    context "when the review only has an approved video" do
      let!(:approved_video) do
        create(:product_review_video, :approved, product_review: empty_message_review)
      end

      it "returns the product review" do
        get :show, params: { id: empty_message_review.external_id }

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["review"]).to match(
          ProductReviewPresenter.new(empty_message_review).product_review_props
        )
      end
    end

    context "when the product page reviews section is disabled" do
      before { product.update!(display_product_reviews: false) }

      it "still returns the review so creator-embedded testimonial cards render" do
        get :show, params: { id: review.external_id }

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["review"].deep_symbolize_keys).to eq(
          ProductReviewPresenter.new(review).product_review_props
        )
      end

      it "returns the review for the product owner" do
        sign_in product.user
        get :show, params: { id: review.external_id }

        expect(response).to be_successful
      end
    end

    it "returns the product review" do
      get :show, params: { id: review.external_id }

      expect(response).to be_successful
      expect(response.parsed_body["review"]["purchase_id"]).to be_nil
    end

    it "includes purchase external id for the product's seller" do
      sign_in product.user
      get :show, params: { id: review.external_id }

      expect(response.parsed_body["review"]["purchase_id"]).to eq(review.purchase.external_id)
    end

    it "includes purchase external id for the review's buyer" do
      buyer = create(:user)
      review.purchase.update!(purchaser: buyer)
      sign_in buyer
      get :show, params: { id: review.external_id }

      expect(response.parsed_body["review"]["purchase_id"]).to eq(review.purchase.external_id)
    end

    it "does not expose purchase external id for another buyer" do
      other_buyer = create(:user)
      sign_in other_buyer
      get :show, params: { id: review.external_id }

      expect(response.parsed_body["review"]["purchase_id"]).to be_nil
    end
  end
end
