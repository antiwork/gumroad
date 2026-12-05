# frozen_string_literal: true

class CommissionsController < ApplicationController
  def update
    commission = Commission.find_by_external_id!(params[:id])
    authorize commission
    ensure_files_can_be_changed!(commission)

    # Match blobs, not signed-ID strings: a blob signed ID changes with the verifier options, so ids
    # the page rendered before such a change would otherwise purge every file. Resolving them all
    # first also means a bad id fails the request before anything is purged.
    submitted_blobs = permitted_params.fetch(:file_signed_ids).map { ActiveStorage::Blob.find_signed!(_1) }.uniq
    submitted_blob_ids = submitted_blobs.map(&:id)
    attached_blob_ids = commission.files.map(&:blob_id)

    commission.files.each do |file|
      file.purge unless submitted_blob_ids.include?(file.blob_id)
    end
    commission.files.attach(submitted_blobs.reject { attached_blob_ids.include?(_1.id) })

    head :no_content
  rescue ActiveRecord::RecordInvalid => e
    render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
  end

  def complete
    commission = Commission.find_by_external_id!(params[:id])
    authorize commission

    begin
      commission.create_completion_purchase!
    rescue ActiveRecord::RecordInvalid => e
      errors = e.record&.errors&.full_messages.presence || ["Failed to complete commission"]
      return render json: { errors: }, status: :unprocessable_entity
    rescue => e
      Rails.logger.error("Commission #{params[:id]} completion failed: #{e.class}: #{e.message}")
      return render json: { errors: ["Failed to complete commission"] }, status: :unprocessable_entity
    end

    head :no_content
  end

  private
    def ensure_files_can_be_changed!(commission)
      return if commission.files_are_editable?

      commission.errors.add(:base, "This commission has already been completed, so its files can no longer be changed.")
      raise ActiveRecord::RecordInvalid, commission
    end

    def permitted_params
      params.permit(file_signed_ids: [])
    end
end
