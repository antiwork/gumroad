# frozen_string_literal: true

class Api::V2::SalesController < Api::V2::BaseController
  include CurrencyHelper
  before_action(only: [:index, :show, :export, :summary]) { doorkeeper_authorize! :view_sales }
  before_action(only: [:mark_as_shipped]) { doorkeeper_authorize! :mark_sales_as_shipped }
  before_action(only: [:refund]) { doorkeeper_authorize! :refund_sales, :edit_sales }
  before_action(only: [:resend_receipt, :revoke_access, :undo_revoke_access]) { doorkeeper_authorize! :edit_sales }
  # BaseController appends the legacy `account` scope to doorkeeper_authorize!.
  # Revoking buyer access must require the seller's explicit edit_sales grant.
  before_action(only: [:revoke_access, :undo_revoke_access]) { require_oauth_scope! :edit_sales }
  before_action :set_page, only: :index

  # Each page costs the caller one HTTP request per RESULTS_PER_PAGE sales, and the callers that
  # read a whole history (the CLI's `sales buyers`/`sales list --all`, the dashboard's customer
  # list, any script looping `next_page_key`) pay that in a tight loop. At 10 a seller with ~60k
  # sales burned ~6,000 requests to read their own sales, which by itself exhausts the edge's
  # 6,000 requests/hour per-IP budget and gets the IP banned with a 1015 mid-walk. 100 matches
  # Api::V2::SubscribersController and turns that walk into ~600 requests.
  RESULTS_PER_PAGE = 100
  # A deprecated `page` becomes the SQL offset `(@page - 1) * RESULTS_PER_PAGE`, and MySQL rejects
  # an offset past its 64-bit range. The signed 64-bit ceiling holds on any server version, and the
  # offset's `- 1` is why the page ceiling is one above this quotient.
  MAX_DEPRECATED_PAGE = (2**63 - 1) / RESULTS_PER_PAGE + 1
  # Fallback for the Redis-tunable query timeouts in #index, matching the value both keys were
  # introduced with.
  DEFAULT_SALES_QUERY_TIMEOUT_SECONDS = 15
  SALES_API_PRELOADS = [
    :preorder,
    :tip,
    :utm_link,
    :purchaser,
    :seller,
    :variant_attributes,
    :purchase_custom_fields,
    :purchase_url_parameter,
    :shipment,
    :product_review,
    :offer_code,
    # `original_offer_code` reads the cached discount's own offer code, which `:offer_code`
    # on the sale does not reach.
    { purchase_offer_code_discount: :offer_code },
    # Per-sale Purchase#as_json (v2) reads nothing else covers: the license, the merchant
    # account behind web_csv_payment_processor, the price behind subscription_duration, and
    # the subscription's own original purchase, payment option and review — the
    # :product_review preload above reaches only the review on this sale.
    :license,
    :merchant_account,
    :price,
    { subscription: [{ last_payment_option: :price }, :original_purchase, { true_original_purchase: :product_review }] },
    { link: [:user, :variant_categories_alive, :alive_variants, :product_review_stat] },
    { upsell_purchase: [:upsell, :selected_product, { upsell_variant: :selected_variant }] },
    # buyer_presentment fields (v2): presentment row + its charge_presentment (fx_rate)
    # and refunds (in-memory presentment refunded sum) — avoids per-sale queries.
    :refunds,
    { purchase_presentment: :charge_presentment },
    { order: { cart: { sent_abandoned_cart_emails: :installment } } },
  ].freeze

  def index
    before = string_param(:before)
    unless params[:before].blank? || before
      return error_400("Invalid date format provided in field 'before'. Dates must be in the format YYYY-MM-DD.")
    end
    begin
      end_date = Date.strptime(before, "%Y-%m-%d") if before
    rescue ArgumentError
      return error_400("Invalid date format provided in field 'before'. Dates must be in the format YYYY-MM-DD.")
    end

    after = string_param(:after)
    unless params[:after].blank? || after
      return error_400("Invalid date format provided in field 'after'. Dates must be in the format YYYY-MM-DD.")
    end
    begin
      start_date = Date.strptime(after, "%Y-%m-%d") if after
    rescue ArgumentError
      return error_400("Invalid date format provided in field 'after'. Dates must be in the format YYYY-MM-DD.")
    end

    email = string_param(:email)&.strip.presence
    name = string_param(:name)&.strip.presence
    license_key = string_param(:license_key)&.strip.presence

    if params[:product_id].present?
      product_id = ObfuscateIds.decrypt(params[:product_id])

      # The de-obfuscation above will fail silently if invalid base64 string is passed.
      # Here, the user is clearly trying to scope their results to a single product,
      # so we cannot proceed with product_id = nil, or we will return a wider than expected result set.
      return error_400("Invalid product ID.") if product_id.nil?
    end

    if params[:order_id].present?
      order_id = scalar_param(:order_id)
      return error_400("Invalid order ID.") if order_id.to_i.to_s != order_id

      purchase_id = ObfuscateIds.decrypt_numeric(order_id.to_i)
    end

    if params[:page] # DEPRECATED
      filtered_sales = filter_sales(start_date:, end_date:, email:, product_id:, purchase_id:, name:, license_key:, root_scope: current_resource_owner.sales)
      begin
        timeout_s = sales_query_timeout_seconds(RedisKey.api_v2_sales_deprecated_pagination_query_timeout)
        WithMaxExecutionTime.timeout_queries(seconds: timeout_s) do
          paginated_sales = filtered_sales.for_sales_api.preload(*SALES_API_PRELOADS).limit(RESULTS_PER_PAGE + 1).offset((@page - 1) * RESULTS_PER_PAGE).to_a
          has_next_page = paginated_sales.size > RESULTS_PER_PAGE
          paginated_sales = paginated_sales.first(RESULTS_PER_PAGE)
          if has_next_page
            success_with_object(:sales, sales_json(paginated_sales), pagination_info(paginated_sales.last))
          else
            success_with_object(:sales, sales_json(paginated_sales))
          end
        end
      rescue WithMaxExecutionTime::QueryTimeoutError
        error_400("The 'page' parameter is deprecated. Please use 'page_key' instead: https://gumroad.com/api#sales")
      end
      return
    end

    if params[:page_key].present?
      page_key = string_param(:page_key)
      return error_400("Invalid page_key.") unless page_key

      begin
        last_purchase_created_at, last_purchase_id = decode_page_key(page_key)
      rescue ArgumentError
        return error_400("Invalid page_key.")
      end
      where_page_data = ["created_at <= ? and id < ?", last_purchase_created_at, last_purchase_id]
    end

    # Guard the main (page_key) pagination path with a query timeout, mirroring the
    # protection on the deprecated `page` path above. The underlying
    # `for_sales_api_ordered_by_date` UNION query can run for minutes on very large
    # accounts with broad filters; without this guard the request runs until
    # Rack::Timeout kills the worker process at 120s.
    begin
      timeout_s = sales_query_timeout_seconds(RedisKey.api_v2_sales_page_key_query_timeout)
      WithMaxExecutionTime.timeout_queries(seconds: timeout_s) do
        paginated_sales = filter_sales(start_date:, end_date:, email:, product_id:, purchase_id:, name:, license_key:)
        subquery_filters = ->(query) {
          query.where(seller_id: current_resource_owner.id).where(where_page_data).order(created_at: :desc, id: :desc).limit(RESULTS_PER_PAGE + 1)
        }
        paginated_sales = paginated_sales.for_sales_api_ordered_by_date(subquery_filters)
        paginated_sales = paginated_sales.preload(*SALES_API_PRELOADS)
        paginated_sales = paginated_sales.limit(RESULTS_PER_PAGE + 1).to_a
        has_next_page = paginated_sales.size > RESULTS_PER_PAGE
        paginated_sales = paginated_sales.first(RESULTS_PER_PAGE)
        additional_response = has_next_page ? pagination_info(paginated_sales.last) : {}
        success_with_object(:sales, sales_json(paginated_sales), additional_response)
      end
    rescue WithMaxExecutionTime::QueryTimeoutError
      error_400("Query timed out. Try narrowing your date range with 'after'/'before' or filtering by product_id.")
    end
  end

  def show
    purchase = current_resource_owner.sales.find_by_external_id(params[:id])
    purchase ? success_with_sale(purchase.as_json(version: 2, include_buyer_presentment: true, include_url_params: true)) : error_with_sale
  end

  def export
    filters = export_filters
    return if performed?

    Exports::PurchaseExportService.export(
      seller: current_resource_owner,
      recipient: current_resource_owner,
      filters:,
      force_async: true
    )
    render_response(true, status: "queued", recipient_email: current_resource_owner.email)
  end

  def summary
    summary_params = sales_summary_params
    return if performed?

    render_response(true, Api::V2::SalesSummary.new(seller: current_resource_owner, **summary_params))
  end

  def mark_as_shipped
    purchase = current_resource_owner.sales.find_by_external_id(params[:id])

    return error_with_sale if purchase.nil?

    shipment = purchase.shipment || Shipment.new(purchase:)

    if params.key?(:tracking_url)
      shipment.tracking_url = string_param(:tracking_url)
    end

    return error_with_sale(shipment) unless shipment.save

    shipment.mark_shipped
    success_with_sale(purchase.as_json(version: 2, include_buyer_presentment: true, include_url_params: true))
  end

  def refund
    purchase = current_resource_owner.sales.find_by_external_id(params[:id])
    return error_with_sale if purchase.nil?

    if purchase.refunded?
      purchase.errors.add(:base, "Purchase is already refunded.")
      return error_with_sale(purchase)
    end

    # The amount_cents param is denominated in the purchase's LISTED currency (the currency
    # the product is priced/displayed in, displayed_price_currency_type) — NOT the buyer's
    # presentment currency. Dividing by that currency's unit scaling factor turns it into a
    # major-unit amount that Purchase#refunding_amount_cents (app/models/purchase.rb) scales
    # back by the SAME listed currency and converts to canonical USD cents; for
    # buyer-presentment purchases the refund path then separately derives the amount to send
    # to Stripe in the buyer's currency via Purchase::PresentmentRefund
    # (app/modules/purchase/refundable.rb, refund_and_save!). Listed-currency input is
    # unambiguous today because the two denominations can never DIFFER while both being
    # non-USD: buyer presentment (the card path) only applies to USD-priced products, and
    # the local-method path that does charge in a non-USD currency (iDEAL/Bancontact in
    # euros, UPI in rupees — see Checkout::BuyerCurrencyEligibility) either charges a
    # product already priced in that same currency or converts from a USD-priced one. So
    # the caller always sees one non-USD amount at most, and the listed currency is the
    # only sensible reading of it. Once a product listed in one non-USD currency can be
    # charged in a DIFFERENT non-USD presentment currency (see gumroad-private#1321), a
    # caller reading the buyer's receipt could reasonably send the presentment amount
    # instead, and this line would silently misinterpret it — the API contract ("amount is
    # in the listed currency") would need to be made explicit or the param re-specified.
    if params[:amount_cents].present? && scalar_param(:amount_cents).nil?
      purchase.errors.add(:base, "Invalid amount.")
      return error_with_sale(purchase)
    end
    amount = scalar_param(:amount_cents).to_i / unit_scaling_factor(purchase.displayed_price_currency_type).to_f if params[:amount_cents].present?

    if purchase.refund!(refunding_user_id: current_resource_owner.id, amount:)
      success_with_sale(purchase.as_json(version: 2, include_buyer_presentment: true, include_url_params: true))
    else
      error_with_sale(purchase)
    end
  end

  def resend_receipt
    purchase = current_resource_owner.sales.find_by_external_id(params[:id])
    return error_with_sale if purchase.nil?

    purchase.resend_receipt
    render_response(true)
  end

  def revoke_access
    purchase = current_resource_owner.sales.find_by_external_id(params[:id])
    return error_with_sale if purchase.nil?

    unless sale_purchase_policy(purchase).revoke_access?
      purchase.errors.add(:base, "Access cannot be revoked for this sale.")
      return error_with_sale(purchase)
    end

    purchase.update!(is_access_revoked: true)
    success_with_sale(purchase.as_json(version: 2, include_buyer_presentment: true, include_url_params: true))
  end

  def undo_revoke_access
    purchase = current_resource_owner.sales.find_by_external_id(params[:id])
    return error_with_sale if purchase.nil?

    unless sale_purchase_policy(purchase).undo_revoke_access?
      purchase.errors.add(:base, "Access is not revoked for this sale.")
      return error_with_sale(purchase)
    end

    purchase.update!(is_access_revoked: false)
    success_with_sale(purchase.as_json(version: 2, include_buyer_presentment: true, include_url_params: true))
  end

  private
    # Query params arrive as user-controlled strings, but a nested or repeated query
    # (`?after[]=x`, `?email[]=a`, `?page_key[]=k`) arrives as an Array or
    # ActionController::Parameters, where `Date.strptime` raises a TypeError, `.strip` a
    # NoMethodError and `decode_page_key` a NoMethodError. Only a scalar carries a value,
    # so anything else is treated as absent here and the caller answers the same 400 or
    # ignores the filter.
    def string_param(key)
      value = params[key]
      value if value.is_a?(String)
    end

    # The refund amount may arrive as a JSON number or a string.
    def scalar_param(key)
      value = params[key]
      value if value.is_a?(String) || value.is_a?(Integer)
    end

    # The timeout is a query guard, not the point of the request: a stalled read uses the same
    # default an unset key does, so the query still runs under the guard.
    def sales_query_timeout_seconds(key)
      ($redis.get(key) || DEFAULT_SALES_QUERY_TIMEOUT_SECONDS).to_i
    rescue *REDIS_TRANSPORT_ERRORS
      DEFAULT_SALES_QUERY_TIMEOUT_SECONDS
    end

    def success_with_sale(sale = nil)
      success_with_object(:sale, sale)
    end

    def sales_json(sales)
      variants = sales.flat_map(&:variant_attributes).grep(Variant)
      ActiveRecord::Associations::Preloader.new(records: variants, associations: :variant_category).call if variants.any?

      following_emails = Follower.active
        .where(followed_id: current_resource_owner.id, email: sales.map(&:email))
        .pluck(:email)
        .to_set { |email| email.to_s.downcase }

      sales.map do |sale|
        sale.as_json(
          version: 2,
          include_buyer_presentment: true,
          include_url_params: true,
          is_following: following_emails.include?(sale.email.to_s.downcase)
        )
      end
    end

    def sale_purchase_policy(purchase)
      Audience::PurchasePolicy.new(
        SellerContext.new(user: current_resource_owner, seller: current_resource_owner),
        purchase
      )
    end

    def error_with_sale(sale = nil)
      error_with_object(:sale, sale)
    end

    def filter_sales(start_date:, end_date:, email:, product_id:, purchase_id:, name: nil, license_key: nil, root_scope: Purchase)
      sales = root_scope
      sales = sales.where("created_at >= ?", start_date) if start_date
      sales = sales.where("created_at < ?", end_date) if end_date
      sales = sales.where(email:) if email.present?
      sales = sales.where(link_id: product_id) if product_id.present?
      sales = sales.where(id: purchase_id) if purchase_id.present?
      sales = sales.where("full_name LIKE ?", "%#{Purchase.sanitize_sql_like(name)}%") if name.present?
      sales = sales.where(id: sale_ids_for_license_key(license_key)) if license_key.present?
      sales.order(created_at: :desc, id: :desc)
    end

    # Licenses for gifted products live on the giftee purchase, which
    # for_sales_api then drops. Prefer the gift's payer leg so a license_key
    # lookup returns the same sale the unfiltered Sales API already lists.
    def sale_ids_for_license_key(license_key)
      holder_ids = License.where(serial: license_key.upcase).select(:purchase_id)
      Purchase.unscoped
        .where(id: holder_ids)
        .joins("LEFT JOIN gifts ON gifts.giftee_purchase_id = purchases.id")
        .select("COALESCE(gifts.gifter_purchase_id, purchases.id)")
    end

    def export_filters
      filters = {}
      if params[:from].present?
        filters[:start_time] = parse_export_date_param(:from)
        return filters if performed?
      end
      if params[:to].present?
        filters[:end_time] = parse_export_date_param(:to)
        return filters if performed?
      end

      if params[:product_id].present?
        product = current_resource_owner.links.find_by_external_id(params[:product_id])
        return error_400("Invalid product ID.") if product.nil?

        filters[:product_ids] = [product.external_id]
      end

      filters
    end

    # `Date.strptime` answers a malformed string with a `Date::Error`, an `ArgumentError`, but a
    # nested param (`from[x]=1`) arrives as `ActionController::Parameters` and raises a `TypeError`,
    # which used to escape as a 500 on the seller's own token. Both are the same 400 to the caller.
    def parse_export_date_param(param)
      value = params[param]
      return error_400("Invalid date format provided in field '#{param}'. Dates must be in the format YYYY-MM-DD.") unless value.is_a?(String)

      Date.strptime(value, "%Y-%m-%d")
      value
    rescue ArgumentError
      error_400("Invalid date format provided in field '#{param}'. Dates must be in the format YYYY-MM-DD.")
    end

    def sales_summary_params
      group_by = params[:group_by].presence
      if group_by.present? && Api::V2::SalesSummary::VALID_GROUPS.exclude?(group_by)
        return error_400("Invalid group_by. Valid values are: #{Api::V2::SalesSummary::VALID_GROUPS.join(', ')}.")
      end

      from = parse_summary_date_param(:from) if params[:from].present?
      return if performed?

      to = params[:to].present? ? parse_summary_date_param(:to) : ActiveSupport::TimeZone[current_resource_owner.timezone].today
      return if performed?

      from ||= to - 29

      return error_400("'from' must be on or before 'to'.") if from > to
      # Hourly grouping produces 24 buckets per day, so it only allows short ranges.
      if group_by == "hour" && (to - from).to_i > CreatorAnalytics::Sales::MAX_HOURLY_DATE_RANGE_DAYS
        return error_400("Date range cannot exceed #{CreatorAnalytics::Sales::MAX_HOURLY_DATE_RANGE_DAYS} days when grouping by hour.")
      end

      { from:, to:, group_by: }
    end

    def parse_summary_date_param(param)
      value = params[param]
      return error_400("Invalid date format provided in field '#{param}'. Dates must be in the format YYYY-MM-DD.") unless value.is_a?(String)

      Date.strptime(value, "%Y-%m-%d")
    rescue ArgumentError
      error_400("Invalid date format provided in field '#{param}'. Dates must be in the format YYYY-MM-DD.")
    end

    def set_page # DEPRECATED
      page = params[:page]
      @page = page.is_a?(Integer) || page.is_a?(String) ? page.to_i : 1
      error_400("Invalid page number. Page numbers start at 1.") unless @page.between?(1, MAX_DEPRECATED_PAGE)
    end
end
