# frozen_string_literal: true

class CheckoutController < ApplicationController
  layout "inertia"

  CART_SHARE_URL_TTL = 7.days

  skip_before_action :set_analytics_meta_tags, only: :show
  before_action :process_cart_id_param, only: [:show]

  def show
    if embedded_arrival?
      # The browser refuses the frame on a site that the seller does not list.
      # Without its scheme, `http://localhost` would only match https.
      override_content_security_policy_directives(
        preserve_schemes: true,
        frame_ancestors: CheckoutPresenter.new(logged_in_user:, ip: request.remote_ip).frame_ancestors(params: checkout_params)
      )
      return render_checkout(empty_cart_presenter, embedded: true)
    end

    render_checkout(CartPresenter.new(logged_in_user:, ip: request.remote_ip, browser_guid: cookies[:_gumroad_guid]))
  end

  def update
    # Guard against the rare case where `cart` is sent as a scalar (e.g. `cart=foo`);
    # `params.require(:cart)` would return the String unchanged and `.permit` would raise.
    unless params[:cart].respond_to?(:permit)
      return refuse_cart_save("Sorry, something went wrong. Please try again.")
    end

    items = update_permitted_params[:items].to_a
    if items.length > Cart::MAX_ALLOWED_CART_PRODUCTS
      return refuse_cart_save("You cannot add more than #{Cart::MAX_ALLOWED_CART_PRODUCTS} products to the cart.")
    end

    # Reject invalid items before the transaction; skipping them during filtering
    # would mark every existing cart product deleted.
    if items.any? { |item| item[:product].blank? || item[:product][:id].blank? }
      return refuse_cart_save("A product in your cart is missing. Refresh the page and try again.")
    end

    cart = nil
    new_subscription_ids = []
    ActiveRecord::Base.transaction do
      if embedded_cart_save?
        cart = Cart.new
      else
        browser_guid = cookies[:_gumroad_guid]
        cart = Cart.fetch_by(user: logged_in_user, browser_guid:) || Cart.new(user: logged_in_user, browser_guid:)
        cart.browser_guid = browser_guid
      end
      cart.ip_address = request.remote_ip
      cart.email = logged_in_user&.email || update_permitted_params[:email].presence
      cart.return_url = update_permitted_params[:returnUrl]
      cart.reject_ppp_discount = update_permitted_params[:rejectPppDiscount] || false
      cart.discount_codes = update_permitted_params[:discountCodes].to_a.map { { code: _1[:code], fromUrl: _1[:fromUrl] } }
      cart.save!
      cart.lock!

      updated_cart_products = items.filter_map do |item|
        # The frontend sends quantity 0 to signal removal (ConfigurationSelector falls back to
        # `quantity ?? 0`). Skip those so they aren't persisted (quantity must be > 0) and let the
        # deletion step below clean up any existing matching record. Match a real numeric zero only:
        # a present-but-nonnumeric quantity ("abc") or a fractional one (0.5, which Integer() would
        # truncate to 0) is NOT a removal signal and must fall through to validation instead of
        # silently deleting the item.
        quantity = Integer(item[:quantity], exception: false) if item[:quantity].present?
        next if quantity&.zero? && item[:quantity].to_f.zero?

        product = Link.find_by_external_id!(item[:product][:id])
        option = item[:option_id].present? ? BaseVariant.find_by_external_id(item[:option_id]) : nil

        cart_product = cart.cart_products.alive.find_or_initialize_by(product:, option:)
        # Scoped: a collaborator id must not be stored on the cart line, where every consumer
        # (CartPresenter, the checkout payload) expects a direct or global affiliate.
        cart_product.affiliate = item[:affiliate_id].to_i.zero? ? nil : Affiliate.direct_or_global_affiliates.find_by_external_id_numeric(item[:affiliate_id].to_i)
        accepted_offer = item[:accepted_offer]
        if accepted_offer.present? && accepted_offer[:id].present?
          cart_product.accepted_offer = Upsell.find_by_external_id(accepted_offer[:id])
          cart_product.accepted_offer_details = {
            original_product_id: accepted_offer[:original_product_id],
            original_variant_id: accepted_offer[:original_variant_id],
          }
        else
          # A cart item that no longer carries an accepted offer must clear any offer left on the
          # existing row. This happens when a buyer removes the product that triggered a cross-sell;
          # retaining the association makes a later cart reload resurrect the discount and upsell.
          cart_product.accepted_offer = nil
          cart_product.accepted_offer_details = {}
        end
        cart_product.price = item[:price]
        cart_product.quantity = item[:quantity]
        cart_product.recurrence = item[:recurrence]
        cart_product.recommended_by = item[:recommended_by]
        # `rent` is a NOT NULL boolean, so a blank value from a client that serializes absent URL
        # params as empty strings casts to nil and aborts the whole cart save. Blank is not a rental.
        cart_product.rent = ActiveModel::Type::Boolean.new.cast(item[:rent]) || false
        # `url_parameters` and `referrer` are required by CartProduct (the former must be a JSON
        # object, the latter must be present). Some clients send a cart item without those keys at
        # all, in which case `item[:x]` is nil and a plain assignment would wipe the value the
        # record already has — including the empty hash CartProduct#assign_default_values just set
        # on a brand-new row, which then fails the JSON-schema validation and aborts the whole cart
        # save. Treat an absent key as "leave it alone" rather than "set it to nil"; a genuinely
        # missing referrer on a new item still fails validation, as it should.
        cart_product.url_parameters = item[:url_parameters] unless item[:url_parameters].nil?
        cart_product.referrer = item[:referrer] unless item[:referrer].nil?
        cart_product.recommender_model_name = item[:recommender_model_name]
        cart_product.call_start_time = item[:call_start_time].present? ? Time.zone.parse(item[:call_start_time]) : nil
        cart_product.pay_in_installments = !!item[:pay_in_installments] && product.allow_installment_plan?
        cart_product.renews_after_duration = product.renews_after_duration?(item[:renews_after_duration])
        cart_product.save!
        if product.is_recurring_billing && ActiveModel::Type::Boolean.new.cast(item[:force_new_subscription])
          new_subscription_ids << cart_product.id
        end
        cart_product
      end

      # Soft-deleting a stale cart product must not require it to be otherwise valid. Legacy/corrupt
      # records can have `quantity <= 0`, which would fail validation and abort the whole update, so
      # skip validations when removing them.
      cart.alive_cart_products.where.not(id: updated_cart_products.map(&:id)).find_each { _1.mark_deleted(validate: false) }

      # The cart in a seller's frame lives in the page alone. These rows exist only to price the
      # answer: saving them would replace the cart the buyer keeps on Gumroad.
      if embedded_cart_save?
        render_written_cart(cart, new_subscription_ids, embedded: true)
        raise ActiveRecord::Rollback
      end
    end
    return if performed?

    # The page saves through Inertia and reads back `cart` and `checkout_payment`: answer from the
    # cart just written rather than redirecting to a GET that looks it up again by cookie (see
    # render_checkout). A plain form post still gets the redirect.
    return redirect_to checkout_path, status: :see_other unless request.inertia?

    render_written_cart(cart, new_subscription_ids)
  rescue ActiveRecord::RecordInvalid, ActiveRecord::Deadlocked => e
    # Buyers occasionally submit absurd quantities or prices (for example by mashing digits)
    # that exceed the database column limits. Those are rejected by CartProduct's numericality
    # validations and the buyer already sees the alert below, so they are expected bad input
    # rather than an application bug — don't report each one to Sentry. Anything else (other
    # validation failures, deadlocks) still notifies as before.
    ErrorNotifier.notify(e) unless cart_product_out_of_range_error?(e)
    Rails.logger.error(e.full_message) if Rails.env.development?
    refuse_cart_save("Sorry, something went wrong. Please try again.")
  end

  private
    # `embed=true` is a checkout inside a frame on the seller's own site.
    # A buyer can open the frame's address in a window of its own, which is the usual checkout. Browsers
    # say `iframe` for a frame and `empty` for the page's own requests; older ones say nothing.
    def embedded_arrival?
      return false if params[:embed] != "true" || request.headers["Sec-Fetch-Dest"] == "document"

      CheckoutPresenter.new(logged_in_user:, ip: request.remote_ip).embeddable?(params: checkout_params)
    end

    # The page sends this back only after the arrival above allowed it. It keeps the buyer's saved
    # cart out of the request and a guest's wish for a new membership in; the order asks for the flag.
    def embedded_cart_save?
      ActiveModel::Type::Boolean.new.cast(params[:embed]) || false
    end

    def empty_cart_presenter
      CartPresenter.new(logged_in_user:, ip: request.remote_ip, browser_guid: nil, cart: Cart.new)
    end

    # A redirect would answer a framed page with the buyer's saved cart, and lose the message when
    # the browser blocks third-party cookies.
    def refuse_cart_save(message)
      return redirect_to(checkout_path, alert: message) unless embedded_cart_save?

      flash.now[:alert] = message
      render_checkout(empty_cart_presenter, embedded: true)
    end

    def render_written_cart(cart, new_subscription_ids, embedded: false)
      cart.reload
      # Not saved: a second live cart for one user is invalid, and only the ownership check reads it.
      cart.user = logged_in_user if embedded
      cart.new_subscription_cart_product_ids = new_subscription_ids
      render_checkout(CartPresenter.new(logged_in_user:, ip: request.remote_ip, browser_guid: cart.browser_guid, cart:, embedded:), embedded:)
    end

    # Renders the page from the cart the caller resolved. The cart save hands in the cart it just
    # wrote instead of redirecting to `show`, because `show` finds the cart again by the
    # `_gumroad_guid` cookie: a guest checkout framed on a seller's site (the widget's overlay) is a
    # third-party context where the browser may not send that cookie, so the redirected GET found no
    # cart, returned `cart: null` and an empty-cart `checkout_payment`, and the payment form remounted
    # in the wrong currency (gp#6033).
    def render_checkout(cart_presenter, embedded: false)
      checkout_presenter = CheckoutPresenter.new(logged_in_user:, ip: request.remote_ip, embedded:)
      # Keep this cache request-scoped; callers can reuse presenters across product state changes.
      arrival_props = nil
      load_arrival_props = -> { arrival_props ||= checkout_presenter.checkout_arrival_props(params: checkout_params) }
      rendered_products = checkout_rendered_products(cart_presenter.cart, checkout_presenter.checkout_seller_context(arrival_props: load_arrival_props.call))
      set_checkout_analytics_meta_tags(rendered_products)
      record_checkout_page_view(rendered_products)
      render inertia: "Checkout/Show", props: {
        embed: embedded,
        several_link_codes: Feature.active?(CheckoutPresenter::SEVERAL_LINK_CODES_FEATURE),
        completed_purchase_notice: Feature.active?(CheckoutPresenter::COMPLETED_PURCHASE_NOTICE_FEATURE),
        open_files_action: Feature.active?(LibraryPresenter::OPEN_FILES_ACTION_FEATURE, logged_in_user),
        empty_cart_store_link: Feature.active?(CheckoutPresenter::EMPTY_CART_STORE_LINK_FEATURE),
        # A legacy /checkout link whose tier is closed or sold out adds no line, so the page says why.
        # In the page rather than as a flash: a toast floats over the Checkout heading on a narrow
        # viewport. The page strips the link's params after the first render, so it shows once rather
        # than on every cart save.
        sold_out_arrival: -> { checkout_presenter.sold_out_arrival_notice(params: checkout_params) },
        owned_in_cart: -> { checkout_presenter.owned_products_in_cart(cart: cart_presenter.cart) },
        cart: -> { cart_presenter.cart_props },
        # The share URL changes on each save. A reload needs a stable key that cannot open the cart.
        buyer_prefill: lambda {
          if !embedded && Feature.active?(CheckoutPresenter::BUYER_PREFILL_LINK_FEATURE)
            { cart_id: (ObfuscateIds.encrypt(cart_presenter.cart.id) if cart_presenter.cart&.persisted?) }
          end
        },
        # The in-app browser notice's "Copy link" copies this. The page strips its own query string
        # after the first render, so the address bar is a bare /checkout, which is an empty cart in the
        # browser the buyer pastes it into. A `cart_id` link carries the cart there (see
        # process_cart_id_param). Depends on the cart, so the cart save re-requests it.
        cart_share_url: -> { cart_share_url(cart_presenter.cart) unless embedded },
        # Set by Checkout::ReturnsController, so a failed bank redirect shows the in-app browser notice.
        payment_failed: -> { flash[:payment_failed].present? },
        checkout: -> { checkout_presenter.checkout_props(params: checkout_params, browser_guid: cookies[:_gumroad_guid], cart: cart_presenter.cart, arrival_props: load_arrival_props.call) },
        # Depends on the cart's contents, so the page re-requests just this prop after every cart
        # edit (see the debounced cart save in pages/Checkout/Show.tsx). Kept out of `checkout` so
        # that refresh doesn't recompute country lists and wishlists as well.
        checkout_payment: -> { checkout_presenter.checkout_payment_props(params: checkout_params, cart: cart_presenter.cart) },
        recommended_products: InertiaRails.optional { recommended_products },
        recommendations_above_payment_form: -> { RecommendedProducts::CheckoutExperiment.phone_placement_treatment?(cookies[:_gumroad_guid]) },
        stripe_fonts_css_source: SellerProfile.seller_fonts_css_source,
        checkout_style: -> { sole_seller_checkout_style(rendered_products) },
      }
    end

    # Only full page loads: every cart edit re-requests `checkout_payment` as a partial reload, and
    # a cart save renders the page too.
    def record_checkout_page_view(rendered_products)
      return if !request.get? || request.headers["X-Inertia-Partial-Data"].present? || is_bot? || impersonating_user&.id

      CheckoutPageViewRecorder.new(
        permalinks: rendered_products.map { _1[:cart_key].first },
        browser_guid: cookies[:_gumroad_guid],
        logged_in_user:,
        current_seller_id: current_seller&.id,
        ip: request.remote_ip
      ).record!
    rescue StandardError => e
      ErrorNotifier.notify(e)
    end

    # Mirrors computeInitialCheckout in Checkout/initialCheckout.ts; keep the two in sync.
    def checkout_rendered_products(cart, seller_context)
      saved = seller_context[:clear_cart] ? [] : checkout_style_cart_products(cart)
      arrivals = seller_context[:products]
      # Saved lines match by permalink alone: the page re-resolves a saved line's option (closed or
      # removed tiers), so this can keep an arrival the page drops but never drops one the page shows.
      saved_permalinks = saved.to_set { _1[:cart_key].first }
      new_line_count = arrivals.reject { saved_permalinks.include?(_1[:cart_key].first) }
        .map { _1[:recurring] ? _1[:cart_key].first : _1[:cart_key] }.uniq.size
      collapsed_line_count = arrivals.filter_map { _1[:cart_key].first if _1[:recurring] }.uniq
        .sum { |permalink| [saved.count { _1[:cart_key].first == permalink } - 1, 0].max }

      if saved.size - collapsed_line_count + new_line_count > Cart::MAX_ALLOWED_CART_PRODUCTS
        saved.first(Cart::MAX_ALLOWED_CART_PRODUCTS)
      else
        saved + arrivals
      end
    end

    def sole_seller_checkout_style(products)
      seller_ids = products.pluck(:seller_id).uniq
      return unless seller_ids.one?

      seller = User.find_by(id: seller_ids.first)
      design = CheckoutDesign.applied_to(seller) if seller
      profile = seller&.seller_profile
      profile = profile.with_checkout_design(design) if design
      css = profile&.custom_styles.presence
      return unless css

      {
        css:,
        seller_id: seller.external_id,
        theme: {
          accent_color: profile.highlight_color,
          indicator_color: profile.accent_color_for_indicators,
          background_color: profile.background_color,
          text_color: profile.text_color_on_background,
          danger_color: profile.danger_color,
          font_family: profile.font_family,
          border_radius: profile.border_radius_css,
          spacing: design&.spacing_css,
        }.compact,
      }
    rescue SassC::SyntaxError
      # A template compilation bug must not break the shared payment surface. Persisted values are
      # checked before compilation, but checkout still fails closed if Sass rejects trusted input.
      nil
    end

    def checkout_style_cart_products(cart)
      return [] unless cart

      cart.visible_cart_products.preload(:product, :option).map do |cart_product|
        {
          seller_id: cart_product.product.user_id,
          cart_key: [cart_product.product.unique_permalink, cart_product.option&.external_id],
        }
      end
    end

    # True when the exception is a CartProduct validation failure caused ONLY by a
    # quantity or price above its column limit (see CartProduct::MAX_QUANTITY /
    # CartProduct::MAX_PRICE) — the known, expected shape of buyer-supplied bad input.
    # If the record has any other validation error alongside the out-of-range one,
    # that's unexpected and must still be reported, so we don't suppress it.
    def cart_product_out_of_range_error?(exception)
      return false unless exception.is_a?(ActiveRecord::RecordInvalid)

      record = exception.record
      return false unless record.is_a?(CartProduct)

      record.errors.any? && record.errors.all? { |error| error.attribute.in?([:quantity, :price]) && error.type == :less_than_or_equal_to }
    end

    def process_cart_id_param
      return if params[:cart_id].blank?

      request_path_except_cart_id_param = "#{request.path}?#{request.query_parameters.except(:cart_id).merge(referrer: UrlService.discover_domain_with_protocol).to_query}"

      # Always show their own cart to the logged-in user
      return redirect_to(request_path_except_cart_id_param) if logged_in_user.present?

      cart = Cart.includes(:user).alive.find_by_secure_external_id(params[:cart_id], scope: "cart_login")
      return redirect_to(request_path_except_cart_id_param) if cart.nil?

      # Prompt the user to log in if the cart matching the `cart_id` param is associated with a user
      return redirect_to login_url(next: request_path_except_cart_id_param, email: cart.user.email), alert: "Please log in to complete checkout." if cart.user.present?

      browser_guid = cookies[:_gumroad_guid]
      if cart.browser_guid != browser_guid
        # Merge the guest cart for the current `browser_guid` with the cart matching the `cart_id` param
        MergeCartsService.new(
          source_cart: Cart.fetch_by(user: nil, browser_guid:),
          target_cart: cart,
          browser_guid:
        ).process
      end

      redirect_to(request_path_except_cart_id_param)
    end

    # One opted-out seller in the cart turns every third-party tracker off for the page. A slow
    # recommendations reload can land after the next cart save, so also count the cart it was sent with.
    def set_checkout_analytics_meta_tags(products)
      seller_ids = products.pluck(:seller_id) + Link.where(id: browser_cart_product_ids).pluck(:user_id)
      disable_third_party_analytics! if User.where(id: seller_ids.uniq).any?(&:disable_third_party_analytics?)
      set_analytics_meta_tags(seller: nil)
    end

    def cart_share_url(cart)
      return if cart.nil? || !cart.alive_cart_products.exists?

      checkout_url(cart_id: cart.secure_external_id(scope: "cart_login", expires_at: CART_SHARE_URL_TTL.from_now))
    end

    def browser_cart_product_ids
      cart_product_ids = params[:cart_product_ids]
      cart_product_ids.is_a?(Array) ? cart_product_ids.filter_map { ObfuscateIds.decrypt(_1) } : []
    end

    RECOMMENDED_PRODUCTS_TIMEOUT_SECONDS = 10
    # The page asks for 2 or 6. A `limit` that is unreadable, zero or negative gets this, not
    # an empty list: `take(0)` returns nothing, and a negative one raises.
    DEFAULT_RECOMMENDED_PRODUCTS_LIMIT = 6

    def recommended_products_limit
      requested = Integer(params[:limit], 10, exception: false)
      return DEFAULT_RECOMMENDED_PRODUCTS_LIMIT if requested.nil? || requested <= 0

      requested
    end

    def recommended_products
      args = {
        purchaser: logged_in_user,
        cart_product_ids: browser_cart_product_ids,
        recommender_model_name: session[:recommender_model_name],
        limit: recommended_products_limit,
        recommendation_type: params[:recommendation_type],
      }

      record_recommendations_exposure

      Timeout.timeout(RECOMMENDED_PRODUCTS_TIMEOUT_SECONDS) do
        prefer_paid_products = !RecommendedProducts::CheckoutExperiment.co_purchase_ordering_treatment?(cookies[:_gumroad_guid])
        RecommendedProducts::CheckoutService.fetch_for_cart(**args, prefer_paid_products:).map do |product_info|
          ProductPresenter.card_for_web(
            product: product_info.product,
            request:,
            recommended_by: product_info.recommended_by,
            target: product_info.target,
            recommender_model_name: product_info.recommender_model_name,
            affiliate_id: product_info.affiliate_id,
          ).merge(co_purchase: product_info.co_purchase?)
        end
      end
    rescue Timeout::Error, Faraday::TimeoutError => e
      Rails.logger.warn("[CheckoutController] Recommended products timed out: #{e.class}")
      []
    end

    # The denominator for the experiments' conversion rate. The row reloads on every cart edit, so
    # count a buyer once per window.
    def record_recommendations_exposure
      return unless RecommendedProducts::CheckoutExperiment.any_active?

      guid = cookies[:_gumroad_guid]
      return if guid.blank? || !Rails.cache.write("checkout_recommendations_view:#{guid}", true, expires_in: 30.minutes, unless_exist: true)

      create_user_event_without_raising(Event::NAME_CHECKOUT_RECOMMENDATIONS_VIEW)
    end

    def checkout_params
      permitted = params.permit(
        :username, :product, :wishlist, :gift_wishlist_product,
        :accepted_offer_id, :affiliate_id, :affiliate_clicked_at, :recommended_by, :recommender_model_name,
        :option, :rent, :recurrence, :pay_in_installments, :renews_after_duration, :price, :quantity,
        :call_start_time, :force_new_subscription, :clear_cart, :full_name, :country,
        product: []
      )
      # Rack keeps only the last of a repeated `product=a&product=b`, so read the list off the query.
      query = URI.decode_www_form(request.query_string).group_by(&:first).transform_values { _1.map(&:last) }
      permitted[:product] = query["product"] if query["product"]&.many?
      permitted.merge!(listed_line_params(query)) if permitted[:product].is_a?(Array) && Feature.active?(CheckoutPresenter::PRODUCT_LIST_LINES_FEATURE)
      permitted
    end

    # `quantity[]=2&quantity[]=1`, or the same without brackets. Read off the query because Rails and
    # Rack drop an entry with no `=`, which would move the later values to the wrong products.
    def listed_line_params(query)
      CheckoutPresenter::LIST_LINE_PARAMS.each_with_object({}) do |name, lists|
        if query.key?("#{name}[]")
          lists[name] = query["#{name}[]"]
        elsif query[name.to_s]&.many?
          lists[name] = query[name.to_s]
        end
      end
    end

    def update_permitted_params
      @_update_permitted_params ||= params.require(:cart).permit(
        :email, :returnUrl, :rejectPppDiscount,
        discountCodes: [:code, :fromUrl],
        items: [
          :option_id, :affiliate_id, :price, :quantity, :recurrence, :recommended_by, :rent,
          :referrer, :recommender_model_name, :call_start_time, :pay_in_installments, :renews_after_duration, :force_new_subscription,
          url_parameters: {}, product: [:id], accepted_offer: [:id, :original_product_id, :original_variant_id],
        ]
      )
    end
end
