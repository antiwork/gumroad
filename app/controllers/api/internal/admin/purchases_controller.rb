# frozen_string_literal: true

class Api::Internal::Admin::PurchasesController < Api::Internal::Admin::BaseController
  include CurrencyHelper
  include Api::Internal::Admin::CursorPaginated

  MAX_SEARCH_RESULTS = 25
  VALID_PURCHASE_STATUSES = %w[successful failed not_charged chargeback refunded].freeze
  LOOKUP_FIELDS = %w[stripe_fingerprint browser_guid ip_address].freeze
  # Parameter names that read like a partial-refund amount but that this endpoint does not read.
  # A request naming any of them would otherwise refund the whole purchase (see #refund).
  PARTIAL_AMOUNT_ALIASES = %w[amount refund_amount refund_amount_cents].freeze
  private_constant :LOOKUP_FIELDS, :PARTIAL_AMOUNT_ALIASES

  def show
    purchase = fetch_purchase
    return render json: { success: false, message: "Purchase not found" }, status: :not_found if purchase.blank?

    ActiveRecord::Associations::Preloader.new(records: [purchase], associations: ADMIN_PURCHASE_INCLUDES).call
    risk_level = Radar::ChargeRiskLevelService.fetch(purchase)
    render json: { success: true, purchase: serialize_purchase(purchase, with_clusters: true, stripe_risk_level: risk_level, with_ping_deliveries: true) }
  end

  def search
    search_params = purchase_search_params

    if search_modifier_without_query?(search_params)
      return render json: { success: false, message: "query is required when product_title_query or purchase_status is provided." }, status: :bad_request
    end

    return render json: { success: false, message: "At least one search parameter is required." }, status: :bad_request if search_params.blank?

    if invalid_purchase_status?(search_params[:purchase_status])
      return render json: { success: false, message: "purchase_status must be one of: #{VALID_PURCHASE_STATUSES.to_sentence(last_word_connector: ', or ')}." }, status: :bad_request
    end

    limit = purchase_search_limit
    purchases = AdminSearchService.new.search_purchases(**search_params, limit: limit.next).includes(*ADMIN_PURCHASE_INCLUDES).to_a
    has_more = purchases.length > limit

    render json: {
      success: true,
      purchases: serialize_purchases_with_risk_levels(purchases.first(limit)),
      count: [purchases.length, limit].min,
      limit:,
      has_more:
    }
  rescue AdminSearchService::InvalidDateError
    render json: { success: false, message: "purchase_date must use YYYY-MM-DD format." }, status: :bad_request
  rescue AdminSearchService::InsufficientSearchCriteriaError
    render json: {
      success: false,
      message: "card_last4 needs a narrower search: also provide card_type, purchase_date, query, email, creator_email, or license_key."
    }, status: :bad_request
  end

  def lookup
    lookup = parse_lookup_params
    return if lookup.nil?

    records, pagination = paginate_with_cursor(
      Purchase.where(lookup[:field] => lookup[:value]).includes(*ADMIN_PURCHASE_INCLUDES),
      order: [[:created_at, :desc], [:id, :desc]]
    )

    render json: {
      success: true,
      lookup:,
      purchases: serialize_purchases_with_risk_levels(records),
      pagination:,
    }
  end

  def resend_receipt
    purchase = fetch_purchase
    return render json: { success: false, message: "Purchase not found" }, status: :not_found if purchase.blank?

    ReceiptResendThrottle.check!(purchase.seller_id)
    record_admin_write(action: "purchases.resend_receipt", target: purchase) do
      purchase.resend_receipt
      render json: {
        success: true,
        message: "Successfully resent receipt for purchase number #{purchase.external_id_numeric} to #{purchase.email}"
      }
    end
  rescue ReceiptResendThrottle::Exceeded => e
    response.set_header("Retry-After", e.retry_after.to_s)
    render json: { success: false, message: e.message, retry_after: e.retry_after }, status: :too_many_requests
  end

  def resend_all_receipts
    email = params[:email].to_s.strip
    return render json: { success: false, message: "email is required" }, status: :bad_request if email.blank?

    purchases = Purchase.where(email: email).successful
    return render json: { success: false, message: "No purchases found for email: #{email}" }, status: :not_found if purchases.empty?

    record_admin_write(action: "purchases.resend_all_receipts") do
      CustomerMailer.grouped_receipt(purchases.ids).deliver_later(queue: "critical")
      count = purchases.count
      # Truncation is decided on CHARGEABLES (a charge renders all its purchases), so
      # resolve the same way the mailer does before comparing to the cap — a purchase
      # count alone can overstate truncation when several purchases share one charge.
      chargeable_count = purchases.map { Charge::Chargeable.find_by_purchase_or_charge!(purchase: _1) }.uniq.size
      message = if chargeable_count > CustomerMailer::GROUPED_RECEIPT_MAX_CHARGEABLES
        "Queued a grouped receipt covering the #{CustomerMailer::GROUPED_RECEIPT_MAX_CHARGEABLES} most recent charges (of #{chargeable_count}) to #{email}"
      else
        "Successfully resent all receipts to #{email}"
      end
      render json: { success: true, message:, count: }
    end
  end

  def refund_taxes
    buyer_email = params[:email].to_s.strip.downcase
    return render json: { success: false, message: "email is required" }, status: :bad_request if buyer_email.blank?

    purchase = fetch_purchase
    if purchase.blank? || purchase.email.to_s.downcase != buyer_email
      return render json: { success: false, message: "Purchase not found or email doesn't match" }, status: :not_found
    end

    record_admin_write(action: "purchases.refund_taxes", target: purchase) do
      if purchase.refund_gumroad_taxes!(refunding_user_id: current_admin_actor_id, note: params[:note], business_vat_id: params[:business_vat_id], vat_exempt_territory: ActiveModel::Type::Boolean.new.cast(params[:vat_exempt_territory]) || false)
        render json: {
          success: true,
          message: "Successfully refunded taxes for purchase number #{purchase.external_id_numeric}",
          purchase: serialize_purchase(purchase)
        }
      else
        message = purchase.errors.full_messages.presence&.to_sentence || "No refundable taxes available"
        render json: { success: false, message: message }, status: :unprocessable_entity
      end
    end
  end

  def reassign
    from_email = params[:from].to_s.strip.presence
    to_email = params[:to].to_s.strip.presence
    confirmed_override = ActiveModel::Type::Boolean.new.cast(params[:confirmed_override])

    record_admin_write(action: "purchases.reassign") do
      result = Purchase::ReassignByEmailService.new(from_email:, to_email:, confirmed_override:).perform

      unless result.success?
        return render json: { success: false, message: result.error_message }, status: status_for_reason(result.reason)
      end

      render json: {
        success: true,
        message: "Successfully reassigned #{result.count} purchases from #{from_email} to #{to_email}. Receipt sent to #{to_email}.",
        count: result.count,
        reassigned_purchase_ids: result.reassigned_purchase_ids
      }
    end
  end

  def refund
    buyer_email = params[:email].to_s.strip.downcase
    return render json: { success: false, message: "email is required" }, status: :bad_request if buyer_email.blank?

    # Refunds through this endpoint are made on the creator's behalf, so a reason is
    # required — it is stored on the refund and emailed to the creator so they know why
    # their sale was refunded.
    reason = params[:reason].to_s.strip.presence
    return render json: { success: false, message: "reason is required" }, status: :bad_request if reason.blank?

    purchase = fetch_purchase
    if purchase.blank? || purchase.email.to_s.downcase != buyer_email
      return render json: { success: false, message: "Purchase not found or email doesn't match" }, status: :not_found
    end

    record_admin_write(action: "purchases.refund", target: purchase) do
      if purchase.stripe_refunded
        return render json: { success: false, message: "Purchase has already been fully refunded" }, status: :unprocessable_entity
      end

      if purchase.stripe_transaction_id.blank? || purchase.amount_refundable_cents <= 0
        return render json: { success: false, message: "Purchase has no charge to refund" }, status: :unprocessable_entity
      end

      # A partial-refund amount must arrive as amount_cents. An unrecognised name for it used to
      # pass silently: the endpoint refunded the WHOLE purchase and answered success, which cannot
      # be undone (#2502, 2026-12-13: a request sent amount: "18.50" and took back the full $37).
      # It runs before the approval hold so a malformed request cannot open a seller request.
      unsupported_amount_key = PARTIAL_AMOUNT_ALIASES.find { |key| params[key].present? }
      if unsupported_amount_key
        return render json: {
          success: false,
          message: "Send a partial refund amount as amount_cents (a positive integer, in the purchase's listed currency); #{unsupported_amount_key} is not read, and a refund request without amount_cents refunds the whole purchase"
        }, status: :unprocessable_entity
      end

      # The seller asked to approve refunds on this product (gp#5420). The refund becomes a
      # request the seller answers from the sale page; once it is escalated or past its
      # deadline the hold lifts. `force` does not skip it: only an explicit override does.
      if ActiveModel::Type::Boolean.new.cast(params[:override_approval_hold])
        Rails.logger.info("[admin/refund] approval hold overridden for purchase #{purchase.external_id_numeric} by #{current_admin_actor_id}") if PurchaseRefundRequest.awaiting_seller_approval?(purchase)
      elsif PurchaseRefundRequest.awaiting_seller_approval?(purchase)
        return render_refund_held_for_seller_approval(purchase, reason:)
      end

      force = ActiveModel::Type::Boolean.new.cast(params[:force])

      unless force
        unless purchase.within_refund_policy_timeframe?
          # Without a snapshot there is no window to have expired, so "outside" would misstate why.
          message = if purchase.purchase_refund_policy.blank?
            "Purchase has no recorded refund policy"
          else
            "Purchase is outside of the refund policy timeframe"
          end
          return render json: { success: false, message: }, status: :unprocessable_entity
        end

        if purchase.purchase_refund_policy&.fine_print.present?
          return render json: { success: false, message: "This product has specific refund conditions that require seller review" }, status: :unprocessable_entity
        end
      end

      amount = nil
      if params[:amount_cents].present?
        raw_amount_cents = params[:amount_cents]
        unless raw_amount_cents.is_a?(Integer) || raw_amount_cents.to_s.match?(/\A\d+\z/)
          return render json: { success: false, message: "amount_cents must be a positive integer" }, status: :unprocessable_entity
        end
        amount_cents = raw_amount_cents.to_i
        if amount_cents <= 0
          return render json: { success: false, message: "amount_cents must be a positive integer" }, status: :unprocessable_entity
        end
        # amount_cents is denominated in the purchase's LISTED currency (the currency the
        # product is priced/displayed in, displayed_price_currency_type) — NOT the buyer's
        # presentment currency. Dividing by that currency's unit scaling factor produces a
        # major-unit amount that Purchase#refunding_amount_cents (app/models/purchase.rb)
        # scales back by the SAME listed currency and converts to canonical USD cents; for
        # buyer-presentment purchases the refund path then separately derives the amount to
        # send to Stripe in the buyer's currency via Purchase::PresentmentRefund
        # (app/modules/purchase/refundable.rb, refund_and_save!). Listed-currency input is
        # unambiguous today because the two denominations can never DIFFER while both
        # being non-USD: buyer presentment (the card path) only applies to USD-priced
        # products, and the local-method path that does charge in a non-USD currency
        # (iDEAL/Bancontact in euros, UPI in rupees — see
        # Checkout::BuyerCurrencyEligibility) either charges a product already priced in
        # that same currency or converts from a USD-priced one. Once a product listed in
        # one non-USD currency can be charged in a DIFFERENT non-USD presentment currency
        # (see gumroad-private#1321), an admin reading the buyer's receipt could
        # reasonably type the presentment amount instead, and this line would silently
        # misinterpret it — the admin UI would need to state which currency it expects
        # (and this endpoint enforce it).
        amount = amount_cents / unit_scaling_factor(purchase.displayed_price_currency_type).to_f
      end

      unless purchase.refund!(refunding_user_id: current_admin_actor_id, amount:, reason:)
        message = purchase.errors.full_messages.presence&.to_sentence || "Refund failed for purchase number #{purchase.external_id_numeric}"
        return render json: { success: false, message: }, status: :unprocessable_entity
      end

      subscription_cancelled = false
      subscription_cancel_error = nil
      subscription = purchase.subscription
      if ActiveModel::Type::Boolean.new.cast(params[:cancel_subscription]) &&
          subscription.present? &&
          subscription.cancelled_at.blank? &&
          !subscription.deactivated?
        begin
          subscription.cancel!(by_seller: true, by_admin: true)
          subscription_cancelled = subscription.cancelled_at.present?
        rescue => e
          subscription_cancel_error = e.message
          Rails.logger.error("[admin/refund] subscription cancel failed for purchase #{purchase.external_id_numeric}: #{e.class}: #{e.message}")
        end
      end

      render json: {
        success: true,
        message: "Successfully refunded purchase number #{purchase.external_id_numeric}",
        purchase: serialize_purchase(purchase),
        subscription_cancelled:,
        subscription_cancel_error:
      }.compact
    end
  end

  def cancel_subscription
    purchase = fetch_purchase_with_email_match
    return unless purchase

    record_admin_write(action: "purchases.cancel_subscription", target: purchase) do
      subscription = purchase.subscription
      if subscription.blank?
        return render json: { success: false, message: "Purchase has no subscription" }, status: :unprocessable_entity
      end

      if subscription.cancelled_at.present?
        return render json: {
          success: true,
          status: "already_cancelled",
          message: "Subscription is already cancelled",
          cancelled_at: subscription.cancelled_at.as_json,
          cancelled_by_admin: subscription.cancelled_by_admin?
        }
      end

      if subscription.deactivated?
        return render json: {
          success: true,
          status: "already_inactive",
          message: "Subscription is no longer active",
          termination_reason: subscription.termination_reason,
          deactivated_at: subscription.deactivated_at&.as_json
        }
      end

      by_seller = ActiveModel::Type::Boolean.new.cast(params[:by_seller]) == true
      begin
        subscription.cancel!(by_seller: by_seller, by_admin: true)
      rescue ActiveRecord::RecordInvalid => e
        # `cancel!` saves inside a lock, so a model rejection (installment plans cannot be
        # buyer-cancelled) rolls back the write and used to surface as an empty 422.
        message = subscription.errors.full_messages.presence&.to_sentence || e.message
        return render json: { success: false, message: }, status: :unprocessable_entity
      end

      render json: {
        success: true,
        message: "Successfully cancelled subscription for purchase number #{purchase.external_id_numeric}",
        cancelled_at: subscription.cancelled_at&.as_json,
        cancelled_by_admin: subscription.cancelled_by_admin?,
        cancelled_by_seller: !subscription.cancelled_by_buyer?
      }
    end
  end

  def block_buyer
    purchase = fetch_purchase_with_email_match
    return unless purchase

    record_admin_write(action: "purchases.block_buyer", target: purchase) do
      if purchase.is_buyer_blocked_by_admin? && purchase.buyer_blocked?
        return render json: {
          success: true,
          status: "already_blocked",
          message: "Buyer is already blocked by admin"
        }
      end

      purchase.block_buyer!(blocking_user_id: current_admin_actor_id, comment_content: params[:comment_content].presence)

      render json: {
        success: true,
        message: "Successfully blocked buyer for purchase number #{purchase.external_id_numeric}"
      }
    end
  end

  def unblock_buyer
    purchase = fetch_purchase_with_email_match
    return unless purchase

    record_admin_write(action: "purchases.unblock_buyer", target: purchase) do
      unless purchase.buyer_blocked? || purchase.is_buyer_blocked_by_admin?
        # buyer_blocked? cannot see an account IP and the unblock would not clear one, so a buyer
        # held only there is reported, not unblocked and not called "not blocked".
        ip_holds = purchase.checkout_ip_holds.to_a
        if ip_holds.any?
          return render json: {
            success: true,
            status: "held_by_ip_block",
            surviving_blocks: ip_holds.map { |block| { object_type: block.object_type, object_value: block.object_value } },
            message: "Nothing the unblock clears is blocking the buyer for purchase number #{purchase.external_id_numeric}, " \
                     "but #{ip_holds.size} IP block(s) still hold them at checkout: " \
                     "#{ip_holds.map { |block| "#{block.object_type} #{block.object_value}" }.join(", ")}. " \
                     "IP blocks are shared, so lifting one is a human decision."
          }
        end

        return render json: {
          success: true,
          status: "not_blocked",
          message: "Buyer is not blocked"
        }
      end

      surviving = purchase.unblock_buyer!
      create_unblock_buyer_comments!(purchase)

      # Stripe can keep refusing this buyer on one of our own Radar rules after every block we hold
      # is gone, and the block we just cleared is what made them cycle cards into it. Read it from
      # Stripe and say so, rather than reporting a clean unblock and inviting a retry Stripe will
      # refuse (gumroad-private#1739). The note distinguishes a velocity predicate (genuinely a
      # ~24h wait) from the value-list rule backing the block just cleared (retry shortly).
      refusal = purchase.processor_rule_refusal
      refusal_note = refusal.present? ? " #{purchase.processor_rule_refusal_note(refusal)}" : ""

      if surviving.any? || refusal.present?
        # Say so rather than reporting a bare success. Three years of "Buyer unblocked" notes were
        # written over unblocks that left a row behind, and the silence is what hid it
        # (gumroad-private#1648).
        return render json: {
          success: true,
          status: "partially_unblocked",
          surviving_blocks: surviving.map { |block| { object_type: block.object_type, object_value: block.object_value } },
          processor_rule_refusal: refusal,
          message: "Unblocked buyer for purchase number #{purchase.external_id_numeric}." +
                   (surviving.any? ? " #{surviving.size} block(s) still hold this buyer: " \
                                     "#{surviving.map { |block| "#{block.object_type} #{block.object_value}" }.join(", ")}." : "") +
                   refusal_note
        }
      end

      render json: {
        success: true,
        message: "Successfully unblocked buyer for purchase number #{purchase.external_id_numeric}"
      }
    end
  end

  def refund_for_fraud
    purchase = fetch_purchase_with_email_match
    return unless purchase

    record_admin_write(action: "purchases.refund_for_fraud", target: purchase) do
      if purchase.stripe_refunded
        return render json: { success: false, message: "Purchase has already been fully refunded" }, status: :unprocessable_entity
      end

      if purchase.stripe_transaction_id.blank? || purchase.amount_refundable_cents <= 0
        return render json: { success: false, message: "Purchase has no charge to refund" }, status: :unprocessable_entity
      end

      unless purchase.refund_for_fraud_and_block_buyer!(current_admin_actor_id)
        message = purchase.errors.full_messages.presence&.to_sentence || "Refund-for-fraud failed for purchase number #{purchase.external_id_numeric}"
        return render json: { success: false, message: }, status: :unprocessable_entity
      end

      render json: {
        success: true,
        message: "Successfully refunded purchase number #{purchase.external_id_numeric} for fraud and blocked the buyer",
        purchase: serialize_purchase(purchase),
        subscription_cancelled: purchase.subscription&.cancelled_at.present?
      }
    end
  end

  private
    def render_refund_held_for_seller_approval(purchase, reason:)
      refund_request = purchase.refund_request
      ineligibility = PurchaseRefundRequest.ineligibility(purchase) if refund_request.nil?
      if refund_request.nil? && ineligibility.nil?
        begin
          refund_request = purchase.create_refund_request!(
            email: purchase.email,
            reason: "other",
            message: reason.first(PurchaseRefundRequest::MAX_MESSAGE_LENGTH)
          )
        rescue ActiveRecord::RecordNotUnique
          refund_request = purchase.reload.refund_request
        end
      end

      message = if refund_request
        "The seller approves refunds for this product. The request is with the seller until #{refund_request.escalation_deadline.strftime(PurchaseRefundRequest::DATE_FORMAT)}; refund after that, or pass override_approval_hold."
      else
        "The seller approves refunds for this product, and no request could be opened (#{ineligibility}). Pass override_approval_hold to refund anyway."
      end

      render json: {
        success: false,
        held_for_seller_approval: true,
        refund_request_id: refund_request&.id,
        respond_by: refund_request&.escalation_deadline&.as_json,
        message:,
      }.compact, status: :conflict
    end

    def create_unblock_buyer_comments!(purchase)
      content = "Buyer unblocked by Admin"
      purchase.comments.create!(content:, comment_type: Comment::COMMENT_TYPE_NOTE, author_id: current_admin_actor_id)
      if purchase.purchaser.present?
        purchase.purchaser.comments.create!(content:, comment_type: Comment::COMMENT_TYPE_NOTE, author_id: current_admin_actor_id, purchase:)
      end
    end

    def fetch_purchase_with_email_match
      buyer_email = params[:email].to_s.strip.downcase
      if buyer_email.blank?
        render json: { success: false, message: "email is required" }, status: :bad_request
        return nil
      end

      purchase = fetch_purchase
      if purchase.blank? || purchase.email.to_s.downcase != buyer_email
        render json: { success: false, message: "Purchase not found or email doesn't match" }, status: :not_found
        return nil
      end

      purchase
    end

    def parse_lookup_params
      present = LOOKUP_FIELDS.select { |field| params[field].to_s.strip.present? }
      if present.empty?
        render json: { success: false, message: "stripe_fingerprint, browser_guid, or ip_address is required" }, status: :bad_request
        return nil
      end

      if present.size > 1
        render json: { success: false, message: "only one of stripe_fingerprint, browser_guid, ip_address is allowed" }, status: :bad_request
        return nil
      end

      field = present.first
      { field:, value: params[field].to_s.strip }
    end

    def fetch_purchase
      return nil unless params[:id].to_s.match?(/\A\d+\z/)
      Purchase.find_by_external_id_numeric(params[:id].to_i)
    end

    def purchase_search_params
      {
        query: params[:query],
        email: params[:email],
        product_title_query: params[:product_title_query],
        purchase_status: params[:purchase_status],
        creator_email: params[:creator_email],
        license_key: params[:license_key],
        transaction_date: params[:purchase_date],
        last_4: params[:card_last4],
        card_type: params[:card_type],
        price: params[:charge_amount],
        expiry_date: params[:expiry_date],
      }.transform_values { _1.is_a?(String) ? _1.strip : _1 }.compact_blank
    end

    def search_modifier_without_query?(search_params)
      search_params[:query].blank? && (search_params[:product_title_query].present? || search_params[:purchase_status].present?)
    end

    def invalid_purchase_status?(purchase_status)
      purchase_status.present? && VALID_PURCHASE_STATUSES.exclude?(purchase_status)
    end

    def purchase_search_limit
      requested_limit = params[:limit].to_i
      return MAX_SEARCH_RESULTS if requested_limit <= 0

      [requested_limit, MAX_SEARCH_RESULTS].min
    end

    def status_for_reason(reason)
      case reason
      when :missing_params then :bad_request
      when :not_found then :not_found
      when :no_changes then :unprocessable_entity
      when :locked then :unprocessable_entity
      when :fingerprint_anomaly then :unprocessable_entity
      when :ambiguous_ownership then :unprocessable_entity
      end
    end
end
