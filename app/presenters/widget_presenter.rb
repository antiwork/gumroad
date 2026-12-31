# frozen_string_literal: true

class WidgetPresenter
  include Rails.application.routes.url_helpers

  attr_reader :seller, :product

  def initialize(seller:, product: nil)
    @seller = seller
    @product = product
  end

  def widget_props
    {
      display_product_select: user_signed_in? && product.blank?,
      products: products.map { |product| product_props(product) },
      affiliated_products: affiliated_products.map { |product| affiliated_product_props(product) },
      default_product: product_props(default_product),
      has_checkout_website: user_signed_in? && seller.embedded_checkout_sites.any?,
    }
  end

  def products
    @products ||= if user_signed_in?
      seller.links.alive.order(created_at: :desc).presence || demo_products
    else
      demo_products
    end
  end

  def affiliated_products
    @affiliated_products ||= if user_signed_in?
      seller.directly_affiliated_products
            .select("links.id, name, custom_permalink, unique_permalink, affiliates.id AS affiliate_id")
            .order("affiliates.created_at DESC")
    else
      Link.none
    end
  end

  private
    def demo_products
      [Link.fetch("demo")].compact
    end

    def user_signed_in?
      seller.present?
    end

    def default_product
      @_default_product ||= product.presence || products.first
    end

    def product_props(product)
      {
        name: product.name,
        script_base_url: non_affiliated_product_script_base_url,
        analytics_script_token: product.analytics_script_token,
        url: product_url(product, host: product_link_base_url),
        gumroad_domain_url: product_url(product, host: product_link_base_url(allow_custom_domain: false)),
        checkout_url: checkout_url(product)
      }
    end

    def affiliated_product_props(product)
      referral_url = DirectAffiliate.new(id: product.affiliate_id).referral_url_for_product(product)
      {
        name: product.name,
        script_base_url: affiliated_product_script_base_url,
        analytics_script_token: product.analytics_script_token,
        url: referral_url,
        gumroad_domain_url: referral_url,
        checkout_url: nil
      }
    end

    def embeds_checkout?
      user_signed_in? && Feature.active?(CheckoutPresenter::EMBEDDED_CHECKOUT_FEATURE, seller)
    end

    # The link for the checkout on the seller's website. Nil when the product cannot open there: the website is on
    # the list of its seller, and a coffee product always opens on Gumroad.
    def checkout_url(product)
      return if !embeds_checkout? || product.user_id != seller.id || product.native_type == Link::NATIVE_TYPE_COFFEE

      short_link_url(product.general_permalink, host: product_link_base_url, price: pay_what_you_want_price(product))
    end

    # Without a price in the link, such a product opens its own page, where the buyer names one.
    def pay_what_you_want_price(product)
      return if !product.customizable_price || product.is_tiered_membership?

      cents = product.suggested_price_cents || product.default_price_cents
      product.single_unit_currency? ? cents.to_s : format("%.2f", cents / 100.0).delete_suffix(".00")
    end

    def product_url(product, host:)
      if product.user == seller
        short_link_url(product.general_permalink, host:)
      else
        # Demo product does not belong to user, don't use the user's subdomain or custom domain
        product.long_url
      end
    end

    def affiliated_product_script_base_url
      UrlService.root_domain_with_protocol
    end

    def non_affiliated_product_script_base_url
      UrlService.widget_script_base_url(seller:)
    end

    def product_link_base_url(allow_custom_domain: true)
      UrlService.widget_product_link_base_url(seller:, allow_custom_domain:)
    end
end
