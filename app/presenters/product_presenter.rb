# frozen_string_literal: true

class ProductPresenter
  include Rails.application.routes.url_helpers
  include ProductsHelper
  include CurrencyHelper
  include PreorderHelper
  include MailerHelper

  extend PreorderHelper

  SALES_COUNT_CACHE_KEY_REFIX = "product-presenter:sales-count-cache"
  SALES_COUNT_CACHE_METRICS_KEY = "#{SALES_COUNT_CACHE_KEY_REFIX}-metrics"
  # Only used when the Redis override cannot be read. An unset key still means "no limit", so this
  # must not become the limit for every picker.
  DEFAULT_EXISTING_PRODUCT_FILES_LIMIT = 100
  # Detail names for the editor's suggestions come from the seller's most recently updated
  # products: those carry the naming they are using now, and a large catalogue should not make
  # every editor page load read all of it.
  CUSTOM_ATTRIBUTE_NAME_SUGGESTION_PRODUCT_LIMIT = 200
  MAX_CUSTOM_ATTRIBUTE_NAME_SUGGESTIONS = 20
  LATEST_SALE_ID_NOT_PROVIDED = Object.new.freeze
  private_constant :LATEST_SALE_ID_NOT_PROVIDED

  attr_reader :product, :editing_page_id, :pundit_user, :request, :ai_generated

  delegate :user, :skus,
           :skus_enabled, :is_licensed, :is_multiseat_license, :quantity_enabled, :description,
           :is_recurring_billing, :should_include_last_post, :should_show_all_posts, :should_show_sales_count,
           :block_access_after_membership_cancellation, :duration_in_months, to: :product, allow_nil: true

  def initialize(product:, editing_page_id: nil, request: nil, pundit_user: nil, ai_generated: false)
    @product = product
    @editing_page_id = editing_page_id
    @request = request
    @pundit_user = pundit_user
    @ai_generated = ai_generated
  end

  def self.new_page_props(current_seller:)
    native_product_types = Link::NATIVE_TYPES - Link::LEGACY_TYPES - Link::SERVICE_TYPES
    native_product_types -= [Link::NATIVE_TYPE_PHYSICAL] unless current_seller.can_create_physical_products?
    service_product_types = Link::SERVICE_TYPES
    release_at_date = displayable_release_at_date(1.month.from_now, current_seller.timezone)

    {
      current_seller_currency_code: current_seller.currency_type,
      native_product_types:,
      service_product_types:,
      release_at_date:,
      show_orientation_text: current_seller.products.visible.none?,
      eligible_for_service_products: current_seller.eligible_for_service_products?,
      ai_generation_enabled: current_seller.eligible_for_ai_product_generation?,
      ai_promo_dismissed: current_seller.dismissed_create_products_with_ai_promo_alert?,
    }
  end

  ASSOCIATIONS_FOR_CARD = ProductPresenter::Card::ASSOCIATIONS
  def self.card_for_web(product:, request: nil, recommended_by: nil, recommender_model_name: nil, target: nil, show_seller: true, affiliate_id: nil, query: nil, offer_code: nil, compute_description: true, compute_inventory: true, description_max_length: ProductPresenter::Card::DESCRIPTION_MAX_LENGTH)
    ProductPresenter::Card.new(product:).for_web(request:, recommended_by:, recommender_model_name:, target:, show_seller:, affiliate_id:, query:, offer_code:, compute_description:, compute_inventory:, description_max_length:)
  end

  def self.card_for_email(product:)
    ProductPresenter::Card.new(product:).for_email
  end

  def self.cached_sales_count(product, latest_sale_id: LATEST_SALE_ID_NOT_PROVIDED)
    return unless product.should_show_sales_count?

    latest_sale_id = product.sales.order(id: :desc).pick(:id) if latest_sale_id.equal?(LATEST_SALE_ID_NOT_PROVIDED)
    cache_key_digest = Digest::SHA256.hexdigest("#{product.cache_key}-#{product.price_cents}-#{latest_sale_id}")
    cache_key = "#{SALES_COUNT_CACHE_KEY_REFIX}_#{cache_key_digest}"
    Rails.cache.fetch(cache_key, expires_in: 1.minute) { product.successful_sales_count }
  rescue Faraday::TimeoutError
    # The page hides a missing count. Buyers must still be able to buy while search is slow.
    nil
  end

  def product_props(**kwargs)
    ProductPresenter::ProductProps.new(product:).props(request:, pundit_user:, **kwargs)
  end

  def profile_product_props(**kwargs)
    product_page_props(**kwargs).merge(
      creator_profile: ProfilePresenter.new(pundit_user:, seller: product.user).creator_profile
    )
  end

  def discover_product_props(discover_props:, **kwargs)
    product_page_props(**kwargs).merge(discover_props)
  end

  def iframe_product_props(**kwargs)
    product_props(**kwargs)
  end

  def product_page_props(seller_custom_domain_url:, **kwargs)
    # Product pages are served on the seller's own domain, which has no endpoint for the section
    # editor to fetch a featured product from, so the seller's own view needs it in the payload.
    sections_props = ProfileSectionsPresenter.new(seller: user, query: product.seller_profile_sections)
                                             .props(request:, pundit_user:, seller_custom_domain_url:, embed_featured_products: true)
    props = {
      **product_props(seller_custom_domain_url:, **kwargs),
      **sections_props,
      sections: product.sections.filter_map { |id| sections_props[:sections].find { |section| section[:id] === ObfuscateIds.encrypt(id) } },
      main_section_index: product.main_section_index || 0,
    }
    if show_storefront_catalog?(rendered_sections: props[:sections], layout: kwargs[:layout])
      # Product sections only: the virtual default-products section must be injected even when
      # the seller's profile has non-product sections, and LinksController#search mirrors this
      # query when accepting its id for pagination.
      # `omit_product` drops the product the buyer is already viewing from the catalog —
      # leading with it reads as a render bug (and wastes the first tile).
      begin
        catalog_props = ProfileSectionsPresenter.new(seller: user, query: user.seller_profile_products_sections.on_profile)
                                                .props(request:, pundit_user:, seller_custom_domain_url:, editing: false, include_default_products_section: true, omit_product: product)
      rescue Faraday::TimeoutError
        # The product can be bought without the rest of the store.
        return props
      end
      props[:sections] = catalog_props[:sections]
      props[:sections].each do |section|
        # The virtual catalog needs a label on product pages: with no heading it reads as
        # stray cards below the product rather than the rest of the store. Saved sections
        # keep the seller's own header choice, including a hidden one.
        section[:header] = "More from #{user.name_or_username}" if section[:id] == ProfileSectionsPresenter::DEFAULT_PRODUCTS_SECTION_ID
      end
      props[:main_section_index] = 0
    end
    props
  end

  # Buyers landing on a shared product link see the rest of the catalog below the product
  # (gumroad-private#2196) unless the seller curated per-page sections or turned the storefront
  # rendering off. Discover product pages keep their own recommendation context, and the
  # seller's own view keeps the empty, editing-shaped payload for the section editor.
  def show_storefront_catalog?(rendered_sections:, layout: nil)
    user.product_page_storefront_enabled? &&
      layout != Product::Layout::DISCOVER &&
      rendered_sections.empty? &&
      pundit_user&.seller != user
  end

  def collaborator_editing?
    pundit_user.present? && pundit_user.seller != user
  end

  def covers
    {
      covers: product.display_asset_previews.as_json,
      main_cover_id: product.main_preview&.guid
    }
  end

  def existing_files
    scope = user.alive_product_files_preferred_for_product(product)
    # The picker offers the seller their whole library; a collaborator's access is to this
    # product only, so their list stops at its files.
    scope = scope.where(link: product) if collaborator_editing?
    scope
        .limit(existing_product_files_limit)
        .order(id: :desc)
        .includes(:alive_subtitle_files, :product_build, thumbnail_attachment: :blob).map { _1.as_json(existing_product_file: true) }
  end

  def edit_props
    refund_policy = product.find_or_initialize_product_refund_policy
    # `.on_profile` excludes the per-product SellerProfileProductsSection rows
    # ProductDuplicatorService provisions for each duplicate's own page (they carry
    # product_id, not nil) — without it every duplicate adds another toggle to this
    # picker instead of the seller's real profile sections (gp#1935).
    profile_sections = product.user.seller_profile_products_sections.on_profile
    collaborator = product.collaborator_for_display
    cancellation_discount = product.cancellation_discount_offer_code
    default_offer_code = product.default_offer_code
    {
      product: {
        name: product.name,
        # The snapshot this editor session is being built from
        # (gumroad-private#1379). The client echoes it back on save, and the
        # server refuses to act on a DELETION whose token no longer matches the
        # product's current state — which is what stops a tab left open for an
        # hour, or a second tab, from removing rows it never knew about.
        #
        # Only deletions are gated on it. Ordinary edits from a stale tab still
        # save, because rejecting those is what made an earlier attempt at this
        # (product-wide optimistic concurrency) block legitimate work.
        editor_revision: Product::EditorRevision.current(product),
        # Which integrations were connected when this editing session loaded.
        #
        # The editor's live `integrations` prop is current state, so "off" there
        # cannot distinguish "the seller just unchecked this" from "it was never
        # on". Under the save contract that difference decides whether we ask
        # the server to disconnect an integration, and disconnecting is
        # irreversible — so the baseline is issued by the server with the rest
        # of the snapshot rather than reconstructed on the client.
        loaded_integrations: Integration::ALL_NAMES.index_with { |name| product.find_integration_by_name(name).present? },
        custom_permalink: product.custom_permalink,
        description: product.description || "",
        price_cents: product.price_cents,
        customizable_price: !!product.customizable_price,
        suggested_price_cents: product.suggested_price_cents,
        **ProductPresenter::InstallmentPlanProps.new(product:).props,
        custom_button_text_option: product.custom_button_text_option.presence,
        custom_summary: product.custom_summary,
        custom_html: product.custom_html,
        custom_view_content_button_text: product.custom_view_content_button_text,
        custom_view_content_button_text_max_length: Product::Validations::MAX_VIEW_CONTENT_BUTTON_TEXT_LENGTH,
        custom_receipt_text: product.custom_receipt_text,
        custom_receipt_text_max_length: Product::Validations::MAX_CUSTOM_RECEIPT_TEXT_LENGTH,
        receipt_upsell: receipt_upsell_props,
        custom_failed_payment_text: product.custom_failed_payment_text,
        custom_failed_payment_text_max_length: Product::Validations::MAX_CUSTOM_FAILED_PAYMENT_TEXT_LENGTH,
        custom_attributes: product.custom_attributes,
        taxonomy_attribute_values: product.seller_taxonomy_attribute_values,
        inferred_taxonomy_attribute_values: product.inferred_taxonomy_attribute_values,
        file_attributes: product.file_info_for_product_page.map { { name: _1.to_s, value: _2 } },
        max_purchase_count: product.max_purchase_count,
        quantity_enabled: product.quantity_enabled,
        can_enable_quantity: product.can_enable_quantity?,
        should_show_sales_count: product.should_show_sales_count,
        hide_sold_out_variants: product.hide_sold_out_variants?,
        # The editor offers and saves a layout only when it gets this key.
        **(product.layouts_enabled? ? { product_layout: product.product_layout } : {}),
        waitlist_enabled: product.waitlist_enabled?,
        is_epublication: product.is_epublication?,
        exclude_from_search: product.exclude_from_search?,
        product_refund_policy_enabled: product.product_refund_policy_enabled?,
        refund_policy: {
          allowed_refund_periods_in_days: RefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS.keys.map do
            {
              key: _1,
              value: RefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS[_1]
            }
          end,
          max_refund_period_in_days: refund_policy.max_refund_period_in_days,
          fine_print: refund_policy.fine_print,
          fine_print_enabled: refund_policy.fine_print.present?,
          refund_approval_required: refund_policy.refund_approval_required?,
          title: refund_policy.title,
        },
        covers: product.display_asset_previews.as_json,
        is_published: !product.draft && product.alive?,
        first_published_at: product.first_published_at&.iso8601,
        **PublishSchedulePresenter.editor_props(product),
        require_shipping: product.require_shipping?,
        integrations: Integration::ALL_NAMES.index_with { |name| @product.find_integration_by_name(name).as_json },
        variants: product.alive_variants.in_order.includes(:variant_category, :alive_rich_contents).map do |variant|
          # A SKU-backed product keeps each option's purchase cap on its SKU row, which is
          # where the storefront and the purchase validators read it, and this presenter
          # walks the Variant rows instead — so the drawer showed "∞" for a colour that was
          # in fact limited. Serve the SKU's number here so the editor shows the limit that
          # is really in force, and hands it back on save (Product::SkuCapCarryOver explains
          # why the save itself must not lose it). Left off combination SKUs: their cap
          # limits the combination, not this member.
          sku_cap = sku_caps_by_variant_id[variant.id]
          props = {
            id: variant.external_id,
            name: variant.name || "",
            description: variant.description || "",
            # The variant's snapshot timestamp. The editor echoes it back with
            # each save so the server can reject writes built from a stale
            # snapshot (see Product::StaleContentWriteGuard). For a membership
            # tier this is the newest of the tier row and its price rows, since
            # tier prices live in a separate table — the guard compares against
            # the same value.
            updated_at: Product::StaleContentWriteGuard.snapshot_at(variant),
            max_purchase_count: sku_cap ? sku_cap.max_purchase_count : variant.max_purchase_count,
            integrations: Integration::ALL_NAMES.index_with { |name| variant.find_integration_by_name(name).present? },
            # The version-scoped baseline. Same value as `integrations` on load,
            # but the two diverge as soon as the seller touches a switch: the
            # live prop follows the UI while this stays on the last committed
            # state, which is what makes "was on, now off" a removal the seller
            # actually asked for rather than an inference from the payload.
            loaded_integrations: Integration::ALL_NAMES.index_with { |name| variant.find_integration_by_name(name).present? },
            rich_content: variant.rich_content_json,
            # Whether the variant has files attached directly (legacy products
            # predating embedded rich-content files). The editor's save-time
            # deletion summary uses this to treat file-only variants as
            # content-bearing, matching the server-side deletion guard.
            has_files: variant.has_files?,
            sales_count_for_inventory: inventory_sold_count(variant, sku_cap),
            active_subscribers_count: variant.active_subscribers_count,
          }
          props[:duration_in_minutes] = variant.duration_in_minutes if product.native_type == Link::NATIVE_TYPE_CALL
          props[:is_printed_edition] = variant.is_printed_edition? if BaseVariant.printed_editions_allowed?(product)
          if product.native_type == Link::NATIVE_TYPE_MEMBERSHIP
            props.merge!(
              customizable_price: !!variant.customizable_price,
              recurrence_price_values: variant.recurrence_price_values(for_edit: true),
              apply_price_changes_to_existing_memberships: variant.apply_price_changes_to_existing_memberships?,
              subscription_price_change_effective_date: variant.subscription_price_change_effective_date,
              subscription_price_change_message: variant.subscription_price_change_message,
            )
            # Absent unless the seller may write it; the editor only sends back what it was served.
            props[:closed_to_new_purchases] = variant.closed_to_new_purchases? if variant.can_close_to_new_buyers?
          else
            props[:price_difference_cents] = variant.price_difference_cents
          end
          props
        end,
        availabilities: product.native_type == Link::NATIVE_TYPE_CALL ?
          product.call_availabilities.map do |availability|
            {
              id: availability.external_id,
              start_time: availability.start_time.iso8601,
              end_time: availability.end_time.iso8601,
            }
          end : [],
        **(product.native_type == Link::NATIVE_TYPE_CALL ? {
          weekly_availability_rules: product.call_availability_rules.map do |rule|
            { day_of_week: rule.day_of_week, start_time: rule.start_time, end_time: rule.end_time }
          end,
          closed_weekly_dates: product.call_availability_exceptions.map { _1.date.iso8601 },
        } : {}),
        shipping_destinations: product.shipping_destinations.alive.map do |shipping_destination|
          {
            country_code: shipping_destination.country_code,
            one_item_rate_cents: shipping_destination.one_item_rate_cents,
            multiple_items_rate_cents: shipping_destination.multiple_items_rate_cents,
          }
        end,
        shipping_excluded_country_codes: product.shipping_excluded_country_codes,
        section_ids: profile_sections.filter_map { |section| section.external_id if section.shown_products.include?(product.id) },
        taxonomy_id: product.taxonomy_id&.to_s,
        tags: product.tags.pluck(:name),
        display_product_reviews: product.display_product_reviews,
        is_adult: product.is_adult,
        discover_fee_per_thousand: product.discover_fee_per_thousand,
        custom_domain: product.custom_domain&.domain || "",
        free_trial_enabled: product.free_trial_enabled,
        free_trial_duration_amount: product.free_trial_duration_amount,
        free_trial_duration_unit: product.free_trial_duration_unit,
        should_include_last_post: product.should_include_last_post,
        should_show_all_posts: product.should_show_all_posts,
        block_access_after_membership_cancellation: product.block_access_after_membership_cancellation,
        duration_in_months: product.duration_in_months,
        **(Feature.active?(:membership_length_choice, product.user) ? {
          membership_length_choice_enabled: product.membership_length_choice_enabled,
          membership_renews_by_default: product.membership_renews_by_default,
        } : {}),
        **(Feature.active?(:license_device_limit, product.user) ? { license_device_limit: product.license_device_limit } : {}),
        subscription_duration: product.subscription_duration,
        collaborating_user: collaborator.present? ? UserPresenter.new(user: collaborator).author_byline_props : nil,
        rich_content: product.rich_content_json,
        files: files_data(product),
        # Served as false in the recoverable hidden-content state (flag on,
        # product level blank, variant pages real — the July 21, 2026 incident
        # shape) so the editor loads the real per-version pages instead of the
        # blank product level; the next save then persists the flag as off,
        # resolving the inconsistency for good.
        has_same_rich_content_for_all_variants: @product.has_same_rich_content_for_all_variants? && !@product.recoverable_hidden_variant_rich_content?,
        is_multiseat_license:,
        call_limitation_info: product.native_type == Link::NATIVE_TYPE_CALL && product.call_limitation_info.present? ?
          {
            minimum_notice_in_minutes: product.call_limitation_info.minimum_notice_in_minutes,
            maximum_calls_per_day: product.call_limitation_info.maximum_calls_per_day,
          } : nil,
        native_type: product.native_type,
        cancellation_discount: cancellation_discount.present? ? {
          discount:
            cancellation_discount.is_cents? ?
            { type: "fixed", cents: cancellation_discount.amount_cents } :
            { type: "percent", percents: cancellation_discount.amount_percentage },
          duration_in_billing_cycles: cancellation_discount.duration_in_billing_cycles,
        } : nil,
        default_offer_code_id: default_offer_code&.external_id,
        default_offer_code: default_offer_code ? {
          id: default_offer_code.external_id,
          code: default_offer_code.code,
          name: default_offer_code.name.presence || "",
          discount: default_offer_code.configured_discount_for_display,
        } : nil,
        public_files: product.alive_public_files.attached.map { PublicFilePresenter.new(public_file: _1).props },
        community_chat_enabled: product.community_chat_enabled?,
      },
      id: product.external_id,
      unique_permalink: product.unique_permalink,
      thumbnail: product.thumbnail&.alive&.as_json,
      refund_policies: product.user
        .product_refund_policies
        .for_visible_and_not_archived_products
        .where.not(product_id: product.id)
        .order(updated_at: :desc)
        .select("refund_policies.*", "links.name")
        .as_json,
      currency_type: product.price_currency_type,
      is_tiered_membership: product.is_tiered_membership,
      can_close_membership_tiers: product.is_tiered_membership && Feature.active?(BaseVariant::CLOSE_TO_NEW_BUYERS_FEATURE, product.user),
      can_set_printed_editions: BaseVariant.printed_editions_allowed?(product) && (product.sells_printed_editions? || product.user.can_create_physical_products?),
      can_print_with_lulu: Lulu.enabled_for?(product),
      is_listed_on_discover: product.recommendable?,
      # The gates behind is_listed_on_discover, so the Share tab can name the one the seller is
      # failing instead of only saying "not listed" (gumroad-private#5132).
      discover_reasons: product.recommendable_reasons,
      # `compliance` alone cannot tell a never-reviewed account from one whose review is open:
      # `compliant?` is false for both, so the checklist told a seller whose review had not
      # started that it was "still under risk review" (gumroad-private#5705). A review is open
      # exactly when the account is on probation or flagged, the same test
      # SettingsPresenter#account_status_details uses. `risk_review_reason` is the category the
      # seller already reads on the payments page, so both surfaces say the same thing.
      user_under_review: product.user.on_probation? || product.user.flagged?,
      risk_review_reason: product.user.risk_review_reason,
      is_physical: product.is_physical,
      profile_sections: profile_sections.map do |section|
        {
          id: section.external_id,
          header: section.header || "",
          product_names: section.product_names,
          default: section.add_new_products,
        }
      end,
      taxonomies: Discover::TaxonomyPresenter.new.taxonomies_for_category_picker,
      taxonomy_attributes: TaxonomyAttribute.active_ordered.map do |attribute|
        {
          taxonomy_id: attribute.taxonomy_id.to_s,
          name: attribute.name,
          label: attribute.label,
          value_type: attribute.value_type,
          values: attribute.normalized_options,
        }
      end,
      earliest_membership_price_change_date: BaseVariant::MINIMUM_DAYS_TIL_EXISTING_MEMBERSHIP_PRICE_CHANGE.days.from_now.in_time_zone(product.user.timezone).iso8601,
      custom_domain_verification_status:,
      sales_count_for_inventory: product.max_purchase_count? ? product.sales_count_for_inventory : 0,
      successful_sales_count: product.successful_sales_count,
      ratings: product.rating_stats,
      seller: UserPresenter.new(user:).author_byline_props,
      # Upload keys must be namespaced by `current_seller` (what the S3 signature endpoint checks),
      # which for a collaborator is their own account, not the owner in the byline above.
      current_seller_external_id: (pundit_user&.seller || product.user).external_id,
      existing_files:,
      s3_url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}",
      aws_key: AWS_ACCESS_KEY,
      available_countries: ShippingDestination::Destinations.shipping_countries.map { { code: _1[0], name: _1[1] } },
      google_client_id: GlobalConfig.get("GOOGLE_CLIENT_ID"),
      seller_refund_policy_enabled: product.user.account_level_refund_policy_enabled?,
      seller_refund_policy: {
        title: product.user.refund_policy.title,
        fine_print: product.user.refund_policy.fine_print,
      },
      cancellation_discounts_enabled: Feature.active?(:cancellation_discounts, product.user),
      # The sender line receipt emails actually go out with (CustomerMailer#receipt builds the
      # same name + noreply@customers address), so the Receipt tab's email-style preview
      # chrome can show an honest From value.
      receipt_email_from: from_address_with_name(product.user.name, "noreply@#{CUSTOMERS_MAIL_DOMAIN}"),
      price_checker_enabled: Feature.active?(:price_checker, product.user),
      **(Feature.active?(:membership_length_choice, product.user) ? { membership_length_choice_available: true } : {}),
      **(Feature.active?(:license_device_limit) ? { license_device_limit_help_available: true } : {}),
      **(product.user.hides_wishlist_button? ? { hide_wishlist_button: true } : {}),
      **(Feature.active?(:pdf_reader_controls, product.user) ? { pdf_reader_controls_enabled: true } : {}),
      **(Feature.active?(:description_image_gallery, product.user) ? { description_image_gallery_enabled: true } : {}),
      **(Feature.active?(:media_embed_display_settings, product.user) ? { media_embed_display_settings_enabled: true } : {}),
      web_build_player_enabled: product.build_player_enabled?,
      has_web_builds: product.build_player_enabled? && product.product_builds.exists?,
      custom_html_pages_enabled: Feature.active?(:custom_html_pages, product.user),
      auto_marketing_enabled: Marketing::Eligibility.enabled_for?(product.user),
      # A collaborator edits the product but cannot email the owner's audience.
      waitlist: pundit_user&.seller == product.user ? WaitlistLaunchEmail.new(product:).props : nil,
      # Hostnames the landing-page preview will follow a "navigate here" request
      # to. Same list the public wrapper enforces (User#custom_html_store_hostnames),
      # so seller HTML previewed in the editor can't open an arbitrary site.
      custom_html_store_hostnames: product.user.custom_html_store_hostnames,
      # Mirrors the values the sandbox bridge is served
      # (RendersCustomHtmlPages#custom_html_navigation_allowlist_js) so the preview
      # admits exactly what the public wrapper admits.
      custom_html_global_nav_hosts: VALID_REQUEST_HOSTS,
      custom_html_global_nav_paths: RendersCustomHtmlPages::GLOBAL_NAV_PATHS,
      dropbox_api_key: DROPBOX_PICKER_API_KEY,
      ai_generated:,
      custom_attribute_name_suggestions: custom_attribute_name_suggestions,
    }
  end

  def admin_info
    {
      custom_summary: product.custom_summary.presence,
      file_info_attributes: product.file_info_for_product_page.map do |k, v|
        { name: k.to_s, value: v }
      end,
      custom_attributes: product.custom_attributes.filter_map do |attr|
        { name: attr["name"], value: attr["value"] } if attr["name"].present? || attr["value"].present?
      end,
      preorder: product.is_in_preorder_state ? { release_date_fmt: displayable_release_at_date_and_time(product.preorder_link.release_at, product.user.timezone) } : nil,
      has_stream_only_files: product.has_stream_only_files?,
      should_show_sales_count: product.should_show_sales_count,
      sales_count: product.should_show_sales_count ? product.successful_sales_count : 0,
      is_recurring_billing: product.is_recurring_billing,
      price_cents: product.price_cents,
    }
  end

  private
    def receipt_upsell_props
      options = Link.where(user_id: product.user_id).alive.where.not(id: product.id).where(draft: false)
                    .order(:name).limit(200).map { |p| { id: p.external_id, name: p.name } }
      {
        enabled: Feature.active?(:receipt_upsell, product.user),
        product_id: product.receipt_upsell_product_id.presence,
        text: product.receipt_upsell_text,
        text_max_length: Product::Validations::MAX_RECEIPT_UPSELL_TEXT_LENGTH,
        options:,
      }
    end

    def custom_attribute_name_suggestions
      recent_products = Link.where(user_id: product.user_id)
                            .where.not(id: product.id)
                            .order(updated_at: :desc)
                            .limit(CUSTOM_ATTRIBUTE_NAME_SUGGESTION_PRODUCT_LIMIT)
                            .select(:json_data)

      # `name` is TEXT rather than VARCHAR: nothing caps the length of a detail name the editor
      # stores, and a name wider than the column comes back NULL from JSON_TABLE (it is not
      # truncated), which would silently drop a name the seller does use on their other products.
      Link.from("(#{recent_products.to_sql}) AS suggestion_products")
          .joins(<<~SQL.squish)
            JOIN JSON_TABLE(
              suggestion_products.json_data,
              '$.custom_attributes[*]' COLUMNS (name TEXT PATH '$.name')
            ) AS detail_names ON TRUE
          SQL
          .where("detail_names.name IS NOT NULL")
          .distinct
          # Order before the limit: the cap would otherwise pick an arbitrary 20 of the seller's
          # names and the list could change between two loads of the same editor.
          .order("detail_names.name ASC")
          .limit(MAX_CUSTOM_ATTRIBUTE_NAME_SUGGESTIONS)
          .pluck("detail_names.name")
          .filter_map { _1.to_s.strip.presence }
          .uniq
    end

    # An unset key means "no limit", which the picker relies on; only a stalled read gets the cap,
    # so a Redis blip cannot uncap the list.
    def existing_product_files_limit
      $redis.get(RedisKey.product_presenter_existing_product_files_limit)
    rescue *REDIS_TRANSPORT_ERRORS
      DEFAULT_EXISTING_PRODUCT_FILES_LIMIT
    end

    def default_sku
      skus_enabled && skus.alive.not_is_default_sku.empty? ? skus.is_default_sku.first : nil
    end

    # Empty unless this is a SKU-backed product (see Product::SkuCapCarryOver).
    def sku_caps_by_variant_id
      @_sku_caps_by_variant_id ||= Product::SkuCapCarryOver.pairs_by_variant_id(product)
    end

    # The sold count the editor shows beside a cap comes from the row that holds the cap: the
    # Sku's while that is what is in force, the Variant's own once it is not.
    def inventory_sold_count(variant, sku_cap)
      return sku_cap.sales_count_for_inventory if sku_cap && variant.max_purchase_count.nil?

      variant.max_purchase_count? ? variant.sales_count_for_inventory : 0
    end

    def collaborating_user
      return @_collaborating_user if defined?(@_collaborating_user)

      collaborator = product.collaborator_for_display
      @_collaborating_user = collaborator.present? ? UserPresenter.new(user: collaborator).author_byline_props : nil
    end

    def rich_content_pages
      variants = @product.alive_variants.includes(:alive_rich_contents, variant_category: { link: :user })

      if refer_to_product_level_rich_content?(has_variants: variants.size > 0)
        product.rich_content_json
      else
        variants.flat_map(&:rich_content_json)
      end
    end

    def refer_to_product_level_rich_content?(has_variants:)
      # The shared-content flag doesn't count when the product level is blank
      # and the real pages live on the variants (the recoverable hidden-content
      # state) — the variant pages are the ones worth showing.
      product.is_physical? || !has_variants || (product.has_same_rich_content_for_all_variants? && !product.recoverable_hidden_variant_rich_content?)
    end

    def custom_domain_verification_status
      custom_domain = @product.custom_domain
      return if custom_domain.blank?

      domain = custom_domain.domain
      if custom_domain.verified?
        {
          success: true,
          message: "#{domain} domain is correctly configured!",
        }
      else
        {
          success: false,
          message: "Domain verification failed. Please make sure you have correctly configured the DNS record for #{domain}.",
        }
      end
    end
end
