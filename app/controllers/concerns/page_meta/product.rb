# frozen_string_literal: true

module PageMeta::Product
  extend ActiveSupport::Concern

  include PageMeta::Base
  include CurrencyHelper

  # 4:3 leaves room for the demo page's bar above the game.
  DEMO_PLAYER_CARD_WIDTH = 640
  DEMO_PLAYER_CARD_HEIGHT = 480

  private
    def set_product_page_meta(product)
      product_description = product.description.present? ? product.plaintext_description : "Available on Gumroad"
      # Descriptions can run to thousands of characters; crawlers cut the snippet to ~160 chars,
      # so the rest is pure head weight. SnippetText caps it on a word boundary — this same
      # string is the og/twitter description that link previews show verbatim.
      product_description = SnippetText.truncate(product_description)

      # On a seller's own domain the page must point search engines at that domain, not at
      # the *.gumroad.com subdomain Link#long_url defaults to — otherwise Search Console
      # reports "Alternate page with proper canonical tag" and indexes the subdomain instead.
      # UsersController does the same for the profile page via User#profile_url.
      canonical_url = product.long_url(host: custom_domain_host_for_meta(product))

      set_meta_tag(name: "description", content: product_description)
      set_meta_tag(property: "gr:page:type", content: "product")
      set_meta_tag(property: "product:retailer_item_id", content: product.unique_permalink)

      # A persisted product can have no live Price record (for example, a rent-only
      # product whose rental price was removed), in which case price_cents is nil.
      # Skip the price meta tags rather than crash the whole product page —
      # Product::StructuredData applies the same nil guard for its "price" field.
      # The currency can be NULL on legacy rows, and a price can survive a
      # blank currency when a stale Price row's currency is NULL too — skip
      # both tags rather than crash or publish an amount with no currency.
      #
      # A tiered membership stores its price on each tier's VariantPrices and
      # keeps the Link column at 0 (Product::Prices#associate_price returns
      # early for it), so product.price_cents reads 0 on a paid membership.
      # Publish the price the page shows — the lowest open tier at the default
      # recurrence, as the product card, the crawl fallback and the JSON-LD
      # Offer do — instead of the unused column.
      price_cents = product.is_tiered_membership? ? product.display_price_cents(for_default_duration: true) : product.price_cents
      currency = product.price_currency_type
      unless price_cents.nil? || currency.blank?
        # JPY is stored in major units (unit_scaling_factor == 1); a hardcoded 100
        # would publish one-hundredth of the listed price.
        set_meta_tag(property: "product:price:amount", content: (price_cents / unit_scaling_factor(currency).to_f).round(2))
        set_meta_tag(property: "product:price:currency", content: currency.upcase)
      end

      set_open_graph_meta(product, product_description:, canonical_url:)

      set_twitter_meta(product, product_description:)

      product.display_asset_previews.select { |asset| asset.file.image? }.each do |asset|
        set_meta_tag(tag_name: "link", rel: "preload", as: "image", href: asset.url)
      end

      # The page imports the calendar after it mounts, where it would wait behind the description's
      # editor. Only call products show a calendar, so only they fetch it with the page's scripts.
      if product.native_type == Link::NATIVE_TYPE_CALL
        set_meta_tag(tag_name: "link", rel: "modulepreload", crossorigin: "anonymous",
                     href: helpers.vite_asset_path("components/ui/Calendar.tsx"), head_key: "call-calendar")
      end

      set_meta_tag(tag_name: "link", rel: "canonical", href: canonical_url, head_key: "canonical")

      if (structured_data = product.structured_data(host: custom_domain_host_for_meta(product))).any?
        set_meta_tag(tag_name: "script", type: "application/ld+json", inner_content: structured_data, head_key: "structured-data")
      end
    end

    # nil unless the request really arrived on a seller-registered custom domain, so Link#long_url
    # keeps its subdomain default everywhere else. Rails' url_for wants a bare host with no
    # trailing slash; seller_custom_domain_url is a root_url.
    #
    # @is_user_custom_domain is deliberately NOT enough on its own: it is also true on a seller's
    # *.gumroad.com subdomain, where re-deriving the canonical from request.host_with_port instead
    # of long_url only introduces ways for the two to disagree (a port, a www prefix) about a URL
    # that was already correct.
    #
    # The domain must also belong to THIS product's seller. /l/:permalink resolves globally, so a
    # product of seller A is reachable over seller B's domain — canonicalizing it onto B's domain
    # would hand B's domain Google's copy of A's page.
    def custom_domain_host_for_meta(product)
      return unless CustomDomain.find_by_host(request.host)&.user_id == product.user_id

      seller_custom_domain_url&.chomp("/")
    end

    def set_open_graph_meta(product, product_description:, canonical_url:)
      set_meta_tag(property: "og:title", content: product.name)
      set_meta_tag(property: "og:description", content: product_description)
      set_meta_tag(property: "og:url", content: canonical_url)

      set_open_graph_image_meta(product)

      set_meta_tag(property: "og:type", content: "#{FACEBOOK_OG_NAMESPACE}:product")
    end

    def set_open_graph_image_meta(product)
      # Cover image (or the thumbnail/poster of a video/oembed cover) — shared
      # with the custom-HTML wrapper document via Link#social_share_image so
      # both surfaces resolve the share image the same way.
      image_url = product.social_share_image
      return if image_url.blank?

      set_meta_tag(property: "og:image", content: image_url)
      set_meta_tag(property: "og:image:alt", content: "")
    end

    # The X player card tags that play the product's public demo, or nil when it has none. X shows the
    # image until the card plays, so a product without one keeps its usual card. The flag goes first so
    # a seller without it skips the build query.
    def demo_player_card_meta(product, image:)
      return if image.blank? || !Feature.active?(ProductBuild::DEMO_FEATURE, product.user)
      return unless ProductBuild.demo_for(product)

      {
        "twitter:card" => "player",
        "twitter:image" => image,
        "twitter:player" => product_build_demo_url(product.external_id, host: DOMAIN, protocol: PROTOCOL),
        "twitter:player:width" => DEMO_PLAYER_CARD_WIDTH,
        "twitter:player:height" => DEMO_PLAYER_CARD_HEIGHT,
      }
    end

    # Equivalent to `twitter_product_card(product, product_description:).html_safe`
    def set_twitter_meta(product, product_description:)
      set_meta_tag(property: "twitter:title", content: product.name)

      demo_card = demo_player_card_meta(product, image: product.social_share_image)
      if demo_card
        demo_card.each { |property, content| set_meta_tag(property:, content:) }
      elsif product.preview_image_path?
        set_meta_tag(property: "twitter:card", content: "summary_large_image")
        set_meta_tag(property: "twitter:image", content: product.preview_url)
        set_meta_tag(property: "twitter:image:alt", content: "")
      elsif product.preview_oembed.present?
        set_meta_tag(property: "twitter:card", content: "player")
        set_meta_tag(property: "twitter:image", content: product.preview_oembed_thumbnail_url)
        set_meta_tag(property: "twitter:player", content: product.preview_oembed_url)
        set_meta_tag(property: "twitter:player:width", content: product.preview_oembed_width)
        set_meta_tag(property: "twitter:player:height", content: product.preview_oembed_height)
      elsif product.preview_video_path?
        set_meta_tag(property: "twitter:card", content: "player")
        set_meta_tag(property: "twitter:image", content: "https://gumroad.com/assets/icon.png")
        set_meta_tag(property: "twitter:player", content: product.preview_url)
        set_meta_tag(property: "twitter:player:width", content: product.preview_width)
        set_meta_tag(property: "twitter:player:height", content: product.preview_height)
      else
        set_meta_tag(property: "twitter:card", content: "summary")
      end

      set_meta_tag(property: "twitter:domain", content: "Gumroad")

      description = if product_description.present?
        product_description
      elsif product.description.present?
        product.plaintext_description
      else
        "Available on Gumroad"
      end
      description = description.length > 200 ? "#{description[0, 197]}..." : description
      set_meta_tag(property: "twitter:description", content: description)

      if product.user&.twitter_handle?
        set_meta_tag(property: "twitter:creator", content: "@#{product.user.twitter_handle}")
      end
    end
end
