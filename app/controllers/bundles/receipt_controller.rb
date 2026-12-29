# frozen_string_literal: true

class Bundles::ReceiptController < Bundles::BaseController
  enable_mobile_app_web_view only: :edit

  before_action :ensure_receipt_tab_enabled

  def edit
    render inertia: "Bundles/Receipt/Edit", props: BundlePresenter.new(bundle: @bundle).edit_receipt_props
  end

  def update
    ActiveRecord::Base.transaction do
      @bundle.update!(receipt_permitted_params)
      @bundle.unpublish! if params[:unpublish].present? && @bundle.published?
    end

    if params[:unpublish].present?
      redirect_to edit_bundle_content_path(@bundle.external_id), notice: "Unpublished!", status: :see_other
    elsif params[:redirect_to].present?
      redirect_to safe_redirect_path(params[:redirect_to]), allow_other_host: true, notice: "Changes saved!", status: :see_other
    else
      redirect_to edit_bundle_receipt_path(@bundle.external_id), notice: "Changes saved!", status: :see_other
    end
  rescue ActiveRecord::RecordNotSaved, ActiveRecord::RecordInvalid, Link::LinkInvalid => e
    error_message = @bundle.errors.full_messages.first || e.message
    redirect_to edit_bundle_receipt_path(@bundle.external_id), alert: error_message, status: :see_other
  end

  private
    def receipt_permitted_params
      permitted = params.permit(:combined_receipt_enabled, :custom_receipt_text, :custom_view_content_button_text).to_h
      permitted.to_h do |key, value|
        [key, key == "combined_receipt_enabled" ? ActiveModel::Type::Boolean.new.cast(value) : value.to_s.presence]
      end
    end

    def ensure_receipt_tab_enabled
      return if Feature.active?(:bundle_combined_receipt, @bundle.user)

      redirect_to edit_bundle_product_path(@bundle.external_id), status: :see_other
    end
end
