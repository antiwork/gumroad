# frozen_string_literal: true

# Turns the audience filter params of `POST /v2/emails` into the attributes SaveInstallmentService
# expects. A filter that cannot be applied is an error and never dropped: a dropped exclusion would
# send the email to people the seller asked to leave out.
class EmailAudienceFilterParams
  InvalidFilter = Class.new(StandardError)

  ALL_AUDIENCES = [
    Installment::AUDIENCE_TYPE, Installment::SELLER_TYPE, Installment::FOLLOWER_TYPE, Installment::PRODUCT_TYPE
  ].freeze
  CUSTOMER_AUDIENCES = [Installment::SELLER_TYPE, Installment::PRODUCT_TYPE].freeze

  AUDIENCES_BY_FILTER = {
    bought_products: [Installment::SELLER_TYPE, Installment::FOLLOWER_TYPE],
    bought_variants: [Installment::SELLER_TYPE, Installment::FOLLOWER_TYPE],
    not_bought_products: ALL_AUDIENCES,
    not_bought_variants: ALL_AUDIENCES,
    created_after: ALL_AUDIENCES,
    created_before: ALL_AUDIENCES,
    not_purchased_since: [Installment::AUDIENCE_TYPE, Installment::FOLLOWER_TYPE],
    waitlisted_products: [Installment::FOLLOWER_TYPE],
    paid_more_than_cents: CUSTOMER_AUDIENCES,
    paid_less_than_cents: CUSTOMER_AUDIENCES,
    bought_from: CUSTOMER_AUDIENCES,
    active_customers_only: CUSTOMER_AUDIENCES,
    minimum_license_uses: CUSTOMER_AUDIENCES,
    opened_post_id: CUSTOMER_AUDIENCES,
    not_clicked_post_id: CUSTOMER_AUDIENCES,
    affiliate_products: [],
  }.freeze
  AUDIENCE_PARAM_NAMES = {
    Installment::AUDIENCE_TYPE => "all",
    Installment::SELLER_TYPE => "customers",
    Installment::FOLLOWER_TYPE => "followers",
    Installment::PRODUCT_TYPE => "product",
  }.freeze

  attr_reader :error

  def initialize(seller:, installment_type:, params:)
    @seller = seller
    @installment_type = installment_type
    @filters = AUDIENCES_BY_FILTER.keys.filter_map do |name|
      value = params[name]
      value = value.compact_blank if value.is_a?(Array)
      # `false` is the default, so it is the same as no filter.
      next if name == :active_customers_only && %w[false 0].include?(value.to_s.downcase)

      [name, value] if value.present?
    end.to_h
  end

  def any?
    @filters.any?
  end

  # Returns the attributes, or nil with `error` set.
  def attributes
    @error = nil
    @filters.to_h do |name, value|
      ensure_filter_applies_to_audience!(name)
      [name, parse(name, value)]
    end
  rescue InvalidFilter => e
    @error = e.message
    nil
  end

  private
    attr_reader :seller, :installment_type

    def ensure_filter_applies_to_audience!(name)
      audiences = AUDIENCES_BY_FILTER.fetch(name)
      return if audiences.include?(installment_type)

      invalid!("#{name} is not supported by this endpoint.") if audiences.empty?
      names = audiences.map { AUDIENCE_PARAM_NAMES.fetch(_1) }
      invalid!("#{name} is not available for this audience. It works with audience: #{names.join(', ')}.")
    end

    def parse(name, value)
      case name
      when :bought_products, :not_bought_products, :waitlisted_products then product_permalinks(name, value)
      when :bought_variants, :not_bought_variants then variant_ids(name, value)
      when :created_after, :created_before, :not_purchased_since then date(name, value)
      when :paid_more_than_cents, :paid_less_than_cents then integer(name, value, minimum: 0)
      when :minimum_license_uses then integer(name, value, minimum: 1)
      when :active_customers_only then true_only(name, value)
      when :bought_from then country(name, value)
      when :opened_post_id, :not_clicked_post_id then post_id(name, value)
      end
    end

    # Accepts the `id` that GET /v2/products returns, or the product's permalink.
    def product_permalinks(name, value)
      identifiers = strings(name, value)
      products = seller.links.visible
      by_external_id = products.by_external_ids(identifiers).index_by(&:external_id)
      by_permalink = products.where(unique_permalink: identifiers).index_by(&:unique_permalink)

      identifiers.map do |identifier|
        product = by_external_id[identifier] || by_permalink[identifier]
        invalid!("#{name}: product #{identifier} was not found.") if product.nil?
        product.unique_permalink
      end.uniq
    end

    def variant_ids(name, value)
      identifiers = strings(name, value)
      product_ids = seller.links.visible.select(:id)
      variants = Variant.alive.joins(:variant_category)
                        .where(variant_categories: { link_id: product_ids, deleted_at: nil })
                        .by_external_ids(identifiers)
      skus = Sku.alive.where(link_id: product_ids).by_external_ids(identifiers)
      found = (variants + skus).map(&:external_id)

      missing = (identifiers - found).first
      invalid!("#{name}: variant #{missing} was not found.") if missing
      identifiers
    end

    def post_id(name, value)
      identifier = string(name, value)
      post = seller.installments.emailed_posts.find_by_external_id(identifier)
      invalid!("#{name}: sent email #{identifier} was not found.") if post.nil?
      post.external_id
    end

    def date(name, value)
      parsed = Date.strptime(string(name, value), "%Y-%m-%d")
      invalid_date!(name) unless parsed.year.between?(1000, 9999)
      parsed.iso8601
    rescue Date::Error
      invalid_date!(name)
    end

    def invalid_date!(name)
      invalid!("#{name} must be a valid date in the format YYYY-MM-DD.")
    end

    def integer(name, value, minimum:)
      parsed = Integer(value.to_s, 10, exception: false)
      invalid!("#{name} must be a whole number of at least #{minimum}.") if parsed.nil? || parsed < minimum
      parsed
    end

    def true_only(name, value)
      return true if %w[true 1].include?(value.to_s.downcase)

      invalid!("#{name} must be true or false.")
    end

    def country(name, value)
      country = string(name, value)
      return country if Compliance::Countries.for_select.any? { |_, country_name| country_name == country }
      return country if country == Compliance::Countries::USA.common_name

      invalid!("#{name}: #{country} is not a country we know. Use the country's English name, like United States.")
    end

    def strings(name, value)
      values = Array.wrap(value)
      invalid!("#{name} must be an ID or a list of IDs.") unless values.all? { scalar?(_1) }
      values.map(&:to_s).uniq
    end

    def string(name, value)
      return value.to_s if scalar?(value)

      invalid!("#{name} must be a single value, not a list or an object.")
    end

    def scalar?(value)
      value.is_a?(String) || value.is_a?(Numeric)
    end

    def invalid!(message)
      raise InvalidFilter, message
    end
end
