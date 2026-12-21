# frozen_string_literal: true

class Subscription::RestartAtCheckoutService
  # Params that carry a payment method the buyer entered at this checkout (Stripe, PayPal or Braintree).
  NEW_PAYMENT_METHOD_PARAM_KEYS = %i[
    stripe_payment_method_id stripe_setup_intent_id paypal_order_id
    billing_agreement_id braintree_nonce braintree_transient_customer_store_key
  ].freeze

  attr_reader :subscription, :product, :params, :buyer, :manage_cookie_verified

  def self.new_payment_method_submitted?(params)
    NEW_PAYMENT_METHOD_PARAM_KEYS.any? { params[_1].present? }
  end

  def initialize(subscription:, product:, params:, buyer: nil, manage_cookie_verified: false, accepted_offer_code: nil)
    @subscription = subscription
    @product = product
    @params = normalize_params(params)
    @buyer = buyer
    @manage_cookie_verified = manage_cookie_verified
    @accepted_offer_code = accepted_offer_code
  end

  def perform
    result = Subscription::UpdaterService.new(
      subscription: subscription,
      params: updater_service_params,
      logged_in_user: buyer,
      gumroad_guid: params.dig(:purchase, :browser_guid),
      remote_ip: params[:remote_ip],
      manage_cookie_verified:
    ).perform(include_charge: true)

    adapt_result(result)
  end

  private
    def normalize_params(params)
      return params.to_unsafe_h.with_indifferent_access if params.respond_to?(:to_unsafe_h)
      return params.to_h.with_indifferent_access if params.respond_to?(:to_h)

      params.with_indifferent_access
    end

    def updater_service_params
      perceived_price_cents = params.dig(:purchase, :perceived_price_cents)&.to_i ||
                              subscription.current_subscription_price_cents(authenticated_offer_code_buyer: buyer)
      original_discount = subscription.original_purchase.purchase_offer_code_discount
      new_discount_code = params.dig(:purchase, :discount_code)
      allocation_offer_code_id = params.dig(:once_per_cart_discount_allocation, :offer_code_id)
      verify_restart_price = params[:restart_without_charge] || params[:restart_charge_cents].present?
      new_offer_code = if new_discount_code.present?
        product.find_offer_code(code: new_discount_code.downcase.strip)
      elsif allocation_offer_code_id.present?
        OfferCode.find_by(id: allocation_offer_code_id)
      elsif @accepted_offer_code && !(verify_restart_price && original_discount.blank? && keep_price_over_offer?(perceived_price_cents))
        @accepted_offer_code
      end

      {
        variants: params[:variants] || default_variant_ids,
        price_id: params[:price_id] || subscription.price&.external_id,
        price_range: perceived_price_cents,
        perceived_price_cents: perceived_price_cents,
        # Checkout quotes a restart price only for a trial product. Without that quote it shows the list price,
        # so the updater must not check the kept fixed price or a $0 restart against it.
        verify_restart_price:,
        perceived_upgrade_price_cents: params[:restart_without_charge] ? 0 : params[:restart_charge_cents] || perceived_price_cents,
        quantity: requested_quantity || subscription.original_purchase.quantity,
        use_existing_card: use_existing_card?,
        card_data_handling_mode: params[:card_data_handling_mode],
        stripe_payment_method_id: params[:stripe_payment_method_id],
        paypal_order_id: params[:paypal_order_id],
        billing_agreement_id: params[:billing_agreement_id],
        visual: params[:visual],
        card_country: params[:card_country],
        braintree_nonce: params[:braintree_nonce],
        braintree_transient_customer_store_key: params[:braintree_transient_customer_store_key],
        braintree_device_data: params[:braintree_device_data],
        stripe_customer_id: params[:stripe_customer_id],
        stripe_setup_intent_id: params[:stripe_setup_intent_id],
        contact_info:,
        offer_code: new_offer_code,
        clear_discount: original_discount.present? && new_offer_code.blank?,
        submitted_pre_discount_price_cents: params[:submitted_pre_discount_price_cents],
        once_per_cart_discount_allocation: params[:once_per_cart_discount_allocation],
      }.compact
    end

    # Checkout still sends the accepted offer for validation when the member keeps a better price.
    def keep_price_over_offer?(perceived_price_cents)
      return true if subscription.has_fixed_length?
      return false if product.is_tiered_membership?
      return false if requested_quantity && requested_quantity != subscription.original_purchase.quantity
      return false if params[:price_id].present? && params[:price_id] != subscription.price&.external_id

      perceived_price_cents >= subscription.current_subscription_price_cents(authenticated_offer_code_buyer: buyer)
    end

    # Checkout (Order::CreateService#build_purchase_params) sends the chosen quantity inside
    # `params[:purchase]`, next to the perceived price it was priced at. Falling back to the original
    # purchase's quantity there would check a one-seat price against a multi-seat floor.
    def requested_quantity
      quantity = params[:quantity].presence || params.dig(:purchase, :quantity).presence
      quantity = Integer(quantity.to_s, 10, exception: false)
      quantity if quantity&.positive?
    end

    def contact_info
      purchase_params = params[:purchase] || {}
      info = {
        email: purchase_params[:email],
        full_name: purchase_params[:full_name],
        street_address: purchase_params[:street_address],
        country: purchase_params[:country],
        state: purchase_params[:state],
        zip_code: purchase_params[:zip_code],
        city: purchase_params[:city],
      }
      if purchase_params[:country].blank?
        # A digital checkout sends the country only as a tax election, which is not saved: renewals reuse
        # the original purchase's IP country, and a new country that disagrees with it fails tax validation.
        # The election's state and ZIP are kept only when it matches the country renewals are taxed for.
        info.except!(:state, :zip_code) unless saved_country?(purchase_params[:sales_tax_country_code_election])
        info.compact_blank!
      end
      info.compact.presence
    end

    def saved_country?(country_code)
      saved_code = Compliance::Countries.find_by_name(subscription.original_purchase.country_or_ip_country)&.alpha2
      saved_code.present? && ISO3166::Country[country_code.to_s]&.alpha2 == saved_code
    end

    def default_variant_ids
      subscription.original_purchase.variant_attributes.map(&:external_id)
    end

    def use_existing_card?
      return false if new_payment_method_params_present?

      card_data_handling_mode = CardParamsHelper.get_card_data_handling_mode(params)
      card_data_handling_mode.blank? || card_data_handling_mode == :reuse
    end

    def new_payment_method_params_present?
      params[:stripe_customer_id].present? || self.class.new_payment_method_submitted?(params)
    end

    def adapt_result(result)
      if result[:success]
        {
          success: true,
          restarted_subscription: true,
          subscription: subscription,
          purchase: result[:purchase].presence,
          requires_card_action: result[:requires_card_action],
          client_secret: result[:client_secret],
          message: result[:success_message] || "Your membership has been restarted!"
        }.compact
      else
        { success: false, error_message: result[:error_message] }
      end
    end
end
