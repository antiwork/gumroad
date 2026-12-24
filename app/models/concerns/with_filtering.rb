# frozen_string_literal: true

module WithFiltering
  extend ActiveSupport::Concern
  include CurrencyHelper, JsonData

  AUDIENCE_TYPE = "audience"
  SELLER_TYPE = "seller"
  PRODUCT_TYPE = "product"
  VARIANT_TYPE = "variant"
  FOLLOWER_TYPE = "follower"
  AFFILIATE_TYPE = "affiliate"
  ABANDONED_CART_TYPE = "abandoned_cart"

  included do
    attr_json_data_accessor :variant
    attr_json_data_accessor :bought_products
    attr_json_data_accessor :not_bought_products
    attr_json_data_accessor :paid_more_than_cents
    attr_json_data_accessor :paid_less_than_cents
    attr_json_data_accessor :created_after
    attr_json_data_accessor :created_before
    attr_json_data_accessor :not_purchased_since
    attr_json_data_accessor :bought_from
    attr_json_data_accessor :active_customers_only
    attr_json_data_accessor :minimum_license_uses
    attr_json_data_accessor :bought_variants
    attr_json_data_accessor :not_bought_variants
    attr_json_data_accessor :affiliate_products
    attr_json_data_accessor :waitlisted_products
    attr_json_data_accessor :not_clicked_post_id
    attr_json_data_accessor :opened_post_id
    attr_json_data_accessor :workflow_trigger_post_id

    # Name of the column containing the recipient type.
    # i.e. "installment_type" (Installment) and "workflow_type" (Workflow)
    mattr_reader :recipient_type_column, default: "#{model_name.singular}_type"

    scope :audience_type, -> { where(recipient_type_column => AUDIENCE_TYPE) }
    scope :seller_type, -> { where(recipient_type_column => SELLER_TYPE) }
    scope :product_type, -> { where(recipient_type_column => PRODUCT_TYPE) }
    scope :variant_type, -> { where(recipient_type_column => VARIANT_TYPE) }
    scope :follower_type, -> { where(recipient_type_column => FOLLOWER_TYPE) }
    scope :affiliate_type, -> { where(recipient_type_column => AFFILIATE_TYPE) }
    scope :abandoned_cart_type, -> { where(recipient_type_column => ABANDONED_CART_TYPE) }
    scope :product_or_variant_type, -> { where(recipient_type_column => [PRODUCT_TYPE, VARIANT_TYPE]) }
    scope :seller_or_audience_type, -> { where(recipient_type_column => [SELLER_TYPE, AUDIENCE_TYPE]) }
    scope :follower_or_audience_type, -> { where(recipient_type_column => [FOLLOWER_TYPE, AUDIENCE_TYPE]) }
    scope :affiliate_or_audience_type, -> { where(recipient_type_column => [AFFILIATE_TYPE, AUDIENCE_TYPE]) }
    scope :seller_or_product_or_variant_type, -> { where(recipient_type_column => [SELLER_TYPE, PRODUCT_TYPE, VARIANT_TYPE]) }
  end

  def audience_type? = attributes[self.recipient_type_column] == AUDIENCE_TYPE
  def seller_type? = attributes[self.recipient_type_column] == SELLER_TYPE
  def product_type? = attributes[self.recipient_type_column] == PRODUCT_TYPE
  def variant_type? = attributes[self.recipient_type_column] == VARIANT_TYPE
  def follower_type? = attributes[self.recipient_type_column] == FOLLOWER_TYPE
  def affiliate_type? = attributes[self.recipient_type_column] == AFFILIATE_TYPE
  def abandoned_cart_type? = attributes[self.recipient_type_column] == ABANDONED_CART_TYPE
  def product_or_variant_type? = product_type? || variant_type?
  def seller_or_product_or_variant_type? = seller_type? || product_or_variant_type?

  def add_and_validate_filters(params, user)
    currency = user.currency_type

    self.paid_more_than_cents = if seller_or_product_or_variant_type?
      if params[:paid_more_than_cents].present?
        integer_filter_cents(params[:paid_more_than_cents])
      elsif params[:paid_more_than].present?
        price_filter_cents(params[:paid_more_than], currency)
      end
    end
    self.paid_less_than_cents = if seller_or_product_or_variant_type?
      if params[:paid_less_than_cents].present?
        integer_filter_cents(params[:paid_less_than_cents])
      elsif params[:paid_less_than].present?
        price_filter_cents(params[:paid_less_than], currency)
      end
    end
    self.bought_products = (!audience_type? && params[:bought_products].present?) ? Array.wrap(params[:bought_products]) : []
    self.not_bought_products = params[:not_bought_products].present? ? Array.wrap(params[:not_bought_products]) : []
    # created "on and after" this timestamp:
    created_after_date = safe_parse_filter_date(params[:created_after])
    self.created_after = created_after_date ? created_after_date.in_time_zone(user.timezone) : nil
    # created "on and before" this timestamp:
    created_before_date = safe_parse_filter_date(params[:created_before])
    self.created_before = created_before_date ? created_before_date.in_time_zone(user.timezone).end_of_day : nil
    # Members with a purchase at or after this timestamp are excluded.
    not_purchased_since_date = (audience_type? || follower_type?) ? safe_parse_filter_date(params[:not_purchased_since]) : nil
    self.not_purchased_since = not_purchased_since_date ? not_purchased_since_date.in_time_zone(user.timezone) : nil
    self.bought_from = seller_or_product_or_variant_type? ? params[:bought_from].presence : nil
    self.active_customers_only = if seller_or_product_or_variant_type?
      ActiveModel::Type::Boolean.new.cast(params[:active_customers_only])
    end
    self.minimum_license_uses = if seller_or_product_or_variant_type? && params[:minimum_license_uses].present?
      minimum_license_uses = params[:minimum_license_uses].to_i
      minimum_license_uses if minimum_license_uses.positive?
    end
    self.bought_variants = (!audience_type? && params[:bought_variants].present?) ? Array.wrap(params[:bought_variants]) : []
    self.not_bought_variants = params[:not_bought_variants].present? ? Array.wrap(params[:not_bought_variants]) : []
    self.affiliate_products = (!audience_type? && params[:affiliate_products].present?) ? Array.wrap(params[:affiliate_products]) : []
    self.waitlisted_products = (follower_type? && params[:waitlisted_products].present?) ? Array.wrap(params[:waitlisted_products]) : []
    # A post the seller picked by its external id, like the product permalinks above.
    self.not_clicked_post_id = params[:not_clicked_post_id].presence
    self.opened_post_id = params[:opened_post_id].presence
    self.workflow_trigger = seller_or_product_or_variant_type? ? params[:workflow_trigger].presence : nil
    # The post an opened-no-click workflow watches, picked by external id like the filters above.
    self.workflow_trigger_post_id = seller_or_product_or_variant_type? ? params[:workflow_trigger_post_id].presence : nil

    if paid_more_than_cents.present? && paid_less_than_cents.present? && paid_more_than_cents > paid_less_than_cents
      errors.add(:base, "Please enter valid paid more than and paid less than values.")
      return false
    end

    if created_after.present? && created_before.present? && created_after > created_before
      errors.add(:base, "Please enter valid before and after dates.")
      return false
    end

    true
  end

  def affiliate_passes_filters(affiliate)
    return false if created_after.present? && affiliate.created_at < created_after
    return false if created_before.present? && affiliate.created_at > created_before
    return false if affiliate_products.present? && (affiliate_products & affiliate.products.pluck(:unique_permalink)).empty?
    true
  end

  # Bounds the parsed value so a compact exponent-form price (e.g. "1e100000") can't force
  # BigDecimal#to_i to allocate a many-thousand-digit Integer.
  MAX_PRICE_FILTER_MAGNITUDE = BigDecimal("1e15")

  # A non-numeric cents filter would crash the comparison below with ArgumentError and make
  # the audience count query fail, so anything that is not an integer is dropped.
  def integer_filter_cents(value)
    Integer(value.to_s, 10, exception: false)
  end

  def price_filter_cents(value, currency)
    amount = BigDecimal(value.to_s)
    return nil unless amount.finite? && amount.abs <= MAX_PRICE_FILTER_MAGNITUDE

    currency_cents = (amount * unit_scaling_factor(currency)).to_i
    get_usd_cents(currency, currency_cents)
  rescue ArgumentError, FloatDomainError
    nil
  end

  def follower_passes_filters(follower)
    return false if created_after.present? && follower.created_at < created_after
    return false if created_before.present? && follower.created_at > created_before
    return false if waitlisted_products.present? && (waitlisted_products & follower.waitlisted_product_permalinks).empty?
    true
  end

  def purchase_passes_filters(purchase, permalink_to_link_id: nil, seller_sales: nil, seller_post_filter_cache: nil, seller_post_probe_batch: nil)
    params = purchase.slice(:email, :country, :ip_country)
    params[:min_created_at] = purchase.created_at
    params[:max_created_at] = purchase.created_at
    params[:min_price_cents] = purchase.price_cents
    params[:max_price_cents] = purchase.price_cents
    params[:product_permalinks] = [purchase.link.unique_permalink]
    params[:variant_external_ids] = purchase.variant_attributes.map(&:external_id)
    params[:subscription_cancelled] = purchase.subscription&.cancelled_at.present?
    params[:license_uses] = purchase.license&.uses

    seller_post_passes_filters(**params.symbolize_keys, permalink_to_link_id:, seller_sales:, seller_post_filter_cache:, seller_post_probe_batch:)
  end

  def seller_post_passes_filters(email: nil, min_created_at: nil, max_created_at: nil, min_price_cents: nil, max_price_cents: nil, country: nil, ip_country: nil, product_permalinks: [], variant_external_ids: [], subscription_cancelled: nil, license_uses: nil, permalink_to_link_id: nil, seller_sales: nil, seller_post_filter_cache: nil, seller_post_probe_batch: nil)
    return false if created_after.present? && (min_created_at.nil? || (min_created_at.present? && min_created_at < created_after))
    return false if created_before.present? && (max_created_at.nil? || (max_created_at.present? && max_created_at > created_before))
    excludes_product = bought_products.present? && (product_permalinks.empty? || (bought_products & product_permalinks).empty?)
    excludes_variants = bought_variants.present? && (variant_external_ids.empty? || (bought_variants & variant_external_ids).empty?)
    if bought_products.present? && bought_variants.present?
      return false if excludes_product && excludes_variants
    elsif bought_products.present?
      return false if excludes_product
    elsif bought_variants.present?
      return false if excludes_variants
    end

    return false if paid_more_than_cents.present? && (min_price_cents.nil? || (min_price_cents.present? && min_price_cents < paid_more_than_cents))
    return false if paid_less_than_cents.present? && (max_price_cents.nil? || (max_price_cents.present? && max_price_cents > paid_less_than_cents))
    return false if bought_from.present? && !(country == bought_from || (country.nil? && ip_country == bought_from))
    return false if ActiveModel::Type::Boolean.new.cast(active_customers_only) && ActiveModel::Type::Boolean.new.cast(subscription_cancelled)
    return false if minimum_license_uses.present? && (license_uses.blank? || license_uses.to_i < minimum_license_uses.to_i)

    exclude_product_ids = if not_bought_products.present?
      if permalink_to_link_id
        not_bought_products.filter_map { |p| permalink_to_link_id[p] }
      else
        # `find_by` would only resolve ONE id when `not_bought_products`
        # contains multiple permalinks (Rails appends `LIMIT 1`). Use
        # `where(...).pluck(:id)` so the fallback matches the cache path,
        # which uses `filter_map` across all permalinks.
        Link.where(unique_permalink: not_bought_products).pluck(:id)
      end
    else
      []
    end

    if exclude_product_ids.present? || not_bought_variants.present?
      # Memoize per (seller, variants, products, email) signature so multiple
      # posts sharing the same exclusion criteria do not re-issue the SAME
      # `seller_sales.where(...).exists?(email:)` SQL once per post. The seller
      # id is part of the key because the existence probe runs against THIS
      # post's seller's sales — a shared cache can span posts from different
      # sellers (e.g. Purchase.product_installments batches a page of library
      # purchases), and without the seller id two sellers whose posts target
      # the same product/variant ids would incorrectly share one result.
      cache_key = [seller_id, Array(not_bought_variants).sort, exclude_product_ids.sort, email]
      cache = seller_post_filter_cache
      if cache && cache.key?(cache_key)
        return false if cache[cache_key]
      else
        matched = if seller_post_probe_batch&.covers?(email:, seller_id:)
          # A batch prefetched this buyer's purchase rows for this seller (and
          # the rest of the batch's sellers) up front, so the existence check
          # runs in Ruby against those rows instead of issuing per-seller SQL
          # (see Purchase::SellerPostProbeBatch for why). `covers?` requires
          # BOTH the email and this post's seller to be in the batch — an
          # uncovered seller means the prefetch never loaded that seller's
          # rows, so it must use the SQL probe below instead.
          seller_post_probe_batch.matched?(
            seller_id:,
            email:,
            not_bought_variant_external_ids: Array(not_bought_variants),
            exclude_product_ids:
          )
        else
          # The email goes before by_external_variant_ids_or_products, which copies the relation
          # into a UNION subquery. Applied after it, MySQL materializes every buyer of the variant
          # before it checks the email.
          (seller_sales || seller.sales)
            .where(email:)
            .not_is_archived_original_subscription_purchase
            .not_subscription_or_original_purchase
            .by_external_variant_ids_or_products(not_bought_variants, exclude_product_ids)
            .exists?
        end
        cache[cache_key] = matched if cache
        return false if matched
      end
    end

    true
  end

  def json_filters
    json = {}
    json[:bought_products] = bought_products if bought_products.present?
    json[:not_bought_products] = not_bought_products if not_bought_products.present?
    json[:not_bought_variants] = not_bought_variants if not_bought_variants.present?
    json[:bought_variants] = bought_variants if bought_variants.present?
    if paid_more_than_cents.present?
      json[:paid_more_than] = Money.new(paid_more_than_cents, seller.currency_type)
                                   .format(no_cents_if_whole: true, symbol: false)
    end
    if paid_less_than_cents.present?
      json[:paid_less_than] = Money.new(paid_less_than_cents, seller.currency_type)
                                   .format(no_cents_if_whole: true, symbol: false)
    end
    json[:created_after] = convert_to_date(created_after) if created_after.present?
    json[:created_before] = convert_to_date(created_before) if created_before.present?
    json[:not_purchased_since] = convert_to_date(not_purchased_since) if not_purchased_since.present?
    json[:bought_from] = bought_from if bought_from.present?
    json[:active_customers_only] = true if ActiveModel::Type::Boolean.new.cast(active_customers_only)
    if minimum_license_uses.present?
      license_uses = minimum_license_uses.to_i
      json[:minimum_license_uses] = license_uses if license_uses.positive?
    end
    json[:affiliate_products] = affiliate_products if affiliate_products.present?
    json[:waitlisted_products] = waitlisted_products if waitlisted_products.present?
    json[:not_clicked_post_id] = not_clicked_post_id if not_clicked_post_id.present?
    json[:opened_post_id] = opened_post_id if opened_post_id.present?
    json[:workflow_trigger] = workflow_trigger if workflow_trigger.present?
    json[:workflow_trigger_post_id] = workflow_trigger_post_id if workflow_trigger_post_id.present?
    json
  end

  def convert_to_date(date)
    date.is_a?(String) ? Date.parse(date) : date
  end

  # Parses a user-supplied date filter and rejects values outside MySQL's
  # DATETIME range (years 1000-9999). Browser <input type="date"> fields can
  # submit 6-digit years that Date.parse accepts but MySQL refuses.
  def safe_parse_filter_date(value)
    return nil if value.blank?
    date = Date.parse(value.to_s)
    return nil if date.year < 1000 || date.year > 9999
    date
  rescue Date::Error, TypeError
    nil
  end
end
