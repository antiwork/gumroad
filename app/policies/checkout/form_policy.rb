# frozen_string_literal: true

class Checkout::FormPolicy < ApplicationPolicy
  def show?
    user.role_accountant_for?(seller) ||
    user.role_admin_for?(seller) ||
    user.role_marketing_for?(seller) ||
    user.role_support_for?(seller)
  end

  def update?
    user.role_admin_for?(seller) ||
    user.role_marketing_for?(seller)
  end

  def permitted_attributes
    {
      user: user_attributes,
      custom_fields: [[:id, :type, :name, :required, :global, :collect_per_product, { products: [] }]]
    }
  end

  private
    def user_attributes
      attributes = [:display_offer_code_field, :recommendation_type, :tipping_enabled, :ach_payments_enabled, :gifting_disabled, :link_disabled, :paypal_card_funding_disabled]
      attributes << :recommend_free_products if Feature.active?(:checkout_free_product_ranking, seller)
      attributes << :tax_inclusive_pricing_enabled if Feature.active?(TaxInclusivePricing::FEATURE, seller)
      attributes << { checkout_design: CheckoutDesign.attribute_names.map(&:to_sym) } if CheckoutDesign.released_to?(seller)
      attributes
    end
end
