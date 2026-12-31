# frozen_string_literal: true

class Checkout::Upsells::OrdersController < Sellers::BaseController
  before_action { e404 unless Feature.active?(:checkout_upsell_order, current_seller) }

  def show
    authorize [:checkout, Upsell], :reorder?

    positions = current_seller.checkout_upsell_positions
    upsells = checkout_upsells
      .includes(:product, :variant, :offer_code, :selected_products, upsell_variants: [:selected_variant, :offered_variant])
      # Matches `offersForCart`: an upsell without a place follows the others, and checkout offers
      # replacements first, then add-ons, then version upgrades.
      .sort_by { [positions.fetch(_1.id, Float::INFINITY), _1.cross_sell? ? 0 : 1, _1.replace_selected_products? ? 0 : 1, _1.id] }

    render json: { upsells: }
  end

  def update
    authorize [:checkout, Upsell], :reorder?

    upsell_ids = params.expect(upsell_ids: []).map { Upsell.from_external_id(_1) }
    current_seller.update!(checkout_upsell_order: upsell_ids & checkout_upsells.ids)

    head :no_content
  end

  private
    def checkout_upsells
      current_seller.upsells.alive.not_is_content_upsell
    end
end
