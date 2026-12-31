# frozen_string_literal: true

class CheckoutPresenter
  CART_SAVE_DEBOUNCE_DURATION_IN_SECONDS = 0.1.seconds
  CLEAR_CART_LINK_FEATURE = :checkout_link_clear_cart
  SEVERAL_LINK_CODES_FEATURE = :checkout_link_several_codes
  BUYER_PREFILL_LINK_FEATURE = :checkout_link_buyer_prefill
  EMBEDDED_CHECKOUT_FEATURE = :embedded_checkout
  URL_LINE_PARAMS = %i[option rent recurrence pay_in_installments renews_after_duration price quantity call_start_time force_new_subscription accepted_offer_id].freeze
  PRODUCT_LIST_LINES_FEATURE = :checkout_link_product_list_lines
  # What a link that lists several products can set for each one. `variant` is a version's name, as on
  # a product link; `option` is its ID.
  LIST_LINE_PARAMS = %i[option variant quantity].freeze

  include Rails.application.routes.url_helpers
  include ActionView::Helpers::SanitizeHelper
  include CardParamsHelper
  include ProductsHelper
  include CurrencyHelper
  include PreorderHelper
  include CardParamsHelper

  attr_reader :logged_in_user, :ip, :embedded, :browser_guid

  # `embedded`: the checkout is in a frame on the seller's own site.
  def initialize(logged_in_user:, ip:, embedded: false, browser_guid: nil)
    @logged_in_user = logged_in_user
    @ip = ip
    @embedded = embedded
    @browser_guid = browser_guid
  end

  def checkout_props(params:, browser_guid:, cart: nil, arrival_props: nil)
    geo = GeoIp.lookup(@ip)
    detected_country = geo.try(:country_name)
    prefill_enabled = Feature.active?(BUYER_PREFILL_LINK_FEATURE)
    # Without a saved country, the street and region may not belong to the country we infer.
    address_owner = logged_in_user unless prefill_enabled && logged_in_user&.country.blank?
    country = address_owner&.country || detected_country
    detected_state = geo.try(:region_name) if [Compliance::Countries::USA, Compliance::Countries::CAN].any? { |country| country.common_name == detected_country }
    credit_card = logged_in_user&.credit_card
    saved_credit_card = CheckoutPresenter.saved_card(credit_card)
    user = checkout_user(params)
    arrival_props ||= checkout_arrival_props(params:, cart:, user:)

    props = {
      **checkout_common,
      recaptcha_key: CheckoutRecaptcha.site_key(logged_in_user),
      recaptcha_score_based: CheckoutRecaptcha.score_based?(logged_in_user),
      # The key to fall back to when the score key refuses the buyer on score alone — the page
      # can't be given it later, since by then the order request has already been refused.
      recaptcha_challenge_key: CheckoutRecaptcha.challenge_site_key,
      country: Compliance::Countries.find_by_name(country)&.alpha2,
      state: address_owner&.state || detected_state,
      address: address_owner ? {
        street: address_owner.street_address,
        zip: address_owner.zip_code,
        city: address_owner.city,
      } : nil,
      saved_credit_card:,
      gift: nil,
      **arrival_props,
      max_allowed_cart_products: Cart::MAX_ALLOWED_CART_PRODUCTS,
      cart_save_debounce_ms: CART_SAVE_DEBOUNCE_DURATION_IN_SECONDS.in_milliseconds,
      tip_options: TipOptionsService.get_tip_options,
      default_tip_option: TipOptionsService.get_default_tip_option,
    }

    prefill_enabled ? props.merge(link_buyer_props(params, props)) : props
  end

  # Which Stripe checkout surface this cart gets (CardElement, server-confirm Payment Element,
  # client-confirm Payment Element) plus the element's mount options.
  #
  # A separate Inertia prop rather than a key inside checkout_props, because the answer depends on
  # the cart's contents and so has to be recomputed whenever the cart is edited. The checkout
  # page's debounced cart save asks for this prop by name in the same request that persists the
  # edit, so the configuration the browser holds always describes the cart the buyer is looking
  # at. Bundling it into checkout_props would either make it stale after a cart edit or force a
  # refresh to recompute every unrelated checkout prop (country lists, GeoIP, wishlists).
  def checkout_payment_props(params:, cart: nil)
    user = params[:username] && User.find_by_username(params[:username])
    # Mirrors what checkout_props seeds the page's cart with: the items being added by this
    # request's params (the "buy now" links land on checkout before the cart is persisted) on top
    # of the saved cart, and the same clear-cart signal a wishlist gift sets. Once an edit has
    # been saved, the params are gone and the cart alone is the whole story.
    add_products = params_add_products(params:, user:, cart:)

    Checkout::StripePaymentPresenter.new(
      cart:,
      add_products: add_products[:add_products],
      clear_cart: add_products[:clear_cart] || false,
      saved_credit_card: CheckoutPresenter.saved_card(logged_in_user&.credit_card),
      ip:,
      buyer: logged_in_user,
      embedded:
    ).props
  end

  def checkout_arrival_props(params:, cart: nil, user: checkout_user(params))
    {
      clear_cart: false,
      **params_add_products(params:, user:, cart:),
    }
  end

  # Saved-cart lines the buyer already owns, so the page can warn before a repeat charge.
  def owned_products_in_cart(cart:)
    return [] if cart.blank? || cart.user_id.blank?

    owned = cart.purchased_cart_products
    ActiveRecord::Associations::Preloader.new(records: owned, associations: [:product, :option]).call
    owned.map { { permalink: _1.product.unique_permalink, option_id: _1.option&.external_id, name: _1.product.name } }
  end

  # The product link adds nothing because its tier, or every tier, is closed or sold out (see
  # add_url_products_props), so the page has to say why. Name the product and its real state, and
  # link to the product page: "pick another option" is a dead end on a single-tier membership, and
  # the /checkout link carries no way back on its own.
  def sold_out_arrival_notice(params:, arrival_props: checkout_arrival_props(params:))
    lines = url_lines(params)
    # The notice holds one product, so a list names its first unavailable one.
    product, line_params = lines.find { |product, line_params| no_selectable_tier?(product, product.cart_item(line_params)) }
    return add_on_arrival_notice(lines, arrival_props) if product.blank?

    tiers = product.tiers.alive.to_a
    requested = tiers.find { _1.external_id == line_params[:option] }
    message = if requested && tiers.many?
      # The default tier is named "Untitled"; checkout shows it under the product's name.
      tier = requested.name.blank? || requested.name == "Untitled" ? "This tier of #{product.name}" : "#{product.name} (#{requested.name})"
      "#{tier} #{requested.closed_to_new_buyers? ? "isn't open to new members right now" : "is sold out"}."
    elsif tiers.all?(&:closed_to_new_buyers?)
      "#{product.name} isn't open to new members right now."
    else
      "#{product.name} is sold out."
    end
    { message:, url: product.long_url }
  end

  # Whether these products may be bought in a frame on the seller's own site. Until a seller lists a
  # website, a site that already frames our checkout keeps the page it has. A wishlist brings products
  # of sellers the link does not name, so it never opens there.
  def embeddable?(params:)
    return false if params[:wishlist].present? || params[:gift_wishlist_product].present?

    sellers = url_sellers(params)
    sellers.any? && sellers.all? { _1.embedded_checkout_sites.any? && Feature.active?(EMBEDDED_CHECKOUT_FEATURE, _1) }
  end

  def frame_ancestors(params:) = EmbeddedCheckoutSites.frame_ancestors(url_sellers(params))

  # Gift-wishlist arrivals replace the saved cart; all other URL products extend it.
  def checkout_seller_context(arrival_props:)
    add_products = arrival_props[:add_products]
    seller_ids = Link.where(unique_permalink: add_products.map { _1.dig(:product, :permalink) })
      .pluck(:unique_permalink, :user_id).to_h

    {
      clear_cart: arrival_props[:clear_cart],
      products: add_products.filter_map do |product|
        permalink = product.dig(:product, :permalink)
        seller_id = seller_ids[permalink]
        # nil-check, not presence: the frontend treats any recurrences value, even [], as recurring.
        { seller_id:, cart_key: [permalink, product[:option_id]], recurring: !product.dig(:product, :recurrences).nil? } if seller_id
      end,
    }
  end

  # `arrival` marks a product the buyer is adding to the cart right now, by arriving at checkout or by
  # accepting a cross-sell (as opposed to one read back from the saved cart); only an arrival can carry
  # proof that they want a cancelled membership restarted.
  #
  # `sold_through` is the upsell a line comes from, when `params` does not name it.
  def checkout_product(product, cart_item, params, include_cross_sells: true, arrival: false, sold_through: nil)
    return unless product.present?
    upsell_variants = product.available_upsell_variants.alive.includes(:selected_variant, :offered_variant)
    bundle_products = product.bundle_products.in_order.includes(:product, :variant).alive.load
    offer = Upsell.find_by_external_id(params[:accepted_offer_id]) if params[:accepted_offer_id]
    accepted_offer = offer if offer&.available_for_checkout?(product)
    option_id = accepted_offer&.variant&.external_id || cart_item[:option]&.fetch(:id)
    sold_with = product.checkout_sold_with_props if needs_main_product?(product, sold_through || accepted_offer)

    value = {
      product: {
        **product_common(product, recommended_by: params[:recommended_by]),
        id: product.external_id,
        duration_in_months: product.duration_in_months,
        **product.membership_length_choice_props,
        url: product.long_url,
        thumbnail_url: product.thumbnail&.alive&.url,
        native_type: product.native_type,
        withdrawal_consent: product.withdrawal_consent_props,
        is_preorder: product.is_in_preorder_state,
        is_multiseat_license: product.multiseat_license_enabled?,
        is_quantity_enabled: product.quantity_enabled,
        quantity_remaining: product.remaining_for_sale_count,
        free_trial: product.free_trial_enabled ? {
          duration: {
            unit: product.free_trial_duration_unit,
            amount: product.free_trial_duration_amount
          }
        } : nil,
        cross_sells: [],
        has_offer_codes: product.has_offer_codes?,
        has_tipping_enabled: product.user.tipping_enabled && !product.is_tiered_membership && !product.is_recurring_billing?,
        require_shipping: product.require_shipping? || bundle_products.any? { _1.product.require_shipping? || _1.ships_as_printed_edition? },
        analytics: product.analytics_data,
        rental: product.rental,
        recurrences: product.recurrences,
        can_gift: product.can_gift?,
        options: product.options.map do |option|
          upsell_variant = upsell_variants.find { |upsell_variant| upsell_variant.selected_variant.external_id == option[:id] }
          option.merge(
            {
              upsell_offered_variant_id: upsell_variant.present? &&
                (
                  product.upsell.seller == logged_in_user ||
                  !already_purchased?(product, upsell_variant.offered_variant)
                ) &&
                upsell_variant.offered_variant.available? ?
                  upsell_variant.offered_variant.external_id :
                  nil
            }
          )
        end,
        ppp_details: product.ppp_details(@ip),
        upsell: product.available_upsell.present? ? {
          id: product.available_upsell.external_id,
          position: product.user.checkout_upsell_positions[product.available_upsell.id],
          text: product.available_upsell.text.to_s,
          description: Rinku.auto_link(sanitize(product.available_upsell.description).to_s, :all, 'target="_blank" rel="noopener"'),
        } : nil,
        archived: product.archived?,
        **(product.sold_only_as_add_on? ? { add_on_only: true } : {}),
        **(sold_with ? { sold_with: } : {}),
        bundle_products: bundle_products.map do |bundle_product|
          {
            product_id: bundle_product.product.external_id,
            name: bundle_product.product.name,
            native_type: bundle_product.product.native_type,
            thumbnail_url: bundle_product.product.thumbnail_alive&.url,
            url: bundle_product.product.long_url,
            quantity: bundle_product.quantity,
            variant: bundle_product.variant.present? ? { id: bundle_product.variant.external_id, name: bundle_product.variant.name } : nil,
            custom_fields: bundle_product.product.custom_field_descriptors,
          }
        end,
      },
      price: cart_item[:price],
      option_id:,
      rent: cart_item[:rental],
      recurrence: cart_item[:recurrence],
      quantity: cart_item[:quantity],
      call_start_time: cart_item[:call_start_time],
      pay_in_installments: cart_item[:pay_in_installments],
      **cart_item.slice(:renews_after_duration),
      force_new_subscription: (logged_in_user.present? || embedded) && (cart_item[:force_new_subscription] || false),
      affiliate_id: params[:affiliate_id],
      recommended_by: params[:recommended_by],
      recommender_model_name: params[:recommender_model_name],
      accepted_offer: accepted_offer ? { id: accepted_offer.external_id, variant_id: accepted_offer&.variant&.external_id, discount: accepted_offer.redeemable_offer_code(quantity: cart_item[:quantity] || 1)&.discount_for_display(buyer: logged_in_user, product: accepted_offer.product) } : nil,
    }
    unless value[:force_new_subscription]
      membership = Subscription.checkout_restart_for_buyer(product:, buyer: logged_in_user) if !arrival || product.free_trial_enabled?
      if membership
        overdue = membership.overdue_for_charge?
        value[:product][:restarts_lapsed_membership] = true if overdue
        # Manage applies any remaining credit. Saved lines also need it unless this tab restores a signed intent.
        value[:product][:restart_url] = manage_subscription_path(membership.external_id) unless overdue && arrival
      end
      value[:restart_intent] = Checkout::RestartIntentToken.issue(product:, buyer: logged_in_user) if arrival && product.is_recurring_billing
    end
    if include_cross_sells
      selected_option_name = value[:product][:options].find { |option| option[:id] == option_id }&.[](:name)
      upsell_positions = product.user.checkout_upsell_positions
      value[:product][:cross_sells] = product.available_cross_sells.filter_map do |cross_sell|
        offered_variant = cross_sell.offered_variant_for(selected_option_name)
        next unless cross_sell.offerable? &&
          cross_sell.product.alive? &&
          !(product.sold_only_as_add_on? && cross_sell.product.sold_only_as_add_on?) &&
          (cross_sell.product.remaining_for_sale_count.nil? || cross_sell.product.remaining_for_sale_count > 0) &&
          (offered_variant.blank? || offered_variant.available?) &&
          (
            cross_sell.seller == logged_in_user ||
            !already_purchased?(cross_sell.product, offered_variant)
          )

        offered_product = cross_sell.product
        offered_product_cart_item = offered_product.cart_item(
          {
            option: offered_variant&.external_id,
            recurrence: offered_product.default_price_recurrence&.recurrence
          }
        )
        {
          id: cross_sell.external_id,
          position: upsell_positions[cross_sell.id],
          replace_selected_products: cross_sell.replace_selected_products,
          text: cross_sell.text.to_s,
          description: Rinku.auto_link(sanitize(cross_sell.description).to_s, :all, 'target="_blank" rel="noopener"'),
          offered_product: checkout_product(offered_product, offered_product_cart_item, affiliate_params_for(cross_sell), include_cross_sells: false, arrival: true, sold_through: cross_sell),
          offered_product_cross_sell_ids: offered_product.available_cross_sells.map(&:external_id),
          discount: cross_sell.redeemable_offer_code&.discount_for_display(buyer: logged_in_user, product: cross_sell.product),
          ratings: offered_product.display_product_reviews? ? {
            count: offered_product.reviews_count,
            average: offered_product.average_rating,
          } : nil,
        }
      end
    end
    value
  end

  def subscription_manager_props(subscription:)
    return nil unless subscription.present? && subscription.original_purchase.present?
    product = subscription.link
    tier_attrs = {
      recurrence: subscription.recurrence,
      variants: subscription.original_purchase.tiers,
      price_cents: subscription.current_plan_displayed_price_cents(authenticated_offer_code_buyer: logged_in_user) / subscription.original_purchase.quantity,
    }
    current_recurrence_alive = product.recurrence_price_enabled?(subscription.recurrence)
    # Overdue plan/seat changes reprice at the live catalog only when that recurrence is
    # still offered. A retired recurrence is only present via subscription_attrs.
    show_current_prices = subscription.deactivated? ||
      (current_recurrence_alive && (subscription.alive? || subscription.overdue_for_charge?))
    versions = subscription.original_purchase.variant_attributes
    categories = product.variant_categories_alive
    if product.is_legacy_subscription? && versions.any?
      categories = categories.where(id: versions.map(&:variant_category_id))
    end
    variant_category = categories.first
    # An option needs the prices of its tier and the recurrences the product sells. Load both once for all tiers.
    options = variant_category ? variant_category.variants.in_order.alive.includes(:alive_prices, variant_category: { link: :alive_prices }).map do |variant|
      subscribed = !subscription.deactivated? && tier_attrs[:variants].include?(variant)
      variant.to_option(subscription_attrs: (tier_attrs unless show_current_prices), subscribed:, use_loaded_counts: true)
    end : []
    tier = versions.find { |version| version.variant_category_id == variant_category&.id } || versions.first
    # Manage lets the member change one category at a time.
    retained_versions = product.is_legacy_subscription? ? versions - [tier] : []
    retained_price = retained_versions.sum { |version| version.price_difference_cents.to_i }
    if tier.present? && !options.any? { |option| option[:id] == tier.external_id }
      options << tier.to_option(subscription_attrs: tier_attrs, subscribed: !subscription.deactivated?)
    end
    # A plan change keeps the subscription's code without rechecking its spend minimum.
    discount = subscription_discount_for_next_charge(subscription, buyer: logged_in_user)&.except(:minimum_amount_cents)
    subscription_price = subscription.current_subscription_price_cents(authenticated_offer_code_buyer: logged_in_user)
    # During a trial the updater applies a changed tier price now. Paid time keeps the original purchase.
    fixed_trial_restart = subscription.deactivated? && subscription.in_free_trial? && subscription.tier.present? && !subscription.tier.customizable_price?
    restart_price = subscription.changed_tier_price_cents(authenticated_offer_code_buyer: logged_in_user) if fixed_trial_restart
    next_charge_price = subscription.charges_completed? ? 0 : subscription.next_charge_price_cents(restart_price:)
    discount_duration = subscription.original_purchase.purchase_offer_code_discount&.duration_in_billing_cycles if discount
    remaining_discount = if discount_duration
      payments = discount_duration - subscription.charges_under_current_discount_count
      if payments.positive? && (!subscription.has_fixed_length? || payments < subscription.remaining_charges_count)
        { payments:, regular_price: restart_price || subscription.renewal_pre_discount_total_cents }
      end
    elsif subscription.deactivated? && next_charge_price.zero? && !subscription.renews_free? && !subscription.charges_completed?
      { payments: nil, regular_price: restart_price || subscription.renewal_pre_discount_total_cents }
    end

    pre_discount_price = if subscription.is_installment_plan
      subscription_price
    elsif discount&.dig(:type) == "fixed" && discount[:once_per_cart]
      subscription.renewal_pre_discount_total_cents
    else
      subscription_price
    end
    prices = product.prices.alive.is_buy.to_a
    if !prices.any? { |price| price.recurrence == subscription.recurrence }
      prices << product.prices.is_buy.where(recurrence: subscription.recurrence).order(deleted_at: :desc).take
    end
    requires_new_payment_method = product.free_trial_enabled? && subscription.deactivated? && subscription.cancelled_by_seller?
    card_to_charge = subscription.credit_card_to_charge unless requires_new_payment_method
    used_paypal = CheckoutPresenter.saved_paypal(card_to_charge)

    {
      **checkout_common,
      product: {
        # An existing subscriber keeps the country they were sold: this page is where a declined
        # renewal updates its card, so the new-sale country restriction must not apply here.
        **product_common(product, recommended_by: nil, restrict_shipping_countries: false),
        id: product.external_id,
        native_type: product.native_type,
        require_shipping: product.require_shipping?,
        recurrences: subscription.is_installment_plan ? [] : prices
                       .sort_by { |price| BasePrice::Recurrence.number_of_months_in_recurrence(price.recurrence) }
                       .map { |price| { id: price.external_id, recurrence: price.recurrence, price_cents: price.price_cents + retained_price } },
        options:,
      },
      contact_info: {
        email: subscription.email,
        full_name: subscription.original_purchase.full_name || "",
        street: subscription.original_purchase.street_address || "",
        city: subscription.original_purchase.city || "",
        state: subscription.original_purchase.state || "",
        zip: subscription.original_purchase.zip_code || "",
        country: Compliance::Countries.find_by_name(
          subscription.original_purchase.country.presence || subscription.original_purchase.ip_country
        )&.alpha2 || "",
      },
      used_card: CheckoutPresenter.saved_card(card_to_charge),
      used_paypal: used_paypal && { **used_paypal, usable: saved_paypal_usable?(subscription, card_to_charge) },
      # When the seller is in the Apple Pay merchant-token rollout (antiwork/gumroad#5727), a
      # payment-method update via Apple Pay declares the subscription's recurring agreement so
      # Apple issues a durable merchant token. This page is where buyers land after a renewal
      # decline — often caused by a device-bound token dying with the old device — so making the
      # replacement token device-independent matters most here.
      request_apple_pay_merchant_tokens: Feature.active?(Checkout::StripePaymentPresenter::APPLE_PAY_MERCHANT_TOKENS_FEATURE_NAME, subscription.seller),
      subscription: {
        id: subscription.external_id,
        option_id: (tier || product.default_tier)&.external_id,
        recurrence: subscription.recurrence,
        price: subscription_price,
        original_price: subscription.price_cents_before_plan_change(authenticated_offer_code_buyer: logged_in_user),
        # Display only: priced for the subscription's account, as the renewal charge is, not for whoever is viewing.
        # A fixed-length membership that has collected every charge never bills again.
        next_charge_price:,
        keeps_trial_price: fixed_trial_restart && restart_price.nil?,
        remaining_discount:,
        pre_discount_price:,
        prorated_discount_price_cents: subscription.prorated_discount_price_cents,
        quantity: subscription.original_purchase.quantity,
        alive: subscription.alive?(include_pending_cancellation: false),
        pending_cancellation: subscription.pending_cancellation?,
        requires_new_payment_method:,
        discount:,
        option_discounts: plan_change_option_discounts(discount, subscription, options, retained_versions),
        end_time_of_subscription: subscription.end_time_of_subscription.iso8601,
        successful_purchases_count: subscription.purchases.successful.count,
        # Charges still owed for fixed-length subscriptions (installment plans, fixed-duration
        # memberships); null when the subscription renews until cancelled. Bounds the recurring
        # agreement declared on the Apple Pay sheet — and 0 (a fixed-length subscription with
        # every charge already collected) tells the client to declare no agreement at all, which
        # a bare count couldn't distinguish from "renews forever".
        remaining_charges_count: subscription.has_fixed_length? ? subscription.remaining_charges_count : nil,
        is_in_free_trial: subscription.in_free_trial?,
        is_test: subscription.is_test_subscription,
        is_overdue_for_charge: subscription.overdue_for_charge?,
        payment_method_update_required: subscription.status == "payment_method_update_required" && !subscription.indian_card_mandate_held?,
        payment_method_confirmation_pending: subscription.alive?(include_pending_cancellation: false) && subscription.indian_card_mandate_held?,
        is_gift: subscription.gift?,
        is_installment_plan: subscription.is_installment_plan,
        # False when the seller has retired the recurrence this buyer is on; the row is still
        # offered above only because it is theirs.
        current_recurrence_available: current_recurrence_alive,
      }
    }
  end

  def self.saved_card(card)
    card.present? && card.card_type != "paypal" ? { type: card.card_type, number: card.visual, expiration_date: card.expiry_visual, requires_mandate: card.requires_mandate? } : nil
  end

  def self.saved_paypal(card)
    card.present? && card.card_type == "paypal" ? { visual: card.visual } : nil
  end

  private
    # The seller showing another seller's product earns their affiliate commission on it.
    def affiliate_params_for(cross_sell)
      affiliation = cross_sell.affiliation
      affiliation ? { affiliate_id: affiliation.external_id_numeric.to_s } : {}
    end

    # Matches what the server does with the account. Native PayPal only charges through the seller's
    # own PayPal merchant account (renewal, user-card fallback and restart alike). Braintree PayPal
    # keeps renewing, but a restart also has to pass User#supports_card?.
    def saved_paypal_usable?(subscription, card)
      seller = subscription.link.user
      return seller.native_paypal_payment_enabled? if card.paypal_charge_processor?

      subscription.alive?(include_pending_cancellation: false) || seller.supports_card?(card.as_json)
    end

    # The items this request's params add to the page's cart, and whether they replace it. Shared
    # by checkout_props (which renders them) and checkout_payment_props (which needs the same set
    # to decide the payment lane), so the two can never disagree about what the cart holds.
    def params_add_products(params:, user:, cart:)
      props = {
        add_products: [],
        **add_url_products_props(params:, user:),
        **checkout_wishlist_props(params:),
        **checkout_wishlist_gift_props(params:),
      }
      saved_cart = cart unless props[:clear_cart] || clears_cart?(params)
      props[:add_products] = without_lone_add_ons(props[:add_products], saved_cart)
      props[:clear_cart] = true if link_replaces_cart?(params, props[:add_products])
      props
    end

    # A product sold only with others arrives when one of them comes with it or is in the saved cart.
    def without_lone_add_ons(add_products, saved_cart)
      add_ons, others = add_products.compact.pluck(:product).partition { _1.key?(:sold_with) }.map { |products| products.pluck(:permalink) }
      return add_products if add_ons.empty?

      permalinks = others + (saved_cart ? saved_cart.visible_cart_products.pluck("links.unique_permalink") : [])
      lone = Link.where(unique_permalink: add_ons).reject { _1.available_as_add_on?(permalinks:) }.map(&:unique_permalink)
      add_products.reject { _1 && lone.include?(_1[:product][:permalink]) }
    end

    def add_on_arrival_notice(lines, arrival_props)
      arrived = arrival_props[:add_products].compact.map { _1[:product][:permalink] }
      product, = lines.find { |product, _| product.sold_only_as_add_on? && arrived.exclude?(product.unique_permalink) }
      return if product.nil?

      # Checkout doesn't offer it either, so don't send the buyer to buy another product for it.
      sold_with = product.sold_with_props if product.alive? && product.remaining_for_sale_count != 0
      reason = "#{product.name} isn't sold on its own, so we didn't add it to your cart."
      last_step = ", then add #{product.name} at checkout."
      notice = if sold_with.nil? || (!sold_with[:any] && sold_with[:products].empty?)
        { message: "You can't buy #{product.name} right now.", url: nil }
      elsif sold_with[:any]
        { message: "#{reason} Buy any other product from", url: product.user.profile_url, link_text: product.user.name_or_username, message_after_link: last_step }
      elsif sold_with[:products].one?
        name, url = sold_with[:products].first.values_at(:name, :url)
        { message: "#{reason} Buy", url:, link_text: name, message_after_link: last_step }
      else
        { message: reason, url: product.long_url, link_text: "Choose a product to buy it with", message_after_link: "." }
      end
      { **notice, variant: "warning" }
    end

    # No other product in the cart, so only an offer that sells it alone or an earlier purchase does.
    def needs_main_product?(product, offer)
      product.sold_only_as_add_on? &&
        !product.available_as_add_on?(permalinks: [], buyer: logged_in_user, browser_guid:, accepted_offer: offer)
    end

    # `clear_cart=true` makes a seller's link start from an empty cart. The link must bring something
    # the buyer can buy: a sold-out or unpublished product still arrives as a line, and a dead link
    # must never cost the buyer their saved cart.
    def link_replaces_cart?(params, add_products)
      return false unless clears_cart?(params)

      in_stock = add_products.compact.select { arrival_in_stock?(_1) }
      Link.alive.where(unique_permalink: in_stock.map { _1.dig(:product, :permalink) }).any?(&:published?)
    end

    def clears_cart?(params) = params[:clear_cart] == "true" && Feature.active?(CLEAR_CART_LINK_FEATURE)

    def arrival_in_stock?(add_product)
      product = add_product[:product]
      option = product[:options].find { _1[:id] == add_product[:option_id] }
      product[:quantity_remaining] != 0 && option&.dig(:quantity_left) != 0
    end

    def add_url_products_props(params:, user:)
      {
        add_products: url_lines(params, user:).filter_map do |product, line_params|
          cart_item = product.cart_item(line_params)
          # No selectable tier (closed or sold out): arriving would add a zero-quantity, $0 line.
          next if no_selectable_tier?(product, cart_item)

          checkout_product(product, cart_item, line_params, arrival: true)
        end.uniq { cart_line_key(_1) }
      }
    end

    # What makes two arriving products the same cart line; the page uses the same rule (`lineKey` in
    # initialCheckout.ts). A cart holds one tier of a membership, but several versions of a product.
    def cart_line_key(add_product)
      product = add_product[:product]
      [product[:permalink], product[:recurrences].nil? ? add_product[:option_id] : nil]
    end

    # Preserve cart_item's fallback from a closed tier to an open tier.
    # A linked tier with no inventory stays selected and reports 0 left.
    def no_selectable_tier?(product, cart_item)
      product.is_tiered_membership && (cart_item[:option].nil? || cart_item[:option][:quantity_left] == 0)
    end

    def checkout_wishlist_props(params:)
      wishlist_with_products = checkout_wishlist_with_products(params)
      return {} if wishlist_with_products.nil?

      wishlist, products = wishlist_with_products
      affiliate_id = wishlist.user.global_affiliate&.external_id_numeric&.to_s

      {
        add_products: products.filter_map do |wishlist_product|
          checkout_wishlist_product(wishlist_product, params.reverse_merge(affiliate_id:))
        end
      }
    end

    def checkout_wishlist_gift_props(params:)
      wishlist_product = gift_wishlist_product(params)
      return {} if wishlist_product.nil?

      {
        clear_cart: true,
        add_products: [checkout_wishlist_product(wishlist_product, params)],
        gift: { type: "anonymous", id: wishlist_product.wishlist.user.external_id, name: wishlist_product.wishlist.user.name_or_username, note: "", hideGifter: false }
      }
    end

    # A row whose version the seller deleted is skipped, not substituted: `cart_item` would fall
    # back to the first option still in stock, so the buyer would be charged for a version the
    # wishlist owner never chose and would never see the swap.
    def checkout_wishlist_product(wishlist_product, params)
      return unless wishlist_product.variant_available?

      cart_item = wishlist_product.product.cart_item(
        option: wishlist_product.variant&.external_id,
        rent: wishlist_product.rent,
        recurrence: wishlist_product.recurrence,
        quantity: wishlist_product.quantity,
      )
      checkout_product(
        wishlist_product.product,
        cart_item,
        params.reverse_merge(recommended_by: RecommendationType::WISHLIST_RECOMMENDATION),
        arrival: true,
      )
    end

    def checkout_user(params)
      params[:username] && User.find_by_username(params[:username])
    end

    def url_sellers(params) = url_lines(params).map { |product, _| product.user }.uniq

    # Each product the URL names, with the params of its line. `product` is one permalink, or a list
    # of them (one link that fills the cart). Unknown and deleted permalinks are skipped, and the list
    # stops at what a cart can hold.
    #
    # A single `option`, `price`, `quantity` or other line param describes one line, so it only applies
    # when the URL names one product. A list of them pairs with the products by position. A list of
    # another length is ignored, because its values could land on the wrong products.
    def url_lines(params, user: checkout_user(params))
      permalinks = Array.wrap(params[:product])
      lists = LIST_LINE_PARAMS.select { params[_1].is_a?(Array) }
      paired = lists.select { params[_1].length == permalinks.length }

      lines = permalinks.each_with_index.filter_map do |permalink, index|
        [permalink, paired.index_with { params[_1][index].presence }] if permalink.is_a?(String) && permalink.present?
      end.uniq.first(Cart::MAX_ALLOWED_CART_PRODUCTS)

      shared_params = params.except(*lists, *(lines.many? ? URL_LINE_PARAMS : []))
      lines.filter_map do |permalink, values|
        product = user ? Link.fetch_leniently(permalink, user:) : Link.fetch(permalink)
        [product, shared_params.merge(listed_line_params(product, values))] if product
      end
    end

    def listed_line_params(product, values)
      option = values[:option]
      option ||= product.options.find { _1[:name] == values[:variant] }&.fetch(:id) if values[:variant]
      quantity = values[:quantity] if values[:quantity].to_i.positive?
      { option:, quantity: }.compact
    end

    def checkout_wishlist_with_products(params)
      wishlist = Wishlist.alive.find_by_external_id(params[:wishlist]) if params[:wishlist].present?
      return if wishlist.nil?

      [
        wishlist,
        wishlist.alive_wishlist_products.available_to_buy.preload(
          :variant,
          product: [
            :user,
            :thumbnail,
            :installment_plan,
            :variant_categories_alive,
            :alive_variants,
            { available_upsell: :seller },
          ]
        ),
      ]
    end

    def gift_wishlist_product(params)
      wishlist_product = WishlistProduct.alive.find_by_external_id(params[:gift_wishlist_product]) if params[:gift_wishlist_product].present?
      return if wishlist_product.nil?
      # You gift someone else's wishlist, never your own.
      return if wishlist_product.wishlist&.user == logged_in_user
      # A deleted version cannot be gifted: `cart_item` would swap in the first option in stock.
      return unless wishlist_product.variant_available?
      # A gift from a wishlist is the only line in its cart.
      return if wishlist_product.product.sold_only_as_add_on?

      wishlist_product
    end

    # The link can replace a location guess, but a saved country belongs to the buyer's address.
    def link_buyer_props(params, props)
      full_name = params[:full_name].to_s.strip.presence
      country = params[:country].to_s.strip.upcase
      link_props = { full_name: }.compact
      return link_props if logged_in_user&.country.present? || country == props[:country] || !props[:countries].key?(country)

      # The rest of the address belongs to the country it replaces. Canada starts on its first
      # province, as when the buyer picks it from the list.
      link_props.merge(country:, state: (props[:ca_provinces].first if country == Compliance::Countries::CAN.alpha2), address: nil)
    end

    def checkout_common
      {
        discover_url: discover_url(protocol: PROTOCOL, host: DISCOVER_DOMAIN),
        countries: Compliance::Countries.for_select.to_h,
        us_states: STATES,
        ca_provinces: Compliance::Countries.subdivisions_for_select(Compliance::Countries::CAN.alpha2).map(&:first),
        recaptcha_key: GlobalConfig.get("RECAPTCHA_MONEY_SITE_KEY"),
        paypal_client_id: PAYPAL_PARTNER_CLIENT_ID,
      }
    end

    def product_common(product, recommended_by:, restrict_shipping_countries: true)
      paypal_account = product.user.merchant_account(PaypalChargeProcessor.charge_processor_id)
      buyer_currency_display = buyer_currency_display_props(product:, price_cents: product.price_cents, ip:)
      shippable_country_codes = restrict_shipping_countries ? product.buyer_country_codes : product.shippable_country_codes(restrict_to_supported_countries: false)

      {
        permalink: product.unique_permalink,
        name: product.name,
        creator: product.user.username ? {
          name: product.user.name || product.user.username,
          profile_url: product.user.profile_url(recommended_by:),
          avatar_url: product.user.avatar_url,
          id: product.user.external_id,
        } : nil,
        currency_code: product.price_currency_type.downcase,
        price_cents: product.price_cents,
        buyer_currency_display:,
        supports_paypal: supports_paypal(product, paypal_account),
        paypal_order_merchant_id: (paypal_account.charge_processor_merchant_id if paypal_account&.currency == Currency::USD),
        # Whole-cart opt-out: the PayPal button set is page-level, so the client ANDs this across
        # every product in the cart before hiding PayPal's card funding button.
        paypal_card_funding_disabled: product.user.paypal_card_funding_disabled?,
        # Per-product for the surfaces that build their own payment config (the subscription manage
        # page and the dashboard preview) and so never see checkoutPayment.stripe_link_enabled.
        link_disabled: product.user.link_disabled?,
        custom_fields: product.custom_field_descriptors,
        exchange_rate: get_rate(product.price_currency_type).to_f / (is_currency_type_single_unit?(product.price_currency_type) ? 100 : 1),
        is_tiered_membership: product.is_tiered_membership,
        is_legacy_subscription: product.is_legacy_subscription?,
        pwyw: product.customizable_price ? { suggested_price_cents: product.suggested_price_cents } : nil,
        installment_plan: product.installment_plan ? {
          number_of_installments: product.installment_plan.number_of_installments,
          recurrence: product.installment_plan.recurrence,
        } : nil,
        is_multiseat_license: product.multiseat_license_enabled?,
        shippable_country_codes:,
        # A digital product can require a shipping address and also sends an empty list, so the
        # client cannot tell "ships nowhere" from "no country restriction" without this.
        ships_nowhere: shippable_country_codes.empty? && (product.is_physical || product.printed_bundle_products.any?),
      }
    end

    # PayPal stays available to buyers on the presentment-display lane: selecting the
    # PayPal tab flips the cart display and charge to canonical USD, and the current browser
    # bundle withholds the quote token. Charge::CreateService also ignores quote tokens after
    # resolving a non-Stripe charge so an older bundle cannot strand a PayPal checkout.
    def supports_paypal(product, paypal_account)
      return if Feature.active?(:disable_paypal_sales)
      return if Feature.active?(:disable_nsfw_paypal_connect_sales) && product.hides_paypal_as_adult?

      if Feature.active?(:disable_paypal_connect_sales)
        return if product.is_recurring_billing? || !product.user.pay_with_paypal_enabled?
        "braintree"
      elsif paypal_account.present?
        "native"
      elsif product.user.pay_with_paypal_enabled?
        "braintree"
      end
    end

    # Answers "has the logged-in buyer already bought this exact product + variant
    # combination?" for upsell and cross-sell filtering. We only ever check the handful
    # of upsell/cross-sell candidates attached to the cart, so we query the buyer's
    # purchases of each candidate product individually instead of loading their entire
    # purchase history. Buyers with thousands of purchases used to time out the whole
    # checkout page when a cart item had a cross-sell, because the old implementation
    # materialized every purchase (with products and variants) just to build a lookup set.
    def already_purchased?(product, variant)
      return false if logged_in_user.nil? || product.nil?
      purchased_variant_ids_for(product).include?(variant&.id)
    end

    # For one product, returns the set of variant ids the buyer's purchases were made
    # with (nil when a purchase had no variant). Memoized per product so repeated checks
    # for the same product (e.g. several upsell variants) reuse the single query.
    def purchased_variant_ids_for(product)
      @_purchased_variant_ids_by_product ||= {}
      @_purchased_variant_ids_by_product[product.id] ||= logged_in_user.purchases.where(link_id: product.id).includes(:variant_attributes).map { |purchase| purchase.variant_attributes.first&.id }.to_set
    end

    # The discount each option keeps on a plan change: the subscription's code on the options in its
    # scope. Only the seat minimum is left to the page, because the buyer picks the seat count there.
    def plan_change_option_discounts(discount, subscription, options, retained_versions)
      return {} if discount.nil?

      product = subscription.link
      option_ids = discount.dig(:option_ids_by_product, product.external_id)
      if option_ids && retained_versions.any?
        purchase = subscription.original_purchase
        code = subscription.auto_renewal_offer_code(authenticated_offer_code_buyer: logged_in_user)&.offer_code ||
          purchase.purchase_offer_code_discount&.offer_code || purchase.offer_code
        # The selector can only check the visible version. Resolve the full selection here.
        resolved = discount.except(:option_ids_by_product)
        return options.to_h do |option|
          [option[:id], (resolved if code&.applicable_to_variants?(product, retained_versions + [option[:id]]))]
        end
      end

      options.to_h { |option| [option[:id], (discount if option_ids.nil? || option_ids.include?(option[:id]))] }
    end

    def subscription_discount_for_next_charge(subscription, buyer: logged_in_user)
      if (auto = subscription.auto_renewal_offer_code(authenticated_offer_code_buyer: buyer))
        return auto.offer_code.discount.merge(
          auto.offer_code_is_percent ? { type: "percent", percents: auto.offer_code_amount } : { type: "fixed", cents: auto.offer_code_amount }
        )
      end

      return nil unless subscription.discount_applies_to_next_charge?

      original_purchase = subscription.original_purchase
      original_offer_code = original_purchase&.purchase_offer_code_discount&.offer_code || original_purchase&.offer_code
      return nil if original_offer_code&.tiered?

      displayed = subscription.original_offer_code&.discount_for_display(buyer:, product: subscription.link, fallback_purchase: original_purchase)
      # The cached discount is a pricing stub with no scope of its own, so without this the Manage
      # page offers the discount on every option while the charge keeps it to the scoped ones.
      persisted_code = original_purchase&.purchase_offer_code_discount&.offer_code
      return displayed unless displayed.present? && persisted_code&.variants&.any?

      displayed.merge(option_ids_by_product: persisted_code.option_ids_by_product)
    end
end
