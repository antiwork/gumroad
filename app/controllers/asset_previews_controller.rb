# frozen_string_literal: true

class AssetPreviewsController < ApplicationController
  before_action :find_product
  after_action :verify_authorized

  def create
    authorize AssetPreview

    return render(json: { success: false, error: "Could not process your preview, please try again." }) unless params[:asset_preview].is_a?(ActionController::Parameters)

    asset_preview = @product.asset_previews.build

    if permitted_params[:signed_blob_id].present?
      signed_blob_id = permitted_params[:signed_blob_id]
      # attach() resolves the raw string with ActiveStorage::Blob.find_signed!, which raises
      # InvalidSignature for a tampered or expired id — resolve here so the request is a 400 and
      # the verified blob is what gets attached.
      blob = signed_blob_id.is_a?(String) ? ActiveStorage::Blob.find_signed(signed_blob_id) : nil
      unless blob
        return render(json: { success: false, error: "Invalid signed_blob_id." }, status: :bad_request)
      end

      asset_preview.file.attach(blob)
    else
      asset_preview.url = permitted_params[:url]
    end

    asset_preview.analyze_file

    if asset_preview.save
      render(json: { success: true, asset_previews: display_asset_previews, active_preview_id: asset_preview.guid })
    else
      asset_preview.file&.blob&.purge
      render(json: { success: false, error: asset_preview.errors.any? ? asset_preview.errors.full_messages.to_sentence : "Could not process your preview, please try again." })
    end
  # attach() identifies the blob by reading its object, so a blob row whose object is gone raises
  # FileNotFoundError (a purged one raises InvalidForeignKey) before the save below.
  rescue ActiveRecord::InvalidForeignKey, ActiveStorage::FileNotFoundError, *INTERNET_EXCEPTIONS
    render(json: { success: false, error: "Could not process your preview, please try again." })
  end

  def destroy
    asset_preview = @product.asset_previews.where(guid: params[:id]).first
    # A stale editor can DELETE a preview that is not in this product; authorizing nil
    # raises Pundit::NotDefinedError, so "nothing to delete" is a plain failed delete.
    unless asset_preview
      skip_authorization
      return render(json: { success: false })
    end

    authorize asset_preview

    if mark_preview_deleted_under_product_lock(asset_preview)
      previews = display_asset_previews
      render(json: { success: true, asset_previews: previews, active_preview_id: previews.first&.guid })
    else
      render(json: { success: false })
    end
  end

  private
    # The product save locks the product row, then writes cover positions. The
    # delete writes the cover, then `touch: true` writes the product row: the
    # reverse order, so the two deadlock when they overlap. Take the product row
    # first here too.
    def mark_preview_deleted_under_product_lock(asset_preview)
      @product.with_lock { asset_preview.mark_deleted! }
    end

    # Each cover's as_json reads file.attachment -> blob -> variant records (and the variant's
    # image blob) to build its URLs. Load that chain for the whole set once, the way the product
    # editor and product cards do, instead of once per cover.
    def display_asset_previews
      @product.display_asset_previews.includes(file_attachment: { blob: { variant_records: { image_attachment: :blob } } })
    end

    def find_product
      e404 unless user_signed_in?
      fetch_product_and_enforce_access
    end

    def permitted_params
      params.require(:asset_preview).permit(:signed_blob_id, :url)
    end
end
