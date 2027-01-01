# frozen_string_literal: true

class ProductPresenter::Card
  DESCRIPTION_MAX_LENGTH = 100
  # Room for the Discover featured card's six-line clamp; the frontend ellipsizes the rest.
  FEATURED_DESCRIPTION_MAX_LENGTH = 300

  include Rails.application.routes.url_helpers
  include ProductsHelper
  include CurrencyHelper

  ASSOCIATIONS = [
    :alive_prices, :product_review_stat, :skus,
    # Read per card by CurrencyHelper#buyer_currency_unquotable_product?; without it every
    # card in a grid costs one SELECT.
    :installment_plan,
    {
      default_offer_code: :variants,
      tiers: :alive_prices,
      user: [:custom_domain, { auto_apply_offer_code: [:excluded_products, :variants], avatar_attachment: { blob: { variant_records: { image_attachment: :blob } } } }],
      variant_categories_alive: :alive_variants,
      thumbnail_alive: { file_attachment: { blob: { variant_records: { image_attachment: :blob } } } },
      display_asset_previews: { file_attachment: { blob: { variant_records: { image_attachment: :blob } } } },
      bundle_products: [:variant, { product: [{ variant_categories_alive: :alive_variants }, :tiers] }],
    }
  ]

  attr_reader :product

  def initialize(product:)
    @product = product
  end

  def for_web(request: nil, recommended_by: nil, recommender_model_name: nil, target: nil, show_seller: true, affiliate_id: nil, query: nil, offer_code: nil, compute_description: true, compute_inventory: true, description_max_length: DESCRIPTION_MAX_LENGTH)
    default_recurrence = product.default_price_recurrence
    base_price_cents = product.display_price_cents(for_default_duration: true)
    price_cents = product.discounted_price_cents(base_price_cents)
    original_price_cents = price_cents < base_price_cents ? base_price_cents : nil
    buyer_currency_display = request.present? ? buyer_currency_display_props(product:, price_cents:, undiscounted_price_cents: base_price_cents, ip: request.remote_ip, preferred_currency: buyer_currency_preference(request), creator_opted_in: creator_opted_in_buyer_local_currency?(request)) : nil

    props = {
      id: product.external_id,
      permalink: product.unique_permalink,
      name: product.name,
      seller: show_seller ? UserPresenter.new(user: product.user).author_byline_props(recommended_by:) : nil,
      ratings: product.display_product_reviews? ? {
        count: product.reviews_count,
        average: product.average_rating,
      } : nil,
      thumbnail_url: product.thumbnail_or_cover_url,
      native_type: product.native_type,
      quantity_remaining: compute_inventory ? product.remaining_for_sale_count : nil,
      is_sales_limited: compute_inventory ? product.max_purchase_count? : false,
      price_cents:,
      currency_code: product.price_currency_type.downcase,
      **(buyer_currency_display.present? ? { buyer_currency_display: } : {}),
      **buyer_local_price_props(product:, original_price_cents:, buyer_currency_display:),
      is_pay_what_you_want: product.has_customizable_price_option?,
      url: url_for_product_page(product, request:, recommended_by:, recommender_model_name:, layout: target, affiliate_id:, query:, offer_code:),
      duration_in_months: product.default_duration_in_months,
      recurrence: default_recurrence&.recurrence,
    }

    # Include base_price_cents when there's a discount to show original price with strikethrough
    props[:original_price_cents] = original_price_cents if original_price_cents.present?
    sale_label = original_price_cents.present? ? product.auto_apply_sale_label : nil
    props[:sale_label] = sale_label if sale_label

    if compute_description
      props[:description] = truncate_description(product.plaintext_description, description_max_length)
    end

    props
  end

  def for_email
    {
      name: product.name,
      thumbnail_url: product.for_email_thumbnail_url,
      url: product.long_url,
      seller: {
        name: product.user.display_name,
        profile_url: product.user.profile_url,
        avatar_url: product.user.avatar_url,
      },
    }
  end

  private
    # A storefront page builds hundreds of cards for one seller. Whether that seller opted in to
    # buyer-local currency is the same for all of them, but each check is a Flipper (Redis) read,
    # so look it up once per seller per request (gp#4844).
    def creator_opted_in_buyer_local_currency?(request)
      seller = product.user
      opted_in = -> { !seller.disable_buyer_local_currency? && Feature.active?(:buyer_local_currency, seller) }
      return opted_in.call unless request.respond_to?(:env)

      memo = (request.env["gumroad.buyer_local_currency_opt_in"] ||= {})
      memo.fetch(seller.id) { memo[seller.id] = opted_in.call }
    end

    # Drops punctuation before the omission so a cut after a sentence period does not end in "....".
    def truncate_description(text, max_length)
      return text if text.length <= max_length

      omission = "..."
      text[0, max_length - omission.length].sub(/[[:punct:][:space:]]+\z/, "") + omission
    end
end
