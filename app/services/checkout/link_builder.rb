# frozen_string_literal: true

# Builds the link that `POST /v2/checkout_links` returns. Checkout mostly drops or replaces what it
# cannot use without a word, so what the seller's own settings rule out is an error here. Stock, and
# the dates and uses left of a code, can change after the link is made. Checkout decides on those.
class Checkout::LinkBuilder
  InvalidParam = Class.new(StandardError)
  Line = Struct.new(:name, :product, :option, :quantity)

  MAX_PRODUCTS = Cart::MAX_ALLOWED_CART_PRODUCTS
  PRODUCT_PARAMS = %w[product_id variant_id quantity].freeze
  # Same as MAX_LINK_DISCOUNT_CODES in Checkout/index.tsx.
  MAX_CODES = 10
  # Our servers refuse a request line over 8 KB.
  MAX_URL_LENGTH = 8_000
  # The other params set these, checkout ignores them for several products, or they open another page.
  # `yearly=true` and the other frequency names are the old form of `recurrence`.
  RESERVED_URL_PARAMS = [
    *CheckoutPresenter::URL_LINE_PARAMS, *CheckoutPresenter::LIST_LINE_PARAMS, *BasePrice::Recurrence::ALLOWED_RECURRENCES,
    :product, :code, :clear_cart, :username, :wishlist, :gift_wishlist_product, :cart_id, :embed, :format
  ].map(&:to_s).uniq.freeze

  attr_reader :error

  def initialize(seller:, products:, codes: nil, clear_cart: nil, url_params: nil)
    @seller = seller
    @products = products
    @codes = codes
    @clear_cart = clear_cart
    @url_params = url_params
  end

  # Returns the link, or nil with `error` set.
  def url
    @error = nil
    lines = parse_products
    query = line_pairs(lines) + code_pairs(lines) + clear_cart_pairs + url_param_pairs
    url = "#{Rails.application.routes.url_helpers.checkout_url(host: UrlService.domain_with_protocol)}?#{URI.encode_www_form(query)}"
    invalid!("The link is longer than #{MAX_URL_LENGTH} characters. Shorten url_params.") if url.length > MAX_URL_LENGTH
    url
  rescue InvalidParam => e
    @error = e.message
    nil
  end

  private
    attr_reader :seller

    # Checkout pairs `option` and `quantity` with the products by position, so every product gets a
    # value as soon as one of them has it. An empty value means the default.
    def line_pairs(lines)
      with_options = lines.any?(&:option)
      with_quantities = lines.any?(&:quantity)
      lines.flat_map do |line|
        pairs = [["product", line.product.unique_permalink]]
        pairs << ["option", line.option&.external_id.to_s] if with_options
        pairs << ["quantity", line.quantity.to_s] if with_quantities
        pairs
      end
    end

    def parse_products
      entries = Array.wrap(@products.presence).map { product_params(_1) }
      invalid!("products is required.") if entries.empty?
      invalid!("products can list at most #{MAX_PRODUCTS} products.") if entries.size > MAX_PRODUCTS

      products = products_by_id(entries.map { _1["product_id"] })
      lines = entries.map do |entry|
        name = "product #{entry['product_id']}"
        product = products[entry["product_id"]]
        invalid!("products: #{name} was not found.") if product.nil?
        ensure_checkout_can_sell!(product, name)
        Line.new(name, product, option(product, name, entry["variant_id"]), quantity(entry["quantity"]))
      end
      ensure_no_line_is_lost!(lines)
      lines
    end

    def product_params(value)
      value = { "product_id" => value } if value.is_a?(String)
      invalid!("products must be a list of product IDs, or of objects with a product_id.") unless value.is_a?(Hash)
      unknown = value.keys.map(&:to_s) - PRODUCT_PARAMS
      invalid!("products: #{unknown.first} is not supported. Use #{PRODUCT_PARAMS.to_sentence}.") if unknown.any?

      entry = PRODUCT_PARAMS.index_with { single_value("products: #{_1}", value[_1]) }
      invalid!("products: every product needs a product_id.") if entry["product_id"].nil?
      entry
    end

    # Accepts the `id` that GET /v2/products returns, or the permalink in the product's URL.
    def products_by_id(ids)
      products = seller.links.visible.includes(:variant_categories_alive, :alive_variants, :skus_alive_not_default)
      products = products.by_external_ids(ids).or(products.where(unique_permalink: ids)).or(products.where(custom_permalink: ids))
      by_external_id = products.index_by(&:external_id)
      ids.index_with { |id| by_external_id[id] || products.find { _1.matches_permalink?(id) } }
    end

    def ensure_checkout_can_sell!(product, name)
      options = product.option_records
      invalid!("products: #{name} is not published.") unless product.alive? && product.published?
      invalid!("products: #{name} is for rent only. Link to its product page instead.") if product.rent_only?
      invalid!("products: #{name} is a call, and the buyer picks a time on its product page. Link to that page instead.") if product.native_type == Link::NATIVE_TYPE_CALL
      invalid!("products: #{name} is closed to new customers.") if options.any? && options.all?(&:closed_to_new_buyers?)
    end

    def option(product, name, id)
      if id.nil?
        # Checkout picks a version of any other product, but shows a coffee product at $0.
        invalid!("products: #{name} needs a variant_id, which sets the amount.") if product.native_type == Link::NATIVE_TYPE_COFFEE
        return
      end

      option = product.option_records.find { _1.external_id == id }
      invalid!("products: variant #{id} was not found in #{name}.") if option.nil?
      invalid!("products: variant #{id} is closed to new customers.") if option.closed_to_new_buyers?
      option
    end

    def quantity(value)
      return if value.nil?

      quantity = Integer(value, 10, exception: false)
      return quantity if quantity&.between?(1, CartProduct::MAX_QUANTITY)

      invalid!("products: quantity must be a whole number from 1 to #{CartProduct::MAX_QUANTITY}.")
    end

    # A cart holds a membership once, and any other product once per version.
    def ensure_no_line_is_lost!(lines)
      lines.group_by(&:product).each do |product, repeated|
        next if repeated.one?

        name = repeated.last.name
        invalid!("products: #{name} is a membership, so it can be listed only once.") if product.is_recurring_billing
        options = repeated.map(&:option)
        next if options.all? && options.uniq.size == options.size

        invalid!("products: #{name} is listed more than once. Use quantity for more copies, or a different variant_id for each version.")
      end
    end

    def code_pairs(lines)
      codes = Array.wrap(@codes.presence).map { OfferCode.normalize_code(single_value("codes: a code", _1)) }.compact_blank.uniq
      invalid!("codes can list at most #{MAX_CODES} codes.") if codes.size > MAX_CODES

      # Several discounts can share a code.
      offer_codes = seller.offer_codes.alive.where(code: codes).includes(:products, :excluded_products, :variants)
                          .group_by { OfferCode.normalize_code(_1.code) }
      codes.map do |code|
        invalid!("codes: #{code} was not found.") unless offer_codes.key?(code)
        offer_code = offer_codes[code].find { |candidate| lines.any? { covers?(candidate, _1) } }
        invalid!("codes: #{code} does not apply to any of the products.") if offer_code.nil?
        ["code", offer_code.code]
      end
    end

    def covers?(offer_code, line)
      offer_code.applicable?(line.product) && offer_code.is_currency_valid?(line.product) &&
        (line.option.nil? || offer_code.applicable_to_variant?(line.product, line.option))
    end

    def clear_cart_pairs
      case single_value("clear_cart", @clear_cart)&.downcase
      when "true", "1" then [["clear_cart", "true"]]
      when nil, "false", "0" then []
      else invalid!("clear_cart must be true or false.")
      end
    end

    def url_param_pairs
      return [] if @url_params.blank?

      invalid!("url_params must be an object with a value for each name.") unless @url_params.is_a?(Hash)
      @url_params.filter_map do |name, value|
        value = single_value("url_params: #{name}", value)
        next if value.nil?

        invalid!("url_params cannot set #{name}.") if RESERVED_URL_PARAMS.include?(name.to_s[/\A[^\[]*/])
        [name.to_s, value]
      end
    end

    # nil and "" both mean "not given".
    def single_value(name, value)
      invalid!("#{name} must be a single value, not a list or an object.") if value.is_a?(Array) || value.is_a?(Hash)
      value.to_s.presence
    end

    def invalid!(message)
      raise InvalidParam, message
    end
end
