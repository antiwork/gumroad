# frozen_string_literal: true

class BaseVariant < ApplicationRecord
  include ActionView::Helpers::SanitizeHelper
  include CurrencyHelper
  include ExternalId
  include Deletable
  include WithProductFilesManyToMany
  include FlagShihTzu
  include MaxPurchaseCount
  include Integrations
  include RichContents
  include TouchesProductForPriceCache

  MINIMUM_DAYS_TIL_EXISTING_MEMBERSHIP_PRICE_CHANGE = 7
  EFFECTIVE_DATE_TOO_SOON_MESSAGE = "The effective date must be at least #{MINIMUM_DAYS_TIL_EXISTING_MEMBERSHIP_PRICE_CHANGE} days from today"
  CLOSE_TO_NEW_BUYERS_FEATURE = :close_membership_tier_to_new_buyers
  PRINTED_EDITIONS_FEATURE = :printed_editions

  has_and_belongs_to_many :purchases
  has_many :subscriptions, through: :purchases
  has_many :base_variant_integrations
  has_many :live_base_variant_integrations, -> { alive }, class_name: "BaseVariantIntegration"
  has_many :active_integrations, through: :live_base_variant_integrations, source: :integration
  has_one :lulu_edition

  delegate :has_stampable_pdfs?, to: :link

  # SKUs store the product on link_id. Versions and tiers (Variant) leave that
  # column nil and reach the product through variant_category.
  def owning_product_id
    return variant_category&.link_id if is_a?(Variant)

    link_id
  end

  # The product this variant belongs to, or nil when it is orphaned (a Variant whose
  # category row is gone). Variant#link raises for those rather than returning nil.
  def owning_product
    is_a?(Variant) ? variant_category&.link : link
  end

  def folder_archive_level?
    product = owning_product
    alive? && product.present? && !product.has_product_level_rich_content?
  end

  scope :in_order, -> { order(created_at: :asc) }

  has_flags 1 => :is_default_sku,
            2 => :apply_price_changes_to_existing_memberships,
            3 => :closed_to_new_purchases,
            4 => :is_printed_edition,
            :column => "flags",
            :flag_query_mode => :bit_operator,
            check_for_column: false

  after_commit :invalidate_product_cache,
               if: ->(base_variant) { base_variant.previous_changes.present? && base_variant.previous_changes.present? != [:updated_at] }
  after_commit :update_product_search_index

  validates_presence_of :name, unless: -> { link.native_type == Link::NATIVE_TYPE_COFFEE }
  validate :max_purchase_count_is_greater_than_or_equal_to_inventory_sold
  validate :price_difference_cents_validation
  validate :apply_price_changes_to_existing_memberships_settings

  before_validation :strip_subscription_price_change_message, unless: -> { subscription_price_change_message.nil? }

  def mark_deleted
    super
    DeleteProductRichContentWorker.perform_async(variant_category.link_id, id)
    DeleteProductFilesArchivesWorker.perform_async(variant_category.link_id, id)
  end

  def price_difference_in_currency_units
    return price_difference_cents if link.single_unit_currency?

    price_difference_cents.to_i / 100.0
  end

  def price_formatted_without_dollar_sign
    return 0 unless price_difference_cents

    display_price(symbol: false)
  end

  def quantity_left(use_loaded_counts: false)
    return nil if max_purchase_count.nil?

    sold = use_loaded_counts ? sales_count_for_inventory_cache : sales_count_for_inventory
    [max_purchase_count - sold.to_i, 0].max
  end

  def available?(use_loaded_counts: false)
    return false if deleted?
    return false if closed_to_new_buyers?
    return true if max_purchase_count.nil?

    quantity_left(use_loaded_counts:) > 0
  end

  def sold_out?
    return false if max_purchase_count.nil?

    quantity_left == 0
  end

  # Checked apart from quantity_left: a lapse frees inventory, and that must not reopen the tier.
  def closed_to_new_buyers?
    closed_to_new_purchases? && can_close_to_new_buyers?
  end

  def can_close_to_new_buyers?
    is_a?(Variant) && link.is_tiered_membership? && Feature.active?(CLOSE_TO_NEW_BUYERS_FEATURE, link.user)
  end

  def free?
    !((price_difference_cents.present? && price_difference_cents > 0) || prices.alive.is_buy.where("price_cents > 0").exists?)
  end

  def as_json(options = {})
    if options[:for_views]
      variant_quantity_left = quantity_left
      # A close is not inventory. A lapse frees capacity, and this payload must not offer the tier again.
      variant_quantity_left = 0 if options[:for_seller] != true && closed_to_new_buyers?
      variant_json = {
        "option" => name,
        "name" => name == "Untitled" ? link.name : name,
        "description" => description,
        "id" => external_id,
        "max_purchase_count" => max_purchase_count,
        "price_difference_cents" => price_difference_cents,
        "price_difference_in_currency_units" => price_difference_in_currency_units,
        "showing" => price_difference_cents != 0,
        "quantity_left" => variant_quantity_left,
        "amount_left_title" => variant_quantity_left ? "#{variant_quantity_left} left" : "",
        "displayable" => name,
        "sold_out" => variant_quantity_left == 0,
        "price_difference" => price_formatted_without_dollar_sign,
        "currency_symbol" => link.currency_symbol,
        "product_files_ids" => product_files.collect(&:external_id),
      }
      if options[:for_seller] == true
        variant_json["active_subscriber_count"] = active_subscribers_count
        variant_json["settings"] = {
          apply_price_changes_to_existing_memberships: apply_price_changes_to_existing_memberships? ?
            { enabled: true, effective_date: subscription_price_change_effective_date, custom_message: subscription_price_change_message } :
            { enabled: false }
        }
      end

      variant_json["integrations"] = {}
      Integration::ALL_NAMES.each do |name|
        variant_json["integrations"][name] = find_integration_by_name(name).present?
      end

      variant_json
    else
      {
        "id" => external_id,
        "max_purchase_count" => max_purchase_count,
        "name" => name,
        "description" => description,
        "price_difference_cents" => price_difference_cents
      }
    end
  end

  def subscription_price_change_effective_date_too_soon?
    subscription_price_change_effective_date < MINIMUM_DAYS_TIL_EXISTING_MEMBERSHIP_PRICE_CHANGE.days.from_now.in_time_zone(user.timezone).to_date
  end

  # +subscribed+: the viewer already holds this tier, so a close doesn't apply to them.
  # +use_loaded_counts+: for a page that has just loaded this record, so the count needs no query of its own.
  def to_option(subscription_attrs: nil, subscribed: false, use_loaded_counts: false)
    {
      id: external_id,
      name: name == "Untitled" ? link.name : name || "",
      quantity_left: !subscribed && closed_to_new_buyers? ? 0 : quantity_left(use_loaded_counts:),
      description: description || "",
      price_difference_cents:,
      recurrence_price_values: link.is_tiered_membership ? recurrence_price_values(subscription_attrs:) : nil,
      is_pwyw: !!customizable_price,
      duration_in_minutes:,
      **(ships_as_printed_edition? ? { requires_shipping: true } : {}),
      **(current_lulu_edition ? { printed_by_lulu: true, shippable_country_codes: } : {}),
    }
  end

  # A printed copy sold as one version of a digital product, so only its buyers give an address.
  def ships_as_printed_edition?
    is_printed_edition? && self.class.printed_editions_allowed?(owning_product)
  end

  # The Lulu setup of a version that Lulu prints now.
  def current_lulu_edition
    lulu_edition if ships_as_printed_edition? && Lulu.enabled_for?(owning_product)
  end

  # Where a new buyer of this printed copy can live: where the seller ships and, when Lulu prints it, where Lulu mails it.
  def shippable_country_codes(quantity: 1)
    codes = owning_product.shippable_country_codes
    current_lulu_edition ? codes & current_lulu_edition.shippable_country_codes(quantity:) : codes
  end

  def self.printed_editions_allowed?(product)
    product.present? &&
      product.native_type.in?([Link::NATIVE_TYPE_DIGITAL, Link::NATIVE_TYPE_EBOOK]) &&
      !product.is_physical? &&
      !product.is_recurring_billing? &&
      Feature.active?(PRINTED_EDITIONS_FEATURE, product.user)
  end

  def sales_count_for_inventory
    # The counter-cache column is kept in sync by Purchase/Subscription callbacks and has been
    # the production source since 2026-04 (the inventory_counter_cache flag was 100% on; removed
    # via gp#1208). The live SUM fallback is gone with the flag.
    #
    # Read the column fresh from the database rather than trusting this instance's loaded
    # attribute: the callbacks bump the counter with `update_all` (no in-memory sync), so a
    # variant loaded before a concurrent purchase would otherwise report a stale count.
    # Inventory protection (Purchase validations under the per-product semaphore) depends on
    # seeing the committed value. This is a primary-key point read — still far cheaper than
    # the SUM over purchases it replaced.
    return sales_count_for_inventory_cache unless persisted?

    self.class.where(id: id).pick(:sales_count_for_inventory_cache)
  end

  def is_downloadable?
    return false if link.purchase_type == "rent_only"
    return false if has_stampable_pdfs?
    return false if stream_only?

    true
  end

  def stream_only?
    link.has_same_rich_content_for_all_variants? ? link.product_files.alive.all?(&:stream_only?) : super
  end

  def active_subscribers_count
    return 0 unless link.is_recurring_billing?

    link.successful_sales_count(variant: self)
  end

  private
    def display_price(options = {})
      attrs = { no_cents_if_whole: true, symbol: true }.merge(options)
      MoneyFormatter.format(price_difference_cents, link.price_currency_type.to_sym, attrs)
    end

    def invalidate_product_cache
      link.invalidate_cache if link.present?
    end

    def price_difference_cents_validation
      if price_difference_cents && price_difference_cents < 0
        errors.add(:base, "Please enter a price that is equal to or greater than the price of the product.")
      end

      if link.native_type == Link::NATIVE_TYPE_COFFEE && price_difference_cents && price_difference_cents <= 0
        errors.add(:base, "Price difference cents must be greater than 0")
      end
    end

    def max_purchase_count_is_greater_than_or_equal_to_inventory_sold
      return unless max_purchase_count_changed?
      return if max_purchase_count.nil?
      cached_sales_count_for_inventory = sales_count_for_inventory.to_i
      return if max_purchase_count >= cached_sales_count_for_inventory

      errors.add(:base, "You have chosen an amount lower than what you have already sold. Please enter an amount greater than #{cached_sales_count_for_inventory}.")
    end

    def apply_price_changes_to_existing_memberships_settings
      if apply_price_changes_to_existing_memberships?
        if !subscription_price_change_effective_date.present?
          errors.add(:base, "Effective date for existing membership price changes must be present")
        elsif subscription_price_change_effective_date_changed? && subscription_price_change_effective_date_too_soon?
          errors.add(:base, EFFECTIVE_DATE_TOO_SOON_MESSAGE)
        end
      end
    end

    def update_product_search_index
      return if link.blank?
      return unless saved_change_to_price_difference_cents? || saved_change_to_closed_to_new_purchases?

      link.enqueue_index_update_for(["available_price_cents"])
    end

    def strip_subscription_price_change_message
      unless strip_tags(subscription_price_change_message).present?
        self.subscription_price_change_message = nil
      end
    end
end
