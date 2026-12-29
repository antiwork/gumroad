# frozen_string_literal: true

class SaveUpsellService
  PERMITTED_PARAMS = [
    :name, :text, :description, :cross_sell, :product_id, :variant_id, :universal, :replace_selected_products, :offer_matching_version, :paused,
    { offer_code: [:amount_cents, :amount_percentage, :code], product_ids: [], upsell_variants: [:selected_variant_id, :offered_variant_id] }
  ].freeze

  # `affiliate_request` asks another seller for permission to offer their product, given as
  # { product_url:, commission_percentage: }. It takes the place of a product_id.
  def initialize(seller:, params:, upsell: nil, affiliate_request: nil)
    @seller = seller
    @params = params
    @cross_sell_request = RequestAffiliateCrossSellService.new(seller:, url: affiliate_request[:product_url], commission_percentage: affiliate_request[:commission_percentage]) if affiliate_request
    @existing_upsell = upsell
  end

  def perform
    @upsell = existing_upsell || seller.upsells.build

    unless valid_upsell_variants_shape?
      upsell.errors.add(:base, "upsell_variants must be an array of variant mappings.")
      return upsell
    end

    unless valid_offer_code_shape?
      upsell.errors.add(:base, "offer_code must be an object.")
      return upsell
    end

    return upsell if cross_sell_request && !cross_sell_requestable?

    # On a persisted upsell, HABTM assignments and mark_deleted! write
    # immediately — before save runs the validations — so a failed save must
    # roll those writes back too.
    ActiveRecord::Base.transaction do
      if cross_sell_request
        cross_sell_request.request!
        if cross_sell_request.error
          upsell.errors.add(:base, cross_sell_request.error)
          raise ActiveRecord::Rollback
        end
      end

      assign_upsell_attributes

      if existing_upsell
        update_upsell_variants
        set_variant
      else
        set_variant
        create_upsell_variants
      end

      raise ActiveRecord::Rollback unless set_offer_code

      unless upsell.save
        # Callers read `errors` to decide success, so a save that fails without
        # populating them (an aborted callback) would render success for a write
        # that never happened.
        upsell.errors.add(:base, "Sorry, something went wrong.") if upsell.errors.empty?
        raise ActiveRecord::Rollback
      end
    end

    cross_sell_request&.approve_automatically if upsell.errors.empty?

    upsell
  end

  private
    attr_reader :seller, :params, :existing_upsell, :upsell, :cross_sell_request

    def cross_sell_requestable?
      if !ActiveModel::Type::Boolean.new.cast(upsell_params[:cross_sell])
        upsell.errors.add(:base, "Another seller's product can only be offered in a cross-sell.")
      elsif cross_sell_request.product.nil?
        upsell.errors.add(:base, cross_sell_request.error)
      end
      upsell.errors.empty?
    end

    def upsell_params
      @upsell_params ||= params.permit(*PERMITTED_PARAMS)
    end

    def assign_upsell_attributes
      upsell.assign_attributes(product: find_product!, selected_products: seller.products.by_external_ids(upsell_params[:product_ids]), **upsell_params.except(:product_id, :variant_id, :product_ids, :offer_code, :upsell_variants))
    end

    def find_product!
      return cross_sell_request.product if cross_sell_request

      external_id = upsell_params[:product_id]
      # The seller keeps editing an upsell whose affiliation has since ended.
      return existing_upsell.product if existing_upsell && existing_upsell.product.external_id == external_id

      seller.products.find_by_external_id(external_id) ||
        seller.products_to_cross_sell_as_affiliate.find_by_external_id(external_id) ||
        # A duplicate of such an upsell reaches the validation, which says why it can't be saved.
        Link.where(id: seller.upsells.alive.cross_sell.select(:product_id)).find_by_external_id!(external_id)
    end

    def set_variant
      if upsell_params[:variant_id].present?
        upsell.variant = BaseVariant.find_by_external_id!(upsell_params[:variant_id])
      else
        upsell.variant = nil
      end
    end

    # Returns false, with an error on the upsell, when the submitted discount cannot be set.
    def set_offer_code
      return set_affiliated_offer_code if upsell.offers_affiliated_product?

      # A code left over from an affiliated product belongs to that product's owner.
      upsell.offer_code = nil if upsell.owned_offer_code.nil?

      if upsell_params[:offer_code].blank?
        upsell.offer_code&.mark_deleted!
        upsell.offer_code = nil
      else
        offer_code = upsell_params[:offer_code].except(:code)
        offer_code[:amount_cents] ||= nil
        offer_code[:amount_percentage] ||= nil
        if upsell.offer_code.present?
          upsell.offer_code.assign_attributes(products: [upsell.product], **offer_code)
        else
          upsell.build_offer_code(user: seller, products: [upsell.product], **offer_code)
        end
      end
      true
    end

    # The product's owner funds a discount on it, so the seller picks one of the owner's codes and
    # cannot set an amount.
    def set_affiliated_offer_code
      upsell.owned_offer_code&.mark_deleted!

      if upsell_params[:offer_code].blank?
        upsell.offer_code = nil
        return true
      end

      code = upsell_params[:offer_code][:code].to_s.strip
      active_offer_code = upsell.product.find_offer_code(code:) if code.present?
      # The seller keeps editing an upsell whose code has since ended.
      return true if active_offer_code.nil? && code.present? && upsell.offer_code&.code == code && !upsell.product_id_changed?

      upsell.offer_code = active_offer_code
      return true if upsell.offer_code

      upsell.errors.add(:base, "Discount code not found. Enter one from #{upsell.product.user.display_name} for this product, with no minimum purchase and no limits on customers, versions or membership payments.", field: :offer_code)
      false
    end

    # A JSON object (or any non-list value) for upsell_variants must be rejected,
    # not iterated: iterating a Hash/Parameters yields [key, value] pairs, so
    # `upsell_variant[:selected_variant_id]` raises TypeError (500).
    def valid_upsell_variants_shape?
      variants = upsell_params[:upsell_variants]
      variants.blank? || variants.is_a?(Array)
    end

    # `permit` lets several objects through, as a list or under numbered keys, where one is expected.
    def valid_offer_code_shape?
      offer_code = upsell_params[:offer_code]
      offer_code.blank? || (offer_code.respond_to?(:key?) && offer_code.keys.none?(/\A-?\d+\z/))
    end

    def create_upsell_variants
      if upsell_params[:upsell_variants].present?
        variants = upsell.product.variants_or_skus

        upsell_params[:upsell_variants].each do |upsell_variant|
          upsell.upsell_variants.build(selected_variant: variants.find_by_external_id(upsell_variant[:selected_variant_id]), offered_variant: variants.find_by_external_id(upsell_variant[:offered_variant_id]))
        end
      end
    end

    def update_upsell_variants
      variants = upsell.product.variants_or_skus
      new_upsell_variants = upsell_params[:upsell_variants] || []

      upsell.upsell_variants.alive.each do |upsell_variant|
        new_offered_variant = new_upsell_variants.find { |new_upsell_variant| new_upsell_variant[:selected_variant_id] == upsell_variant.selected_variant.external_id }
        if new_offered_variant.present?
          upsell_variant.offered_variant = variants.find_by_external_id!(new_offered_variant[:offered_variant_id])
        else
          upsell_variant.mark_deleted!
        end
      end

      new_upsell_variants.each do |new_upsell_variant|
        selected_variant = BaseVariant.find_by_external_id!(new_upsell_variant[:selected_variant_id])
        if upsell.upsell_variants.alive.find_by(selected_variant:).blank?
          upsell.upsell_variants.build(selected_variant:, offered_variant: BaseVariant.find_by_external_id!(new_upsell_variant[:offered_variant_id]))
        end
      end
    end
end
