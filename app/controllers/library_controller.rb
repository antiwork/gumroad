# frozen_string_literal: true

class LibraryController < Sellers::BaseController
  layout "inertia"

  skip_before_action :check_suspended

  before_action :check_user_confirmed, only: [:index]
  before_action :set_purchase, only: [:archive, :unarchive, :delete]

  RESEND_CONFIRMATION_EMAIL_TIME_LIMIT = 24.hours
  private_constant :RESEND_CONFIRMATION_EMAIL_TIME_LIMIT

  MAX_TRACKED_PURCHASE_ANALYTICS = 50
  private_constant :MAX_TRACKED_PURCHASE_ANALYTICS

  MAX_BULK_DOWNLOAD_PURCHASES = 100

  def index
    authorize Purchase

    set_meta_tag(title: "Library")
    presenter = LibraryPresenter.new(logged_in_user)

    render inertia: "Library/Index", props: presenter.library_props(
      page: string_param(:page),
      sort: string_param(:sort),
      query: string_param(:query),
      creator_ids: string_param(:creators).split(","),
      bundle_ids: string_param(:bundles).split(","),
      show_archived_only: params[:show_archived_only] == "true",
      subscriptions_only: params[:subscriptions_only] == "true",
    ).merge(
      purchase_analytics: purchase_analytics_props,
      receipt_purchases: presenter.receipt_purchases(tracked_purchase_external_ids),
      bulk_download: bulk_download_enabled? ? { max_purchases: MAX_BULK_DOWNLOAD_PURCHASES } : nil,
      open_files_action: Feature.active?(LibraryPresenter::OPEN_FILES_ACTION_FEATURE, logged_in_user),
      **transfer_props,
    )
  end

  def download_files
    authorize Purchase, :index?
    return e404 unless bulk_download_enabled?

    external_ids = string_param(:purchase_ids).split(",").first(MAX_BULK_DOWNLOAD_PURCHASES)
    render json: LibraryPresenter.new(logged_in_user).bulk_download_files(external_ids)
  end

  def archive
    authorize @purchase

    @purchase.update!(is_archived: true)

    redirect_to library_path, notice: "Product archived!", status: :see_other
  end

  def unarchive
    authorize @purchase

    @purchase.update!(is_archived: false)

    redirect_to library_path, notice: "Product unarchived!", status: :see_other
  end

  def delete
    authorize @purchase

    @purchase.update!(is_deleted_by_buyer: true)

    redirect_to library_path, notice: "Removed from your library!", status: :see_other
  end

  private
    # Every filter param is a scalar in the URLs the page builds. An array- or hash-shaped one is
    # not a filter to honour, and reaches String-only code (sanitize_sql_like, to_i) if passed on.
    def string_param(name)
      value = params[name]
      value.is_a?(String) ? value : ""
    end

    def bulk_download_enabled?
      Feature.active?(:library_bulk_download, logged_in_user)
    end

    def tracked_purchase_external_ids
      raw_ids = params[:purchase_id]
      (raw_ids.is_a?(Array) ? raw_ids : Array(raw_ids))
        .select { |id| id.is_a?(String) }
        .first(MAX_TRACKED_PURCHASE_ANALYTICS)
    end

    def transfer_props
      enabled = LibraryTransfer.enabled_for?(logged_in_user)
      pending = LibraryTransfer.pending_for(logged_in_user) if enabled
      {
        can_transfer: enabled,
        pending_transfer: pending && { to_email: pending.to_email, product_name: pending.product_name },
      }
    end

    def purchase_analytics_props
      external_ids = tracked_purchase_external_ids
      return {} if external_ids.empty?

      logged_in_user.purchases.by_external_ids(external_ids).each_with_object({}) do |purchase, props|
        analytics = PurchaseSellerAnalyticsPresenter.new(purchase).props
        props[purchase.external_id] = analytics if analytics
      end
    end

    def set_purchase
      @purchase = logged_in_user.purchases.find_by_external_id!(params[:id])
    end

    def check_user_confirmed
      return if logged_in_user.confirmed?

      if logged_in_user.confirmation_sent_at.blank? || logged_in_user.confirmation_sent_at < RESEND_CONFIRMATION_EMAIL_TIME_LIMIT.ago
        # resend_confirmation_instructions clears any stale SendGrid suppression
        # on the address first, so this resend can't be silently dropped.
        logged_in_user.resend_confirmation_instructions
      end

      flash.keep(:alert)
      flash[:warning] = "Please check your email to confirm your address before you can see that."

      redirect_to settings_main_path
    end
end
