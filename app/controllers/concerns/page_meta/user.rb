# frozen_string_literal: true

module PageMeta::User
  extend ActiveSupport::Concern

  include PageMeta::Base

  private
    # The custom-HTML profile wrapper builds its own <head> and can't use
    # set_meta_tag, so both render sites read this to stay in sync.
    def profile_meta_description(user)
      return user.bio.squish.first(300) if user.bio.present?

      "Get the latest products and updates from #{user.name_or_username} on Gumroad."
    end

    # Only the home page reads the seller's SEO fields; /subscribe and /coffee
    # keep the defaults.
    def profile_home_title(user)
      user.seller_profile.seo_title || user.name_or_username
    end

    def profile_home_meta_description(user)
      user.seller_profile.seo_description || profile_meta_description(user)
    end

    # Every other page class emits a canonical (PageMeta::Product, Wishlist,
    # Discover); the storefront root did not, so one profile was indexable under
    # many URLs (/, /?recommended_by=search, /?sort=..., /?utm_*, /?_gl=...) and
    # Search Console split its impressions between them. The custom-HTML wrapper
    # already emits this same URL from User#profile_url, so both render sites
    # agree. Query parameters carry referral/sort state only, never different
    # content, so they are dropped.
    def set_profile_canonical_tag(user)
      # The overlay variant is the profile rendered inside another page; pointing
      # its canonical at the profile would publish the modal URL as the profile.
      return if @as_modal

      # Same URL the custom-HTML wrapper emits (profile_custom_html_wrapper_document),
      # so the two render sites agree: the seller's custom domain when there is one to
      # point at, their subdomain otherwise.
      canonical_url = seller_canonical_domain_url(user) || seller_custom_domain_url&.chomp("/") || user.subdomain_with_protocol
      return if canonical_url.blank?

      set_meta_tag(tag_name: "link", rel: "canonical", href: canonical_url, head_key: "canonical")
    end

    def set_profile_home_seo_meta(user)
      seller_profile = user.seller_profile
      if seller_profile.seo_title
        set_meta_tag(title: seller_profile.seo_title)
        set_meta_tag(property: "og:title", content: seller_profile.seo_title)
      end
      if seller_profile.seo_description
        set_meta_tag(name: "description", content: seller_profile.seo_description)
        set_meta_tag(property: "og:description", content: seller_profile.seo_description)
      end
    end

    def set_user_page_meta(user)
      set_meta_tag(property: "og:site_name", content: "Gumroad")
      set_meta_tag(property: "og:type", content: "website")

      if user.bio.present?
        title = "Subscribe to #{user.name_or_username} on Gumroad"
      else
        title = "Subscribe to #{user.name_or_username}"
      end
      description = profile_meta_description(user)
      set_meta_tag(property: "og:title", content: title)
      set_meta_tag(name: "description", content: description)
      set_meta_tag(property: "og:description", content: description)

      card = PageMeta::ShareCard.for(user)
      card.attributes.each { |property, content| set_meta_tag(property:, content:) } if card

      # Only the generated preview reads as "Subscribe to ..."; with an uploaded
      # avatar, or no image at all, the title carries the seller's name instead.
      if user.name.present? && !card&.subscribe_preview?
        set_meta_tag(property: "og:title", content: user.name)
      end

      if user.seller_profile.custom_styles.present?
        set_custom_styles_meta_tag(user.seller_profile)
      end
      set_default_font_preload_meta_tag(user.seller_profile)
    end
end
