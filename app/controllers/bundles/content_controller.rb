# frozen_string_literal: true

class Bundles::ContentController < Bundles::BaseController
  enable_mobile_app_web_view only: :edit

  def edit
    props = BundlePresenter.new(bundle: @bundle).edit_content_props(pundit_user:)

    props[:search_data] = InertiaRails.defer(merge: true) { search_results }

    flash.now[:alert] = "Select products and save your changes to finish converting this product to a bundle." unless @bundle.is_bundle?

    render inertia: "Bundles/Content/Edit", props:
  end

  def update
    authorize @bundle

    products = content_permitted_params
    # A form-encoded submit sends products[0][product_id], which Strong Parameters reads as a
    # hash the service cannot parse — and an empty list would delete the bundle's current
    # products. Answer it the way the API does instead of raising.
    unless products.is_a?(Array)
      return redirect_to edit_bundle_content_path(@bundle.external_id), alert: "Products must be an array."
    end

    should_publish = params[:publish].present? && !@bundle.published?
    should_unpublish = params[:unpublish].present? && @bundle.published?

    bundle = nil
    ActiveRecord::Base.transaction do
      @bundle.is_bundle = true
      @bundle.native_type = Link::NATIVE_TYPE_BUNDLE
      bundle = Bundle::UpdateProductsService.new(bundle: @bundle, products:).perform

      bundle.publish! if should_publish
      bundle.unpublish! if should_unpublish
    end

    if should_publish
      redirect_to edit_bundle_share_path(bundle.external_id), notice: "Published!", status: :see_other
    elsif should_unpublish
      redirect_back fallback_location: edit_bundle_content_path(bundle.external_id), notice: "Unpublished!", status: :see_other
    elsif params[:redirect_to].present?
      redirect_to safe_redirect_path(params[:redirect_to]), allow_other_host: true, notice: "Changes saved!", status: :see_other
    else
      redirect_back fallback_location: edit_bundle_content_path(bundle.external_id), notice: "Changes saved!", status: :see_other
    end
  rescue ActiveRecord::RecordNotSaved, ActiveRecord::RecordInvalid, Link::LinkInvalid => e
    error_message = @bundle.errors.full_messages.first || e.message
    redirect_to edit_bundle_content_path(@bundle.external_id), alert: error_message
  end

  def update_purchases_content
    include_earlier = params[:include_pre_bundle_purchases].to_s == "true"
    if @bundle.is_bundle? && (@bundle.has_outdated_purchases? || (include_earlier && @bundle.pre_bundle_purchases.exists?))
      @bundle.update!(has_outdated_purchases: false) if @bundle.has_outdated_purchases?
      UpdateBundlePurchasesContentJob.perform_async(@bundle.id, include_earlier)
      notice = if include_earlier
        "We're giving your customers access. Until we finish, this page may still ask you to update. Check back later for anyone we couldn't include."
      else
        "Queued an update to the content of all outdated purchases."
      end
      redirect_to edit_bundle_content_path(@bundle.external_id), notice:, status: :see_other
    else
      redirect_to edit_bundle_content_path(@bundle.external_id), alert: "This bundle has no purchases with outdated content."
    end
  end

  # Not part of `update`: the form only holds the products.
  def remove_text
    e404 unless @bundle.is_bundle? && Feature.active?(:bundle_pages, @bundle.user)

    Bundle::PageText.new(@bundle).remove!

    render json: { success: true }
  end

  private
    def content_permitted_params
      params.permit(products: %i[product_id variant_id quantity position]).fetch(:products, [])
    end

    def search_results
      @search_results ||= BundleSearchProductsService.new(
        bundle: @bundle,
        seller: current_seller,
        query: params[:query].presence,
        page: params[:page].presence || 1,
        all: params[:all] == "true"
      ).call
    end
end
