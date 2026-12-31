# frozen_string_literal: true

class BundlePresenter
  include Rails.application.routes.url_helpers
  include MailerHelper

  attr_reader :bundle

  def initialize(bundle:)
    @bundle = bundle
  end

  def edit_product_props
    shared_props.merge(
      currency_type: bundle.price_currency_type,
      thumbnail: bundle.thumbnail&.alive&.as_json,
      sales_count_for_inventory: bundle.sales_count_for_inventory,
      ratings: bundle.rating_stats,
      refund_policies: bundle.user
        .product_refund_policies
        .for_visible_and_not_archived_products
        .where.not(product_id: bundle.id)
        .order(updated_at: :desc)
        .select("refund_policies.*", "links.name")
        .as_json,
      seller_refund_policy_enabled: bundle.user.account_level_refund_policy_enabled?,
      **(bundle.user.hides_wishlist_button? ? { hide_wishlist_button: true } : {}),
      seller_refund_policy: {
        title: bundle.user.refund_policy.title,
        fine_print: bundle.user.refund_policy.fine_print,
      },
      **(Feature.active?(:description_image_gallery, bundle.user) ? { description_image_gallery_enabled: true } : {}),
    )
  end

  def edit_content_props(pundit_user: nil)
    # The stored flag can predate the first purchase the update can reach, so check for one here too.
    has_bundle_purchases = bundle.has_outdated_purchases? && bundle.updatable_bundle_purchases.exists?
    has_pre_bundle_purchases = bundle.is_bundle? && bundle.pre_bundle_purchases.exists?
    skipped_purchases = Bundle::SkippedPurchases.new(bundle)
    shared_props.merge(
      products_count: bundle.user.products.alive.not_archived.not_is_recurring_billing.not_is_bundle.not_call.count,
      has_outdated_purchases: has_bundle_purchases || has_pre_bundle_purchases,
      has_bundle_purchases:,
      has_pre_bundle_purchases:,
      # Lazy so the page's product search doesn't recompute it. Inertia runs this in the controller, hence the local.
      skipped_buyers: -> { skipped_purchases.props(pundit_user:) if has_pre_bundle_purchases },
      # This tab edits the bundle's own page only when it gets these keys.
      **(Feature.active?(:bundle_pages, bundle.user) ? bundle_page_props(pundit_user) : {}),
    )
  end

  def edit_share_props
    # See ProductPresenter#edit_props for why this must exclude per-product sections (gp#1935).
    profile_sections = bundle.user.seller_profile_products_sections.on_profile
    shared_props.merge(
      taxonomies: Discover::TaxonomyPresenter.new.taxonomies_for_category_picker,
      profile_sections: profile_sections.map do |section|
        {
          id: section.external_id,
          header: section.header || "",
          product_names: section.product_names,
          default: section.add_new_products,
        }
      end,
      currency_type: bundle.price_currency_type,
      sales_count_for_inventory: bundle.sales_count_for_inventory,
      ratings: bundle.rating_stats,
      seller_refund_policy_enabled: bundle.user.account_level_refund_policy_enabled?,
      **(bundle.user.hides_wishlist_button? ? { hide_wishlist_button: true } : {}),
      seller_refund_policy: {
        title: bundle.user.refund_policy.title,
        fine_print: bundle.user.refund_policy.fine_print,
      },
      # The bundle Share tab has no inline HTML editor — the panel only reports whether a landing
      # page is live and offers Remove — so the HTML itself never leaves the server.
      custom_html_pages_enabled: Feature.active?(:custom_html_pages, bundle.user),
      has_custom_landing_page: bundle.custom_html.present?,
    )
  end

  def edit_receipt_props
    shared_props.merge(
      combined_receipt_enabled: !!bundle.combined_receipt_enabled,
      custom_view_content_button_text: bundle.custom_view_content_button_text,
      custom_view_content_button_text_max_length: Product::Validations::MAX_VIEW_CONTENT_BUTTON_TEXT_LENGTH,
      custom_receipt_text: bundle.custom_receipt_text,
      custom_receipt_text_max_length: Product::Validations::MAX_CUSTOM_RECEIPT_TEXT_LENGTH,
      receipt_email_from: from_address_with_name(bundle.user.name, "noreply@#{CUSTOMERS_MAIL_DOMAIN}"),
    )
  end

  def self.bundle_product(product:, quantity: 1, selected_variant_id: nil)
    variants = product.variants_or_skus
    ProductPresenter.card_for_web(product:).merge(
      {
        is_quantity_enabled: product.quantity_enabled,
        quantity:,
        price_cents: product.price_cents,
        created_at: product.created_at.iso8601,
        variants: variants.present? ? {
          selected_id: selected_variant_id || BundleProduct.default_variant(variants).external_id,
          list: variants.map do |variant|
            {
              id: variant.external_id,
              name: variant.name,
              description: variant.description || "",
              price_difference: variant.price_difference_cents || 0,
              **(variant.ships_as_printed_edition? ? { is_printed_edition: true } : {}),
            }
          end
        } : nil,
      }
    )
  end

  def self.file_props(file)
    {
      id: file.external_id,
      name: file.name_displayable,
      filetype: file.filetype,
      size: file.size_displayable,
    }
  end

  private
    # A custom HTML page replaces the product page, so a layout would change nothing.
    def custom_page_active?
      Feature.active?(:custom_html_pages, bundle.user) && bundle.custom_html.present?
    end

    def refund_policy
      @refund_policy ||= bundle.find_or_initialize_product_refund_policy
    end

    def refund_policy_props
      {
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
      }
    end

    def bundle_page_props(pundit_user)
      page_text = Bundle::PageText.new(bundle)
      {
        file_uploads: {
          aws_access_key_id: AWS_ACCESS_KEY,
          s3_url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}",
          # A collaborator's uploads go to their own folder, not the bundle owner's.
          user_id: (pundit_user&.seller || bundle.user).external_id,
        },
        # Until a product's first save here makes it a bundle, this is still its own content page. The seller can't
        # remove the text yet, but the preview shows it, because the bundle's page will.
        page_text: (page_text.document if bundle.is_bundle?),
        page_preview: page_text.pages_in_order,
        can_email_buyers: can_email_buyers?(pundit_user),
      }
    end

    # A collaborator edits the bundle from their own account, which can't email the owner's buyers.
    def can_email_buyers?(pundit_user)
      pundit_user.present? && pundit_user.seller == bundle.user &&
        Pundit.policy!(pundit_user, [Installment]).create? && bundle.purchases_with_content_access.exists?
    end

    def shared_props
      collaborator = bundle.collaborator_for_display
      default_offer_code = bundle.default_offer_code
      {
        bundle: {
          name: bundle.name,
          description: bundle.description || "",
          custom_permalink: bundle.custom_permalink,
          price_cents: bundle.price_cents,
          customizable_price: !!bundle.customizable_price,
          suggested_price_cents: bundle.suggested_price_cents,
          **ProductPresenter::InstallmentPlanProps.new(product: bundle).props,
          custom_button_text_option: bundle.custom_button_text_option,
          custom_summary: bundle.custom_summary,
          custom_attributes: bundle.custom_attributes,
          max_purchase_count: bundle.max_purchase_count,
          quantity_enabled: bundle.quantity_enabled,
          should_show_sales_count: bundle.should_show_sales_count,
          # The editor offers and saves a layout only when it gets this key.
          **(bundle.layouts_enabled? && !custom_page_active? ? { product_layout: bundle.product_layout } : {}),
          is_epublication: bundle.is_epublication?,
          product_refund_policy_enabled: bundle.product_refund_policy_enabled?,
          refund_policy: refund_policy_props,
          covers: bundle.display_asset_previews.as_json,
          taxonomy_id: bundle.taxonomy_id&.to_s,
          tags: bundle.tags.pluck(:name),
          display_product_reviews: bundle.display_product_reviews,
          hide_bundle_product_reviews: bundle.hide_bundle_product_reviews?,
          exclude_from_search: bundle.exclude_from_search?,
          is_adult: bundle.is_adult,
          discover_fee_per_thousand: bundle.discover_fee_per_thousand,
          section_ids: bundle.user.seller_profile_products_sections.on_profile.filter_map { |section| section.external_id if section.shown_products.include?(bundle.id) },
          is_published: !bundle.draft && bundle.alive?,
          **PublishSchedulePresenter.editor_props(bundle),
          products: bundle.bundle_products.alive.in_order.includes(:variant, product: ProductPresenter::ASSOCIATIONS_FOR_CARD).map { self.class.bundle_product(product: _1.product, quantity: _1.quantity, selected_variant_id: _1.variant&.external_id) },
          collaborating_user: collaborator.present? ? UserPresenter.new(user: collaborator).author_byline_props : nil,
          public_files: bundle.alive_public_files.attached.map { PublicFilePresenter.new(public_file: _1).props },
          # A converted bundle keeps files of its own; its members' files are separate.
          retained_files: bundle.alive_product_files.map { self.class.file_props(_1) },
          default_offer_code: default_offer_code ? {
            id: default_offer_code.external_id,
            code: default_offer_code.code,
            name: default_offer_code.name.presence || "",
            discount: default_offer_code.configured_discount_for_display,
          } : nil,
        },
        id: bundle.external_id,
        unique_permalink: bundle.unique_permalink,
        is_bundle: bundle.is_bundle?,
      }.tap do |props|
        # Keeps the editor preview the same as the public bundle page.
        props[:bundle][:hide_bundle_item_strikethrough] = true if Feature.active?(:hide_bundle_item_strikethrough, bundle.user)
        # The editor offers the Receipt tab only when it gets this key.
        props[:bundle][:receipt_tab_enabled] = true if Feature.active?(:bundle_combined_receipt, bundle.user)
        # With this key the Content tab shows the bundle's own files, and the Product tab doesn't.
        props[:bundle][:page_enabled] = true if Feature.active?(:bundle_pages, bundle.user)
      end
    end
end
