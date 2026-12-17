# frozen_string_literal: true

class ProductPresenter::ProductProps
  include Rails.application.routes.url_helpers
  include ProductsHelper
  include CurrencyHelper

  SALES_COUNT_CACHE_KEY_REFIX = ProductPresenter::SALES_COUNT_CACHE_KEY_REFIX
  SALES_COUNT_CACHE_METRICS_KEY = ProductPresenter::SALES_COUNT_CACHE_METRICS_KEY

  def initialize(product:)
    @product = product
    @seller = product.user
  end

  def props(seller_custom_domain_url:, request:, pundit_user:, recommended_by: nil, discount_code: nil, quantity: 1, layout: nil, purchase_id: nil, purchase_email_digest: nil)
    discount_code_result = discount_code_props(discount_code, quantity, pundit_user&.user)
    ppp_details = product.ppp_details(request.remote_ip)
    displayed_price_cents = displayed_price_cents(discount_code_result:, ppp_details:, quantity:)
    original_price_cents = product.price_cents if displayed_price_cents.present? && displayed_price_cents < product.price_cents
    buyer_currency_display = buyer_currency_display_props(product:, price_cents: displayed_price_cents, ip: request.remote_ip, preferred_currency: buyer_currency_preference(request))
    options = product.options
    rental = product.rental
    can_edit = pundit_user&.user ? Pundit.policy!(pundit_user, product).edit? : false

    {
      product: {
        id: product.external_id,
        permalink: product.unique_permalink,
        name: product.name,
        seller: UserPresenter.new(user: seller).author_byline_props(custom_domain_url: seller_custom_domain_url, recommended_by:),
        collaborating_user: collaborator.present? ? UserPresenter.new(user: collaborator).author_byline_props : nil,
        covers: product.display_asset_previews.as_json,
        main_cover_id: product.main_preview&.guid,
        thumbnail_url: product.thumbnail&.alive&.url,
        quantity_remaining: product.remaining_for_sale_count,
        long_url: product.long_url,
        is_sales_limited: product.max_purchase_count?,
        ratings: product.display_product_reviews? ? product.rating_stats : nil,
        # Excludes this product so its own reviews never inflate the seller
        # rollup shown on its page (gumroad-private#1669).
        **(seller.reputation_summary_enabled? ? { seller_reputation: seller.seller_reputation_summary(exclude_product: product, snapshot_only: true) } : {}),
        custom_button_text_option: product.custom_button_text_option,
        is_compliance_blocked: product.compliance_blocked(request.remote_ip),
        is_published: !product.draft && product.alive?,
        is_stream_only: product.has_stream_only_files?,
        streamable: product.streamable?,
        sales_count: ProductPresenter.cached_sales_count(product),
        summary: product.custom_summary.presence,
        attributes: attributes_props,
        description_html: product.html_safe_description,
        currency_code: (product.price_currency_type.presence || Currency::USD).downcase,
        price_cents: product.price_cents,
        buyer_currency_display:,
        **buyer_local_price_props(product:, original_price_cents:, buyer_currency_display:),
        rental_price_cents: product.rental_price_cents,
        pwyw: product.customizable_price ? { suggested_price_cents: product.suggested_price_cents, default_price_cents: pwyw_default_price_cents(options:, rental:) } : nil,
        **ProductPresenter::InstallmentPlanProps.new(product:).props,
        is_legacy_subscription: product.is_legacy_subscription?,
        is_tiered_membership: product.is_tiered_membership,
        is_recurring_billing: product.is_recurring_billing,
        is_physical: product.is_physical,
        custom_view_content_button_text: product.custom_view_content_button_text.presence,
        is_multiseat_license: product.multiseat_license_enabled?,
        is_licensed: product.is_licensed?,
        hide_sold_out_variants: product.hide_sold_out_variants?,
        native_type: product.native_type,
        preorder: product.is_in_preorder_state ? { release_date: product.preorder_link.release_at } : nil,
        duration_in_months: product.duration_in_months,
        rental:,
        is_quantity_enabled: product.quantity_enabled,
        free_trial: product.free_trial_enabled ? {
          duration: {
            unit: product.free_trial_duration_unit,
            amount: product.free_trial_duration_amount
          }
        } : nil,
        recurrences: product.recurrences,
        options:,
        analytics: product.analytics_data,
        has_third_party_analytics: product.has_third_party_analytics?("product"),
        ppp_details:,
        can_edit:,
        # The seller's own purchase is a test purchase, which the checkout accepts before the product is
        # published (Purchase#product_is_sellable), so the page offers the seller a buy button on a draft.
        # A team member who can edit is not the purchaser the checkout checks, so this is the seller only.
        viewer_is_seller: pundit_user&.user.present? && pundit_user.user.id == product.user_id,
        waitlist: waitlist_props(can_edit:),
        refund_policy: refund_policy_props,
        bundle_products: product.bundle_products.in_order.includes(:variant, product: ProductPresenter::ASSOCIATIONS_FOR_CARD).alive.map { bundle_product_props(_1, request:, recommended_by:, layout:) },
        public_files: product.alive_public_files.attached.map { PublicFilePresenter.new(public_file: _1).props },
        file_summaries: Product::FileSummaryService.new(product).perform,
      },
      discount_code: discount_code_result,
      sale_label: sale_label(discount_code_result),
      selection_discounts: selection_discounts(url_code: discount_code, quantity:, recurrence: product.recurrences&.dig(:default), buyer: pundit_user&.user),
      purchase: purchase_props(product.purchase_info_for_product_page(pundit_user&.user, incoming_browser_guid(request), purchase_id:, purchase_email_digest:)),
      wishlists: pundit_user&.seller.present? ? (
        pundit_user.seller.wishlists.alive.includes(:alive_wishlist_products).map { |wishlist| WishlistPresenter.new(wishlist:).listing_props(product:) }
      ) : [],
    }
  end

  # The code each option would get at its own price for this selection, so every option row and the
  # selected price show what checkout will charge. Rentals are weighed on their own price, in
  # rent_options when the buyer can also buy. price_cents is the pay-what-you-want amount for option_id.
  def selection_discounts(url_code:, quantity:, recurrence:, buyer:, option_id: nil, price_cents: nil)
    quantity = [quantity.to_i, 1].max
    inputs = { url_code: url_code.presence, quantity:, recurrence:, option_id:, price_cents: }
    return inputs.merge(options: {}, rent_options: nil) if url_code.blank? && BestOfferCodeService.new(product:, buyer:).default_offer_codes.empty?

    records = product.option_records.index_by(&:external_id)
    all_options = product.options
    evaluations = {}
    quotes = ->(rent) do
      (all_options.presence || [nil]).filter_map do |option|
        id = option&.dig(:id)
        item = product.cart_item({ option: id, rent:, recurrence:, quantity:, price: id == option_id ? price_cents : nil }, all_options)
        # A tier closed to new buyers cannot be picked, and cart_item prices another one in its place.
        next if id && item[:option]&.dig(:id) != id

        result = BestOfferCodeService.new(product:, url_code:, quantity:, buyer:, comparison_price_cents: item[:price], option: records[id], evaluations:).result
        [id.to_s, { discount_code: result, sale_label: sale_label(result) }]
      end.to_h
    end
    rental = product.rental
    inputs.merge(options: quotes.(!!rental&.dig(:rent_only)), rent_options: rental && !rental[:rent_only] ? quotes.(true) : nil)
  end

  private
    attr_reader :product, :seller

    # The count is for the seller's own view of the page; visitors never get it.
    def waitlist_props(can_edit:)
      return unless product.accepts_waitlist_signups?

      {
        recaptcha_site_key: FollowRecaptcha.required?(seller) ? FollowRecaptcha.site_key : nil,
        count: can_edit ? product.waitlist_entries.joins(:follower).merge(Follower.active).count : nil,
      }
    end

    # The amount the pay-what-you-want box starts with. It is 0 only when nothing the buyer can pick
    # (option or rental) raises the minimum above $0 and the seller suggests no amount,
    # because a suggested price shows as the empty box's placeholder.
    def pwyw_default_price_cents(options:, rental:)
      return if product.is_tiered_membership || product.is_legacy_subscription?
      return unless product.price_cents.zero? && product.suggested_price_cents.to_i.zero?
      return unless rental.nil? || rental[:price_cents].zero?

      0 if options.all? { _1[:price_difference_cents].to_i.zero? }
    end

    # A guid ApplicationController#set_gumroad_guid minted for this response cannot
    # be on any purchase, so skip the purchases lookup for it.
    def incoming_browser_guid(request)
      return if request.try(:env)&.[](ApplicationController::MINTED_GUMROAD_GUID_ENV_KEY)

      request.cookie_jar[:_gumroad_guid]
    end

    # Only the seller's own auto-applied sale gets its label: a buyer who arrived with a different
    # ?code= that won the discount must not see this label next to a price it did not produce.
    def sale_label(discount_code_result)
      return unless discount_code_result&.dig(:valid)

      auto_code = product.user.auto_apply_offer_code_for(product)
      return if auto_code.nil?
      return unless OfferCode.normalize_code(discount_code_result[:code]).to_s.casecmp?(auto_code.code.to_s)

      auto_code.sale_label.presence || OfferCode::DEFAULT_SALE_LABEL
    end

    def discount_code_props(discount_code_from_url, quantity, buyer)
      BestOfferCodeService.new(
        product: product,
        url_code: discount_code_from_url,
        quantity: quantity,
        buyer: buyer
      ).result
    end

    def purchase_props(purchase_info)
      return if purchase_info.blank?

      {
        id: purchase_info[:id],
        email_digest: purchase_info[:email_digest],
        created_at: purchase_info[:created_at],
        review: purchase_info[:review],
        review_account_name: purchase_info[:review_account_name],
        should_show_receipt: purchase_info[:should_show_receipt],
        was_paid: purchase_info[:was_paid],
        is_gift_receiver_purchase: purchase_info[:is_gift_receiver_purchase],
        show_view_content_button_on_product_page: purchase_info[:show_view_content_button_on_product_page],
        total_price_including_tax_and_shipping: purchase_info[:total_price_including_tax_and_shipping],
        content_url: purchase_info[:content_url],
        subscription_has_lapsed: purchase_info[:subscription_has_lapsed],
        membership: purchase_info[:membership],
        # Only present for licensed products, and only when the visitor is identified
        # (signed-in purchaser or an HMAC'd receipt link). Link#purchase_info_for_product_page
        # strips it for purchases matched by the browser cookie alone.
        license_key: purchase_info[:license_key],
      }
    end

    def attributes_props
      product.custom_attributes.filter_map do |attr|
        { name: attr["name"], value: attr["value"] } if attr["name"].present? || attr["value"].present?
      end + product.file_info_for_product_page.map { |k, v| { name: k.to_s, value: v } }
    end

    def collaborator
      @_collaborator ||= product.collaborator_for_display
    end

    def bundle_product_props(bundle_product, request:, recommended_by: nil, layout: nil)
      product = bundle_product.product
      {
        id: product.external_id,
        name: product.name,
        ratings: (!@product.hide_bundle_product_reviews? && product.display_product_reviews?) ? {
          count: product.reviews_count,
          average: product.average_rating,
        } : nil,
        price: bundle_product.standalone_price_cents,
        currency_code: (product.price_currency_type.presence || Currency::USD).downcase,
        thumbnail_url: product.thumbnail_alive&.url,
        native_type: product.native_type,
        url: url_for_product_page(product, request:, recommended_by:, layout:),
        quantity: bundle_product.quantity,
        variant: bundle_product.variant&.name,
      }
    end

    def displayed_price_cents(discount_code_result:, ppp_details:, quantity:)
      return if product.price_cents.nil?

      price_cents = discounted_price_cents(product.price_cents, discount_code_result, quantity)
      ppp_price_cents = ppp_price_cents(product.price_cents, ppp_details)
      ppp_price_cents.present? && ppp_price_cents < price_cents ? ppp_price_cents : price_cents
    end

    def discounted_price_cents(price_cents, discount_code_result, quantity)
      return price_cents unless discount_code_result&.dig(:valid)

      discount = discount_code_result[:discount]
      return price_cents if quantity.to_i < discount[:minimum_quantity].to_i

      if discount[:type] == "fixed"
        [price_cents - discount[:cents], 0].max
      else
        price_cents - (price_cents * (discount[:percents] / 100.0)).round
      end
    end

    def ppp_price_cents(price_cents, ppp_details)
      return if ppp_details.blank? || price_cents.zero?

      [
        (ppp_details[:factor] * price_cents).round,
        ppp_details[:minimum_price]
      ].max
    end

    def refund_policy_props
      if seller.account_level_refund_policy_enabled?
        {
          title: seller.refund_policy.title,
          fine_print: seller.refund_policy.fine_print.present? ? ActionController::Base.helpers.simple_format(seller.refund_policy.fine_print) : nil,
          updated_at: seller.refund_policy.updated_at.to_date,
        }
      elsif product.product_refund_policy_enabled? && product.product_refund_policy.present?
        # The enabled flag can be out of sync with the underlying record: a product may have
        # product_refund_policy_enabled set while its ProductRefundPolicy row was deleted or
        # never created. Product::AsJson applies the same presence guard for this reason.
        {
          title: product.product_refund_policy.title,
          fine_print: product.product_refund_policy.fine_print.present? ? ActionController::Base.helpers.simple_format(product.product_refund_policy.fine_print) : nil,
          updated_at: product.product_refund_policy.updated_at.to_date,
        }
      else
        nil
      end
    end
end
