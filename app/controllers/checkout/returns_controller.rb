# frozen_string_literal: true

class Checkout::ReturnsController < ApplicationController
  include ClientConfirmedOrderFinalization

  layout "inertia"

  # These GET requests finalize a payment, so a slow search must not stop them halfway.
  skip_before_action :limit_search_time

  before_action :set_noindex_header

  # Stripe sends the buyer back here immediately after `orders#prepare` created the order.
  around_action :use_primary_database, only: %i[show voucher cancel]

  def show
    order = Order.find_by_secure_external_id(params[:id], scope: "confirm")
    e404 unless order

    charge = order.charges.find { _1.stripe_payment_intent_id.present? }
    e404 unless charge && ActiveSupport::SecurityUtils.secure_compare(charge.stripe_payment_intent_id, params[:payment_intent].to_s)

    responses, charge_intent = finalize_client_confirmed_order(order)
    results = responses.values

    if results.any? && results.all? { _1[:success] && !_1[:processing] }
      redirect_to success_redirect_url(order), allow_other_host: true
    elsif results.any? { _1[:processing] } || charge_intent&.succeeded?
      if charge_intent&.awaiting_customer_initiated_payment? && multibanco_voucher(charge_intent)
        view_token = order.secure_external_id(scope: "view_multibanco", expires_at: 8.days.from_now)
        redirect_to voucher_checkout_return_path(view_token, payment_intent: charge.stripe_payment_intent_id)
      else
        set_meta_tag(title: "Processing your payment")
        render inertia: "Checkout/Returns/Pending"
      end
    else
      restore_cart(order)
      flash[:alert] = failure_message(responses)
      flash[:payment_failed] = true
      redirect_to checkout_path
    end
  end

  # The card confirmation token lasts an hour, while a voucher can be paid for
  # seven days. Keep a separately scoped view URL so a buyer can reopen it and
  # cancel it before choosing another payment method.
  def voucher
    order = Order.find_by_secure_external_id(params[:id], scope: "view_multibanco")
    e404 unless order

    charge = order.charges.find { _1.stripe_payment_intent_id.present? }
    e404 unless charge && ActiveSupport::SecurityUtils.secure_compare(charge.stripe_payment_intent_id, params[:payment_intent].to_s)

    charge_intent = ChargeProcessor.get_charge_intent(charge.merchant_account, charge.stripe_payment_intent_id)
    if charge_intent&.awaiting_customer_initiated_payment? && (details = multibanco_voucher(charge_intent))
      set_meta_tag(title: "Pay with Multibanco")
      cancel_token = order.secure_external_id(scope: "cancel_multibanco", expires_at: 8.days.from_now)
      cancel_url = cancel_checkout_return_path(cancel_token, payment_intent: charge.stripe_payment_intent_id)
      render inertia: "Checkout/Returns/Multibanco", props: { voucher: details, cancel_url: }
    elsif charge_intent&.succeeded?
      responses, = finalize_client_confirmed_order(order)
      settled = responses.values.present? && responses.values.all? { _1[:success] && !_1[:processing] }
      set_meta_tag(title: settled ? "Payment confirmed" : "Processing your payment")
      render inertia: "Checkout/Returns/Pending", props: { settled: }
    elsif charge_intent&.processing?
      set_meta_tag(title: "Processing your payment")
      render inertia: "Checkout/Returns/Pending"
    else
      flash[:alert] = "This voucher is no longer payable. Check your email before starting another payment."
      redirect_to checkout_path
    end
  end

  # A voucher can remain payable for days. Cancel it at Stripe before releasing the
  # order, so a buyer who switches to card cannot be charged for both attempts.
  def cancel
    order = Order.find_by_secure_external_id(params[:id], scope: "cancel_multibanco")
    e404 unless order

    charge = order.charges.find { _1.stripe_payment_intent_id.present? }
    e404 unless charge && ActiveSupport::SecurityUtils.secure_compare(charge.stripe_payment_intent_id, params[:payment_intent].to_s)

    charge_intent = ChargeProcessor.get_charge_intent(charge.merchant_account, charge.stripe_payment_intent_id)
    status = charge_intent&.payment_intent&.status
    cancellable = charge_intent&.awaiting_customer_initiated_payment? && multibanco_voucher(charge_intent)
    cancellable ||= status.in?([StripeIntentStatus::REQUIRES_PAYMENT_METHOD, StripeIntentStatus::REQUIRES_CONFIRMATION])

    if status != StripeIntentStatus::CANCELED
      unless cancellable
        flash[:alert] = "This payment may already be complete. Check its status before paying again."
        return redirect_to_voucher_view(order, charge)
      end

      ChargeProcessor.cancel_payment_intent!(charge.merchant_account, charge.stripe_payment_intent_id)
    end

    order.purchases.in_progress.find_each do |purchase|
      next unless purchase.processor_payment_intent_id == charge.stripe_payment_intent_id

      Purchase::MarkFailedService.new(purchase).perform
    end
    charge.destroy_presentment_records! if charge.client_confirmed?
    restore_cart(order)
    redirect_to checkout_path
  rescue ChargeProcessorError => e
    ErrorNotifier.notify(e) { _1.add_metadata(:order, { id: order.id }) }
    flash[:alert] = "The voucher could not be canceled. Check its status before paying again."
    redirect_to_voucher_view(order, charge)
  end

  private
    def redirect_to_voucher_view(order, charge)
      view_token = order.secure_external_id(scope: "view_multibanco", expires_at: 8.days.from_now)
      redirect_to voucher_checkout_return_path(view_token, payment_intent: charge.stripe_payment_intent_id)
    end

    def multibanco_voucher(charge_intent)
      intent = charge_intent&.payment_intent
      action = intent&.[](:next_action)
      return unless action&.[](:type) == "multibanco_display_details"

      details = action[:multibanco_display_details]
      return if details.blank?

      hosted_url = details[:hosted_voucher_url]
      hosted_url = nil unless hosted_url.present? && stripe_hosted_voucher_url?(hosted_url)
      return if hosted_url.blank? && (details[:entity].blank? || details[:reference].blank?)

      {
        entity: details[:entity],
        reference: details[:reference],
        amount_cents: intent[:amount],
        expires_at: details[:expires_at],
        hosted_url:
      }
    end

    def stripe_hosted_voucher_url?(url)
      uri = URI.parse(url)
      uri.scheme == "https" && (uri.host == "stripe.com" || uri.host&.end_with?(".stripe.com"))
    rescue URI::InvalidURIError
      false
    end

    def restore_cart(order)
      cart = Cart.find_by(order:)
      return if cart.nil? || cart.alive?
      return if Cart.fetch_by(user: cart.user, browser_guid: cart.browser_guid).present?

      cart.mark_undeleted!
    end

    def success_redirect_url(order)
      purchases = order.purchases.select(&:successful?)
      purchase = purchases.first
      return checkout_path if purchase.nil?

      if purchases.one? && purchase.has_download_page?
        if purchase.link.native_type == Link::NATIVE_TYPE_COFFEE
          "#{purchase.url_redirect.download_page_url}?purchase_email=#{CGI.escape(purchase.email)}"
        else
          "#{purchase.url_redirect.download_page_url}?receipt=true"
        end
      elsif logged_in_user&.confirmed? && purchases.all?(&:has_download_page?)
        library_url(purchase_id: purchases.map(&:external_id))
      else
        purchase.link.long_url
      end
    end

    def failure_message(responses)
      responses.values.filter_map { _1[:error_message] }.first || "Sorry, something went wrong."
    end
end
