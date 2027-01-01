# frozen_string_literal: true

# Products section
class LinkPolicy < ApplicationPolicy
  def index?
    user.role_accountant_for?(seller) ||
    user.role_admin_for?(seller) ||
    user.role_marketing_for?(seller) ||
    user.role_support_for?(seller)
  end

  def new?
    user.role_admin_for?(seller) ||
    user.role_marketing_for?(seller)
  end

  def create?
    new?
  end

  def edit?
    return true if user.is_team_member?

    update?
  end

  def show?
    new?
  end

  def update?
    # The record's owner needs no role lookup: `role_owner_for?` below answers for them anyway, and
    # the collaborator check ahead of it is a links/affiliates query per row (a mobile product page
    # of 20 paid 20 of them, all false). Both cheap conditions first, in that order.
    return true if record.user == user && user.role_owner_for?(seller)
    return true if user.collaborator_for?(record)
    return false if record.user != seller

    user.role_admin_for?(seller) ||
    user.role_marketing_for?(seller)
  end

  def unpublish?
    new?
  end

  def publish?
    new?
  end

  def destroy?
    new?
  end

  def release_preorder?
    new?
  end

  def update_sections?
    update?
  end

  def disable_downloads_for_all_files?
    update?
  end

  def stamp_all_pdfs?
    update?
  end

  def add_file?
    update?
  end

  def remove_file?
    update?
  end

  def remove_text?
    update?
  end

  def update_purchases_content?
    update?
  end

  def product_permitted_attributes
    attributes = [
      :name,
      :custom_html,
      :description,
      :custom_permalink,
      :price_currency_type,
      :price_cents,
      :customizable_price,
      :suggested_price_cents,
      :max_purchase_count,
      :quantity_enabled,
      :should_show_sales_count,
      :hide_sold_out_variants,
      :product_layout,
      :waitlist_enabled,
      :exclude_from_search,
      :custom_button_text_option,
      :custom_summary,
      :custom_view_content_button_text,
      :custom_receipt_text,
      :receipt_upsell_product_id,
      :receipt_upsell_text,
      :custom_failed_payment_text,
      :is_epublication,
      :display_product_reviews,
      :is_adult,
      :discover_fee_per_thousand,
      :taxonomy_id,
      :product_refund_policy_enabled,
      :seller_refund_policy_enabled,
      :custom_domain,
      :free_trial_enabled,
      :free_trial_duration_amount,
      :free_trial_duration_unit,
      :should_include_last_post,
      :should_show_all_posts,
      :block_access_after_membership_cancellation,
      :duration_in_months,
      :membership_length_choice_enabled,
      :membership_renews_by_default,
      :subscription_duration,
      :has_same_rich_content_for_all_variants,
      # Request protocol marker only; LinksController excludes it before
      # assigning product attributes.
      :rich_content_provenance_version,
      :require_shipping,
      :is_multiseat_license,
      :license_device_limit,
      :community_chat_enabled,
      :default_offer_code_id,
      refund_policy: [
        :max_refund_period_in_days,
        :title,
        :fine_print,
        :refund_approval_required
      ],
      covers: [],
      custom_attributes: [
        :name,
        :value
      ],
      taxonomy_attribute_values: {},
      file_attributes: [
        :name,
        :value
      ],
      integrations: Integration::ALL_NAMES.index_with do |name|
        integration_class = Integration.class_for(name)
        [*integration_class.connection_settings, { integration_details: integration_class::INTEGRATION_DETAILS }]
      end,
      variants: [
        :id,
        # The editor's own id for a variant created in the current session
        # (submitted alongside id: null). The save response maps it to the
        # canonical server id so the next save updates the created variant
        # instead of re-creating it.
        :client_id,
        # The variant's snapshot timestamp as served to the editor, echoed
        # back so the stale-write guard can reject a save built from an
        # outdated snapshot (see Product::StaleContentWriteGuard). Never
        # written to the record.
        :updated_at,
        :name,
        :description,
        :price_difference_cents,
        :max_purchase_count,
        :price_difference_cents,
        :duration_in_minutes,
        :customizable_price,
        :apply_price_changes_to_existing_memberships,
        :closed_to_new_purchases,
        :is_printed_edition,
        :subscription_price_change_effective_date,
        :subscription_price_change_message,
        recurrence_price_values: BasePrice::Recurrence::PERMITTED_PARAMS,
        rich_content:,
        integrations: Integration::ALL_NAMES,
      ],
      availabilities: [
        :id,
        :start_time,
        :end_time,
      ],
      weekly_availability_rules: [:day_of_week, :start_time, :end_time],
      closed_weekly_dates: [],
      shipping_destinations: [
        :country_code,
        :one_item_rate_cents,
        :multiple_items_rate_cents,
      ],
      shipping_excluded_country_codes: [],
      section_ids: [],
      tags: [],
      rich_content:,
      confirmed_removed_variant_ids: [],
      confirmed_removed_rich_content_ids: [],
      # External ids of version-level pages the seller chose to KEEP in the
      # hidden-content conflict dialog ("Keep version content"). They are
      # hidden from the editor by the shared-content flag, so they can't
      # appear in the payload — this list tells the server their absence is
      # not a deletion.
      preserved_rich_content_ids: [],
      files: [:id, :display_name, :description, :folder_id, :size, :position, :url, :isbn,
              :extension, :stream_only, :pdf_stamp_enabled, :hide_kindle_and_read_buttons, :modified,
              :copy_word_limit, :print_limit,
              :file_size, subtitle_files: [:url, :language], thumbnail: [:signed_id]],
      call_limitation_info: [:minimum_notice_in_minutes, :maximum_calls_per_day],
      public_files: [:id, :name, status: [:type]],
      cancellation_discount: [
        { discount: [:type, :cents, :percents] },
        :duration_in_billing_cycles
      ],
      installment_plan: [
        :number_of_installments,
      ]
    ]

    attributes
  end

  def bundle_permitted_attributes
    [
      :name,
      :description,
      :custom_permalink,
      :price_cents,
      :customizable_price,
      :suggested_price_cents,
      :max_purchase_count,
      :quantity_enabled,
      :should_show_sales_count,
      :taxonomy_id,
      :display_product_reviews,
      :is_adult,
      :discover_fee_per_thousand,
      :custom_button_text_option,
      :custom_summary,
      :custom_view_content_button_text,
      :custom_receipt_text,
      :receipt_upsell_product_id,
      :receipt_upsell_text,
      :custom_failed_payment_text,
      :is_epublication,
      :product_refund_policy_enabled,
      :seller_refund_policy_enabled,
      refund_policy: [:max_refund_period_in_days, :title, :fine_print, :refund_approval_required],
      section_ids: [],
      tags: [],
      covers: [],
      custom_attributes: [:name, :value],
      products: [:product_id, :variant_id, :quantity, :position],
      installment_plan: [:number_of_installments]
    ]
  end

  private
    def variant_shared_attributes
      [
        :id,
        :name,
        :description,
        :price_difference_cents,
        :max_purchase_count,
        rich_content:,
        integrations: Integration::ALL_NAMES,
      ]
    end

    def rich_content
      [
        :id,
        # A page copied in the editor gets a new client id. Its source id lets
        # the server prove that an otherwise-new dead foreign embed came from
        # stored content in this same product before repairing it.
        :source_id,
        :title,
        :layout,
        :updated_at,
        { description: {} }
      ]
    end
end
