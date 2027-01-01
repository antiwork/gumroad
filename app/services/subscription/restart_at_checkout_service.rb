# frozen_string_literal: true

class Subscription::RestartAtCheckoutService
  # Checkout sends one of these when the buyer pays with anything but the saved card it shows.
  NEW_PAYMENT_METHOD_PARAMS = %i[
    stripe_payment_method_id stripe_customer_id stripe_setup_intent_id paypal_order_id billing_agreement_id
    braintree_transient_customer_store_key stripe_error
  ].freeze

  attr_reader :subscription, :product, :params, :buyer, :manage_cookie_verified

  def initialize(subscription:, product:, params:, buyer: nil, manage_cookie_verified: false)
    @subscription = subscription
    @product = product
    @params = normalize_params(params)
    @buyer = buyer
    @manage_cookie_verified = manage_cookie_verified
  end

  def perform(inventory_locked: false)
    if fixed_length_charge_adds_tax?
      return { success: false, error_message: "You weren't charged for this membership. To restart it, open an earlier receipt for it and select Manage membership." }
    end

    if !checkout_without_payment? && reusing_saved_card?
      selected_card = buyer&.credit_card
      unless selected_card && params[:payment_details_source] == PurchasePaymentFlow::SAVED_PAYMENT_METHOD &&
             params[:saved_card_id] == ObfuscateIds.encrypt(selected_card.id)
        return { success: false, error_message: "We couldn't confirm your saved card. Please refresh checkout and select your payment method again." }
      end
    end

    result = Subscription::UpdaterService.new(
      subscription: subscription,
      params: updater_service_params(selected_card),
      logged_in_user: buyer,
      gumroad_guid: params.dig(:purchase, :browser_guid),
      remote_ip: params[:remote_ip],
      manage_cookie_verified:
    ).perform(inventory_locked:)

    adapt_result(result)
  end

  private
    def normalize_params(params)
      return params.to_unsafe_h.with_indifferent_access if params.respond_to?(:to_unsafe_h)
      return params.to_h.with_indifferent_access if params.respond_to?(:to_h)

      params.with_indifferent_access
    end

    def perceived_price_cents
      @_perceived_price_cents ||= params.dig(:purchase, :perceived_price_cents)&.to_i ||
                                  subscription.current_subscription_price_cents(authenticated_offer_code_buyer: buyer)
    end

    def updater_service_params(selected_card = nil)
      original_discount = subscription.original_purchase.purchase_offer_code_discount
      new_discount_code = params.dig(:purchase, :discount_code)
      allocation_offer_code_id = params.dig(:once_per_cart_discount_allocation, :offer_code_id)
      new_offer_code = if new_discount_code.present?
        product.find_offer_code(code: new_discount_code.downcase.strip)
      elsif allocation_offer_code_id.present?
        OfferCode.find_by(id: allocation_offer_code_id)
      end

      {
        variants: params[:variants] || default_variant_ids,
        price_id: params[:price_id] || subscription.price&.external_id,
        price_range: perceived_price_cents,
        perceived_price_cents: perceived_price_cents,
        perceived_upgrade_price_cents: perceived_price_cents,
        quantity: requested_quantity || subscription.original_purchase.quantity,
        use_existing_card: use_existing_card?,
        checkout_without_payment: checkout_without_payment?,
        # A matching fingerprint can still refer to a different payment method and mandate.
        account_card: (selected_card if selected_card != subscription.credit_card),
        card_data_handling_mode: params[:card_data_handling_mode],
        stripe_payment_method_id: params[:stripe_payment_method_id],
        paypal_order_id: params[:paypal_order_id],
        billing_agreement_id: params[:billing_agreement_id],
        visual: params[:visual],
        card_country: params[:card_country],
        braintree_transient_customer_store_key: params[:braintree_transient_customer_store_key],
        braintree_device_data: params[:braintree_device_data],
        stripe_customer_id: params[:stripe_customer_id],
        stripe_setup_intent_id: params[:stripe_setup_intent_id],
        stripe_error: params[:stripe_error],
        contact_info:,
        offer_code: new_offer_code,
        clear_discount: original_discount.present? && new_offer_code.blank?,
        submitted_pre_discount_price_cents: params[:submitted_pre_discount_price_cents],
        pre_discount_unit_price_cents: picked_unit_price_cents,
        once_per_cart_discount_allocation: params[:once_per_cart_discount_allocation],
        charge_shown_in:,
        purchasing_power_parity_country:,
        tax_inclusive_pricing: (tax_inclusive_pricing? unless subscription.has_fixed_length?),
      }.compact
    end

    # Checkout shows its price under today's tax rule. The membership can be from before that rule.
    def tax_inclusive_pricing?
      TaxInclusivePricing.applies_to?(seller: product.user, country_code: buyer_country_code)
    end

    # A fixed-length membership keeps the tax rule it was sold under. Where tax is due, the old rule adds
    # it to the total that checkout shows. Where none is due, both rules charge the same.
    def fixed_length_charge_adds_tax?
      original_purchase = subscription.original_purchase
      return false unless subscription.has_fixed_length? && tax_inclusive_pricing? && !original_purchase.was_priced_tax_inclusive?

      buyer_location = {
        country: buyer_country_code,
        postal_code: params.dig(:purchase, :zip_code) || original_purchase.zip_code,
        ip_address: original_purchase.ip_address,
        vat_exempt_territory: subscription.vat_exempt_territory?,
      }
      SalesTaxCalculator.new(product:, price_cents: perceived_price_cents, buyer_location:).calculate.tax_cents.positive?
    end

    def buyer_country_code
      ISO3166::Country[params.dig(:purchase, :country).to_s]&.alpha2 || saved_country_code
    end

    # The checkout's current location, set by the server. The flag only says which price the buyer was shown.
    def purchasing_power_parity_country
      return unless ActiveModel::Type::Boolean.new.cast(params.dig(:purchase, :is_purchasing_power_parity_discounted))

      params.dig(:purchase, :ip_country).presence
    end

    def charge_shown_in
      return :quoted_currency if params[:buyer_currency_quote].present?

      :listed_currency if params[:direct_listed_currency_rate].present?
    end

    def picked_unit_price_cents
      total = params.dig(:purchase, :price_cents).to_i
      quantity = requested_quantity || subscription.original_purchase.quantity
      total / quantity if total.positive? && (total % quantity).zero?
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
      saved_country_code.present? && ISO3166::Country[country_code.to_s]&.alpha2 == saved_country_code
    end

    def saved_country_code
      Compliance::Countries.find_by_name(subscription.original_purchase.country_or_ip_country)&.alpha2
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
      NEW_PAYMENT_METHOD_PARAMS.any? { !params[_1].nil? }
    end

    def checkout_without_payment?
      use_existing_card? && params[:payment_details_source].blank? && params[:saved_card_id].blank? && perceived_price_cents.zero?
    end

    def reusing_saved_card?
      # Without new payment details, a restart can use either saved card even if the request omitted its source.
      use_existing_card? && (params[:payment_details_source].present? || params[:saved_card_id].present? ||
        buyer&.credit_card_id.present? || subscription.credit_card_to_charge.present?)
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
