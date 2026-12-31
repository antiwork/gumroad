# frozen_string_literal: true

class Upsell < ApplicationRecord
  include Deletable, ExternalId, FlagShihTzu, Upsell::Sorting

  has_paper_trail

  has_flags 1 => :replace_selected_products,
            2 => :is_content_upsell,
            4 => :offer_matching_version,
            :column => "flags",
            :flag_query_mode => :bit_operator,
            check_for_column: false

  # `cross_sell` is a non-null column with no DB default; default it here so the
  # public API can omit the key on create instead of raising NotNullViolation.
  attribute :cross_sell, :boolean, default: false

  belongs_to :seller, class_name: "User"
  # For a cross-sell, this is the product that will be added to the cart if the buyer accepts the offer.
  # For an upsell, this is the product on which the buyer is offered a version change.
  belongs_to :product, class_name: "Link"
  belongs_to :variant, class_name: "BaseVariant", optional: true
  belongs_to :offer_code, optional: true, autosave: true, inverse_of: :upsell

  has_many :upsell_variants, autosave: true
  has_many :upsell_purchases
  has_many :purchases, through: :upsell_purchases
  has_many :purchases_that_count_towards_volume, -> { counts_towards_volume }, through: :upsell_purchases, source: :purchase
  has_and_belongs_to_many :selected_products, class_name: "Link", join_table: "upsells_selected_products", association_foreign_key: "selected_product_id"

  validates_presence_of :seller, :product
  validates_presence_of :name, unless: :is_content_upsell?

  validate :selected_products_belong_to_seller
  validate :product_belongs_to_seller
  validate :variant_belongs_to_product
  validate :offer_code_belongs_to_seller_and_product
  validate :has_one_upsell_variant_per_selected_variant
  validate :has_one_upsell_per_product
  validate :product_is_not_call

  scope :upsell, -> { where(cross_sell: false) }
  scope :cross_sell, -> { where(cross_sell: true) }
  scope :available_to_customers, -> { alive.where(paused: false) }

  # Checkout for one seller can offer another seller's product, but only while that product's owner
  # keeps this seller as a direct affiliate for it. The affiliation is the owner's consent and sets
  # what this seller earns, so ending it ends the offer.
  def offers_affiliated_product?
    product.present? && product.user_id != seller_id
  end

  def self.checkout_affiliates(offers)
    affiliated = offers.select(&:offers_affiliated_product?)
    return {} if affiliated.empty?

    # Only load the products in this cart. The same affiliate may sell the owner's whole catalog.
    pairs = affiliated.map { [_1.product.user_id, _1.seller_id] }.uniq
    DirectAffiliate.alive.joins(:affiliate_user).merge(User.not_suspended)
      .where([:seller_id, :affiliate_user_id] => pairs)
      .eager_load(:products).where(links: { id: affiliated.map(&:product_id) })
      .preload(:seller, :affiliate_user).index_by { [_1.seller_id, _1.affiliate_user_id] }
  end

  def offerable?(affiliates: nil)
    !offers_affiliated_product? || affiliation(affiliates:).present?
  end

  def available_for_checkout?(product, affiliates: nil)
    alive? && !paused? && product_id == product.id && offerable?(affiliates:)
  end

  # A post links its offer straight to checkout, and a replacement takes the selected products out of
  # the cart. Either way the offered product can be the only one the buyer pays for.
  def sells_alone?(product)
    cross_sell? && available_for_checkout?(product) && (is_content_upsell? || replace_selected_products?)
  end

  def affiliation(affiliates: nil)
    return unless offers_affiliated_product? && cross_sell? && not_is_content_upsell?
    # Its owner decides which products it is sold with.
    return if product.sold_only_as_add_on?
    return unless Feature.active?(:affiliate_cross_sells, seller) && product.user&.account_active?

    affiliate = affiliates ? affiliates[[product.user_id, seller_id]] : direct_affiliate
    affiliate if affiliate&.eligible_for_purchase_credit?(product:)
  end

  def self.commission_percentage(basis_points)
    return if basis_points.nil?

    basis_points.multiple_of?(100) ? basis_points / 100 : basis_points / 100.0
  end

  # What this seller earns on the offered product. "pending" and "declined" are the owner's answer
  # to this seller's request to become an affiliate, with the commission the request asks for.
  # "ended" means the owner no longer has this seller as an affiliate for the product, "unavailable"
  # that the owner does but it can't sell right now.
  def affiliate_offer_terms
    affiliate = affiliation if product.alive?
    return { status: "active", commission_percentage: Upsell.commission_percentage(affiliate.basis_points(product_id:)) } if affiliate
    return { status: "unavailable", commission_percentage: nil } if direct_affiliate

    request = affiliate_request
    case request&.state
    when "created" then { status: "pending", commission_percentage: request.affiliate_percentage }
    when "ignored" then { status: "declined", commission_percentage: request.affiliate_percentage }
    else { status: "ended", commission_percentage: nil }
    end
  end

  # The offer code this seller made for the upsell. An affiliated product's code belongs to its
  # owner and sells outside this upsell too, so nothing here may edit or delete it.
  def owned_offer_code
    offer_code if offer_code&.user_id == seller_id
  end

  # The offer code to price an accepted offer with. Purchase checks a code's own limits only when
  # the buyer typed it, so another seller's code is checked here.
  def redeemable_offer_code(quantity: 1)
    return offer_code if offer_code.nil? || !offers_affiliated_product?

    offer_code if shareable_offer_code? && offer_code.is_valid_for_purchase?(purchase_quantity: quantity)
  end

  def as_json(options = {})
    json = {
      id: external_id,
      name:,
      cross_sell:,
      replace_selected_products:,
      offer_matching_version:,
      universal:,
      text:,
      description:,
      paused:,
      product: {
        id: product.external_id,
        name: product.name,
        currency_type: product.price_currency_type.downcase || "usd",
        variant: variant.present? ? {
          id: variant.external_id,
          name: variant.name
        } : nil,
      },
      discount: offer_code&.configured_discount_for_display,
      selected_products: selected_products.map do |product|
        {
          id: product.external_id,
          name: product.name,
        }
      end,
      # Filtered in Ruby so a list that preloaded the variants does not query them per upsell.
      upsell_variants: upsell_variants.filter_map do |upsell_variant|
        next unless upsell_variant.alive?

        {
          id: upsell_variant.external_id,
          selected_variant: {
            id: upsell_variant.selected_variant.external_id,
            name: upsell_variant.selected_variant.name
          },
          offered_variant: {
            id: upsell_variant.offered_variant.external_id,
            name: upsell_variant.offered_variant.name
          },
        }
      end,
    }
    if offers_affiliated_product?
      json[:affiliate_offer] = { **affiliate_offer_terms, seller_name: product.user.display_name, discount_code: offer_code&.code }
    end
    json
  end

  # With `offer_matching_version`, a cross-sell follows the version the buyer selected on the
  # product it appears on: the offered product's version of the same name. Falls back to the
  # fixed `variant` when the two products share no version name.
  def offered_variant_for(selected_option_name)
    return variant unless offer_matching_version? && selected_option_name.present?

    offerable_versions.detect { |offered| displayed_version_name(offered) == selected_option_name } || variant
  end

  private
    def direct_affiliate
      DirectAffiliate.valid_for_product(product).find_by(seller_id: product.user_id, affiliate_user_id: seller_id)
    end

    # Mirrors `Link#options`: checkout only offers versions from the first variant category,
    # under their displayed name.
    def offerable_versions
      return product.variants_or_skus if product.skus_enabled?

      first_category = product.variant_categories_alive.to_a.first
      product.variants_or_skus.select { |offered| offered.variant_category_id == first_category&.id }
    end

    def displayed_version_name(offered)
      !product.skus_enabled? && offered.name == "Untitled" ? product.name : offered.name
    end

    def selected_products_belong_to_seller
      if selected_products.any? { _1.user != seller }
        errors.add(:base, "All offered products must belong to the current seller.")
      end
    end

    def affiliate_request
      return unless offers_affiliated_product? && cross_sell? && not_is_content_upsell?

      AffiliateRequest.where(requester_id: seller_id, product_id:, seller_id: product.user_id).last
    end

    def product_belongs_to_seller
      return if offerable? || affiliate_request&.created?
      # An affiliation can end at any time, and its upsell must still pause, edit and delete.
      return if persisted? && !product_id_changed? && !seller_id_changed? && !cross_sell_changed?

      errors.add(:base, "You can't offer this product. Choose another one.", field: :product_id)
    end

    def variant_belongs_to_product
      if variant.present? && variant.link != product
        errors.add(:base, "The offered variant must belong to the offered product.")
      end
    end

    def offer_code_belongs_to_seller_and_product
      return if offer_code.blank?
      return offer_code_is_shareable if offers_affiliated_product?

      if offer_code.user != seller || offer_code.products.exclude?(product)
        errors.add(:base, "The offer code must belong to the seller and the offered product.")
      end
    end

    def offer_code_is_shareable
      return if persisted? && !product_id_changed? && !offer_code_id_changed?
      return if shareable_offer_code?

      errors.add(:base, "This discount code can't be used in an upsell. Ask #{product.user.display_name} for one with no minimum purchase or other conditions.", field: :offer_code)
    end

    # A code with conditions prices differently per cart or per buyer, which an upsell cannot show
    # before the buyer accepts, so only a plain code qualifies.
    def shareable_offer_code?
      offer_code.user_id == product.user_id &&
        offer_code.alive? &&
        !offer_code.inactive? &&
        offer_code.applicable?(product) &&
        offer_code.is_currency_valid?(product) &&
        !offer_code.is_cancellation_discount? &&
        !offer_code.existing_customers_only? &&
        !offer_code.new_customers_only? &&
        !offer_code.tiered? &&
        !offer_code.once_per_cart? &&
        !(product.is_recurring_billing? && offer_code.duration_in_billing_cycles.present?) &&
        offer_code.minimum_quantity.to_i <= 1 &&
        offer_code.minimum_amount_cents.to_i.zero? &&
        offer_code.restricted_variants_for(product).empty?
    end

    def has_one_upsell_variant_per_selected_variant
      if upsell_variants.alive.group(:selected_variant_id).count.values.any? { |count| count > 1 }
        errors.add(:base, "The upsell cannot have more than one upsell variant per selected variant.")
      end
    end

    def has_one_upsell_per_product
      if !cross_sell? && deleted_at.blank? && seller.upsells.upsell.alive.where(product:).where.not(id:).any?
        errors.add(:base, "You can only create one upsell per product.")
      end
    end

    def product_is_not_call
      if product.native_type == Link::NATIVE_TYPE_CALL
        errors.add(:base, "Calls cannot be offered as upsells.")
      end
    end
end
