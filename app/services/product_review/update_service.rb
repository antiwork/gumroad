# frozen_string_literal: true

class ProductReview::UpdateService
  INVALID_VIDEO_URL_MESSAGE = "Please provide a valid file URL."

  def initialize(product_review, rating:, message:, anonymous: :unchanged, video_options: {})
    @product_review = product_review
    @anonymous = anonymous
    @rating = rating
    @message = message
    @video_options = video_options.to_h.with_indifferent_access
  end

  def update
    @product_review.transaction do
      # Lock to avoid race condition as we update the aggregated stats based on
      # the changes.
      @product_review.with_lock do
        update_rating_and_message
        update_video
      end
    end

    @product_review
  end

  private
    def update_rating_and_message
      attributes = { rating: @rating, message: @message }
      # :unchanged keeps whatever the buyer already chose, including "no choice made" on a new
      # review. Writing false here is what republished a hidden identity.
      attributes[:anonymous] = @anonymous unless @anonymous == :unchanged
      @product_review.update!(**attributes)
    end

    def update_video
      create_video(@video_options[:create] || {})
      destroy_video(@video_options[:destroy] || {})
    end

    def create_video(options)
      return unless options[:url]

      ensure_video_url_owned!(options[:url])

      @product_review.videos.alive.pending_review.each(&:mark_deleted!)

      @product_review.videos.create!(
        approval_status: :pending_review,
        video_file_attributes: {
          url: options[:url],
          thumbnail: options[:thumbnail_signed_id],
          user_id: @product_review.purchase.purchaser_id
        }
      )
    end

    # The bucket is shared by every account and the video URL comes straight from the client, so a
    # review may only point at an upload in the buyer's own folder (attachments/<buyer external id>/...),
    # the same rule product files and subtitles follow (WithProductFiles#ensure_storage_url_owned!).
    def ensure_video_url_owned!(url)
      purchaser = @product_review.purchase&.purchaser
      folder = purchaser && S3UploadFolder.from_url(url)
      return if folder.present? && folder == purchaser.external_id

      video_file = VideoFile.new(url:)
      video_file.errors.add(:base, INVALID_VIDEO_URL_MESSAGE)
      raise ActiveRecord::RecordInvalid.new(video_file)
    end

    def destroy_video(options)
      return unless options[:id]

      @product_review.videos.find_by_external_id(options[:id])&.mark_deleted
    end
end
