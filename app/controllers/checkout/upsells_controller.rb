# frozen_string_literal: true

class Checkout::UpsellsController < Sellers::BaseController
  include Pagy::Backend

  enable_mobile_app_web_view only: :index

  PER_PAGE = 20

  layout "inertia", only: [:index]

  def index
    authorize [:checkout, Upsell]

    set_meta_tag(title: "Upsells")
    pagination, upsells = fetch_upsells
    upsells_props = Checkout::UpsellsPresenter.new(pundit_user:, pagination:, upsells:).upsells_props

    render inertia: "Checkout/Upsells/Index",
           props: upsells_props
  end

  def paged
    authorize [:checkout, Upsell]

    pagination, upsells = fetch_upsells

    render json: { upsells:, pagination: }
  end

  def cart_item
    authorize [:checkout, Upsell]

    product = current_seller.products.find_by_external_id(params[:product_id]) ||
      current_seller.products_to_cross_sell_as_affiliate.find_by_external_id(params[:product_id]) ||
      Link.where(id: current_seller.upsells.alive.cross_sell.select(:product_id)).find_by_external_id!(params[:product_id])

    render json: cart_item_for(product)
  end

  # Finds another seller's product from its pasted URL, so the form can offer it.
  def affiliate_product
    authorize [:checkout, Upsell]

    cross_sell_request = RequestAffiliateCrossSellService.new(seller: current_seller, url: params[:url])
    product = cross_sell_request.product
    return render json: { success: false, error: cross_sell_request.error } if product.nil?

    render json: {
      success: true,
      product: Checkout::UpsellsPresenter.product_props([product], seller: current_seller).first,
      cart_item: cart_item_for(product),
      **cross_sell_request.terms,
    }
  end

  def create
    authorize [:checkout, Upsell]

    @upsell = SaveUpsellService.new(seller: current_seller, params:, affiliate_request:).perform

    if @upsell.errors.empty?
      pagination, upsells = fetch_upsells
      render json: { success: true, upsells:, pagination: }
    else
      render_save_error
    end
  end

  def update
    @upsell = current_seller.upsells.includes(:product, :offer_code, upsell_variants: [:selected_variant]).find_by_external_id!(params[:id])
    authorize [:checkout, @upsell]

    SaveUpsellService.new(seller: current_seller, params:, upsell: @upsell, affiliate_request:).perform

    if @upsell.errors.empty?
      pagination, upsells = fetch_upsells
      render json: { success: true, upsells:, pagination: }
    else
      render_save_error
    end
  end

  def destroy
    upsell = current_seller.upsells.includes(:offer_code, :upsell_variants).find_by_external_id!(params[:id])
    authorize [:checkout, upsell]

    upsell.owned_offer_code&.mark_deleted
    upsell.upsell_variants.each(&:mark_deleted)

    if upsell.mark_deleted
      pagination, upsells = fetch_upsells
      render json: { success: true, upsells:, pagination: }
    else
      render json: { success: false, error: upsell.errors.first.message }
    end
  end

  def statistics
    upsell = current_seller.upsells.alive.find_by_external_id!(params[:id])
    authorize [:checkout, upsell]

    statistics = Upsell.where(id: upsell.id)
      .joins(:purchases_that_count_towards_volume)
      .group(:selected_product_id, :upsell_variant_id)
      .select(:selected_product_id, :upsell_variant_id, "SUM(purchases.quantity) AS total_quantity", "#{Upsell::REVENUE_CENTS_SQL} AS total_revenue_cents")

    selected_products = {}
    upsell_variants = {}
    total = 0
    revenue_cents = 0

    statistics.each do |record|
      product_id = ObfuscateIds.encrypt(record.selected_product_id)
      selected_products[product_id] = (selected_products[product_id] || 0) + record.total_quantity
      upsell_variants[ObfuscateIds.encrypt(record.upsell_variant_id)] = record.total_quantity if record.upsell_variant_id.present?
      total += record.total_quantity
      revenue_cents += record.total_revenue_cents.to_i
    end

    render json: {
      uses: {
        total:,
        selected_products:,
        upsell_variants:,
      },
      revenue_cents:,
    }
  end

  private
    def affiliate_request
      request = params.permit(affiliate_request: %i[product_url commission_percentage])[:affiliate_request]
      # `permit` lets a list of objects through where one object is expected.
      request.presence unless request.is_a?(Array)
    end

    def cart_item_for(product)
      CheckoutPresenter.new(logged_in_user: nil, ip: nil).checkout_product(
        product,
        product.cart_item({
                            option: product.is_tiered_membership ? product.alive_variants.first.external_id : nil
                          }),
        {}
      )
    end

    # `field` names the form input the message belongs to, when it belongs to one.
    def render_save_error
      error = @upsell.errors.first
      render json: { success: false, error: error.message, field: error.options[:field] }
    end

    def paged_params
      params.permit(:page, sort: [:key, :direction])
    end

    def fetch_upsells
      upsells = current_seller.upsells
                      .alive
                      .not_is_content_upsell
                      .includes(:product, :variant, :offer_code, :selected_products, upsell_variants: [:selected_variant, :offered_variant])
                      .sorted_by(**paged_params[:sort].to_h.symbolize_keys)
                      .order(updated_at: :desc)
      upsells = upsells.where("name LIKE :query", query: "%#{params[:query]}%") if params[:query].present?

      pagination, upsells = pagy(upsells, page: [paged_params[:page].to_i, 1].max, limit: PER_PAGE)

      [PagyPresenter.new(pagination).props, upsells]
    end
end
