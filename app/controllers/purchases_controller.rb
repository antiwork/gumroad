# frozen_string_literal: true

class PurchasesController < ApplicationController
  include CurrencyHelper, PreorderHelper, RecommendationType, VerifyCheckoutRecaptcha, ProcessRefund, TransferredPurchaseAccess
  include Order::ResponseHelpers
  include SubscriptionManageAccess
  include OptOutRetry
  include SendsTempfile
  SEARCH_RESULTS_PER_PAGE = 100
  MAX_CONFIRMATION_EMAILS_PER_HOUR = 5
  # ES rejects from + size past index.max_result_window, and a negative from outright.
  MAX_RESULT_WINDOW = 10_000

  PARAM_TO_ATTRIBUTE_MAPPINGS = {
    friend: :friend_actions,
    plugins: :purchaser_plugins,
    vat_id: :business_vat_id,
    is_preorder: :is_preorder_authorization,
    cc_zipcode: :credit_card_zipcode,
    tax_country_election: :sales_tax_country_code_election,
    stripe_setup_intent_id: :processor_setup_intent_id
  }

  PARAMS_TO_REMOVE_IF_BLANK = [:full_name, :email]

  PUBLIC_ACTIONS = %i[
    confirm subscribe unsubscribe receipt resend_receipt
    update_subscription charge_preorder confirm_receipt_email
  ].freeze
  before_action :authenticate_mobile_export!, only: :export
  before_action :authenticate_user!, except: PUBLIC_ACTIONS
  after_action :verify_authorized, except: PUBLIC_ACTIONS

  before_action :authenticate_subscription!, only: %i[update_subscription]
  before_action :authenticate_preorder!, only: %i[charge_preorder]
  before_action :validate_purchase_request, only: [:update_subscription, :charge_preorder]
  before_action :set_purchase, only: %i[
    update resend_receipt change_can_contact cancel_preorder_by_seller receipt
    revoke_access undo_revoke_access confirm_receipt_email
  ]
  before_action :verify_receipt_resend_access!, only: :resend_receipt
  around_action :limit_receipt_resends, only: :resend_receipt
  before_action :verify_current_seller_is_seller_for_purchase, only: %i[update change_can_contact cancel_preorder_by_seller revoke_access undo_revoke_access]
  skip_before_action :set_analytics_meta_tags, only: %i[receipt confirm_receipt_email]
  before_action :set_purchase_analytics_meta_tags, only: :confirm_receipt_email
  before_action :hide_layouts, only: %i[subscribe unsubscribe receipt confirm_receipt_email]
  before_action :set_noindex_header, only: [:receipt, :confirm_receipt_email]

  # #confirm reads back the purchase the buyer's own checkout request just created.
  around_action :use_primary_database, only: :confirm

  def confirm
    @purchase = Purchase.find_by_secure_external_id(params[:id], scope: "confirm")
    e404 unless @purchase

    service = Purchase::ConfirmService.new(purchase: @purchase, params:)
    error = service.perform

    if error
      render_error(error, purchase: @purchase)
    else
      create_purchase_event(@purchase) unless service.already_completed? && purchase_event_recorded?(@purchase)
      handle_recommended_purchase(@purchase) if @purchase.was_product_recommended

      render_create_success(@purchase)
    end
  end

  def unsubscribe
    @purchase = Purchase.find_by_secure_external_id(params[:id], scope: "unsubscribe")

    # If the confirmation_text is present, we are here from secure_redirect_controller#create.
    # There's a chance Charge#id is used instead of Purchase#id in the original unsubscribe URL.
    # We need to look up the purchase by Charge#id in that case.
    if params[:confirmation_text].present? && @purchase.present? && @purchase.email != params[:confirmation_text]
      @purchase = Purchase.find_by(id: @purchase.charge.id) if @purchase.charge.present?
      if @purchase&.email != params[:confirmation_text]
        Rails.logger.info("[Error unsubscribing buyer] purchase: #{@purchase&.id}, confirmation_text: #{params[:confirmation_text]}")
        return redirect_to(root_path)
      end
    end

    if @purchase.present?
      begin
        Follower.with_opt_out_lock_wait { @purchase.unsubscribe_buyer }
      rescue ActiveRecord::LockWaitTimeout
        # A post handoff is holding their follow, which is unchanged; the purchases may already be opted out, and a
        # retry finishes the unsubscribe.
        retry_opt_out_later(retry_page: true)
      end
      return
    end

    # Fall back to legacy external_id and initiate secure redirect flow
    purchase = Purchase.find_by_external_id(params[:id])
    charge = Charge.find_by_external_id(params[:id])
    e404 if purchase.blank? && charge.blank?

    confirmation_emails = Set.new
    if charge.present? && charge.successful_purchases.any?
      confirmation_emails += charge.successful_purchases.map(&:email)
      unless purchase.present?
        purchase = charge.successful_purchases.last
      end
    end
    confirmation_emails << purchase.email

    if confirmation_emails.any?
      destination_url = unsubscribe_purchase_url(id: purchase.secure_external_id(scope: "unsubscribe", expires_at: 2.days.from_now))

      # Bundle confirmation_text and destination into a single encrypted payload
      secure_payload = {
        destination: destination_url,
        confirmation_texts: confirmation_emails.to_a,
        created_at: Time.current.to_i,
        send_confirmation_text: true
      }
      encrypted_payload = SecureEncryptService.encrypt(secure_payload.to_json)

      message = "Please enter your email address to unsubscribe"
      error_message = "Email address does not match"
      field_name = "Email address"

      redirect_to secure_url_redirect_path(
        encrypted_payload: encrypted_payload,
        message: message,
        field_name: field_name,
        error_message: error_message
      )
      return
    end

    e404
  end

  def subscribe
    (@purchase = Purchase.find_by_external_id(params[:id])) || e404

    # GET renders a confirmation page; the state change only happens on POST.
    # Mail clients and security scanners prefetch GET links in emails, which used to
    # silently re-opt buyers back into a creator's emails after they unsubscribed.
    return unless request.post?

    # Each save schedules RefreshAudienceMemberJob after commit; until_executing coalesces
    # queued refreshes for the same buyer without dropping a change that lands mid-run.
    Purchase.where(email: @purchase.email, seller_id: @purchase.seller_id, can_contact: false).find_each do |purchase|
      purchase.can_contact_reason = nil
      purchase.update!(can_contact: true)
    rescue ActiveRecord::RecordInvalid
      # Mirrors `Purchase#unsubscribe_buyer`. Some old purchase rows no longer pass today's
      # validations, and letting one of them raise here would abort the loop and leave the
      # buyer's remaining rows marked uncontactable — a half-resubscribed state that keeps
      # them out of the creator's audience.
      Rails.logger.info "Could not update purchase (#{purchase.id}) with validations turned on. Re-subscribing the buyer without running validations."

      purchase.can_contact = true
      purchase.can_contact_reason = nil
      purchase.save(validate: false)
    end
    @subscribed = true
  end

  def charge_preorder
    return render json: { success: true, next: @preorder.link.long_url } if @preorder.state != "authorization_successful"

    card_data_handling_mode = CardParamsHelper.get_card_data_handling_mode(params)
    card_data_handling_error = CardParamsHelper.check_for_errors(params)
    card_saved = false
    unless card_data_handling_error || use_existing_card?
      chargeable = CardParamsHelper.build_chargeable(params)
      if chargeable
        card = CreditCard.create(chargeable, card_data_handling_mode, nil)
        card_saved = card.errors.empty?
        @preorder.credit_card = card if card_saved
        @preorder.save
      end
    end

    purchase_params = {
      card_data_handling_mode:,
      card_data_handling_error:
    }

    purchase = @preorder.charge!(ip_address: request.remote_ip, browser_guid: cookies[:_gumroad_guid], purchase_params:)
    success = purchase&.successful? || purchase&.pending_buyer_presentment_settlement? || false
    log_new_card_outcome(card_saved:, success:)
    if success
      @preorder.mark_charge_successful! if purchase.successful?
      return render json: { success: true, next: @preorder.link.long_url }
    end

    render json: { success: false, error_message: PurchaseErrorCode.customer_error_message(card_data_handling_error&.error_message) }
  end

  def update_subscription
    previous_card_id = @subscription.credit_card_id
    # The seller's server gives out this link, so the member may not be the one who uses it.
    # A link that has expired counts too: the page still says that it asks first.
    opened_by_seller = params[:manage_session].present?
    subscription_params = permitted_subscription_params
    # The email that asks the member goes to this address, so the page cannot change it first.
    subscription_params[:contact_info]&.delete(:email) if opened_by_seller
    result =
      Subscription::UpdaterService.new(subscription: @subscription,
                                       gumroad_guid: cookies[:_gumroad_guid],
                                       params: subscription_params,
                                       logged_in_user:,
                                       remote_ip: request.remote_ip,
                                       manage_cookie_verified: true,
                                       member_confirms_raises: opened_by_seller).perform

    unless use_existing_card?
      # Read from the database: a failed update rolls the card back, but a pending mandate keeps it.
      card_saved = Subscription.where(id: @subscription.id).pick(:credit_card_id) != previous_card_id
      log_new_card_outcome(card_saved:, success: result[:success])
    end
    result = ask_member_to_confirm(result) if result[:requires_member_confirmation]

    render json: result
  end

  def search
    authorize [:audience, Purchase], :index?

    per_page = SEARCH_RESULTS_PER_PAGE
    # A malformed or zero page would send ES a negative offset (400) and a page past the last
    # window an out-of-range one, so clamp into the legal window instead of failing the request.
    page = scalar_page_param.to_i.clamp(1, MAX_RESULT_WINDOW / per_page)
    offset = (page - 1) * per_page
    query = params[:query].to_s.strip

    search_options = {
      seller: current_seller,
      seller_query: query,
      state: Purchase::ALL_SUCCESS_STATES,
      exclude_non_original_subscription_purchases: true,
      exclude_commission_completion_purchases: true,
      from: offset,
      size: per_page,
      sort: [:_score, { created_at: :desc }, { id: :desc }]
    }
    # Preload refunds: the v2 serializer's amount_refundable_in_currency sums refunds
    # per purchase, and Refund#effective?/loaded? uses the in-memory association when
    # present — without this, each serialized row issues its own SUM query.
    # buyer_presentment itself is Sales-API-only (include_buyer_presentment option),
    # so no presentment preloads are needed here.
    purchases_records = PurchaseSearchService.search(search_options).records.
      includes(:refunds).load

    imported_customers_records = current_seller.imported_customers.alive.
      where("email LIKE ?", "%#{query}%").
      order(id: :desc).limit(per_page).offset(offset).
      load

    result = purchases_records + imported_customers_records

    can_ping = current_seller.urls_for_ping_notification(ResourceSubscription::SALE_RESOURCE_NAME).size > 0

    render json: result.as_json(include_receipt_url: true, include_ping: { value: can_ping }, version: 2, include_variant_details: true, query:, pundit_user:)
  end

  def update
    authorize [:audience, @purchase]

    email = scalar_string_param(:email)
    @purchase.email = email.strip if email.present?
    @purchase.full_name = params[:full_name] if params[:full_name].present?
    @purchase.street_address = params[:street_address] if params[:street_address].present?
    @purchase.city = params[:city] if params[:city].present?
    @purchase.state = params[:state] if params[:state].present?
    @purchase.zip_code = params[:zip_code] if params[:zip_code].present?
    @purchase.country = Compliance::Countries.find_by_name(params[:country])&.common_name if params[:country].present?
    @purchase.quantity = scalar_param(:quantity) if @purchase.is_multiseat_license? && scalar_param(:quantity).to_i > 0
    @purchase.save

    if email.present? && @purchase.is_bundle_purchase?
      @purchase.product_purchases.each { _1.update!(email:) }
    end

    giftee_email = scalar_string_param(:giftee_email)
    if giftee_email && @purchase.gift
      gift = @purchase.gift
      giftee_purchase = gift.giftee_purchase

      gift.giftee_email = giftee_email
      gift.save!

      # A gift can lack a linked giftee purchase; then only gift.giftee_email changes and nothing is re-sent.
      if giftee_purchase.present?
        giftee_purchase.email = giftee_email
        giftee_purchase.save!

        giftee_purchase.resend_receipt
      end
    end

    if @purchase.errors.empty?
      render json: { success: true, purchase: @purchase.as_json(pundit_user:) }
    else
      render json: { success: false }
    end
  end

  def refund
    authorize [:audience, Purchase]
    process_refund(seller: current_seller, user: logged_in_user, purchase_external_id: params[:id], amount: params[:amount], impersonating: impersonating?)
  end

  def revoke_access
    authorize [:audience, @purchase]

    @purchase.revoke_access!
    head :no_content
  end

  def undo_revoke_access
    authorize [:audience, @purchase]

    @purchase.restore_access!
    head :no_content
  end

  def resend_receipt
    return e404 if receipt_orderable_missing?(@purchase)

    if logged_in_user&.member_of?(@purchase.seller)
      ReceiptResendThrottle.with_slot(@purchase.seller_id) { @purchase.resend_receipt }
    else
      @purchase.resend_receipt
    end
    head :no_content
  rescue ReceiptResendThrottle::Exceeded => e
    response.set_header("Retry-After", e.retry_after.to_s)
    head :too_many_requests
  rescue *REDIS_TRANSPORT_ERRORS => e
    # The enqueue is the whole request: answer "try again" rather than claim the receipt was sent.
    ErrorNotifier.notify(e, purchase_id: @purchase.id)
    head :service_unavailable
  end

  def change_can_contact
    authorize [:audience, @purchase]

    @purchase.can_contact = ActiveModel::Type::Boolean.new.cast(params[:can_contact])
    @purchase.save!

    head :no_content
  end

  def cancel_preorder_by_seller
    authorize [:audience, @purchase]

    if @purchase.preorder.mark_cancelled
      render json: { success: true }
    else
      render json: { success: false }
    end
  end

  def confirm_receipt_email
    set_meta_tag(title: "Confirm Email")
    @hide_layouts = true
  end

  def receipt
    email_matches = params[:email].present? && ActiveSupport::SecurityUtils.secure_compare(@purchase.email.downcase, params[:email].to_s.strip.downcase)
    if email_matches && transferred_away?(@purchase)
      return deny_transferred_purchase(page_path: request.fullpath, confirm_path: confirm_receipt_email_purchase_path(@purchase.external_id))
    end

    if (@purchase.purchaser && @purchase.purchaser == logged_in_user) ||
       (logged_in_user && logged_in_user.is_team_member?) ||
       email_matches
      return e404 if receipt_orderable_missing?(@purchase)

      whole_order_charge = @purchase.whole_order_receipt_charge
      message = if whole_order_charge
        CustomerMailer.receipt(nil, whole_order_charge.id, for_email: false)
      else
        # Another email's items are on this charge, so show only what this email bought.
        CustomerMailer.receipt(@purchase.id, for_email: false, single_purchase: true)
      end
      # Generate the same markup used in the email
      Premailer::Rails::Hook.perform(message)

      render html: message.html_part.body.raw_source.html_safe, layout: false
    else
      if params[:email].present?
        flash[:alert] = "Wrong email. Please try again."
      end
      redirect_to confirm_receipt_email_purchase_path(@purchase.external_id)
    end
  end

  # A malformed date filter used to reach the service unparsed and raise out of `Date.parse`, which
  # answered a 500 page on the seller's own session. Reject it rather than dropping the filter: a
  # silently dropped range would send a seller who asked for one week a CSV of every sale they have.
  def export
    authorize [:audience, Purchase], :index?

    filters = params.slice(:start_time, :end_time, :product_ids, :variant_ids)
    [:start_time, :end_time].each do |key|
      next if filters[key].blank?
      return render json: { success: false, error: "Invalid #{key}." }, status: :bad_request if DateParamParsing.parse(filters[key]).nil?
    end

    tempfile = Exports::PurchaseExportService.export(
      seller: current_seller,
      recipient: impersonating_user || logged_in_user,
      filters:,
      force_async: params[:force_async].present?,
      in_seller_time_zone: params[:in_seller_time_zone].present?,
    )

    if tempfile
      send_tempfile tempfile
    elsif request.format.json?
      # The analytics dashboard enqueues this export from JS and only tells the seller their CSV
      # is coming once it succeeds, so it needs an answer rather than a redirect to a whole page.
      render json: { success: true }
    else
      redirect_to customers_path, notice: "You will receive an email in your inbox with the data you've requested shortly.", status: :see_other
    end
  end

  protected
    def authenticate_mobile_export!
      return if user_signed_in?
      return if params[:access_token].blank?
      return unless mobile_export_token_matches?

      doorkeeper_authorize! :creator_api
      return if performed?
      return if current_api_user.blank?

      sign_in_current_api_user
      @_current_seller ||= current_api_user
    end

    def mobile_export_token_matches?
      mobile_token = params[:mobile_token].to_s
      expected_token = Api::Mobile::BaseController::MOBILE_TOKEN

      mobile_token.bytesize == expected_token.bytesize &&
        ActiveSupport::SecurityUtils.secure_compare(mobile_token, expected_token)
    end

    def verify_receipt_resend_access!
      user = logged_in_user
      return if user.present? && (current_seller == @purchase.seller || @purchase.purchaser == user || user.is_team_member?)

      # The download page works for guest buyers. Its token is separate from the purchase ID
      # and may point to an earlier purchase in the same subscription or bundle.
      token = params[:download_token]
      return e404 unless token.is_a?(String) && token.present?

      redirect = UrlRedirect.find_by(token:)
      e404 unless redirect&.purchase&.receipt_purchase&.id == @purchase.id
    end

    def limit_receipt_resends
      user = logged_in_user
      actor = user&.member_of?(@purchase.seller) || user&.is_team_member? ? :seller : :buyer
      PurchaseReceiptResendThrottle.with_slot(@purchase.id, actor:) do
        yield
        # A gift sender can receive a receipt even if the second enqueue fails.
        response.status == 204 || @purchase.receipt_resend_enqueued?
      end
    rescue PurchaseReceiptResendThrottle::Exceeded => e
      response.set_header("Retry-After", e.retry_after.to_s)
      render json: { error: "You’ve reached the limit for this receipt.", retry_after: e.retry_after }, status: :too_many_requests
    rescue *REDIS_TRANSPORT_ERRORS => e
      ErrorNotifier.notify(e, purchase_id: @purchase.id)
      head :service_unavailable
    end

    def verify_current_seller_is_seller_for_purchase
      e404_json if @purchase.nil? || @purchase.seller != current_seller
    end

    def validate_purchase_request
      # Don't allow the purchase to go through if the buyer is a bot. Pretend that the purchase succeeded instead.
      return render json: { success: true } if is_bot?

      # Don't allow the purchase to go through if cookies are disabled and it's a paid purchase
      contains_paid_purchase = if params[:line_items].present?
        params[:line_items].any? { |product_params| product_params[:perceived_price_cents] != "0" }
      else
        params[:perceived_price_cents] != "0"
      end
      browser_guid = cookies[:_gumroad_guid]
      return render_error("Cookies are not enabled on your browser. Please enable cookies and refresh this page before continuing.") if contains_paid_purchase && browser_guid.blank?

      # Verify reCAPTCHA response
      if skip_recaptcha?
        @recaptcha_outcome = "skipped"
      elsif redeem_new_card_recaptcha_pass?
        @recaptcha_outcome = "pass"
      elsif spent_checkout_recaptcha_pass?
        @recaptcha_outcome = "pass_refused"
        log_new_card_outcome(card_saved: false, success: false)
        render_recaptcha_required
      elsif valid_recaptcha_response_and_hostname?(site_key: GlobalConfig.get("RECAPTCHA_MONEY_SITE_KEY"))
        @recaptcha_outcome = "accepted"
      else
        @recaptcha_outcome = "refused"
        log_new_card_outcome(card_saved: false, success: false)
        render_error(recaptcha_failure_message)
      end
    end

    # A pass vouches for the new card of a membership, never for a change that keeps the saved card.
    def redeem_new_card_recaptcha_pass?
      return false if action_name != "update_subscription" || use_existing_card?

      redeem_checkout_recaptcha_pass?(purpose: CheckoutRecaptchaPass::SUBSCRIPTION, delivers_free_products: false)
    end

    # The [recaptcha_score] line does not say which action or record the CAPTCHA was for.
    # "accepted" includes failing open when Google errors. "skipped" means a wallet payment, or no site key
    # outside production.
    # "pass" means the CAPTCHA ran at the card setup. "pass_refused" means that pass had expired, was already
    # used or did not cover this card, so the page runs a new CAPTCHA and submits again.
    def log_new_card_outcome(card_saved:, success:)
      return if use_existing_card?

      record = @subscription || @preorder
      Rails.logger.info(
        "[new_card_recaptcha] action=#{action_name} id=#{record.external_id} " \
        "recaptcha=#{@recaptcha_outcome} card_saved=#{card_saved} success=#{success}"
      )
    end

    def render_create_success(purchase)
      render json: purchase.purchase_response
    end

    def render_error(error_message, purchase: nil)
      render json: error_response(error_message, purchase:)
    end

    def handle_recommended_purchase(purchase)
      return unless purchase.successful? || purchase.preorder_authorization_successful? || purchase.is_free_trial_purchase?

      if RecommendationType.is_product_recommendation?(purchase.recommended_by)
        recommendation_type = RecommendationType::PRODUCT_RECOMMENDATION
        recommended_by_link = Link.find_by(unique_permalink: purchase.recommended_by)
      else
        recommendation_type = purchase.recommended_by
        recommended_by_link = nil
      end

      purchase_info_params = {
        purchase:,
        recommended_link: purchase.link,
        recommended_by_link:,
        recommendation_type:,
        recommender_model_name: purchase.recommender_model_name,
      }

      if purchase.was_discover_fee_charged?
        purchase_info_params[:discover_fee_per_thousand] = purchase.link.discover_fee_per_thousand
      end

      RecommendedPurchaseInfo.create!(purchase_info_params)
    end

    def permitted_subscription_params
      params.except("g-recaptcha-response").permit(:id, :price_id, :card_data_handling_mode, :card_country, :card_country_source,
                                                   :stripe_payment_method_id, :stripe_customer_id, :stripe_setup_intent_id, :paymentToken, :billing_agreement_id, :visual,
                                                   :braintree_device_data, :braintree_transient_customer_store_key, :use_existing_card,
                                                   :price_range, :perceived_price_cents, :perceived_upgrade_price_cents, :quantity, :keep_current_plan,
                                                   :declined, stripe_error: {}, variants: [], contact_info: [:email, :full_name,
                                                                                                             :street_address, :city, :state, :zip_code, :country]).to_h
    end

    def hide_layouts
      @body_id = "app"
      @on_purchases_page = @hide_layouts = true
    end

    def ask_member_to_confirm(result)
      requested = result[:requested]
      count = $redis.eval(Throttling::OPEN_WINDOW_SCRIPT, keys: [RedisKey.membership_confirmation_emails(@subscription.id)], argv: [1.hour.to_i]).to_i
      if count > MAX_CONFIRMATION_EMAILS_PER_HOUR
        return { success: false, error_message: "We can't email another link yet. Open the latest one and make your change there." }
      end

      CustomerLowPriorityMailer.subscription_change_confirmation(@subscription.id, requested:).deliver_later(queue: "critical")
      address = EmailRedactorService.redact(@subscription.email)
      result.except(:requested).merge(error_message: "We emailed a link to #{address}. Open it to confirm.")
    end

    def authenticate_subscription!
      @subscription = Subscription.find_by_external_id!(params[:id])
      e404 unless manages_subscription?(@subscription)
    end

    def authenticate_preorder!
      @preorder = Preorder.find_by_external_id(params[:id])
      e404 if @preorder.blank?
    end

    # A page, quantity or email can arrive as a nested query (`?page[a]=1`), which Rails
    # parses to ActionController::Parameters or an Array; only a scalar carries a value, so
    # anything else is treated as absent (first page, unchanged field).
    def scalar_page_param
      page = params[:page]
      page if page.is_a?(String) || page.is_a?(Integer)
    end

    def scalar_string_param(key)
      value = params[key]
      value if value.is_a?(String)
    end

    def scalar_param(key)
      value = params[key]
      value if value.is_a?(String) || value.is_a?(Integer)
    end

    # Read and cast the way Subscription::UpdaterService sees it, so the CAPTCHA is never skipped for a card
    # that gets saved. `permit` drops a nested value, which would otherwise cast to true.
    def use_existing_card?
      ActiveModel::Type::Boolean.new.cast(params.slice(:use_existing_card).permit(:use_existing_card)[:use_existing_card])
    end

    def skip_recaptcha?
      site_key = GlobalConfig.get("RECAPTCHA_MONEY_SITE_KEY")

      return true if (Rails.env.development? || Rails.env.test?) && site_key.blank?
      # A seller's API key can open a session, so a script must not change what a saved card pays.
      return false if params[:manage_session].present?
      # Saving a new card needs the CAPTCHA even when nothing is due today: the card is checked with its
      # issuer either way.
      return true if use_existing_card?
      return true if valid_wallet_payment?

      false
    end

    def set_purchase_analytics_meta_tags
      set_analytics_meta_tags(seller: @purchase.seller)
    end

    # The receipt/resend paths resolve a Chargeable that can promote a charge-backed
    # purchase to its Order. When that Order has no successful purchase, the orderable
    # has no buyer email and rendering/sending the receipt raises NoMethodError (see
    # gumroad-private#483 / Sentry GUMROAD-4D). Treat that as a missing receipt (404)
    # rather than 500ing. Order#email is nil-safe as of this change.
    def receipt_orderable_missing?(purchase)
      Charge::Chargeable.find_by_purchase_or_charge!(purchase:).orderable.email.blank?
    rescue ActiveRecord::RecordNotFound
      true
    end
end
