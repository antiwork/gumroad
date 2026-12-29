# frozen_string_literal: true

class Api::Internal::Admin::BaseController < Api::Internal::BaseController
  include AdminActor
  include AfterCommitEverywhere

  ADMIN_AUDIT_REDACTED_PARAM_PATTERN = /password|secret|token|two_factor|otp|webhook_url|license_key|email/i
  ADMIN_AUDIT_ACTION_REDACTED_PARAM_KEYS = {
    "purchases.reassign" => %w[from to],
    # The counter-notice carries the counter-notifier's name and address; the report keeps it.
    "piracy_reports.counter_notice" => %w[body],
    # The id is the buyer's access token; target_external_id already names the redirect.
    "url_redirects.grant_download" => %w[id],
    "url_redirects.revoke_download" => %w[id],
    # A signed authorization; the audit row keeps the snapshot's request id instead.
    "low_balance_probation_recoveries.execute" => %w[snapshot]
  }.freeze
  # Some params match the redaction pattern above but are the very thing the
  # audit row exists to record. For SendGrid suppression removal the email
  # address is the subject of the write — redacting it would leave an audit row
  # that says a suppression was removed without saying for whom.
  ADMIN_AUDIT_ACTION_UNREDACTED_PARAM_KEYS = {
    "sendgrid_emails.remove_suppression" => %w[email],
    "stranded_buyers.recover" => %w[email],
    # The law firm's address is what the notice is about: an audit row that hid it would record
    # that a seller was notified without recording who the notice points them at.
    "stripe_restraint_notices.create" => %w[firm_email]
  }.freeze
  ADMIN_AUDIT_ACTIONS_ALLOWING_NULL_TARGET = %w[
    low_balance_probation_recoveries.execute
    low_balance_probation_recoveries.preview
    products.file_download_url
    products.hold_sales
    products.release_sales_hold
    purchases.reassign
    purchases.resend_all_receipts
    sendgrid_emails.remove_suppression
    stranded_buyers.recover
  ].freeze
  ADMIN_PURCHASE_INCLUDES = [:link, :seller, :refunds, { affiliate_credit: :affiliate_user }, :early_fraud_warning, :disputes, :merchant_account].freeze
  USER_LOOKUP_BAD_REQUEST_MESSAGE = "email, user_id, or username is required"
  USER_ID_REQUIRED_MESSAGE = "user_id is required for mutating admin actions. " \
    "Use /internal/admin/users/info to look up the user_id by email or username."
  private_constant :USER_LOOKUP_BAD_REQUEST_MESSAGE, :USER_ID_REQUIRED_MESSAGE

  # Each controller accepts tokens of exactly one scope, so a narrow-scope token (the piracy
  # agent's) can never reach the general admin endpoints, and the reverse. Narrow-scope tokens are
  # minted from the console, but auth#revoke and auth#rotate can kill or replace one by external id.
  class_attribute :required_token_scope, default: AdminApiToken::ADMIN_SCOPE

  skip_before_action :verify_authenticity_token
  before_action :verify_authorization_header!
  before_action :authorize_admin_token!

  private
    def authorize_admin_token!
      token = bearer_token
      admin_api_token = AdminApiToken.authenticate(token)
      return render_invalid_authorization unless admin_api_token
      # Closing an account revokes the actor's tokens, but a token can also outlive a closure that
      # did not run through User#deactivate!, so the actor itself is checked on every request.
      return render_invalid_authorization unless admin_api_token.actor_user&.alive?
      return render_insufficient_scope unless admin_api_token.scope == required_token_scope

      set_current_admin_actor!(admin_api_token.actor_user, admin_token: admin_api_token)
      admin_api_token.record_used! if record_admin_token_use?
    end

    # A controller can skip the usage stamp for requests that must write nothing, such as previews.
    def record_admin_token_use?
      true
    end

    def require_per_actor_token!
      return if Current.admin_token.present? && !Current.admin_token.legacy_admin_token?

      render json: { success: false, message: "per-actor admin token is required" }, status: :unauthorized
    end

    def verify_authorization_header!
      render json: { success: false, message: "unauthenticated" }, status: :unauthorized if request.authorization.nil?
    end

    def bearer_token
      authorization_header = request.authorization.to_s
      authorization_header.match(/\ABearer (.+)\z/)&.[](1)
    end

    def render_invalid_authorization
      render json: { success: false, message: "authorization is invalid" }, status: :unauthorized
    end

    def render_insufficient_scope
      render json: { success: false, message: "token scope does not allow this endpoint" }, status: :forbidden
    end

    def serialize_admin_actor(admin_actor)
      {
        external_id: admin_actor.external_id,
        name: admin_actor.name.presence || admin_actor.email,
        email: admin_actor.email
      }
    end

    def serialize_admin_token(admin_api_token)
      {
        external_id: admin_api_token.external_id,
        expires_at: admin_api_token.expires_at&.as_json
      }
    end

    def current_admin_actor_id
      Current.admin_actor.id
    end

    def find_internal_admin_user_for_read_or_render(include_deleted: false)
      unless params[:email].present? || internal_admin_user_id_param.present? || params[:username].present?
        render json: { success: false, message: USER_LOOKUP_BAD_REQUEST_MESSAGE }, status: :bad_request
        return
      end

      user = internal_admin_user_for(include_deleted:)
      return user if user.present?

      render json: { success: false, message: "User not found" }, status: :not_found
      nil
    end

    # Write-path user lookup. Defaults to alive users only so mutations can't
    # silently target soft-deleted accounts. Pass include_deleted: true only for
    # writes that are safe on deleted accounts (currently just admin comments,
    # which are an audit trail and don't mutate the user row itself).
    def find_internal_admin_user_for_write_or_render(include_deleted: false)
      if params[:user_id].blank?
        render_internal_admin_user_id_required
        return
      end

      scope = include_deleted ? User : User.alive
      user = scope.find_by(external_id: params[:user_id])
      if user.blank?
        render json: { success: false, message: "User not found" }, status: :not_found
        return
      end

      return user if params[:expected_email].blank? || user.email.to_s.casecmp(params[:expected_email].to_s).zero?

      render json: { success: false, message: "expected_email does not match the user's current email" }, status: :conflict
      nil
    end

    def internal_admin_user_success_payload(user, payload = {})
      { success: true, user_id: user.external_id }.merge(payload)
    end

    def render_internal_admin_user_id_required
      render json: { success: false, message: USER_ID_REQUIRED_MESSAGE }, status: :bad_request
    end

    # `undo_record` is a callable, read after the write, that returns what the write changed.
    # It is stored without redaction, so it must not hold personal data.
    def record_admin_write(action:, target: nil, undo_record: nil)
      validate_admin_audit_target!(action:, target:)

      error = nil
      begin
        yield
      rescue => e
        error = e
        raise
      ensure
        write_admin_audit_log(action:, target:, error:, undo_record: undo_record&.call)
      end
    end

    def validate_admin_audit_target!(action:, target:)
      return if action.present? && (target.present? || ADMIN_AUDIT_ACTIONS_ALLOWING_NULL_TARGET.include?(action))

      raise ArgumentError, "admin write audit target is required for #{action.presence || "unknown action"}"
    end

    def write_admin_audit_log(action:, target:, error:, undo_record: nil)
      return if Current.admin_actor.blank? || Current.admin_token.blank?

      attributes = {
        actor_user_id: Current.admin_actor.id,
        admin_api_token_id: Current.admin_token.id,
        action:,
        target_type: admin_audit_target_type(target),
        target_id: target&.id,
        target_external_id: admin_audit_target_external_id(target),
        route: admin_audit_route,
        http_method: request.request_method,
        params_snapshot: admin_audit_params_snapshot(action).except("undo_record").merge({ "undo_record" => undo_record.presence }.compact),
        request_id: request.request_id,
        response_status: error.present? ? Rack::Utils.status_code(:internal_server_error) : response.status,
        error_class: error&.class&.name,
        created_at: Time.current
      }

      after_commit do
        AdminApiAuditLog.create!(attributes)
      rescue => e
        handle_admin_audit_log_failure(e, attributes)
      end
    end

    def admin_audit_route
      request.path
    end

    def admin_audit_target_type(target)
      target&.class&.base_class&.name
    end

    def admin_audit_target_external_id(target)
      return if target.blank?
      return target.external_id.to_s if target.respond_to?(:external_id) && target.external_id.present?

      target.external_id_numeric.to_s if target.respond_to?(:external_id_numeric) && target.external_id_numeric.present?
    end

    def handle_admin_audit_log_failure(error, attributes)
      Rails.logger.error("Failed to record admin audit log for #{attributes[:action]}: #{error.class.name}: #{error.message}")
      ErrorNotifier.notify(error) do |report|
        report.add_metadata(:admin_audit_log, attributes.except(:params_snapshot))
      end
    end

    def admin_audit_params_snapshot(action)
      redacted_admin_audit_value(params.to_unsafe_h.except("controller", "action", "format"), action:)
    end

    def redacted_admin_audit_value(value, key: nil, action:)
      return "[REDACTED]" if admin_audit_redacted_param_key?(key, action:)

      case value
      when ActionController::Parameters
        redacted_admin_audit_value(value.to_unsafe_h, key:, action:)
      when Hash
        value.to_h.each_with_object({}) do |(nested_key, nested_value), redacted|
          redacted[nested_key] = redacted_admin_audit_value(nested_value, key: nested_key, action:)
        end
      when Array
        value.map { redacted_admin_audit_value(_1, key:, action:) }
      else
        value
      end
    end

    def admin_audit_redacted_param_key?(key, action:)
      return false if ADMIN_AUDIT_ACTION_UNREDACTED_PARAM_KEYS.fetch(action, []).include?(key.to_s)

      key.to_s.match?(ADMIN_AUDIT_REDACTED_PARAM_PATTERN) ||
        ADMIN_AUDIT_ACTION_REDACTED_PARAM_KEYS.fetch(action, []).include?(key.to_s)
    end

    def internal_admin_user_id_param
      params[:user_id].presence || params[:external_id].presence
    end

    def internal_admin_user_for(include_deleted:)
      scope = include_deleted ? User : User.alive
      if internal_admin_user_id_param.present?
        scope.find_by(external_id: internal_admin_user_id_param)
      elsif params[:email].present?
        scope.by_email(params[:email]).first
      else
        Subdomain.find_seller_by_username(params[:username], scope:) ||
          scope.find_by(external_id: params[:username].to_s)
      end
    end

    def serialize_purchase(purchase, with_clusters: false, stripe_risk_level: nil, with_ping_deliveries: false)
      {
        id: purchase.external_id_numeric.to_s,
        email: purchase.email,
        seller_email: purchase.seller&.email,
        seller: serialize_purchase_seller(purchase),
        product_name: purchase.link&.name,
        link_name: purchase.link_name,
        product_id: purchase.link&.external_id_numeric&.to_s,
        formatted_total_price: purchase.formatted_total_price,
        price_cents: purchase.price_cents,
        currency_type: purchase.displayed_price_currency_type.to_s,
        amount_refundable_cents_in_currency: amount_refundable_cents_in_currency(purchase),
        purchase_state: purchase.purchase_state,
        refund_status: refund_status(purchase),
        chargeback_date: purchase.chargeback_date&.as_json,
        created_at: purchase.created_at.as_json,
        receipt_url: receipt_purchase_url(purchase.external_id, host: UrlService.domain_with_protocol, email: purchase.email),
        charge_processor: purchase.charge_processor_id,
        paypal_order_id: purchase.paypal_order_id,
        ip_address: purchase.ip_address,
        ip_country: purchase.ip_country,
        billing_country: purchase.country,
        card_country: purchase.card_country,
        country_mismatches: serialize_purchase_country_mismatches(purchase),
        card: serialize_purchase_card(purchase),
        dispute: serialize_purchase_latest_dispute(purchase),
        early_fraud_warning: serialize_purchase_early_fraud_warning(purchase),
        affiliate_credit: serialize_purchase_affiliate_credit(purchase),
        stripe_risk_level:,
      }.tap do |payload|
        refund_amount = refund_amount_cents(purchase)
        payload[:refund_amount] = refund_amount if refund_amount.positive?
        payload[:refund_date] = latest_refund(purchase)&.created_at&.as_json if payload[:refund_status].present?
        payload[:clusters] = serialize_purchase_clusters(purchase) if with_clusters
        payload[:ping_deliveries] = purchase.ping_deliveries.recent.limit(PingDelivery::MAX_RECENT).map(&:as_props) if with_ping_deliveries
      end
    end

    def serialize_purchases_with_risk_levels(purchases, **options)
      risk_levels = Radar::ChargeRiskLevelService.fetch_bulk(purchases)
      purchases.map do |purchase|
        serialize_purchase(purchase, stripe_risk_level: risk_levels[purchase.id], **options)
      end
    end

    def serialize_purchase_card(purchase)
      {
        bin: purchase.card_bin,
        type: purchase.card_type,
        visual: purchase.card_visual,
        expiry_month: purchase.card_expiry_month,
        expiry_year: purchase.card_expiry_year,
      }
    end

    def serialize_purchase_seller(purchase)
      seller = purchase.seller
      return nil if seller.blank?

      {
        id: seller.external_id,
        email: seller.email,
        name: seller.name,
      }
    end

    def serialize_purchase_country_mismatches(purchase)
      billing = normalize_country_to_alpha2(purchase.country)
      ip = normalize_country_to_alpha2(purchase.ip_country)
      card = normalize_country_to_alpha2(purchase.card_country)
      {
        billing_vs_ip: countries_differ?(billing, ip),
        billing_vs_card: countries_differ?(billing, card),
        ip_vs_card: countries_differ?(ip, card),
      }
    end

    def countries_differ?(a, b)
      return false if a.blank? || b.blank?

      a != b
    end

    def normalize_country_to_alpha2(value)
      return nil if value.blank?

      string = value.to_s
      return string.upcase if string.length == 2

      Compliance::Countries.find_by_name(string)&.alpha2 || string.upcase
    end

    def serialize_purchase_latest_dispute(purchase)
      dispute = if purchase.association(:disputes).loaded?
        purchase.disputes.max_by(&:created_at)
      else
        purchase.disputes.order(:created_at).last
      end
      return nil if dispute.nil?

      {
        id: dispute.external_id,
        state: dispute.state,
        reason: dispute.reason,
        charge_processor_dispute_id: dispute.charge_processor_dispute_id,
        created_at: dispute.created_at.as_json,
        initiated_at: dispute.initiated_at&.as_json,
        formalized_at: dispute.formalized_at&.as_json,
        won_at: dispute.won_at&.as_json,
        lost_at: dispute.lost_at&.as_json,
      }
    end

    def serialize_purchase_early_fraud_warning(purchase)
      efw = purchase.early_fraud_warning
      return nil if efw.nil?

      {
        id: efw.id.to_s,
        processor_id: efw.processor_id,
        fraud_type: efw.fraud_type,
        charge_risk_level: efw.charge_risk_level,
        actionable: efw.actionable,
        resolution: efw.resolution,
        resolution_message: efw.resolution_message,
        resolved_at: efw.resolved_at&.as_json,
        processor_created_at: efw.processor_created_at.as_json,
      }
    end

    def serialize_purchase_affiliate_credit(purchase)
      credit = purchase.affiliate_credit
      return nil if credit.nil?

      {
        amount_cents: credit.amount_cents,
        fee_cents: credit.fee_cents,
        basis_points: credit.basis_points,
        affiliate_user_id: credit.affiliate_user&.external_id,
      }
    end

    def serialize_purchase_clusters(purchase)
      {
        fingerprint_count: purchase_cluster_count(:stripe_fingerprint, purchase.stripe_fingerprint, purchase.id),
        browser_count: purchase_cluster_count(:browser_guid, purchase.browser_guid, purchase.id),
        ip_count: purchase_cluster_count(:ip_address, purchase.ip_address, purchase.id),
      }
    end

    def purchase_cluster_count(column, value, exclude_id)
      return nil if value.blank?

      Purchase.where(column => value).where.not(id: exclude_id).count
    end

    def serialize_payout(payment)
      bank_account = payment.bank_account
      {
        external_id: payment.external_id,
        amount_cents: payment.amount_cents,
        currency: payment.currency,
        state: payment.state,
        created_at: payment.created_at.as_json,
        processor: payment.processor,
        bank_account_visual: bank_account&.account_number_visual,
        paypal_email: payment.payment_address,
        trace_id: nil,
        stripe_transfer_id: payment.stripe_transfer_id,
        bank_account: serialize_payout_bank_account(bank_account)
      }
    end

    def serialize_payout_bank_account(bank_account)
      return nil if bank_account.nil?
      return nil if bank_account.is_a?(CardBankAccount)

      {
        bank_number: bank_account.routing_number,
        account_holder_full_name: bank_account.account_holder_full_name,
        account_type: bank_account.account_type,
        currency: bank_account.currency
      }
    end

    def refund_status(purchase)
      if purchase.refunded?
        "refunded"
      elsif purchase.stripe_partially_refunded
        "partially_refunded"
      end
    end

    def refund_amount_cents(purchase)
      # Match Purchase#amount_refunded_cents (which uses the Refund.effective scope)
      # when the association is preloaded, so reversed failed refunds don't inflate
      # the refunded amount only on preloaded code paths.
      return purchase.refunds.select(&:effective?).sum(&:amount_cents) if purchase.association(:refunds).loaded?

      purchase.amount_refunded_cents
    end

    def amount_refundable_cents_in_currency(purchase)
      return 0 unless purchase.charge_processor_id.in?(ChargeProcessor.charge_processor_ids)
      refundable_usd_cents = purchase.listed_amount_refundable_cents(purchase.price_cents - refund_amount_cents(purchase))
      purchase.usd_cents_to_currency(purchase.displayed_price_currency_type, refundable_usd_cents, purchase.rate_converted_to_usd)
    end

    def latest_refund(purchase)
      return purchase.refunds.max_by(&:created_at) if purchase.association(:refunds).loaded?

      purchase.refunds.order(:created_at).last
    end
end
