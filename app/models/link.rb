# frozen_string_literal: true

require "zip/filesystem"

class Link < ApplicationRecord
  has_paper_trail
  ANALYTICS_SCRIPT_TOKEN_PURPOSE = :external_landing_page_script
  ANALYTICS_VIEW_TOKEN_PURPOSE = :external_landing_page_view

  # Moving the definition of these flags will cause an error.
  include FlagShihTzu
  include ActionView::Helpers::SanitizeHelper
  has_flags 1 => :product_refund_policy_enabled,
            2 => :is_recurring_billing,
            3 => :free_trial_enabled,
            4 => :is_in_preorder_state,
            5 => :archived,
            6 => :is_duplicating,
            7 => :is_licensed,
            8 => :is_physical,
            9 => :skus_enabled,
            10 => :block_access_after_membership_cancellation,
            11 => :is_price_tax_exclusive_DEPRECATED,
            12 => :should_include_last_post,
            13 => :from_bundle_marketing,
            14 => :quantity_enabled,
            15 => :has_outdated_purchases,
            16 => :is_adult,
            17 => :display_product_reviews,
            18 => :allow_double_charges,
            19 => :is_tiered_membership,
            20 => :should_show_all_posts,
            21 => :is_multiseat_license,
            22 => :should_show_sales_count,
            23 => :is_epublication,
            24 => :transcode_videos_on_purchase,
            25 => :has_same_rich_content_for_all_variants,
            26 => :is_bundle,
            27 => :purchasing_power_parity_disabled,
            28 => :is_collab,
            29 => :is_unpublished_by_admin,
            30 => :community_chat_enabled,
            31 => :created_via_cli,
            32 => :DEPRECATED_moderated_by_iffy,
            33 => :hide_sold_out_variants,
            34 => :hide_bundle_product_reviews,
            35 => :waitlist_enabled,
            36 => :exclude_from_search,
            :column => "flags",
            :flag_query_mode => :bit_operator,
            check_for_column: false

  include ProductsHelper, PreorderHelper, CurrencyHelper, SocialShareUrlHelper, Product::AsJson, Product::WithdrawalConsent, Product::Stats, Product::Preview,
          Product::Validations, Product::Caching, Product::NativeTypeTemplates, Product::Recommendations,
          Product::Prices, Product::Shipping, Product::Searchable, Product::Tags, Product::Taxonomies,
          Product::ReviewStat, Product::Utils, Product::PublicationStatus, Product::StructuredData, ActionView::Helpers::SanitizeHelper,
          ActionView::Helpers::NumberHelper, TimestampScopes, ExternalId,
          WithFileProperties, JsonData, Deletable, WithProductFiles, WithCdnUrl, MaxPurchaseCount,
          Integrations, Product::StaffPicked, RichContents, Product::Sorting, Product::CreationLimit

  has_cdn_url :description

  TIME_EVENTS_TABLE_CREATED = Time.zone.parse("2012-10-11 23:35:41")

  PURCHASE_PROPERTIES = ["updated_at"].freeze
  MAX_ALLOWED_FILE_SIZE_FOR_SEND_TO_KINDLE = 15_500_000.bytes

  METADATA_CACHE_NAMESPACE = :product_metadata_cache
  REQUIRE_CAPTCHA_FOR_SELLERS_YOUNGER_THAN = 6.months
  UNPUBLISHED_BY_ADMIN_MESSAGE = "This product was unpublished by Gumroad and cannot be republished by the seller."

  # Product creates, saves and deletes write profile sections, often inside a transaction the caller
  # opened, so their wait for the seller_profiles row is bounded well below MySQL's 50s default.
  PROFILE_SECTIONS_LOCK_WAIT_TIMEOUT_SECONDS = 1

  # Tax categories: https://developers.taxjar.com/api/reference/#get-list-tax-categories
  # Categories mapping choices: https://www.notion.so/gumroad/System-support-for-US-sales-tax-collection-on-Gumroad-MPF-sales-9fa88740bf3c4453b476b7fa0a7af1e7#3404578361074b4ca24a6fb63464f522
  NATIVE_TYPES_TO_TAX_CODE = {
    "digital" => "31000",
    "course" => "86132000A0002",
    "ebook" => "31000",
    "newsletter" => "55111516A0310",
    "membership" => "55111516A0310",
    "podcast" => "55111516A0310",
    "audiobook" => "31000",
    "physical" => nil,
    "bundle" => "55111500A9220",
    "commission" => nil,
    "call" => nil,
    "coffee" => nil,
  }.freeze
  NATIVE_TYPES = NATIVE_TYPES_TO_TAX_CODE.keys.freeze
  NATIVE_TYPES.each do |native_type|
    self.const_set("NATIVE_TYPE_#{native_type.upcase}", native_type)
  end
  SERVICE_TYPES = [NATIVE_TYPE_COMMISSION, NATIVE_TYPE_CALL, NATIVE_TYPE_COFFEE].freeze
  # "classic" is the layout every product page had before sellers could choose one.
  PRODUCT_LAYOUT_CHOICES = %w[classic side centered].freeze

  NEW_PAYPAL_SELLER_PERIOD = 30.days
  MISSING_DELIVERABLE_MESSAGE = "Add a file or text for buyers on the Content tab before you publish."
  LEGACY_TYPES = ["podcast", "newsletter", "audiobook"].freeze
  TAXJAR_SAAS_TAX_CODE = "30070"

  # Callers classifying many links in one run pass `software_and_plugins_taxonomy_ids`
  # (Taxonomy.software_and_plugins_subtree_ids) so the subtree is looked up once per run rather
  # than once per link.
  def taxjar_product_tax_code(software_and_plugins_taxonomy_ids: nil)
    native_code = NATIVE_TYPES_TO_TAX_CODE[native_type]
    return TAXJAR_SAAS_TAX_CODE if native_code == "31000" && software_discover_taxonomy?(software_and_plugins_taxonomy_ids:)

    native_code
  end

  def software_discover_taxonomy?(software_and_plugins_taxonomy_ids: nil)
    return false if taxonomy_id.blank?

    (software_and_plugins_taxonomy_ids || Taxonomy.software_and_plugins_subtree_ids).include?(taxonomy_id)
  end

  DEFAULT_BOOSTED_DISCOVER_FEE_PER_THOUSAND = 300

  # Longest custom permalink a seller can set. Matches the varchar(255) column;
  # the editor's input uses the same number as its maxLength so the field stops
  # accepting characters at the point the server would reject the value.
  CUSTOM_PERMALINK_MAX_LENGTH = 255

  MAX_LICENSE_DEVICE_LIMIT = 1_000

  belongs_to :user, optional: true
  has_many :prices
  has_many :alive_prices, -> { alive }, class_name: "Price"
  has_one :installment_plan, -> { alive }, class_name: "ProductInstallmentPlan"
  # Products only have the root page (the custom HTML product-page takeover);
  # slugged first-class pages are a user-level concept.
  has_one :page, -> { roots }, as: :pageable, dependent: :destroy, autosave: true
  delegate :custom_html, to: :page, allow_nil: true

  # The kill switch for everything after a build deploys: the player, and the editor's version history.
  def build_player_enabled? = Feature.active?(:product_build_player, user)

  def custom_html=(value)
    if value.blank?
      page.custom_html = nil if page.present?
      return
    end

    (page || build_page).custom_html = value
  end
  has_many :sales, class_name: "Purchase"
  has_many :orders, through: :sales, source: :order
  has_many :sold_calls, through: :sales, source: :call
  has_many :asset_previews
  has_many :product_builds, -> { order(:number) }, foreign_key: :product_id, dependent: :destroy, inverse_of: :product
  has_many :waitlist_entries, foreign_key: :product_id
  has_one :thumbnail, foreign_key: "product_id"
  has_one :thumbnail_alive, -> { alive }, class_name: "Thumbnail", foreign_key: "product_id"
  has_many :display_asset_previews, -> { alive.in_order }, class_name:  "AssetPreview"
  has_many :gifts
  has_many :url_redirects
  has_many :variant_categories
  has_many :variant_categories_alive, -> { alive }, class_name: "VariantCategory"
  has_many :variants, through: :variant_categories, class_name: "Variant"
  has_many :alive_variants, through: :variant_categories_alive, source: :alive_variants
  has_many :tier_categories, -> { alive.is_tier_category }, class_name: "VariantCategory"
  has_many :tiers, through: :tier_categories, class_name: "Variant"
  has_one :tier_category, -> { alive.is_tier_category }, class_name: "VariantCategory"
  has_one :default_tier, through: :tier_category
  has_many :skus
  has_many :skus_alive, -> { alive }, class_name: "Sku"
  has_many :skus_alive_not_default, -> { alive.not_is_default_sku }, class_name: "Sku"
  has_many :installments
  has_many :subscriptions
  has_and_belongs_to_many :offer_codes, join_table: "offer_codes_products", foreign_key: "product_id"
  belongs_to :default_offer_code, class_name: "OfferCode", optional: true
  has_many :transcoded_videos
  has_many :imported_customers
  has_many :licenses
  has_one :preorder_link
  belongs_to :affiliate_application, class_name: "OauthApplication", optional: true
  has_many :affiliate_credits
  has_many :comments, as: :commentable
  has_many :sales_holds, class_name: "ProductSalesHold", foreign_key: :product_id
  has_one :publish_schedule, class_name: "ProductPublishSchedule", foreign_key: :product_id, inverse_of: :product
  has_many :workflows
  has_many :dropbox_files
  has_many :shipping_destinations
  has_many :shipping_exclusions, foreign_key: :product_id
  has_many :product_affiliates
  has_many :affiliates, through: :product_affiliates
  has_many :direct_affiliates, -> { direct_affiliates }, through: :product_affiliates, source: :affiliate
  has_many :global_affiliates, -> { global_affiliates }, through: :product_affiliates, source: :affiliate
  has_many :confirmed_collaborators, -> { confirmed_collaborators }, through: :product_affiliates, source: :affiliate
  has_many :pending_or_confirmed_collaborators, -> { pending_or_confirmed_collaborators }, through: :product_affiliates, source: :affiliate
  has_many :self_service_affiliate_products, foreign_key: :product_id
  has_many :third_party_analytics
  has_many :alive_third_party_analytics, -> { alive }, class_name: "ThirdPartyAnalytic"
  # info of purchases this product has recommended
  has_many :recommended_purchase_infos, class_name: "RecommendedPurchaseInfo", foreign_key: :recommended_by_link_id
  # info of recommended purchases that have bought this product
  has_many :recommended_by_purchase_infos, class_name: "RecommendedPurchaseInfo", foreign_key: :recommended_link_id
  has_one :product_review_stat
  has_many :product_reviews
  has_many :product_integrations, class_name: "ProductIntegration", foreign_key: :product_id
  has_many :live_product_integrations, -> { alive }, class_name: "ProductIntegration", foreign_key: :product_id
  has_many :active_integrations, through: :live_product_integrations, source: :integration
  has_many :product_cached_values, foreign_key: :product_id
  has_one :upsell, -> { upsell.alive }, foreign_key: :product_id
  has_one :available_upsell, -> { upsell.available_to_customers },
          class_name: "Upsell", foreign_key: :product_id
  has_many :available_upsell_variants, through: :available_upsell, source: :upsell_variants
  has_many :available_cross_sells, ->(link) {
    includes(:selected_products)
      .where(selected_products: { id: link.id })
      .or(where(universal: true))
  }, through: :user, source: :available_cross_sells
  has_and_belongs_to_many :custom_fields, join_table: "custom_fields_products", foreign_key: "product_id"
  has_many :global_checkout_custom_fields, -> { global.not_is_post_purchase }, through: :user, source: :custom_fields
  has_and_belongs_to_many :product_checkout_custom_fields, -> { not_is_post_purchase },
                          class_name: "CustomField", join_table: "custom_fields_products", foreign_key: "product_id"
  has_one :product_refund_policy, foreign_key: "product_id"
  has_one :staff_picked_product, foreign_key: "product_id"
  has_one :custom_domain, -> { alive }, foreign_key: "product_id"
  has_many :bundle_products, foreign_key: "bundle_id", inverse_of: :bundle
  has_many :wishlist_products, foreign_key: "product_id"
  has_many :call_availabilities, foreign_key: "call_id"
  has_many :call_availability_rules, foreign_key: "call_id"
  has_many :call_availability_exceptions, foreign_key: "call_id"
  has_one :call_limitation_info, foreign_key: "call_id"
  has_many :seller_profile_sections, foreign_key: :product_id
  has_many :public_files, as: :resource
  has_many :alive_public_files, -> { alive }, class_name: "PublicFile", as: :resource
  has_many :communities, as: :resource, dependent: :destroy
  has_one :active_community, -> { alive }, class_name: "Community", as: :resource

  before_validation :associate_price, on: :create
  before_validation :set_unique_permalink
  before_validation :lock_seller_for_permalink_checks
  before_validation :release_custom_permalink_if_possible, if: :custom_permalink_changed?
  after_save :stage_renamed_custom_permalink, if: :saved_change_to_custom_permalink?
  after_commit :redirect_renamed_custom_permalinks
  after_rollback :discard_renamed_custom_permalinks
  validates :user, presence: true
  validates :name, presence: true, length: { maximum: 255 }
  # Keep in sync with Product::BulkUpdateSupportEmailService.
  validates :support_email, email_format: true, not_reserved_email_domain: true, allow_nil: true
  validates :default_price_cents, presence: true
  validates :unique_permalink, presence: true, uniqueness: { case_sensitive: false }, format: { with: /\A[a-zA-Z_]+\z/ }
  # The three sources describing this field to a seller have to agree: the
  # editor's input constraint (CustomPermalinkInput), the helper text under it,
  # and these messages. A seller who types a rejected value should be told which
  # rule they hit, not just that the value "is invalid".
  #
  # CUSTOM_PERMALINK_MAX_LENGTH mirrors the column (varchar(255)); without an
  # explicit validation an over-long value fails at the database instead of
  # coming back as a field error the editor can show.
  validates :custom_permalink,
            format: { with: /\A[a-zA-Z0-9_-]+\z/, message: "can only contain letters, numbers, dashes, and underscores" },
            length: { maximum: CUSTOM_PERMALINK_MAX_LENGTH, message: "must be #{CUSTOM_PERMALINK_MAX_LENGTH} characters or fewer" },
            uniqueness: { scope: :user_id, case_sensitive: false, message: "is already used by another one of your products" },
            allow_nil: true, allow_blank: true
  validate :suggested_price_greater_than_price
  validate :suggested_price_must_be_within_storage_range
  validate :duration_multiple_of_price_options
  validate :custom_and_unique_permalink_uniqueness
  validate :custom_permalink_of_licensed_product, if: :custom_permalink_or_is_licensed_changed?
  validate :max_purchase_count_is_greater_than_or_equal_to_inventory_sold
  validate :free_trial_only_enabled_if_recurring_billing
  validates :native_type, inclusion: { in: NATIVE_TYPES }
  validates :product_layout, inclusion: { in: PRODUCT_LAYOUT_CHOICES }
  validates :discover_fee_per_thousand, inclusion: { in: [100, *(300..1000)], message: "must be between 30% and 100%" }
  validates :free_trial_duration_unit, presence: true, if: :free_trial_enabled?
  # Only allow "1 week" and "1 month" free trials for now
  validates :free_trial_duration_amount, presence: true,
                                         numericality: { only_integer: true,
                                                         equal_to: 1,
                                                         allow_nil: true },
                                         if: ->(link) { link.free_trial_enabled? && (!link.persisted? || link.free_trial_duration_amount_changed?) }
  validate :price_must_be_within_range
  validate :require_shipping_for_physical
  validate :valid_tier_version_structure, if: :is_tiered_membership, on: :update
  validate :calls_must_have_at_least_one_duration, on: :update
  validate :alive_category_variants_presence, on: :update
  validate :content_has_no_adult_keywords, if: -> { description_changed? || name_changed? }
  validate :name_does_not_impersonate_gumroad, if: :name_changed?
  validate :custom_view_content_button_text_length
  validates :custom_receipt_text, length: { maximum: Product::Validations::MAX_CUSTOM_RECEIPT_TEXT_LENGTH }
  validates :custom_failed_payment_text, length: { maximum: Product::Validations::MAX_CUSTOM_FAILED_PAYMENT_TEXT_LENGTH }
  validate :custom_failed_payment_text_is_plain_text
  validates :receipt_upsell_text, length: { maximum: Product::Validations::MAX_RECEIPT_UPSELL_TEXT_LENGTH }
  validate :receipt_upsell_product_is_valid
  validates :license_device_limit,
            numericality: { in: 1..MAX_LICENSE_DEVICE_LIMIT, message: "must be between 1 and #{MAX_LICENSE_DEVICE_LIMIT}" },
            allow_nil: true
  validates_presence_of :filetype
  validates_presence_of :filegroup
  validate :bundle_is_not_in_bundle, if: :is_bundle_changed?
  validate :published_bundle_must_have_at_least_one_product, on: :update
  validate :user_is_eligible_for_service_products, on: :create, if: :is_service?
  validate :commission_price_is_valid, if: -> { native_type == Link::NATIVE_TYPE_COMMISSION }
  validate :one_coffee_per_user, if: -> { native_type == Link::NATIVE_TYPE_COFFEE && (new_record? || (archived_changed? && !archived?)) }
  validate :quantity_enabled_state_is_allowed
  validate :default_offer_code_must_be_valid
  validate :content_moderation_check, if: -> {
    !@content_moderation_checked_for_publish && (publishing? || (persisted? && published? && (name_changed? || description_changed?)))
  }

  validates_associated :installment_plan, message: -> (link, _) { link.installment_plan.errors.full_messages.first }

  attr_accessor :publishing

  after_save :cancel_pending_publish_schedule, if: :publish_schedule_invalidated?
  before_save :downcase_filetype
  before_save :remove_xml_tags
  # The offer code guards only watch visible products, so a default discount can
  # detach while a product is deleted, and a currency change detaches a universal
  # code no OfferCode save ever sees. Both repair here, in the same write.
  # Persisted-only: on a duplicate every attribute reads as changed, and the
  # join rows that make the code applicable are copied after this first save.
  # After, not before: the detachment predicate runs in SQL against the row's new
  # currency, so it has to see the saved value.
  after_save :clear_detached_default_offer_code, if: -> { saved_change_to_deleted_at?(to: nil) || (!previously_new_record? && saved_change_to_price_currency_type?) }
  after_save :set_customizable_price
  after_update :invalidate_cache, if: ->(link) { (link.saved_changes.keys - PURCHASE_PROPERTIES).present? }
  after_update :bump_seller_reputation_version_for_rollup_change, if: -> { saved_changes.keys.intersect?(User::ReputationSummary::ROLLUP_LINK_COLUMNS) }
  after_save :note_default_offer_code_assignment
  after_commit :repair_detached_default_offer_code, if: -> { @default_offer_code_assignment_pending }
  after_rollback :forget_default_offer_code_assignment
  after_update :create_licenses_for_existing_customers,
               if: ->(link) { link.saved_change_to_is_licensed? && link.is_licensed? }
  after_update :delete_unused_prices, if: :saved_change_to_purchase_type?
  after_update if: :indexnow_submission_needed? do
    @indexnow_pending ||= :update
    @indexnow_pending = :search_change if search_exclusion_changed?
  end
  after_commit :submit_to_indexnow, if: -> { @indexnow_pending }
  after_rollback -> { @indexnow_pending = nil }
  # Noted at save time: a later save in the same transaction resets saved_changes before commit.
  after_save -> { @watched_price_points_check_pending = true }, if: :watched_price_points_check_needed?
  after_commit :check_watched_price_points, if: -> { @watched_price_points_check_pending }
  after_update -> { PartnerMigration.record_first_publication(self) }, if: -> { saved_change_to_first_published_at? && first_published_at.present? }

  enum :subscription_duration, %i[monthly yearly quarterly biannually every_two_years]
  enum :purchase_type, %i[buy_only rent_only buy_and_rent] # Indicates whether this product can be bought or rented or both.

  # Enum assignment raises on an unknown value. Keep the product's current mode instead of
  # coercing to buy_only: the coercion converts the product and delete_unused_prices then
  # drops its rental price, silently and with no editor control to undo it.
  def purchase_type=(value)
    current = purchase_type
    super(value)
  rescue ArgumentError
    super(current || :buy_only)
  end

  def price_currency_type=(value)
    super(value.present? ? value.to_s.downcase : value)
  end

  enum :free_trial_duration_unit, %i[week month]

  attr_json_data_accessor :excluded_sales_tax_regions, default: -> { [] }
  attr_json_data_accessor :sections, default: -> { [] }
  attr_json_data_accessor :main_section_index, default: -> { 0 }
  attr_json_data_accessor :custom_view_content_button_text
  attr_json_data_accessor :custom_receipt_text
  attr_json_data_accessor :combined_receipt_enabled, default: -> { false }
  attr_json_data_accessor :receipt_upsell_product_id
  attr_json_data_accessor :receipt_upsell_text
  attr_json_data_accessor :custom_failed_payment_text
  # Lets the buyer of a fixed-length membership choose at purchase between ending after
  # `duration_in_months` and renewing until they cancel. Read through
  # `offers_membership_length_choice?`, which also checks the feature flag.
  attr_json_data_accessor :membership_length_choice_enabled, default: -> { false }
  attr_json_data_accessor :membership_renews_by_default, default: -> { false }
  # How many devices can use each license key. Read through `enforced_license_device_limit`, which also
  # checks the feature flag.
  attr_json_data_reader :license_device_limit
  attr_json_data_accessor :product_layout, default: "classic"
  attr_json_data_accessor :content_moderation_disabled, default: -> { false }
  alias_method :content_moderation_disabled?, :content_moderation_disabled

  scope :alive,                           -> { where(purchase_disabled_at: nil, banned_at: nil, deleted_at: nil) }
  scope :visible,                         -> { where(deleted_at: nil) }
  # SQL mirror of #default_offer_code_detached?, so the repairs can re-evaluate
  # detachment inside their own UPDATE instead of reading it first. Kept beside
  # that method — the two must agree, and only this form is race-free.
  # `<=>` is MySQL's NULL-safe equality: a NULL price_currency_type counts as a
  # mismatch, matching the Ruby predicate rather than swallowing the row.
  scope :with_detached_default_offer_code, -> {
    where(<<~SQL.squish)
      links.default_offer_code_id IS NOT NULL AND (
        NOT EXISTS (
          SELECT 1 FROM offer_codes oc
          WHERE oc.id = links.default_offer_code_id
            AND oc.deleted_at IS NULL AND oc.code IS NOT NULL AND oc.code != ''
            AND oc.new_customers_only = FALSE
        )
        OR EXISTS (
          SELECT 1 FROM offer_codes oc
          WHERE oc.id = links.default_offer_code_id AND oc.universal = FALSE
            AND NOT EXISTS (
              SELECT 1 FROM offer_codes_products ocp
              WHERE ocp.offer_code_id = oc.id AND ocp.product_id = links.id
            )
        )
        OR EXISTS (
          SELECT 1 FROM offer_codes oc
          WHERE oc.id = links.default_offer_code_id AND oc.universal = TRUE
            AND (
              (oc.currency_type IS NOT NULL AND oc.currency_type != ''
                AND NOT (links.price_currency_type <=> oc.currency_type))
              OR EXISTS (
                SELECT 1 FROM offer_codes_excluded_products ocep
                WHERE ocep.offer_code_id = oc.id AND ocep.product_id = links.id
              )
            )
        )
      )
    SQL
  }
  scope :visible_and_not_archived,        -> { visible.not_archived }
  scope :by_user,                         ->(user) { where(user.present? ? { user_id: user.id } : "1 = 1") }
  scope :by_general_permalink,            ->(permalink) { where("unique_permalink = ? OR custom_permalink = ?", permalink, permalink) }
  scope :by_unique_permalinks,            ->(permalinks) { where("unique_permalink IN (?)", permalinks) }
  scope :has_paid_sales,                  lambda {
    distinct.joins(:sales).where("purchases.purchase_state = 'successful' AND purchases.price_cents > 0" \
    " AND (purchases.stripe_refunded IS NULL OR purchases.stripe_refunded = 0)")
  }
  scope :not_draft,                       -> { where(draft: false) }
  scope :has_paid_sales_between, lambda { |begin_time, end_time|
    distinct.joins(:sales).where(["purchases.purchase_state = 'successful' AND purchases.price_cents > 0 AND purchases.created_at > ?" \
    "AND purchases.created_at < ? AND (purchases.stripe_refunded IS NULL OR purchases.stripe_refunded = 0)", begin_time, end_time])
  }
  scope :membership, -> { is_recurring_billing }
  scope :non_membership, -> { not_is_recurring_billing }

  # A flag change can make a closed tier purchasable again. Discover keeps the old price until this runs.
  def self.refresh_discover_prices_for_closed_tiers(user: nil)
    products = is_tiered_membership.joins(:tiers).merge(Variant.alive.closed_to_new_purchases).distinct
    products = products.where(user_id: user.id) if user
    products.find_each do |product|
      product.touch
      product.enqueue_index_update_for(["available_price_cents"])
    end
  end
  scope :with_min_price, ->(min_price) { min_price.present? ? distinct.joins(:prices).where("prices.deleted_at IS NULL AND prices.price_cents >= ?", min_price) : where("1 = 1") }

  # !! MySQL ONLY !! Retrieves products in the order specified by the ids array. Relies on MySQL FIELD.
  scope :ordered_by_ids, ->(ids) { order([Arel.sql("FIELD(links.id, ?)"), ids]) }

  scope :with_direct_affiliates, -> { left_outer_joins(:direct_affiliates) }
  scope :for_affiliate_user, ->(affiliate_user_id) { where(affiliates: { affiliate_user_id: }) }
  scope :with_user_category, ->(category_ids) {
    distinct.joins(user: [:categories]).where(categories: category_ids)
  }

  scope :collabs_as_collaborator, ->(user) do
    joins(product_affiliates: :affiliate)
      .is_collab
      .where(affiliates: { affiliate_user: user })
      .merge(Collaborator.invitation_accepted.alive)
  end
  scope :collabs_as_seller_or_collaborator, ->(user) do
    joins(product_affiliates: :affiliate)
      .is_collab
      .where("affiliates.seller_id = :user_id OR affiliates.affiliate_user_id = :user_id", user_id: user.id)
      .merge(Collaborator.invitation_accepted.alive)
  end

  scope :for_balance_page, ->(user) do
    products_as_seller = Link.where(user: user)
    collabs_as_collaborator = Link.collabs_as_collaborator(user)

    subquery_sqls = [products_as_seller, collabs_as_collaborator].map(&:to_sql)
    from("(" + subquery_sqls.join(" UNION ") + ") AS #{table_name}")
  end

  scope :not_call, -> { where.not(native_type: NATIVE_TYPE_CALL) }
  scope :can_be_bundle, -> { non_membership.not_call.where.missing(:variant_categories_alive).or(is_bundle) }

  scope :with_latest_product_cached_values, ->(user_id:) {
    products_ids_sql = Link.where(user_id:).select(:id).to_sql # redundant subquery for performance
    cte_join_sql = <<~SQL.squish
      INNER JOIN (
        SELECT product_id, MAX(id) AS max_id
        FROM product_cached_values
        WHERE product_id IN (#{products_ids_sql})
        GROUP BY product_id
      ) latest ON product_cached_values.product_id = latest.product_id AND product_cached_values.id = latest.max_id
    SQL
    join_sql = <<~SQL.squish
      LEFT JOIN latest_product_cached_values ON latest_product_cached_values.product_id = links.id
    SQL

    with(latest_product_cached_values: ProductCachedValue.joins(cte_join_sql)).joins(join_sql)
  }

  scope :eligible_for_content_upsells, -> { visible_and_not_archived.not_is_tiered_membership }

  before_create :set_default_discover_fee_per_thousand
  after_create :initialize_tier_if_needed
  after_create :add_to_profile_sections
  after_create :initialize_suggested_amount_if_needed!
  after_create :initialize_call_limitation_info_if_needed!
  after_create :initialize_duration_variant_category_for_calls!

  def set_default_discover_fee_per_thousand
    self.discover_fee_per_thousand = DEFAULT_BOOSTED_DISCOVER_FEE_PER_THOUSAND if user.discover_boost_enabled?
  end

  def initialize_tier_if_needed
    if is_tiered_membership
      self.subscription_duration ||= BasePrice::Recurrence::DEFAULT_TIERED_MEMBERSHIP_RECURRENCE
      category = variant_categories.create!(title: "Tier")
      category.variants.create!(name: "Untitled")

      initialize_default_tier_prices!
    end
  end

  def initialize_default_tier_prices!
    if default_tier.present?
      # create a default price for the default tier
      initial_price_cents = read_attribute(:price_cents) || 0
      initial_price_cents = initial_price_cents * 100.0 if single_unit_currency?
      default_tier.save_recurring_prices!(
        subscription_duration.to_s => {
          enabled: true,
          price: formatted_dollar_amount(initial_price_cents)
        }
      )
    end
  end

  def initialize_suggested_amount_if_needed!
    return unless native_type == NATIVE_TYPE_COFFEE
    category = variant_categories.create!(title: "Suggested Amounts")
    category.variants.create!(name: "", price_difference_cents: price_cents)
    update!(price_cents: 0, customizable_price: true)
  end

  def initialize_call_limitation_info_if_needed!
    return unless native_type == NATIVE_TYPE_CALL
    create_call_limitation_info!
  end

  def initialize_duration_variant_category_for_calls!
    return unless native_type == NATIVE_TYPE_CALL
    variant_categories.create!(title: "Duration")
  end

  def banned?
    banned_at.present?
  end

  def alive?
    purchase_disabled_at.nil? && banned_at.nil? && deleted_at.nil?
  end
  alias_method :alive, :alive?

  def published?
    deleted_at.nil? && purchase_disabled_at.nil? && !draft
  end

  # Signups close at launch. A staff takedown also leaves the product unpublished, but it is not a launch
  # to wait for.
  def accepts_waitlist_signups?
    waitlist_enabled? && !published? && deleted_at.nil? && banned_at.nil? && !is_unpublished_by_admin?
  end

  def compliance_blocked(ip)
    return false if ip.blank?

    location = GeoIp.lookup(ip)
    return false if location.nil?

    Compliance::Countries.blocked_location?(alpha2: location.country_code, subdivision_code: location.region_name)
  end

  def admins_can_generate_url_redirects?
    alive_product_files.any?
  end
  alias_method :admins_can_generate_url_redirects, :admins_can_generate_url_redirects?

  def rentable?
    rent_only? || buy_and_rent?
  end

  def buyable?
    buy_only? || buy_and_rent?
  end

  # `validate: false` is for account closure, which deletes every product an account owns: a legacy
  # product row that no longer validates must not raise and abort the whole closure.
  def delete!(validate: true)
    mark_deleted!(validate:)
    clear_featured_product_sections!(validate:)
    remove_from_profile_sections(validate:)
    custom_domain&.mark_deleted!(validate:)
    alive_public_files.update_all(scheduled_for_deletion_at: 10.minutes.from_now)
    CancelSubscriptionsForProductWorker.perform_in(10.minutes, id) if subscriptions.active.present?
    DeleteProductFilesWorker.perform_in(10.minutes, id)
    DeleteProductRichContentWorker.perform_in(10.minutes, id)
    DeleteProductFilesArchivesWorker.perform_in(10.minutes, id, nil)
    DeleteWishlistProductsJob.perform_in(10.minutes, id)
  end

  def publish!(skip_seller_plan_gate: false)
    enforce_publish_gates!(skip_seller_plan_gate:)
    transcode_after_publish = auto_transcode_videos?
    caller_flags_change = changes["flags"]&.map(&:to_i)

    # A listing's first-live date is recorded only on the publish that takes it live for the
    # first time. `draft?` is the only "never been live" signal: unpublishing, an admin
    # re-enable (both call publish! again) and a restore all leave draft false, so they must not
    # stamp a date on a listing published long before this column existed — those stay NULL,
    # which means "not recorded", never "never published". Sellers cite this date in copyright
    # filings, so a later publish must not move it.
    record_first_published_at = draft?
    self.purchase_disabled_at = nil
    self.deleted_at = nil
    self.draft = false
    self.publishing = true
    caller_has_transaction = Link.connection.transaction_open?
    transaction_committed = false
    lock_retries = 0
    begin
      errors.clear
      content_moderation_check
      raise ActiveRecord::RecordInvalid, self if errors.any?

      @content_moderation_checked_for_publish = true
      Link.transaction do
        AfterCommitEverywhere.after_commit { transaction_committed = true } unless caller_has_transaction
        # A restore takes the seller row before this product row, as a permalink claim does, so the two cannot deadlock.
        lock_seller_for_permalink_checks
        locked_values = Array(Link.where(id:).lock.pick(:flags, :first_published_at))
        current_flags = locked_values[0].to_i
        # Read the recorded date under the same lock: two overlapping publishes could otherwise
        # both read NULL and each write its own time, moving a date that is meant to be permanent.
        self.first_published_at = locked_values[1] || Time.current if record_first_published_at
        if caller_flags_change
          # Merge only the caller's changed bits because all Link flags share one column.
          previous_flags, requested_flags = caller_flags_change
          changed_bits = previous_flags ^ requested_flags
          self.flags = (current_flags & ~changed_bits) | (requested_flags & changed_bits)
        else
          self.flags = current_flags
        end
        # The checks at the top read this record as loaded; a takedown or hold that committed since is only visible now.
        enforce_not_unpublished_by_admin!
        enforce_no_active_sales_hold!(lock: true)
        # Callers recheck their own preconditions here: under the product lock, before anything is written.
        yield if block_given?
        self.transcode_videos_on_purchase = true
        save!

        if transcode_after_publish
          product_id = id
          AfterCommitEverywhere.after_commit do
            product = Link.find(product_id)
            product.transcode_videos!
            product.update_flag!(:transcode_videos_on_purchase, false, true)
          rescue StandardError => error
            ErrorNotifier.notify(error, product_id:)
          end
        end

        user.direct_affiliates.alive.apply_to_all_products.order(:id).each do |affiliate|
          next unless ProductAffiliate.create_if_missing!(affiliate:, product: self)

          affiliate_id = affiliate.id
          product_id = id
          AfterCommitEverywhere.after_commit do
            AffiliateMailer.notify_direct_affiliate_of_new_product(affiliate_id, product_id).deliver_later
          end
        end
      end
    rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
      lock_retries += 1
      retry if lock_retries <= 2 && !caller_has_transaction && !transaction_committed
      raise
    ensure
      @content_moderation_checked_for_publish = false
      self.publishing = false
    end
  end

  def publishing?
    !!publishing
  end

  # PayPal Connect sends funds straight to the seller. Even a free product can accept a payment.
  def publish_deliverable_error(preorder_release: false)
    return unless draft? || preorder_release

    published_at = first_published_at if preorder_release
    return if user.created_at + NEW_PAYPAL_SELLER_PERIOD <= (published_at || Time.current)
    return unless Feature.active?(:new_paypal_seller_deliverable_gate, user)
    return if user.paypal_connect_account.blank?
    return if native_type == NATIVE_TYPE_COFFEE
    # Preorders collect payment at release, when PreorderLink checks the content.
    return if !preorder_release && is_in_preorder_state? && preorder_link.present?
    if is_bundle?
      return if bundle_products.alive.exists?

      return "Add a product to this bundle on the Content tab before you publish."
    end
    return if community_chat_enabled? && communities.alive.exists?

    case ContentModeration::ModerateRecordService.new(self, :product).publish_deliverable_status
    when :present then return
    when :unchecked
      message = "We couldn't verify your files. Check that the upload finished or add text on the Content tab, then try again."
      errors.add(:base, message)
      raise DeliverableCheckIncomplete, message
    end

    return "Add a file or text for buyers on the Content tab before you release this pre-order." if preorder_release

    MISSING_DELIVERABLE_MESSAGE
  end

  # The read-only checks publish! runs before it takes locks; the scheduler refuses to accept a
  # product that already fails them. Returns the seller-facing message or nil.
  def publish_precheck_error(check_deliverable: true)
    return "To publish a product, we need you to have an email." if user.email.blank?

    enforce_publish_gates!(check_deliverable:)
    nil
  rescue DeliverableCheckIncomplete
    # A schedule can wait for storage. The job still needs confirmation before it publishes.
    nil
  rescue LinkInvalid => e
    TextScrubber.plain_text(e.message)
  ensure
    errors.clear
  end

  def unpublish!(is_unpublished_by_admin: false)
    self.purchase_disabled_at ||= Time.current
    self.is_unpublished_by_admin = true if is_unpublished_by_admin
    save!
  end

  # Staff restore path — the only caller allowed to clear the admin-takedown marker.
  # The clear rides along in publish!'s save!, so a publish that fails its other
  # guards leaves the takedown intact.
  def publish_by_admin!
    self.is_unpublished_by_admin = false
    publish!(skip_seller_plan_gate: true)
  end

  # Memberships are unpublished rather than deleted so existing members keep their access
  # while the listing comes off sale. Returns the disposition applied, because the caller
  # cannot infer it afterwards — `alive?` is false for both.
  def take_down_for_tos_violation!
    if is_tiered_membership?
      # Seller publish flows must not be able to reverse an admin takedown.
      unpublish!(is_unpublished_by_admin: true)
      "unpublished"
    else
      delete!
      "deleted"
    end
  end

  SalesHoldSellerChanged = Class.new(StandardError)

  # Takes the listing off sale until released, touching nothing else. Returns the active hold and
  # whether this call created it.
  def hold_sales!(seller:, held_by:)
    transaction do
      lock_for_sales_hold!(seller)
      # Plain read: the product lock already serializes hold writers, and a locking read of a missing
      # row takes a gap lock that two holds inserting at once can deadlock on.
      hold = sales_holds.active.first
      if hold.nil?
        unpublished_listing = purchase_disabled_at.nil?
        unpublish! if unpublished_listing
        hold = sales_holds.create!(held_by:, unpublished_listing:)
        [hold, true]
      else
        [hold, false]
      end
    end
  end

  # Lifts only this hold. The listing is not relisted here: publishing is the seller's, and goes
  # through every check publish! makes. Returns false if the hold was already released.
  def release_sales_hold!(hold, seller:, released_by:)
    transaction do
      lock_for_sales_hold!(seller)
      hold.lock!
      if hold.active?
        hold.update!(released_at: Time.current, released_by:)
        true
      else
        false
      end
    end
  end

  def active_sales_hold
    sales_holds.active.first
  end

  def purchases_with_content_access
    with_bundle_content_access(sales)
  end

  # Purchases the seller's "Yes, update" on the bundle's Content tab gives newly added products to.
  def updatable_bundle_purchases
    with_bundle_content_access(sales.is_bundle_purchase)
  end

  # Bought before the product became a bundle. These buyers keep the original content only, unless the
  # seller includes them in an update. A recurring charge never carries the bundle flag, so it says
  # nothing about when the buyer bought. The date keeps out a new bundle sale that is not flagged yet.
  def pre_bundle_purchases
    first_product_added_at = bundle_products.minimum(:created_at)
    return sales.none unless first_product_added_at && bundle_products_for_earlier_buyers.exists?

    with_bundle_content_access(sales.not_is_bundle_purchase.not_is_bundle_product_purchase.not_subscription_or_original_purchase)
      .where(created_at: ...first_product_added_at.change(usec: 0))
  end

  def publishable?
    user.can_publish_products?
  end

  def has_filegroup?(filegroup)
    alive_product_files.map(&:filegroup).include?(filegroup)
  end

  def has_filetype?(filetype)
    alive_product_files.map(&:filetype).include?(filetype)
  end

  def has_stampable_pdfs?
    alive_product_files.any?(&:must_be_pdf_stamped?)
  end
  alias_method :has_stampable_pdfs, :has_stampable_pdfs?

  def streamable?
    has_filegroup?("video")
  end
  alias_method :streamable, :streamable?

  # Whether a $0 checkout must still solve a CAPTCHA. Free checkouts have no card to
  # decline, but each one still sends a receipt from our transactional mailer, making a
  # free product a way to relay mail through Gumroad's reputation.
  #
  # Required for new sellers (no track record yet), and for any seller not `compliant` —
  # age alone isn't a safe signal: a 4-year-old account scripted 150k+ free checkouts to
  # scraped addresses in 2026 (gumroad-private#1397) while sailing past an age-only check.
  # `not_reviewed` (the default for accounts nobody has looked at) is deliberately included
  # here alongside known-bad states. Suspended sellers never reach this method.
  def require_captcha?
    return true if user.created_at > REQUIRE_CAPTCHA_FOR_SELLERS_YOUNGER_THAN.ago

    !user.compliant?
  end

  def stream_only?
    alive_product_files.all?(&:stream_only?)
  end

  def listenable?
    has_filegroup?("audio")
  end

  def readable?
    # Mirrors ProductFile#readable?: PDFs and EPUBs can be read in the browser.
    has_filetype?("pdf") || has_filetype?("epub")
  end

  alias_method :browser_readable?, :readable?

  def can_enable_rentals?
    streamable? && !is_in_preorder_state && !is_recurring_billing
  end

  def can_enable_quantity?
    [NATIVE_TYPE_MEMBERSHIP, NATIVE_TYPE_CALL].exclude?(native_type)
  end

  # Coffee products have a page of their own, which has no parts to move.
  def layouts_enabled?
    native_type != NATIVE_TYPE_COFFEE && Feature.active?(:product_layouts, user)
  end

  # Whether a bundle's receipt shows the bundle as one item instead of one item per product.
  def combined_receipt?
    !!combined_receipt_enabled && Feature.active?(:bundle_combined_receipt, user)
  end

  # Whether buyers of this bundle get a page of its own, with the bundle's files and then its products.
  # Without one, the bundle opens in the buyer's Library, which shows only the products.
  def has_bundle_page?
    is_bundle? && Feature.active?(:bundle_pages, user) && has_files?
  end

  # Whether buyers should be offered a per-seat quantity for this product's license.
  # Calls are excluded even when the is_multiseat_license flag is set (which can happen
  # via the API or data that predates the editor hiding the toggle for calls): a call
  # books exactly one slot per purchase, so a seat count would conflict with scheduling.
  # Read this instead of the raw flag anywhere that decides whether to show or apply seats.
  def multiseat_license_enabled?
    is_multiseat_license? && native_type != NATIVE_TYPE_CALL
  end

  def license_device_limit=(value)
    set_json_data_for_attr("license_device_limit", ActiveModel::Type::Integer.new.cast(value))
  end

  def enforced_license_device_limit
    license_device_limit if license_device_limit && Feature.active?(:license_device_limit, user)
  end

  def eligible_for_installment_plans?
    ProductInstallmentPlan.eligible_for_product?(self)
  end

  def allow_installment_plan?
    installment_plan.present?
  end

  def has_downloadable_content?
    return false unless has_files?

    return false if stream_only?

    true
  end

  def customize_file_per_purchase?
    # Add other forms of per-purchase file customizations here (e.g. video watermark).
    has_stampable_pdfs?
  end

  def allow_parallel_purchases?
    return false if native_type == NATIVE_TYPE_CALL

    # A returning member can still take a seat on a retired version.
    return max_purchase_count.nil? && !base_variants.where.not(max_purchase_count: nil).exists? if is_legacy_subscription?

    !max_purchase_count?
  end

  def link
    self
  end

  # host: lets a caller serving the page on one of the seller's other hosts (their live custom
  # domain) keep the link on that host — /l/:id is routed under UserCustomDomainConstraint too,
  # so the same path resolves there.
  def long_url(recommended_by: nil, recommender_model_name: nil, include_protocol: true, layout: nil, affiliate_id: nil, query: nil, code: nil, autocomplete: false, host: nil)
    host ||= user.subdomain_with_protocol || UrlService.domain_with_protocol
    options = { host: }
    options[:recommended_by] = recommended_by if recommended_by.present?
    options[:recommender_model_name] = recommender_model_name if recommender_model_name.present?
    options[:layout] = layout if layout.present?
    options[:query] = query if query.present?
    options[:affiliate_id] = affiliate_id if affiliate_id.present?
    options[:code] = code if code.present?
    options[:autocomplete] = "true" if autocomplete

    product_long_url = Rails.application.routes.url_helpers.short_link_url(general_permalink, options)
    product_long_url.sub!(/\A#{PROTOCOL}:\/\//o, "") unless include_protocol
    product_long_url
  end

  def thumbnail_or_cover_url
    thumbnail_alive&.url || display_asset_previews.find(&:image_url?)&.url
  end

  def for_email_thumbnail_url
    thumbnail_alive&.url ||
      ActionController::Base.helpers.image_url("native_types/thumbnails/#{native_type}.png")
  end

  # Both of these parse and sanitize the whole description, and one rendered product page asks for
  # them several times (props, meta description, JSON-LD), so memoize them per description value.
  def plaintext_description
    return "" if description.blank?
    return @plaintext_description if defined?(@plaintext_description) && @plaintext_description_source == description

    @plaintext_description_source = description
    @plaintext_description =
      # to_text separates block elements — sanitize(tags: []) fused "</h2><p>" into
      # "What you getA 25-page guide" — and decodes entities, so callers get real text
      # rather than "Fish &amp; Chips".
      Loofah.fragment(description).to_text(encode_special_chars: false).squish
  end

  def html_safe_description
    return unless description.present?
    return @html_safe_description if defined?(@html_safe_description) && @html_safe_description_source == description

    @html_safe_description_source = description
    @html_safe_description = Rinku.auto_link(sanitize(MediaEmbeds::LegacyEmbeds.rewrite(description), scrubber: description_scrubber), :all, 'target="_blank" rel="noopener noreferrer nofollow"').html_safe
  end

  def to_param
    unique_permalink
  end

  def twitter_share_url
    twitter_url(long_url, social_share_text)
  end

  def social_share_text
    if user.twitter_handle.present?
      return "I pre-ordered #{name} from @#{user.twitter_handle} on @Gumroad" if is_in_preorder_state

      "I got #{name} from @#{user.twitter_handle} on @Gumroad"
    else
      return "I pre-ordered #{name} on @Gumroad" if is_in_preorder_state

      "I got #{name} on @Gumroad"
    end
  end

  def self.human_attribute_name(attr, _)
    case attr
    when "discover_fee_per_thousand" then "Gumroad fee"
    when "native_type" then "Product type"
    else super
    end
  end

  def file_info_for_product_page
    removed_file_info_attributes = self.removed_file_info_attributes
    multifile_aware_product_file_info.delete_if { |key, _value| removed_file_info_attributes.include?(key) }
  end

  # Public: Returns the file info (size, dimensions, etc) if there's only one file associated with this product.
  # A bundle's own files are not what its page describes — buyers get its members' files — so one of
  # them must not stand in for the bundle's size.
  def multifile_aware_product_file_info
    return {} if is_bundle?

    multifile_aware_product_file_info = {}
    if alive_product_files.count == 1
      multifile_aware_product_file_info = alive_product_files.first.file_info(require_shipping)
    end
    multifile_aware_product_file_info
  end

  def single_unit_currency?
    currency.key?("single_unit")
  end

  # True when the product, a live variant or SKU, or a product inside a bundle has a sales cap.
  # Checkout offers no voucher method (Multibanco) on such a cart: an unpaid voucher keeps its
  # purchase in_progress, which counts against the cap for up to 7 days.
  def inventory_limited?
    return true unless max_purchase_count.nil?
    return true if variants_or_skus.where.not(max_purchase_count: nil).exists?
    return false unless is_bundle?

    bundle_products.alive.includes(:product, :variant).any? do
      _1.product.inventory_limited? || !_1.variant&.max_purchase_count.nil?
    end
  end

  # Profile cards load the counts in bulk. Checkout must read the committed counts again.
  def remaining_for_sale_count(use_loaded_counts: false)
    return 0 unless variants_available?(use_loaded_counts:)
    return tiers.first.quantity_left(use_loaded_counts:) if tiers.size == 1

    minimum_bundle_product_quantity_left = if is_bundle?
      alive_bundles = if bundle_products.loaded?
        bundle_products.select(&:alive?)
      else
        bundle_products.alive
      end
      alive_bundles.flat_map do
        [_1.product.remaining_for_sale_count(use_loaded_counts:), _1.variant&.quantity_left(use_loaded_counts:)]
      end.compact.min
    end

    product_quantity_left = unless max_purchase_count.nil?
      sold = use_loaded_counts ? sales_count_for_inventory_cache : sales_count_for_inventory
      max_purchase_count - sold.to_i
    end

    quantity_left = [product_quantity_left, minimum_bundle_product_quantity_left].compact.min
    return if quantity_left.nil?

    [quantity_left, 0].max
  end

  def remaining_call_availabilities
    Product::ComputeCallAvailabilitiesService.new(self).perform
  end

  def options
    skus_enabled? ? option_records.map(&:to_option_for_product) : option_records.map(&:to_option)
  end

  # The SKU or Variant records behind #options, in the same order.
  def option_records
    if skus_enabled?
      skus_alive_not_default.to_a
    elsif variant_categories_alive.any?
      first_category = variant_categories_alive.first
      if alive_variants.loaded?
        alive_variants
          .select { |v| v.variant_category_id == first_category.id }
          .sort_by { |v| [v.position_in_category.nil? ? 0 : 1, v.position_in_category.to_i, v.created_at || Time.at(0)] }
      else
        variants.where(variant_category: first_category).in_order.alive.to_a
      end
    else
      []
    end
  end

  def variants_or_skus
    skus_enabled? ? skus.not_is_default_sku.alive : alive_variants
  end

  def recurrences
    return nil unless is_recurring_billing

    enabled_prices = prices.alive.is_buy.select { |price| BasePrice::Recurrence.number_of_months_in_recurrence(price.recurrence) }
    reminders_on = Feature.active?(:membership_renewal_reminders, user)
    enabled = enabled_prices.sort_by { |price| BasePrice::Recurrence.number_of_months_in_recurrence(price.recurrence) }.map { |price| { recurrence: price.recurrence, price_cents: price.price_cents, id: price.external_id, renewal_reminder_days: reminders_on ? BasePrice::Recurrence.renewal_reminder_lead_days(price.recurrence) : [] } }
    default = default_price_recurrence&.recurrence || enabled.first&.fetch(:recurrence, nil)
    return nil if default.nil?

    # A trial's first charge gets only the trial-ending email; renewal reminders start after it.
    free_trial_reminder_days = Subscription::FREE_TRIAL_EXPIRING_REMINDER_EMAIL.in_days.to_i if reminders_on && free_trial_enabled?
    { default:, enabled:, free_trial_reminder_days: }
  end

  def rental
    return unless rentable?

    price_cents = rental_price_cents
    return if price_cents.nil?

    { price_cents:, rent_only: rent_only? }
  end

  def is_legacy_subscription?
    !is_tiered_membership && is_recurring_billing
  end

  def sales_count_for_inventory
    # Read the column fresh from the DB, not this instance's loaded attribute: the
    # counter-cache callbacks bump it with `update_all` (no in-memory sync), so a stale
    # Link could under/over-report during a concurrent purchase. Inventory protection
    # (Purchase#sold_out, under the per-product semaphore) depends on the committed value.
    return sales_count_for_inventory_cache unless persisted?

    self.class.where(id: id).pick(:sales_count_for_inventory_cache)
  end

  def variants_available?(use_loaded_counts: false)
    return true if variant_categories_alive.empty?

    variant_categories_alive.any? { _1.available?(use_loaded_counts:) }
  end

  # Returns a visible (non-deleted) product identified by a permalink.
  #
  # Params:
  # +general_permalink+ - unique or custom permalink to locate the product by
  # +user+ - if passed, the search will be scoped to this user's products only.
  #          if not passed, the search will return the earliest product by unique or custom permalink.
  #                         NOTE: a custom permalink can match different products by different sellers,
  #                         this option should only be used to support legacy URLs.
  def self.fetch_leniently(general_permalink, user: nil)
    live_match = Link.by_user(user).visible.by_general_permalink(general_permalink).order(created_at: :asc, id: :asc).first
    return live_match if live_match.present?

    legacy_redirect = Link.by_user(user).visible.find_by(id: LegacyPermalink.select(:product_id).where(permalink: general_permalink))
    return legacy_redirect if legacy_redirect.present? || user.blank?

    # A seller-scoped row fills collisions the global legacy table cannot
    # represent without taking precedence from its established mappings.
    Link.by_user(user).visible.find_by(
      id: ProductPermalinkRedirect.select(:product_id).where(seller_id: user.id, permalink: general_permalink)
    )
  end

  def self.fetch(unique_permalink, user: nil)
    Link.by_user(user).visible.find_by(unique_permalink:)
  end

  def analytics_script_token
    self.class.analytics_view_verifier.generate({ product_id: id }, purpose: ANALYTICS_SCRIPT_TOKEN_PURPOSE)
  end

  def analytics_script_token?(token)
    payload = self.class.analytics_view_verifier.verified(token.to_s, purpose: ANALYTICS_SCRIPT_TOKEN_PURPOSE)
    payload.is_a?(Hash) && payload["product_id"] == id
  end

  def analytics_view_token(source_url:, event_id: SecureRandom.uuid)
    self.class.analytics_view_verifier.generate({ product_id: id, source_url: source_url.to_s, event_id: }, purpose: ANALYTICS_VIEW_TOKEN_PURPOSE, expires_in: 10.minutes)
  end

  def analytics_view_token?(token, source_url:)
    analytics_view_token_payload(token, source_url:).present?
  end

  def analytics_view_token_payload(token, source_url:)
    payload = self.class.analytics_view_verifier.verified(token.to_s, purpose: ANALYTICS_VIEW_TOKEN_PURPOSE)
    payload if payload.is_a?(Hash) && payload["product_id"] == id && payload["source_url"] == source_url.to_s && payload["event_id"].present?
  end

  def self.analytics_view_verifier
    Rails.application.message_verifier(:product_analytics_view)
  end

  def can_gift?
    # Gifting is off for pre-orders (the gift flow assumes an immediately chargeable
    # purchase) and for sellers who have disabled the checkout gift option on their
    # checkout settings page (gumroad-private#1191).
    !is_in_preorder_state && !user.gifting_disabled?
  end

  def time_fields
    fields = attributes.keys.keep_if { |key| key.include?("_at") && send(key) }
    fields << "last_partner_sync" if last_partner_sync
    fields
  end

  def general_permalink
    custom_permalink.presence || unique_permalink
  end

  def matches_permalink?(permalink)
    permalink.present? && (permalink.downcase == unique_permalink.downcase || permalink.downcase == custom_permalink&.downcase)
  end

  def permalink_overlaps_with_other_sellers?
    permalinks = [unique_permalink.presence, custom_permalink.presence].compact
    products_by_other_sellers = Link.where.not(user_id:)
    products_by_other_sellers.where(unique_permalink: permalinks).or(products_by_other_sellers.where(custom_permalink: permalinks)).present?
  end

  def add_removed_file_info_attributes(removed_file_info_attributes)
    self.json_data ||= {}
    if self.json_data["removed_file_info_attributes"]
      self.json_data["removed_file_info_attributes"].concat(removed_file_info_attributes)
    else
      self.json_data["removed_file_info_attributes"] = removed_file_info_attributes
    end
  end

  def removed_file_info_attributes
    removed_file_info_attributes = self.json_data.present? ? self.json_data["removed_file_info_attributes"] : []
    if removed_file_info_attributes.present?
      removed_file_info_attributes.map(&:to_sym)
    else
      []
    end
  end

  def save_shipping_destinations!(shipping_destinations)
    shipping_destinations ||= []
    deduped_destinations = shipping_destinations.uniq { |destination| destination["country_code"] }

    if deduped_destinations.size != shipping_destinations.size
      errors.add(:base, "Sorry, shipping destinations have to be unique.")
      raise LinkInvalid, "Sorry, shipping destinations have to be unique."
    end

    remaining_shipping_destinations = self.shipping_destinations.alive.pluck(:id)

    # Cannot empty out shipping destinations for a published physical product
    if alive? && (shipping_destinations.empty? || shipping_destinations.first == "")
      errors.add(:base, no_shipping_destination_message)
      raise LinkInvalid, no_shipping_destination_message
    end

    shipping_destinations.each do |destination|
      next if destination.try(:[], "country_code").blank?

      shipping_destination = ShippingDestination.find_or_create_by(country_code: destination["country_code"], link_id: id)
      # TODO: :product_edit_react cleanup
      one_item_rate_cents = destination["one_item_rate_cents"]
      multiple_items_rate_cents = destination["multiple_items_rate_cents"]
      one_item_rate_cents ||= string_to_price_cents(price_currency_type, destination["one_item_rate"])
      multiple_items_rate_cents ||= string_to_price_cents(price_currency_type, destination["multiple_items_rate"])

      begin
        shipping_destination.one_item_rate_cents = one_item_rate_cents
        shipping_destination.multiple_items_rate_cents = multiple_items_rate_cents
        shipping_destination.deleted_at = nil
        shipping_destination.is_virtual_country = ShippingDestination::Destinations::VIRTUAL_COUNTRY_CODES.include?(shipping_destination.country_code)

        self.shipping_destinations << shipping_destination

        # only write to DB if changing attribute
        shipping_destination.save! if shipping_destination.changed?

        remaining_shipping_destinations.delete(shipping_destination.id)
      rescue ActiveRecord::RecordNotUnique => e
        errors.add(:base, "Sorry, shipping destinations have to be unique.")
        raise e
      end
    end

    record_deactivation_timestamp = Time.current
    # Deactivate the remaining shipping destinations that were not echo'ed back
    remaining_shipping_destinations.each do |id|
      ShippingDestination.find(id).update(deleted_at: record_deactivation_timestamp)
    end
  end

  # Full replacement of the exception list, like `save_shipping_destinations!`: the editor sends
  # the whole list, so anything absent is dropped.
  def save_shipping_exclusions!(country_codes)
    country_codes = Array(country_codes).map { _1.to_s.strip }.reject(&:blank?).uniq
    unexcludable = country_codes - ShippingExclusion.excludable_country_codes

    if unexcludable.present?
      message = "Sorry, #{unexcludable.to_sentence} cannot be excluded from shipping."
      errors.add(:base, message)
      raise LinkInvalid, message
    end

    # Checkout reads an empty coverage list as "no shipping restriction" and offers every
    # country, so a product that excludes everything it ships to would show a normal checkout
    # where every purchase then fails. Refuse that state rather than persisting it.
    covered = shipping_destinations.alive.flat_map { |shipping_destination| shipping_destination.country_or_countries.keys }.uniq
    if country_codes.present? && covered.present? && (covered - country_codes).empty?
      message = "You've excluded every country this product ships to. Remove an excluded country or add a shipping destination."
      errors.add(:base, message)
      raise LinkInvalid, message
    end

    shipping_exclusions.where.not(country_code: country_codes).delete_all
    (country_codes - shipping_exclusions.pluck(:country_code)).each do |country_code|
      shipping_exclusions.create!(country_code:)
    end
    shipping_exclusions.reset
  end

  def shipping_excluded_country_codes
    shipping_exclusions.order(:country_code).pluck(:country_code)
  end

  def excludes_shipping_to?(country_code)
    return false if country_code.blank?

    shipping_exclusions.exists?(country_code:)
  end

  # Country codes a physical product can actually ship to: the union of its destinations, minus
  # its exclusions. Digital products have no shipping surface. `restrict_to_supported_countries:
  # false` keeps an existing subscriber's country on the manage page, where they update their card.
  def shippable_country_codes(restrict_to_supported_countries: true)
    if (printed_copies = printed_bundle_products).any?
      return printed_copies.map { _1.product.shippable_country_codes(restrict_to_supported_countries:) }.reduce(:&)
    end
    return [] unless is_physical || sells_printed_editions?

    included = shipping_destinations.alive.flat_map { |shipping_destination| shipping_destination.country_or_countries.keys }
    shippable = included.uniq - shipping_excluded_country_codes
    if restrict_to_supported_countries && Product::Shipping.restricted_to_supported_countries?
      shippable &= Product::Shipping::SUPPORTED_COUNTRY_CODES
    end
    shippable
  end

  # Where a new buyer of this product can live. A version's own limit is in its option, but a bundle has no
  # option for its printed copies. Publishing does not ask this, because the limit goes away while Lulu checks a new file.
  def buyer_country_codes
    printed_copies = printed_bundle_products
    return shippable_country_codes if printed_copies.empty?

    printed_copies.map { _1.variant.shippable_country_codes(quantity: _1.quantity) }.reduce(:&)
  end

  # Asks the database, because the editor saves versions and shipping in the same request.
  def sells_printed_editions?
    BaseVariant.printed_editions_allowed?(self) && alive_variants.is_printed_edition.exists?
  end

  # The printed copies a bundle includes. A bundle has no shipping settings of its own, so each copy
  # ships where its own product ships, at that product's rate.
  def printed_bundle_products
    return [] unless is_bundle?

    bundle_products.alive.printed_editions.includes(:product, :variant).select(&:ships_as_printed_edition?)
  end

  # What earlier buyers of a bundle can be given for free. They gave no address and paid no shipping, so
  # a printed copy added later is for new buyers only.
  def bundle_products_for_earlier_buyers
    # Disabling printed sales must not grant past buyers copies they never paid to ship.
    bundle_products.alive.where.not(id: bundle_products.alive.printed_editions.select(:id))
  end

  # USD cents to ship one sale, or nil when a part of it can't ship to the country.
  # rate - the exchange rate already read for this product's currency.
  # versions - the versions being bought. When Lulu prints one, the buyer pays Lulu's rate and not the seller's.
  def shipping_cents_to(country_code, quantity:, printed_edition: false, rate: nil, versions: [], zip_code: nil)
    printed_copies = printed_edition ? printed_bundle_products : []
    if printed_copies.any?
      amounts = printed_copies.map do |printed_copy|
        copy = printed_copy.product
        copy.shipping_cents_to(
          country_code,
          quantity: quantity * printed_copy.quantity,
          printed_edition: true,
          rate: (rate if copy.price_currency_type == price_currency_type),
          versions: [printed_copy.variant],
          zip_code:
        )
      end
      return amounts.include?(nil) ? nil : amounts.sum
    end

    destination = ShippingDestination.for_product_and_country_code(product: self, country_code:, printed_edition:)
    return if destination.nil?

    lulu_edition = versions.filter_map(&:current_lulu_edition).first
    if lulu_edition
      return if versions.many?(&:ships_as_printed_edition?)

      return lulu_edition.shipping_cents_to(country_code, quantity:, zip_code:)
    end

    destination.calculate_shipping_rate(quantity:, currency_type: price_currency_type, rate:)
  end

  # Lulu prints a copy only from files it accepted. Without this error the buyer is told to change the address, which does not help.
  def lulu_files_error(versions:)
    versions = printed_bundle_products.map(&:variant) if is_bundle?
    return if versions.filter_map(&:current_lulu_edition).all?(&:ready?)

    [PurchaseErrorCode::LULU_FILES_NOT_READY, "We can't print and ship #{name} right now. Try again later."]
  end

  # Check the parcel limit without pricing shipping again. A bundle has to fit every book's limit.
  def lulu_shipping_error(country_code, versions:, quantity:, zip_code:)
    limits = if is_bundle?
      printed_bundle_products.filter_map do |copy|
        edition = copy.variant.current_lulu_edition
        edition.shipping_limit_to(country_code, zip_code:) / copy.quantity if edition
      end
    else
      versions.filter_map { _1.current_lulu_edition&.shipping_limit_to(country_code, zip_code:) }
    end
    # Checkout quotes one version per product. A bundle prices each book separately.
    if !is_bundle? && limits.any? && versions.many?(&:ships_as_printed_edition?)
      return [PurchaseErrorCode::MISSING_VARIANTS, "Choose one printed version of this product."]
    end
    limit = limits.min
    return if limit.nil? || quantity.to_i <= limit

    if limit.zero?
      [PurchaseErrorCode::NO_SHIPPING_COUNTRY_CONFIGURED, "#{name} can't ship to this ZIP code. Try a different shipping address."]
    else
      [PurchaseErrorCode::INVALID_QUANTITY, "Too many copies of #{name} to ship in one order. Please lower the quantity to #{limit}."]
    end
  end

  # quantity - the copies in one item: a bundle can hold more than one copy of a book.
  # new_sale - Lulu's limits are for new sales only. A sale already made keeps shipping where it was sold.
  def ships_to?(country_code, printed_edition: false, versions: [], quantity: 1, new_sale: true)
    printed_copies = printed_edition ? printed_bundle_products : []
    if printed_copies.any?
      return printed_copies.all? { _1.product.ships_to?(country_code, printed_edition: true, versions: [_1.variant], quantity: _1.quantity, new_sale:) }
    end
    return false if new_sale && !versions.filter_map(&:current_lulu_edition).all? { country_code.in?(_1.shippable_country_codes(quantity:)) }

    ShippingDestination.for_product_and_country_code(product: self, country_code:, printed_edition:).present?
  end

  # A book can still ship in a live bundle when the seller unpublishes the book itself.
  def enforce_bundle_shipping_destinations!
    BundleProduct.alive.printed_editions.where(product: self).includes(:bundle).each do |member|
      member.bundle.enforce_shipping_destinations_presence! if member.bundle.published?
    end
  end

  def enforce_shipping_destinations_presence!
    printed_edition = sells_printed_editions? || printed_bundle_products.any?
    return unless is_physical || printed_edition
    # Not just destinations: a destination the product excludes still leaves nothing to ship to.
    return if shippable_country_codes.present?

    message = if is_bundle? && printed_edition
      if Product::Shipping.restricted_to_supported_countries?
        "Your bundle needs a country that every printed edition in it can ship to: the United States, Canada, or the United Kingdom. Add it in each product's shipping settings."
      else
        "Your bundle needs a country that every printed edition in it can ship to. Add it in each product's shipping settings."
      end
    elsif Product::Shipping.restricted_to_supported_countries? && shipping_destinations.alive.exists?
      "#{printed_edition ? "Printed editions" : "Physical products"} can only ship to the United States, Canada, and the United Kingdom. Add one of those as a shipping destination."
    else
      no_shipping_destination_message
    end
    errors.add(:base, message)
    raise LinkInvalid, message
  end

  def save_default_sku!(sku_id, custom_sku)
    sku = skus.find_by_external_id(sku_id)
    sku.update!(custom_sku:) unless sku.nil?
  end

  def sku_title
    variant_categories_alive.present? ? variant_categories_alive.map(&:title).join(" - ") : "Version"
  end

  def variant_list(seller = nil)
    return { categories: [], skus: [], skus_enabled: } if variant_categories_alive.empty?

    variants = { categories:
      variant_categories_alive.each_with_index.map do |category, i|
        {
          id: category.external_id,
          i:,
          name: category.title,
          options:
            category.variants.in_order.alive.map do |variant|
              variant.as_json(for_views: true, for_seller: seller.present? && (seller == user || seller.is_team_member?))
            end
        }
      end }

    if skus_enabled
      variants[:skus] = skus.not_is_default_sku.alive.map do |sku|
        sku.as_json(for_views: true)
      end
      variants[:skus_title] = sku_title
      variants[:skus_enabled] = true
    end

    variants
  end

  def reorder_previews(preview_positions)
    asset_previews.alive.each do |preview|
      position = preview_positions[preview.guid].try(:to_i)
      if preview.position != position
        preview.position = position
        preview.save!
      end
    end
  end

  def find_offer_code(code:)
    offer_codes.alive.find_by_code(code) || universal_offer_codes.find_by_code(code)
  end

  # The code that applies with no ?code= in the URL. An explicit per-product default wins over
  # the seller's shop-wide auto-apply code only while buyers can still redeem it; a lapsed one
  # would otherwise hold this product at full price through the shop-wide sale.
  def effective_default_offer_code
    # Checkout pins a default where the buyer can't remove it, so a new-customer default would
    # block every returning buyer; the repairs clear these, and nothing prices with one meanwhile.
    explicit = default_offer_code unless default_offer_code&.new_customers_only?
    auto_code = user.auto_apply_offer_code_for(self)
    return explicit if auto_code.nil?
    return auto_code if explicit.nil?

    # In-memory checks only: scope detachment (default_offer_code_detached?) costs a query per
    # product on card pages, and OfferCode#repair_detached_default_discounts clears those defaults.
    # An existing-customers-only default cannot price the page for an unknown buyer, so the sale
    # takes over here; BestOfferCodeService still weighs it against the sale for a buyer who qualifies.
    redeemable = !explicit.deleted? && explicit.code.present? && !explicit.inactive? && !explicit.existing_customers_only? &&
                 explicit.is_currency_valid?(self) && default_offer_code_uses_left?(explicit)
    redeemable ? explicit : auto_code
  end

  # The label for a discount produced by the seller's auto-applied code; "Sale" when they set none.
  def auto_apply_sale_label
    code = effective_default_offer_code
    return if code.nil? || code != user.auto_apply_offer_code_for(self)

    code.sale_label.presence || OfferCode::DEFAULT_SALE_LABEL
  end

  # A default discount buyers can no longer redeem: the code was deleted,
  # carries no code (checkout resolves defaults by code, and legacy rows could
  # point at codeless upsell discounts), or stopped applying to this product.
  # Checkout refuses such a discount while card surfaces still quote it. A new-customer code
  # counts too: as a default it can't be removed at checkout, so returning buyers couldn't pay.
  def default_offer_code_detached?
    return false if default_offer_code_id.nil?

    default_offer_code.nil? || default_offer_code.deleted? || default_offer_code.code.blank? || default_offer_code.new_customers_only? ||
      !default_offer_code.applicable?(self)
  end

  def find_offer_code_by_external_id(external_id)
    offer_codes.alive.find_by_external_id(external_id) ||
      user.offer_codes.universal_with_matching_currency(price_currency_type).alive.find_by_external_id(external_id)
  end

  # Public: Universal offer codes that apply to this product: matching currency and not excluding it.
  def universal_offer_codes
    user.offer_codes.universal_with_matching_currency(price_currency_type).alive.not_excluding_product(self)
  end

  # Public: Find all alive offer codes associated with product and user in order of created at.
  #
  # Returns list of offer codes.
  # Pass exclude_new_customers_only to drop those codes before the search and limit apply.
  def product_and_universal_offer_codes(query = nil, limit = nil, reverse = false, exclude_new_customers_only: false)
    product_codes = offer_codes.alive
    universal_codes = universal_offer_codes
    if exclude_new_customers_only
      product_codes = product_codes.where(new_customers_only: false)
      universal_codes = universal_codes.where(new_customers_only: false)
    end

    if query.present?
      product_codes = product_codes.search_by_name_or_code(query, reverse:)
      universal_codes = universal_codes.search_by_name_or_code(query, reverse:)
    end

    combined_codes = (product_codes + universal_codes).sort_by(&:created_at)
    combined_codes.reverse! if reverse
    limit ? combined_codes.first(limit) : combined_codes
  end

  def purchase_info_for_product_page(requested_user, browser_guid, purchase_id: nil, purchase_email_digest: nil)
    # Review reminder emails for bundles link to this product page with the purchase's
    # external id and email digest in the URL, because a buyer opening the email may not
    # be signed in (and may be on a different browser than the one they bought on). The
    # digest is an HMAC of the purchase id + email, so presenting a matching pair proves
    # the visitor received the email for that purchase — the same check
    # ProductReviewsController#set performs before accepting a review.
    digest_purchase = purchase_for_email_digest(purchase_id, purchase_email_digest)
    return digest_purchase.purchase_info if digest_purchase

    return nil unless requested_user || browser_guid

    eligible_purchases = Purchase.none
    eligible_purchases = requested_user.purchases.where(link: self) if requested_user

    # Whether the purchase we end up returning belongs to the signed-in visitor rather
    # than merely to whoever is using this browser. Captured before the browser_guid
    # fallback below replaces the relation, because it decides whether the license key
    # may travel to the page (see the strip below).
    matched_signed_in_purchaser = eligible_purchases.present?

    # When a gift purchase is made, we set the same browser_guid for the gifter and giftee purchases.
    # When fetching purchases using browser_guid, exclude gift receiver purchases so that we won't show
    # the giftee purchase to gifter on the same browser.
    eligible_purchases = sales.not_is_gift_receiver_purchase.where(browser_guid:, purchaser_id: nil) if browser_guid && eligible_purchases.blank?

    eligible_purchases = if is_in_preorder_state
      eligible_purchases.preorder_authorization_successful_or_gift
    else
      eligible_purchases.successful_gift_or_nongift.not_fully_refunded.not_chargedback_or_chargedback_reversed.not_additional_contribution
    end

    bought_purchase = eligible_purchases.not_is_gift_sender_purchase.last
    return nil if bought_purchase.nil? || bought_purchase.rental_expired?

    info = bought_purchase.purchase_info
    # The license key is a credential, and the product page is public. Keep it only when
    # we know WHO the visitor is: a signed-in purchaser, or someone presenting the HMAC'd
    # purchase id + email digest from their own email (handled above). A purchase matched
    # by the _gumroad_guid cookie alone proves nothing about identity — anyone on a shared
    # or public browser would otherwise see the previous buyer's key.
    matched_signed_in_purchaser ? info : info.except(:license_key)
  end

  # True when the visitor presents a review-reminder link for this product: a purchase
  # external id together with that purchase's email digest. The custom-HTML landing page
  # has no review form, so the product page lets a verified review link skip it.
  def review_link_purchase?(purchase_id, purchase_email_digest)
    purchase_for_email_digest(purchase_id, purchase_email_digest).present?
  end

  def save_duration!(duration)
    self.duration_in_months = duration.present? ? duration.to_i : nil
    save!
  end

  def confirmed_collaborator
    confirmed_collaborators.alive.take
  end
  alias_method :collaborator, :confirmed_collaborator

  def collaborator_for_display
    confirmed_collaborator.affiliate_user if confirmed_collaborator&.show_as_co_creator_for_product?(self)
  end

  def percentage_revenue_cut_for_user(user)
    is_seller = user.id == user_id

    if !is_collab? || confirmed_collaborator.blank?
      return is_seller ? 100 : 0
    end

    collaborator_percentage_cut = product_affiliates
      .find_by(affiliate: confirmed_collaborator)
      .affiliate_percentage

    if is_seller
      100 - collaborator_percentage_cut
    elsif user.id == confirmed_collaborator.affiliate_user_id
      collaborator_percentage_cut
    else
      0
    end
  end

  def current_base_variants
    BaseVariant.alive.where("link_id = ? OR variant_category_id IN (?)", id, variant_categories_alive.pluck(:id))
  end

  def base_variants
    BaseVariant.where("link_id = ? OR variant_category_id IN (?)", id, variant_categories.pluck(:id))
  end

  def custom_attributes
    self.json_data.present? && self.json_data["custom_attributes"].present? ? self.json_data["custom_attributes"] : []
  end

  # The seller's explicit Share-tab answers. `taxonomy_attribute_values` below layers inferred
  # values underneath these for filtering/indexing; this raw accessor is what the editor writes
  # to and what a re-run of the classifier must never overwrite (gumroad-private#1788: "a
  # seller's explicit answer always wins").
  def seller_taxonomy_attribute_values
    self.json_data.present? && self.json_data["taxonomy_attribute_values"].present? ? self.json_data["taxonomy_attribute_values"] : {}
  end

  # Classifier output, stored separately from `seller_taxonomy_attribute_values` so a backfill
  # or a registry change can re-run and wholesale-replace this key without touching anything a
  # seller typed in.
  def inferred_taxonomy_attribute_values
    self.json_data.present? && self.json_data["inferred_taxonomy_attribute_values"].present? ? self.json_data["inferred_taxonomy_attribute_values"] : {}
  end

  # Merged view used for filtering, indexing, and the product page: inferred values fill gaps,
  # seller values always take priority over them.
  def taxonomy_attribute_values
    inferred_taxonomy_attribute_values.merge(seller_taxonomy_attribute_values)
  end

  def save_taxonomy_attribute_values(argument)
    submitted_values = (argument || {}).to_h
    values = taxonomy_attributes_for_current_taxonomy.each_with_object({}) do |attribute, normalized_values|
      value = attribute.normalize_value(submitted_values[attribute.name])
      normalized_values[attribute.name] = value if value.present?
    end

    self.json_data ||= {}
    self.json_data["taxonomy_attribute_values"] = values
    saved = save
    enqueue_index_update_for(["taxonomy_attribute_filters"]) if saved
    saved
  end

  # Called by the classifier (on create/update and by the backfill), never by the editor.
  # Normalizes through the same attribute-definition rules as seller input so a bad classifier
  # guess can't write a value the enum/boolean/number validators would have rejected.
  def save_inferred_taxonomy_attribute_values(argument)
    submitted_values = (argument || {}).to_h
    values = taxonomy_attributes_for_current_taxonomy.each_with_object({}) do |attribute, normalized_values|
      value = attribute.normalize_value(submitted_values[attribute.name])
      normalized_values[attribute.name] = value if value.present?
    end

    self.json_data ||= {}
    self.json_data["inferred_taxonomy_attribute_values"] = values
    saved = save
    enqueue_index_update_for(["taxonomy_attribute_filters"]) if saved
    saved
  end

  def taxonomy_attribute_filter_tokens
    values = taxonomy_attribute_values
    taxonomy_attributes_for_current_taxonomy.filter_map { |attribute| attribute.filter_token_for(values[attribute.name]) }
  end

  def taxonomy_attributes_for_current_taxonomy
    taxonomy&.taxonomy_attributes || TaxonomyAttribute.none
  end

  def checkout_custom_fields
    if association(:global_checkout_custom_fields).loaded? &&
       association(:product_checkout_custom_fields).loaded?
      global_checkout_custom_fields.to_a.concat(product_checkout_custom_fields.to_a)
    else
      user.custom_fields.not_is_post_purchase.global.to_a.concat(custom_fields.not_is_post_purchase)
    end
  end

  def custom_field_descriptors
    checkout_custom_fields.map do |custom_field|
      {
        id: custom_field.external_id,
        type: custom_field.type,
        name: custom_field.name,
        required: custom_field.required,
        collect_per_product: custom_field.collect_per_product,
      }
    end
  end

  %w[custom_summary custom_button_text_option custom_attributes purchase_terms].each do |method_name|
    define_method "save_#{method_name}" do |argument|
      self.json_data ||= {}
      self.json_data[method_name] = argument
      save
    end
  end

  %w[custom_summary custom_button_text_option purchase_terms].each do |method_name|
    define_method method_name do
      self.json_data.present? ? self.json_data[method_name] : nil
    end
  end

  def has_third_party_analytics?(location)
    alive_third_party_analytics.where(location: [location, "all"]).present? || user.third_party_analytics.universal.alive.where(location: [location, "all"]).present?
  end

  def default_price_recurrence
    alive_prices.find(&:is_default_recurrence?)
  end

  def has_adult_keywords?
    AdultKeywordDetector.adult?(name) || AdultKeywordDetector.adult?(description) || user.adult_keyword_profile_match.present?
  end
  alias_method :has_adult_keywords, :has_adult_keywords?

  # Public: Check if a zip archive should ever be generated for this product (in general, not
  # for a specific purchase). False for rent_only or stampable-PDF products, since neither
  # produces downloadable files.
  def is_downloadable?
    purchase_type != "rent_only" && !has_stampable_pdfs? && has_downloadable_content?
  end

  def has_content?
    (has_product_level_rich_content? ? alive_rich_contents : alive_variants.flat_map(&:alive_rich_contents)).any? { _1.description.any? }
  end

  def has_offer_codes?
    user.display_offer_code_field && (offer_codes.alive.present? || universal_offer_codes.present?)
  end

  def statement_description
    user.name_or_username || "Gumroad"
  end

  def gumroad_amount_for_paypal_order(amount_cents:, affiliate_id: nil, vat_cents: 0, was_recommended: false)
    # Volume rate applies to direct sales only (recommended keeps the full discover
    # rate). This path has always ignored custom_fee_per_thousand; unchanged here.
    fee_per_thousand = if !was_recommended && user.high_volume_seller_fee?
      User::HIGH_VOLUME_FEE_PER_THOUSAND
    else
      Purchase::GUMROAD_FLAT_FEE_PER_THOUSAND
    end

    if was_recommended
      gumroad_fee_cents = (amount_cents * (fee_per_thousand + discover_fee_per_thousand - Purchase::GUMROAD_DISCOVER_EXTRA_FEE_PER_THOUSAND)) / 1000
    else
      gumroad_fee_cents = (amount_cents * fee_per_thousand) / 1000
    end

    affiliate_fee_cents = if
      affiliate_id.present? &&
      (affiliate = Affiliate.find_by(id: affiliate_id)) &&
      affiliate&.eligible_for_purchase_credit?(product: link, was_recommended:)

      ((affiliate.affiliate_basis_points / 10_000.0) * amount_cents).floor
    else
      0
    end

    gumroad_fee_cents + affiliate_fee_cents + vat_cents
  end

  def free_trial_details
    return nil unless free_trial_enabled?
    { duration: { amount: free_trial_duration_amount, unit: free_trial_duration_unit } }
  end

  def free_trial_duration
    return nil unless free_trial_enabled?
    free_trial_duration_amount.public_send(free_trial_duration_unit)
  end

  def rated_as_adult?
    is_adult? || user.all_adult_products? || has_adult_keywords?
  end

  # Whether checkout hides PayPal on this product while disable_nsfw_paypal_connect_sales is
  # active. Same as rated_as_adult?, except that an adult keyword in the seller's bio does not
  # count: the bio is about the seller, not the product, and would hide PayPal on every product.
  def hides_paypal_as_adult?
    is_adult? ||
      user.all_adult_products? ||
      AdultKeywordDetector.adult?(name) ||
      AdultKeywordDetector.adult?(description) ||
      user.adult_keyword_profile_match(User::PAYPAL_ADULT_KEYWORD_PROFILE_FIELDS).present?
  end

  def has_customizable_price_option?
    return customizable_price? unless is_tiered_membership?

    candidates = association(:tiers).loaded? ? tiers : nil
    tiers_for_displayed_price(candidates).any?(&:customizable_price?)
  end

  def recurrence_price_enabled?(recurrence)
    if association(:alive_prices).loaded?
      alive_prices.any? { |price| price.is_buy? && price.recurrence == recurrence.to_s }
    else
      prices.alive.is_buy.exists?(recurrence:)
    end
  end

  def ppp_details(ip)
    geo = GeoIp.lookup(ip)
    ppp_factor = purchasing_power_parity_enabled? && geo.present? ? PurchasingPowerParityService.new.get_factor(geo.country_code, user) : 1
    ppp_factor < 1 ?
      {
        country: geo.country_name,
        factor: ppp_factor,
        minimum_price: currency["min_price"]
      } : nil
  end

  def purchasing_power_parity_enabled?
    not_purchasing_power_parity_disabled? && user.purchasing_power_parity_enabled?
  end

  # prebuilt_options lets a caller pricing several options pass the list it already built. It is
  # positional because callers pass params as bare keywords.
  def cart_item(params, prebuilt_options = nil)
    attrs = {}
    attrs[:rental] = rental.present? && (rent_only? || ActiveModel::Type::Boolean.new.cast(params[:rent]) == true)
    attrs[:options] = prebuilt_options || options
    requested = attrs[:options].find { |o| o[:id] == params[:option] }
    # A closed tier reports quantity 0. Selecting it here makes checkout add a zero-quantity item.
    requested = nil if requested && Variant.find_by_external_id(requested[:id])&.closed_to_new_buyers?
    attrs[:option] = requested || (native_type != NATIVE_TYPE_COFFEE ? attrs[:options].find { |o| o[:quantity_left] != 0 } : nil)
    variant = attrs[:option] ? Variant.find_by_external_id(attrs[:option][:id]) : nil
    prices = (is_tiered_membership && variant ? variant : self).prices.is_buy.alive
    recurrence = if is_recurring_billing
      recurring_prices = prices.select { |price| BasePrice::Recurrence.number_of_months_in_recurrence(price.recurrence) }
      recurring_prices.find { |price| price.recurrence == params[:recurrence] } ||
        recurring_prices.find { |price| price.recurrence == default_price_recurrence&.recurrence } ||
        recurring_prices.min_by { |price| BasePrice::Recurrence.number_of_months_in_recurrence(price.recurrence) }
    end
    attrs[:recurrence] = recurrence&.recurrence
    attrs[:pay_in_installments] = ActiveModel::Type::Boolean.new.cast(params[:pay_in_installments]) == true && allow_installment_plan?
    if offers_membership_length_choice?
      buyer_choice = params[:renews_after_duration]
      attrs[:renews_after_duration] = buyer_choice.to_s.empty? ? renews_after_duration_by_default? : renews_after_duration?(buyer_choice)
    end
    attrs[:price] = [
      customizable_price.present? || variant&.customizable_price.present? ? params[:price].to_i : 0,
      (recurrence&.price_cents || (attrs[:rental] ? rental_price_cents : price_cents).to_i) +
      (attrs[:option]&.fetch(:price_difference_cents) || 0)
    ].max
    attrs[:price] = currency["min_price"] if purchasing_power_parity_enabled? && attrs[:price] != 0 && attrs[:price] < currency["min_price"]
    attrs[:quantity] = params[:quantity].to_i if params[:quantity].present?
    attrs[:call_start_time] = native_type == NATIVE_TYPE_CALL ? params[:call_start_time] : nil
    attrs[:force_new_subscription] = ActiveModel::Type::Boolean.new.cast(params[:force_new_subscription]) == true && is_recurring_billing
    attrs
  end

  def analytics_data
    user.analytics_data
  end

  def offers_membership_length_choice?
    is_recurring_billing? &&
      duration_in_months.present? &&
      ActiveModel::Type::Boolean.new.cast(membership_length_choice_enabled) == true &&
      Feature.active?(:membership_length_choice, user)
  end

  # What the buyer asked for, honoured only while the seller offers the choice. Anything but a clear
  # "true" means the membership ends: a buyer is never put on open-ended billing they did not pick.
  def renews_after_duration?(requested)
    requested.to_s == "true" && offers_membership_length_choice?
  end

  def renews_after_duration_by_default?
    offers_membership_length_choice? && ActiveModel::Type::Boolean.new.cast(membership_renews_by_default) == true
  end

  # The length to quote where the buyer has not chosen yet (cards, landing page prices, link
  # previews). nil means the price reads as open-ended.
  def default_duration_in_months
    duration_in_months unless renews_after_duration_by_default?
  end

  # Merged into the buyer-facing product props, so nothing is added while the choice is not offered.
  def membership_length_choice_props
    return {} unless offers_membership_length_choice?

    { membership_length_choice: { renews_by_default: renews_after_duration_by_default? } }
  end

  def has_multiple_variants?
    skus_enabled? ? skus.alive.not_is_default_sku.count > 1 : alive_variants.count > 1
  end

  def has_active_paid_variants?
    alive_variants.exists?(price_difference_cents: 1..)
  end

  def enable_transcode_videos_on_purchase!
    return if transcode_videos_on_purchase?

    self.transcode_videos_on_purchase = true
    save!
  end

  def auto_transcode_videos?
    user.auto_transcode_videos? || has_successful_sales?
  end

  def find_or_initialize_product_refund_policy
    product_refund_policy || build_product_refund_policy(seller: user)
  end

  # The unique index on refund_policies.product_id is the only arbiter under REPEATABLE READ:
  # the read above can miss a policy another writer committed after this transaction's snapshot,
  # and the insert then raises RecordNotUnique (the fine-print moderation call between the two
  # widens that window). When the index that failed is this one, update the row that won instead.
  # The re-read is a locking read because a plain one keeps the old snapshot and would not see it.
  def update_product_refund_policy!(attributes)
    find_or_initialize_product_refund_policy.update!(attributes)
  rescue ActiveRecord::RecordNotUnique => e
    raise unless e.message.include?(ProductRefundPolicy::UNIQUE_PRODUCT_INDEX)

    policy = ProductRefundPolicy.lock("LOCK IN SHARE MODE").find_by(product_id: id)
    raise if policy.nil?

    policy.update!(attributes)
    association(:product_refund_policy).target = policy
    policy
  end

  PermalinkChangedDuringLock = Class.new(StandardError)

  # Takes the seller lock before the product lock when claiming a permalink. If the stored permalink moved
  # since this record loaded, raises for a retry rather than take the seller lock out of order. No plain read
  # runs first: it would pin the transaction's snapshot ahead of the locks. Call inside the editor's bounded
  # lock wait.
  def lock_for_permalink_claim!(permalink)
    seller_locked = false
    if user_id.present? && permalink.present? && permalink != custom_permalink
      User.where(id: user_id).lock.pick(:id)
      seller_locked = true
    end

    lock!
    return if seller_locked || permalink.blank? || permalink == custom_permalink

    raise PermalinkChangedDuringLock
  end

  # `.on_profile`: a duplicate's own per-product section starts as a copy of the
  # original's shown_products, so an unscoped write here can silently strip products
  # from a sibling duplicate's section.
  # Raises User::ProfileSectionsLockTimeout when the profile row stays held: the seller chose these
  # sections in this save, so the caller fails the whole save as retryable rather than drop them.
  def show_in_sections!(section_external_ids)
    # The profile editor locks the seller, then the profile row. Take them in that order here too, ahead of
    # the profile lock below, so a save that also changes the permalink cannot deadlock with it.
    lock_seller_for_permalink_checks
    user.with_profile_sections_lock(lock_wait_timeout_seconds: PROFILE_SECTIONS_LOCK_WAIT_TIMEOUT_SECONDS) do
      user.seller_profile_products_sections.on_profile.reload.each do |section|
        shown = section.shown_products.include?(id)
        selected = section_external_ids.include?(section.external_id)
        if selected && !shown
          section.update!(shown_products: section.shown_products + [id])
        elsif !selected && shown
          section.update!(shown_products: section.shown_products - [id])
        end
      end
    end
  end

  # The add `add_to_profile_sections` makes on create, callable on its own by the retry job that
  # re-adds a product whose create-time wait ran out (gp#5572). Under the bounded wait, and it
  # raises User::ProfileSectionsLockTimeout so the caller decides what a lost wait means: the
  # create reports and queues a retry, the retry job just raises and Sidekiq runs it again.
  # A product already in a section is left alone, so a retry after a partial add cannot list it twice.
  def add_to_profile_sections!
    user.with_profile_sections_lock(lock_wait_timeout_seconds: PROFILE_SECTIONS_LOCK_WAIT_TIMEOUT_SECONDS) do
      # A locking read sees edits committed since the import took its snapshot.
      sections = user.seller_profile_products_sections.where("json_data->'$.add_new_products' = true")
      # InnoDB can also scan a busy opted-out row. Retry after commit instead
      # of blocking the import for the full session timeout.
      begin
        sections = sections.lock("FOR UPDATE NOWAIT").load
      rescue ActiveRecord::StatementInvalid => e
        raise unless e.cause.is_a?(Mysql2::Error) && e.cause.error_number == 3572 # ER_LOCK_NOWAIT

        raise User::ProfileSectionsLockTimeout
      end
      sections.each do |section|
        next if section.shown_products.include?(id)
        section.update!(shown_products: section.shown_products + [id])
      end
    end
  end

  # When a product is soft-deleted, strip its id from any
  # SellerProfileProductsSection.shown_products (a JSON array of product ids).
  # Without this, the section keeps pointing at the dead product id and
  # renders as an empty container the seller can't remove, since
  # ProfileSectionsPresenter filters shown products by is_alive_on_profile.
  # Deliberately unscoped: per-product sections list other products too
  # (e.g. "Related"), so a dead id must be stripped from those as well.
  # Raises User::ProfileSectionsLockTimeout when the profile row stays held.
  def remove_from_profile_sections!(validate: true)
    user.with_profile_sections_lock(lock_wait_timeout_seconds: PROFILE_SECTIONS_LOCK_WAIT_TIMEOUT_SECONDS) do
      user.seller_profile_products_sections.reload.each do |section|
        next unless section.shown_products.include?(id)
        section.shown_products -= [id]
        section.save!(validate:)
      end
    end
  end

  def has_integration?(integration_type)
    active_integrations.where(type: integration_type).exists?
  end

  def get_integration(integration_type)
    active_integrations.where(type: integration_type).first
  end

  # Run inside the save transaction so a stale ready archive dies with the commit. Folder ZIPs are
  # built only when someone asks for one (GenerateProductFilesArchivesJob).
  def invalidate_stale_product_files_archives!(for_files: [])
    if has_product_level_rich_content?
      invalidate_stale_folder_archives!(for_files:)

      alive_variants.find_each { _1.product_files_archives.alive.each(&:mark_deleted!) }
    else
      alive_variants.find_each { _1.invalidate_stale_folder_archives!(for_files:) }

      product_files_archives.alive.each(&:mark_deleted!)
    end
  end

  def folder_archive_level?
    has_product_level_rich_content?
  end

  def has_product_level_rich_content?
    is_physical? || alive_variants.empty? || (has_same_rich_content_for_all_variants? && !recoverable_hidden_variant_rich_content?)
  end

  # Detects a stored state the editor cannot faithfully display: the product
  # claims every version shares the product-level content
  # (has_same_rich_content_for_all_variants is on), yet the product level has
  # no visible content while version-level pages still do. This is the state
  # that caused the July 21, 2026 content wipe: support restored a product's
  # per-version pages without turning the flag off, so the editor (and buyers)
  # resolved to the blank product level, the real content became unreachable,
  # and the next ordinary save deleted it.
  #
  # When the hidden version content is unambiguously the only real content
  # (the product level is blank), we treat the product as effectively using
  # per-version content so the editor and buyers see the real pages again —
  # the seller recovers just by reloading. When BOTH sides have visible
  # content we cannot pick a winner automatically; saves that would delete the
  # hidden pages fail closed instead and require an explicit choice (see
  # Product::RichContentDeletionGuard).
  def recoverable_hidden_variant_rich_content?
    return false unless has_same_rich_content_for_all_variants?
    return false if is_physical?
    return false if alive_rich_contents.any?(&:has_editor_content?)

    alive_variants.any? { |variant| variant.alive_rich_contents.any?(&:has_editor_content?) }
  end

  def has_embedded_license_key?
    (has_product_level_rich_content? ? alive_rich_contents : alive_variants.flat_map(&:alive_rich_contents)).any?(&:has_license_key?)
  end

  # The collections has_embedded_license_key? reads are stale mid-request when pages were written
  # through another instance, so derive the flag from the stored rows instead.
  def recompute_is_licensed!
    alive_variants.reset
    alive_rich_contents.reset
    self.is_licensed = has_embedded_license_key?
  end

  def has_another_collaborator?(collaborator: nil)
    query = pending_or_confirmed_collaborators.alive
    query = query.where.not(id: collaborator.id) if collaborator.present?
    query.exists?
  end

  def is_service?
    SERVICE_TYPES.include?(native_type)
  end

  def cancellation_discount_offer_code
    offer_codes.is_cancellation_discount.alive.first
  end

  def toggle_community_chat!(enable)
    if enable
      # The flag alone does not mean chat works: a row written by product duplication carries it
      # with no Community row (the copy never got one), so a bare `community_chat_enabled?`
      # early return made the seller's next save a no-op and left the row unrepairable except by
      # toggling off and on again. Treat "flag on but no live community" as not enabled.
      return if community_chat_enabled? && active_community.present?

      transaction do
        update!(community_chat_enabled: true)
        # Read the rows, not `active_community`: the guard above may have loaded it as nil.
        return if communities.alive.exists?
        community = communities.deleted.order(deleted_at: :asc).last
        if community.present?
          community.mark_undeleted!
        else
          communities.create!(seller: user)
        end
      end
    else
      return unless community_chat_enabled?

      transaction do
        update!(community_chat_enabled: false)
        communities.alive.each(&:mark_deleted!)
      end
    end
  end

  def support_email_or_default
    support_email || user.support_or_form_email
  end

  protected
    def downcase_filetype
      self.filetype = filetype.downcase if filetype.present?
    end

    # Removes XML tags accidentally pasted into descriptions from other apps (e.g. Word),
    # such as `<!--?xml ... ?-->` comment tags and `<!--[if gte mso 9]>...<![endif]-->` blocks.
    def remove_xml_tags
      return if description.blank?

      self.description = description.gsub(/<!--\?xml.+\?-->|<!--\[if gte mso.+<!\[endif\]-->/m, "")
    end

    def generate_unique_permalink
      chars = ("a".."z").to_a
      candidate = chars.sample
      # "comps" is routed as a collection action on /v2/products, so a product holding it as
      # its unique_permalink would be unreachable through the API's show/update endpoints.
      while candidate == "comps" || self.class.exists?(unique_permalink: candidate) || user.links.where(custom_permalink: candidate).exists? do
        candidate += chars.sample
      end
      candidate
    end

    def set_unique_permalink
      self.unique_permalink ||= generate_unique_permalink
    end

    # Make sure custom permalink does not duplicate a unique permalink of another product by the same user.
    # A deleted product no longer answers on its URL, so only visible (non-deleted) products hold a slug.
    # Unpublished and banned products still resolve in fetch_leniently, so they keep theirs.
    def custom_and_unique_permalink_uniqueness
      # The user_id hint keeps the locking reads below on this seller's own rows; the optimizer could otherwise
      # pick a global permalink index and range-lock other sellers' rows.
      other_products_by_user = (id.present? ? user.links.where.not(id:) : user.links).optimizer_hints("INDEX(links index_links_on_user_id)")
      validate_restored_unique_permalink_is_free(other_products_by_user)
      validate_claimed_custom_permalink_is_free(other_products_by_user)
      # A repeat delete can keep a reused permalink. A new claim would prevent a later restore.
      return if deleted? && !claiming_custom_permalink?
      return if unique_permalink == custom_permalink

      duplicates_unique_permalink = other_products_by_user.visible.where(unique_permalink: custom_permalink).lock(serialize_permalink_checks?).exists?
      errors.add(:custom_permalink, "is already used by another one of your products") if duplicates_unique_permalink
    end

    # A custom permalink may reuse a deleted product's unique_permalink, and unique_permalink never
    # changes, so restoring that product would make two live products answer on one slug and
    # fetch_leniently would hand it to the older one.
    def validate_restored_unique_permalink_is_free(other_products_by_user)
      return unless restoring_deleted_product?
      return unless other_products_by_user.visible.where(custom_permalink: unique_permalink).lock(serialize_permalink_checks?).exists?

      errors.add(:base, "Can't restore this product: another one of your products already uses its URL as a custom permalink")
    end

    # The uniqueness validator reads from the transaction's snapshot, which can predate a claim that committed
    # while this save waited for the seller lock. A locking read sees it.
    def validate_claimed_custom_permalink_is_free(other_products_by_user)
      return unless claiming_custom_permalink? && serialize_permalink_checks?
      return if errors.added?(:custom_permalink, "is already used by another one of your products")
      return unless other_products_by_user.where(custom_permalink:).lock.exists?

      errors.add(:custom_permalink, "is already used by another one of your products")
    end

    def restoring_deleted_product?
      will_save_change_to_deleted_at? && deleted_at.nil?
    end

    def claiming_custom_permalink?
      custom_permalink.present? && will_save_change_to_custom_permalink?
    end

    def serialize_permalink_checks?
      user_id.present? && (restoring_deleted_product? || claiming_custom_permalink?)
    end

    # The claim and the restore lock different product rows and no constraint spans them, so they take
    # the seller's row to run one at a time. The checks above then read with FOR UPDATE: under
    # REPEATABLE READ a plain read could still see the snapshot from before the other save committed.
    def lock_seller_for_permalink_checks
      User.where(id: user_id).lock.pick(:id) if serialize_permalink_checks?
    end

    def custom_permalink_of_licensed_product
      return unless is_licensed?
      return if custom_permalink.blank?

      force_product_id_timestamp = $redis.get(RedisKey.force_product_id_timestamp)&.to_datetime
      return if force_product_id_timestamp.blank?
      return if created_at.blank? || created_at > force_product_id_timestamp

      licensed_products_of_other_sellers = Link.is_licensed
                                               .where(created_at: ..force_product_id_timestamp)
                                               .where.not(user_id:)
      licensed_product_with_duplicate_permalink = licensed_products_of_other_sellers
                                                     .where(unique_permalink: custom_permalink)
                                                     .or(licensed_products_of_other_sellers.where(custom_permalink:))
      return if licensed_product_with_duplicate_permalink.empty?

      # This is not "you already used this handle" — the conflict is with a
      # DIFFERENT seller's licensed product. License keys issued before the
      # force-product-id cutover are looked up by permalink alone, so two
      # sellers sharing one permalink would make those keys ambiguous. The
      # seller can't free the handle themselves, so say who holds it and what
      # to do instead of reporting a generic invalid/taken value.
      errors.add(:custom_permalink, "is in use by another Gumroad account, so it can't be used for a product with license keys. Pick a different one.")
    end

    # Runs after the row is written, as a predicated UPDATE rather than a nil
    # assignment on this instance: writing the column from our own snapshot would
    # overwrite a valid default a concurrent request assigned between our read and
    # our write, and that clear marks no assignment pending, so nothing repairs it.
    # Same transaction as the undelete/currency change, so the product is never
    # visible carrying a default checkout refuses.
    def clear_detached_default_offer_code
      return if default_offer_code_id.nil?
      return if self.class.where(id:).with_detached_default_offer_code.update_all(default_offer_code_id: nil).zero?

      # Mirror the clear locally without dirtying the attribute — a later save in
      # the same request would otherwise write this nil back over an assignment
      # that landed in between.
      write_attribute(:default_offer_code_id, nil)
      clear_attribute_changes([:default_offer_code_id])
      association(:default_offer_code).reset
    end

    # saved_changes only reflects the last save in a transaction, and flows like
    # LinksController#update save the product more than once; accumulate the
    # assignment signal until commit.
    def note_default_offer_code_assignment
      @default_offer_code_assignment_pending ||= saved_change_to_default_offer_code_id? && default_offer_code_id.present?
    end

    def forget_default_offer_code_assignment
      @default_offer_code_assignment_pending = false
    end

    # Closes the write-skew race with a concurrent discount edit: each side
    # validates against its own snapshot, so an assignment and a detaching code
    # edit can both commit. Whichever commits second clears the pointer here.
    # OfferCode#repair_detached_default_discounts covers the other commit order.
    # Detachment is re-evaluated inside the UPDATE (with_detached_default_offer_code),
    # so a reattachment landing between here and the write makes it match zero rows
    # rather than clearing a default that became valid again.
    def repair_detached_default_offer_code
      forget_default_offer_code_assignment
      return if default_offer_code_id.nil?

      updated = Link.where(id:).with_detached_default_offer_code.update_all(default_offer_code_id: nil)
      invalidate_cache if updated > 0
    end

    def default_offer_code_must_be_valid
      return unless default_offer_code.present?
      return if being_marked_as_deleted?
      return unless new_record? || default_offer_code_id_changed?

      # Codeless discounts (upsells, cancellation offers) are excluded: their own
      # flows rewrite their product lists outside the detachment guards, and the
      # discounts dashboard never offers them as defaults.
      if !user.offer_codes.alive.where.not(code: nil).where(id: default_offer_code.id).exists?
        errors.add(:default_offer_code, "must belong to your offer codes")
      elsif default_offer_code.inactive?
        errors.add(:default_offer_code, "cannot be expired")
      elsif !default_offer_code.applicable?(self)
        errors.add(:default_offer_code, "must apply to this product")
      elsif default_offer_code.new_customers_only?
        # Checkout keeps a default on the cart with no way to remove it, so a returning buyer could not pay.
        errors.add(:default_offer_code, "cannot be limited to new customers")
      end
    end

    def enforce_not_unpublished_by_admin!
      return unless is_unpublished_by_admin?

      errors.add(:base, UNPUBLISHED_BY_ADMIN_MESSAGE)
      raise LinkInvalid, UNPUBLISHED_BY_ADMIN_MESSAGE
    end

    def publish_schedule_invalidated?
      (saved_change_to_deleted_at? && deleted_at.present?) || saved_change_to_draft?(to: false) ||
        (saved_change_to_purchase_disabled_at? && purchase_disabled_at.present?) || (saved_change_to_banned_at? && banned_at.present?) ||
        # A new draft already has purchase_disabled_at, so taking one down changes only this flag.
        (saved_change_to_flags? && is_unpublished_by_admin? && !flags_before_last_save.to_i.anybits?(Link.flag_mapping["flags"][:is_unpublished_by_admin]))
    end

    def cancel_pending_publish_schedule
      ProductPublishSchedule.cancel_pending!(id)
    end

    def enforce_publish_gates!(skip_seller_plan_gate: false, check_deliverable: true)
      enforce_not_unpublished_by_admin!
      enforce_no_active_sales_hold!
      enforce_shipping_destinations_presence!
      enforce_user_email_confirmation!
      enforce_seller_plan! unless skip_seller_plan_gate
      enforce_merchant_account_exits_for_new_users!
      return unless check_deliverable

      deliverable_error = publish_deliverable_error
      return unless deliverable_error

      errors.add(:base, deliverable_error)
      raise LinkInvalid, deliverable_error
    end

    def enforce_no_active_sales_hold!(lock: false)
      holds = sales_holds.active
      return unless (lock ? holds.lock : holds).exists?

      errors.add(:base, UNPUBLISHED_BY_ADMIN_MESSAGE)
      raise LinkInvalid, UNPUBLISHED_BY_ADMIN_MESSAGE
    end

    def enforce_user_email_confirmation!
      return if user.confirmed?

      errors.add(:base, "You have to confirm your email address before you can do that.")
      raise LinkInvalid, "You have to confirm your email address before you can do that."
    end

    # Paid-publish experiment. Only a listing's first publish is held (`draft?` is the only
    # never-been-live signal), and the experiment module returns nil for the control arm, an
    # unconfigured Stripe price, or a seller outside the rollout — every one of those keeps the
    # free flow instead of blocking a publish we could not charge for.
    def enforce_seller_plan!
      return unless draft?

      offer = SellerPlan::Experiment.offer_for(self)
      return if offer.nil? || offer.active?

      checkout_path = Rails.application.routes.url_helpers.seller_plan_checkout_path
      message = "<span>Publishing a product now requires the Gumroad seller plan " \
                "($#{offer.price_cents / 100}/month). " \
                "<a href=\"#{checkout_path}\">Start your plan</a> to continue.</span>"
      errors.add(:base, message)
      raise LinkInvalid, message
    end

    def enforce_merchant_account_exits_for_new_users!
      return if publishable?

      errors.add(:base, publish_blocked_message)
      raise LinkInvalid, publish_blocked_message
    end

    # A seller whose payout setup Stripe rejected has a saved bank account and no rail, so telling
    # them to connect a payment method sends them looking for something that is already there. Point
    # at the rejection instead — the seller-visible note recorded when Stripe refused the account
    # (gumroad-private#1777).
    #
    # Keyed on the note's own marker rather than on the newest seller-visible payout note, which is
    # usually an unrelated skipped-payout explanation.
    def publish_blocked_message
      rejection = user.latest_payout_setup_rejection_note
      return "You must connect at least one payment method before you can publish this product for sale." if rejection.blank?

      "Your payout setup hasn't gone through yet, so you can't publish this product for sale. #{rejection.content}"
    end

    def free_trial_only_enabled_if_recurring_billing
      if !is_recurring_billing && (free_trial_enabled? || free_trial_duration_unit.present? || free_trial_duration_amount.present?)
        errors.add(:base, "Free trials are only allowed for subscription products.")
      end
    end

    class LinkInvalid < StandardError
    end

    class DeliverableCheckIncomplete < LinkInvalid
    end

    def self.short_url_base
      SHORT_DOMAIN.to_s
    end

  private
    def no_shipping_destination_message
      return "The product needs to be shippable to at least one destination." if is_physical

      "Your printed edition needs at least one country it can ship to."
    end

    def with_bundle_content_access(purchases)
      purchases.successful_gift_or_nongift.not_chargedback_or_chargedback_reversed.not_fully_refunded.not_is_access_revoked
    end

    # Seller before product, the order publish! and the permalink claim take them in. `seller` is the
    # account the operator looked up; if it was deleted, changed email or stopped owning this product
    # since, nothing is written.
    def lock_for_sales_hold!(seller)
      locked_seller_id, locked_email = User.alive.where(id: seller.id).lock.pick(:id, :email)
      lock!
      return if locked_seller_id.present? && locked_email == seller.email && user_id == locked_seller_id

      raise SalesHoldSellerChanged, "The product's seller changed since it was looked up"
    end

    # Publish/unpublish flips these columns; content edits to a live listing also
    # warrant a ping so search engines re-crawl the updated page.
    def indexnow_submission_needed?
      saved_change_to_purchase_disabled_at? || saved_change_to_deleted_at? || saved_change_to_draft? || search_exclusion_changed? ||
        (published? && (saved_change_to_name? || saved_change_to_description? || saved_change_to_custom_permalink?))
    end

    # Price edits on a persisted product land on its Price rows, which enqueue their own check.
    def watched_price_points_check_needed?
      previously_new_record? ||
        saved_change_to_purchase_disabled_at?(to: nil) ||
        saved_change_to_deleted_at?(to: nil)
    end

    def check_watched_price_points
      @watched_price_points_check_pending = false
      CheckWatchedPricePointsJob.enqueue_for(user_id)
    end

    def search_exclusion_changed?
      saved_change_to_flags? && (flags_before_last_save.to_i ^ flags.to_i).anybits?(Link.flag_mapping["flags"][:exclude_from_search])
    end

    def submit_to_indexnow
      search_changed = @indexnow_pending == :search_change
      @indexnow_pending = nil
      if search_changed && exclude_from_search?
        SubmitToIndexnowJob.perform_async([id], true)
      else
        SubmitToIndexnowJob.perform_async([id])
      end
    end

    # Looks up a purchase of this product by external id and verifies the caller also
    # holds that purchase's email digest (an HMAC of purchase id + email). Both values
    # come from review-reminder email links, so a match proves the visitor received the
    # email for that purchase without requiring them to be signed in. Mirrors the
    # authorization check in ProductReviewsController#set. Uses secure_compare so the
    # digest comparison isn't vulnerable to timing attacks.
    #
    # The lookup is scoped to Purchase.allowing_reviews_to_be_counted — exact parity
    # with review eligibility — because the reminder email only links purchases that
    # can leave a review, and any purchase this method accepts gets a review form
    # rendered on the product page. A looser scope here would render forms that always
    # error on submit (ProductReview enforces allows_review_to_be_counted? at write
    # time); a stricter one would dead-end valid reminder links.
    def purchase_for_email_digest(purchase_id, purchase_email_digest)
      return nil if purchase_id.blank? || purchase_email_digest.blank?

      purchase = sales.allowing_reviews_to_be_counted.find_by_external_id(purchase_id)
      return nil unless purchase&.email_digest.present?
      return nil unless ActiveSupport::SecurityUtils.secure_compare(purchase.email_digest, purchase_email_digest.to_s)

      purchase
    end

    # When a product is soft-deleted, clear any references to it from
    # SellerProfileFeaturedProductSection.featured_product_id (a JSON column).
    # Without this, the section's cached props would point at a missing product
    # and crash the seller's profile page until the cache TTL elapsed.
    def clear_featured_product_sections!(validate: true)
      SellerProfileFeaturedProductSection
        .where(seller_id: user_id)
        .where('CAST(JSON_EXTRACT(json_data, "$.featured_product_id") AS UNSIGNED) = ?', id)
        .find_each do |section|
          section.json_data = section.json_data.except("featured_product_id")
          section.save!(validate:)
        end
    end

    # A held profile row must not fail the delete, or abort an account closure that deletes every
    # product: the pages already hide a deleted product, so the cleanup can finish in a job.
    def remove_from_profile_sections(validate: true)
      remove_from_profile_sections!(validate:)
    rescue User::ProfileSectionsLockTimeout => e
      ErrorNotifier.notify(e.cause || e, product_id: id, seller_id: user_id, profile_sections_lock_timeout: true)
      AfterCommitEverywhere.after_commit { RemoveProductFromProfileSectionsJob.perform_async(id) }
    end

    def compute_ppp_prices(price_cents, factors, currency)
      factors.keys.index_with do |country_code|
        price_cents == 0 ? 0 : [factors[country_code] * price_cents, currency["min_price"]].max.round
      end
    end

    def release_custom_permalink_if_possible
      deleted_product = user.links.deleted.find_by(custom_permalink:)
      deleted_product&.update(custom_permalink: nil)
    end

    # Stage per save because the product editor saves twice, and its second save
    # clears the permalink change from dirty tracking before commit.
    def stage_renamed_custom_permalink
      outgoing = custom_permalink_previously_was.presence
      return if outgoing.blank?

      @staged_renamed_custom_permalinks ||= []
      @staged_renamed_custom_permalinks << outgoing
    end

    def discard_renamed_custom_permalinks
      @staged_renamed_custom_permalinks = nil
    end

    def redirect_renamed_custom_permalinks
      outgoing_slugs = @staged_renamed_custom_permalinks
      discard_renamed_custom_permalinks
      return if outgoing_slugs.blank?

      # Map every hop, including a slug that only existed inside this transaction.
      outgoing_slugs.uniq.each { redirect_renamed_custom_permalink(_1) }
    end

    def redirect_renamed_custom_permalink(outgoing)
      record_product_permalink_redirect(outgoing)
      record_legacy_permalink(outgoing)
    end

    def record_product_permalink_redirect(outgoing)
      existing = ProductPermalinkRedirect.find_by(seller_id: user_id, permalink: outgoing)
      if existing
        # Both rows are this seller's, so the latest release wins. A seller-owned
        # legacy mapping still outranks this row in fetch_leniently, so the
        # repoint only reaches readers where no such mapping exists. Repointing at
        # a product the reader skips would retire a URL that still resolves.
        existing.update(product_id: id) unless existing.product_id == id || deleted_at.present?
        return
      end
      return if LegacyPermalink.joins(:product).where(permalink: outgoing, links: { user_id: }).exists?

      redirect = ProductPermalinkRedirect.create(permalink: outgoing, product_id: id, seller_id: user_id)
      Rails.logger.warn("ProductPermalinkRedirect not recorded for #{outgoing.inspect}: #{redirect.errors.full_messages.to_sentence}") unless redirect.persisted?
    rescue ActiveRecord::RecordNotUnique
      # A concurrent rename by this seller won the insert; both targets are hers.
      nil
    end

    def record_legacy_permalink(outgoing)
      return if live_product_answers_on?(outgoing)
      return if LegacyPermalink.exists?(permalink: outgoing)

      mapping = LegacyPermalink.create(permalink: outgoing, product_id: id)
      Rails.logger.warn("LegacyPermalink not recorded for #{outgoing.inspect}: #{mapping.errors.full_messages.to_sentence}") unless mapping.persisted?
      withdraw_legacy_permalink(mapping.id) if mapping.persisted? && live_product_answers_on?(outgoing)
    rescue ActiveRecord::RecordNotUnique
      # A concurrent rename won the row; first writer keeps it.
      nil
    end

    # Uncached: the second call has to see a claim committed since the first.
    def live_product_answers_on?(permalink)
      Link.uncached { Link.visible.by_general_permalink(permalink).exists? }
    end

    # Scoped to `id` so this only ever removes a row this call owns.
    def withdraw_legacy_permalink(mapping_id)
      LegacyPermalink.where(id: mapping_id, product_id: id).delete_all
    end

    def create_licenses_for_existing_customers
      CreateLicensesForExistingCustomersWorker.perform_in(5.seconds, id)
    end

    # Deliberately unscoped: "Add new products by default" is a seller-facing
    # toggle on per-product sections too (EditSections), so honor it there.
    # Best-effort: a held profile row must not fail the create or roll back the caller's transaction.
    # The add is dropped when that wait runs out, so report it and queue the retry that re-adds it:
    # gp#5572 (an MCP draft that never reached the profile) and gp#5029 (the same drop mid-import)
    # were both final losses. Only the acquisition is bounded — a section write timing out behind
    # the lock still raises, and the retry job lets that raise so Sidekiq runs it again.
    def add_to_profile_sections
      add_to_profile_sections!
    rescue User::ProfileSectionsLockTimeout => e
      ErrorNotifier.notify(e.cause || e, product_id: id, seller_id: user_id, profile_sections_lock_timeout: true)
      # Queued after the create commits: the retry looks the product up, and a row this transaction
      # has not committed yet is invisible to it.
      AfterCommitEverywhere.after_commit { AddProductToProfileSectionsJob.perform_async(id) }
    end

    def alive_category_variants_presence
      return if deleted_at.present?
      return if archived?
      # Mirrors valid_tier_version_structure: taking a product off sale must not be
      # blocked by the structure it is taking off sale, or a broken product can never
      # be unpublished (and admin takedowns that unpublish every product roll back).
      return if purchase_disabled_at.present? && purchase_disabled_at_changed?

      has_alive_categories_without_variants = variant_categories.alive.left_joins(:alive_variants).where(base_variants: { id: nil }).exists?

      if has_alive_categories_without_variants
        errors.add(:base, "Sorry, the product versions must have at least one option.")
      end
    end

    def valid_tier_version_structure
      return if deleted_at.present?
      return if archived?
      return if purchase_disabled_at.present? && purchase_disabled_at_changed?

      if variant_categories.alive.size != 1
        errors.add(:base, "Memberships should only have one Tier version category.")
        raise LinkInvalid, "Memberships should only have one Tier version category."
        return
      end

      if variant_categories.alive.first.variants.alive.size == 0
        errors.add(:base, "Memberships should have at least one tier.")
        raise LinkInvalid, "Memberships should have at least one tier."
      end
    end

    def quantity_enabled_state_is_allowed
      if quantity_enabled && !can_enable_quantity?
        errors.add(:base, "Customers cannot be allowed to choose a quantity for this product.")
      end
    end

    def custom_permalink_or_is_licensed_changed?
      custom_permalink_changed? || is_licensed_changed?
    end

    def description_scrubber
      unless Loofah::HTML5::SafeList::ACCEPTABLE_CSS_PROPERTIES.include?("position")
        # Media embeds position their frame with a "position" style, which Loofah does not allow by default.
        Loofah::HTML5::SafeList::ACCEPTABLE_CSS_PROPERTIES.add("position")
      end

      Loofah::Scrubber.new do |node|
        if %w[strong b em u s h1 h2 h3 h4 h5 h6 pre code ul ol li hr blockquote p a figure figcaption img div span iframe br upsell-card public-file-embed review-card].exclude?(node.name) && !node.text?
          node.remove
        elsif node.name == "iframe"
          if MediaEmbeds::Providers.frame?(node["src"]) || MediaEmbeds::LegacyEmbeds.frame?(node["src"])
            node.attributes.each do |attr|
              node.remove_attribute(attr.first) unless %w[src title frameborder allowfullscreen scrolling allow style].include?(attr.first)
            end
          else
            node.remove
          end
        elsif node.name == "upsell-card"
          node.attributes.each do |attr|
            node.remove_attribute(attr.first) unless %w[id productid variantid discount].include?(attr.first)
          end
        elsif node.name == "review-card"
          node.attributes.each do |attr|
            node.remove_attribute(attr.first) unless %w[reviewid].include?(attr.first)
          end
          begin
            review_data = node["reviewid"]
            unless product_reviews.find_by_external_id(review_data)
              node.remove
            end
          end
        else
          Loofah::HTML5::Scrub.scrub_attributes(node)
        end
        # WebViews in native apps don't have a base URL, so the protocol can't be determined automatically for URLs starting with //
        if node.name == "img" && node["src"]&.start_with?("//")
          node.attribute("src").value = "#{PROTOCOL}:#{node["src"]}"
        end
      end
    end

    def content_moderation_check
      return if user&.vip_creator?

      result = ContentModeration::ModerateRecordService.check(self, :product)
      return if result.passed

      errors.add(:base, ContentModeration::ModerateRecordService.seller_message(result.reasons, "product"))
    end
end
