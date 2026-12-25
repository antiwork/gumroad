# frozen_string_literal: true

class SaveUpsellService
  PERMITTED_PARAMS = [
    :name, :text, :description, :cross_sell, :product_id, :variant_id, :universal, :replace_selected_products, :offer_matching_version, :paused,
    { offer_code: [:amount_cents, :amount_percentage], product_ids: [], upsell_variants: [:selected_variant_id, :offered_variant_id] }
  ].freeze

  def initialize(seller:, params:, upsell: nil)
    @seller = seller
    @params = params
    @existing_upsell = upsell
  end

  def perform
    @upsell = existing_upsell || seller.upsells.build

    unless valid_upsell_variants_shape?
      upsell.errors.add(:base, "upsell_variants must be an array of variant mappings.")
      return upsell
    end

    # On a persisted upsell, HABTM assignments and mark_deleted! write
    # immediately — before save runs the validations — so a failed save must
    # roll those writes back too.
    ActiveRecord::Base.transaction do
      assign_upsell_attributes

      if existing_upsell
        update_upsell_variants
        set_variant
      else
        set_variant
        create_upsell_variants
      end

      set_offer_code

      unless upsell.save
        # Callers read `errors` to decide success, so a save that fails without
        # populating them (an aborted callback) would render success for a write
        # that never happened.
        upsell.errors.add(:base, "Sorry, something went wrong.") if upsell.errors.empty?
        raise ActiveRecord::Rollback
      end
    end

    upsell
  end

  private
    attr_reader :seller, :params, :existing_upsell, :upsell

    def upsell_params
      @upsell_params ||= params.permit(*PERMITTED_PARAMS)
    end

    def assign_upsell_attributes
      upsell.assign_attributes(product: seller.products.find_by_external_id!(upsell_params[:product_id]), selected_products: seller.products.by_external_ids(upsell_params[:product_ids]), **upsell_params.except(:product_id, :variant_id, :product_ids, :offer_code, :upsell_variants))
    end

    def set_variant
      if upsell_params[:variant_id].present?
        upsell.variant = BaseVariant.find_by_external_id!(upsell_params[:variant_id])
      else
        upsell.variant = nil
      end
    end

    def set_offer_code
      if upsell_params[:offer_code].blank?
        upsell.offer_code&.mark_deleted!
        upsell.offer_code = nil
      else
        offer_code = upsell_params[:offer_code]
        offer_code[:amount_cents] ||= nil
        offer_code[:amount_percentage] ||= nil
        if upsell.offer_code.present?
          upsell.offer_code.assign_attributes(products: [upsell.product], **offer_code)
        else
          upsell.build_offer_code(user: seller, products: [upsell.product], **offer_code)
        end
      end
    end

    # A JSON object (or any non-list value) for upsell_variants must be rejected,
    # not iterated: iterating a Hash/Parameters yields [key, value] pairs, so
    # `upsell_variant[:selected_variant_id]` raises TypeError (500).
    def valid_upsell_variants_shape?
      variants = upsell_params[:upsell_variants]
      variants.blank? || variants.is_a?(Array)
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
