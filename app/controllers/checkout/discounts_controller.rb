# frozen_string_literal: true

class Checkout::DiscountsController < Sellers::BaseController
  include Pagy::Backend

  enable_mobile_app_web_view only: :index

  PER_PAGE = 10

  rescue_from ActiveModel::RangeError, with: :handle_range_error

  before_action :clean_params, only: [:create, :update]

  layout "inertia", only: [:index]

  def index
    authorize [:checkout, OfferCode]

    set_meta_tag(title: "Discounts")
    pagination, offer_codes = fetch_offer_codes
    presenter = Checkout::DiscountsPresenter.new(pundit_user:, offer_codes:, pagination:)

    render inertia: "Checkout/Discounts/Index",
           props: presenter.discounts_props.merge(flash_sale_enabled: Marketing::FlashSale.enabled_for?(current_seller))
  end

  def paged
    authorize [:checkout, OfferCode]

    pagination, offer_codes = fetch_offer_codes
    presenter = Checkout::DiscountsPresenter.new(pundit_user:)

    render json: { offer_codes: offer_codes.map { presenter.offer_code_props(_1) }, pagination: }
  end

  def statistics
    offer_code = current_seller.offer_codes.find_by_external_id!(params[:id])
    authorize [:checkout, offer_code]

    purchases = offer_code.purchases.offer_code_statistics
    uses = purchases.not_is_commission_completion_purchase
    per_item = uses.left_joins(:purchase_offer_code_discount)
                   .where(purchase_offer_code_discounts: { once_per_cart: [false, nil] })
                   .group(:link_id).sum(:quantity)
    legacy_per_cart = uses.joins(:purchase_offer_code_discount)
                          .where(purchase_offer_code_discounts: { once_per_cart: true, once_per_cart_allocation_id: nil })
                          .group(:link_id).count
    allocation_representatives = uses.joins(:purchase_offer_code_discount)
                                     .where(purchase_offer_code_discounts: { once_per_cart: true })
                                     .where.not(purchase_offer_code_discounts: { once_per_cart_allocation_id: nil })
                                     .group("purchase_offer_code_discounts.once_per_cart_allocation_id")
                                     .select("MIN(purchases.id)")
    allocated_per_cart = uses.where(id: allocation_representatives).group(:link_id).count
    uses_by_product = per_item.merge(legacy_per_cart) { |_link_id, item_uses, cart_uses| item_uses + cart_uses }
                              .merge(allocated_per_cart) { |_link_id, legacy_uses, allocation_uses| legacy_uses + allocation_uses }
    products = uses_by_product.transform_keys { ObfuscateIds.encrypt(_1) }

    render json: { uses: { total: uses_by_product.values.sum, products: }, revenue_cents: purchases.sum(:price_cents) }
  end

  def create
    authorize [:checkout, OfferCode]

    parse_date_times
    offer_code = current_seller.offer_codes.build(
      products: selected_products,
      variants: selected_options,
      ownership_products:,
      ownership_variants:,
      excluded_products:,
      **offer_code_params.except(:selected_product_ids, :selected_option_ids, :ownership_product_ids, :ownership_option_ids, :excluded_product_ids)
    )

    if offer_code.save
      pagination, offer_codes = fetch_offer_codes
      presenter = Checkout::DiscountsPresenter.new(pundit_user:)
      render json: { success: true, offer_codes: offer_codes.map { presenter.offer_code_props(_1) }, pagination: }
    else
      render json: { success: false, error_message: offer_code.errors.full_messages.first }
    end
  end

  def update
    offer_code = OfferCode.find_by_external_id!(params[:id])
    authorize [:checkout, offer_code]

    parse_date_times
    update_params = offer_code_params.except(:selected_product_ids, :selected_option_ids, :ownership_product_ids, :ownership_option_ids, :excluded_product_ids, :code, :ownership_duration_tiers).to_h
    if params.key?(:ownership_duration_tiers)
      update_params[:ownership_duration_tiers] = params[:ownership_duration_tiers].nil? ? nil : offer_code_params[:ownership_duration_tiers]
    end

    if offer_code.update(
      **update_params,
      products: selected_products(offer_code),
      variants: selected_options(offer_code),
      ownership_products: ownership_products(offer_code),
      ownership_variants: ownership_variants(offer_code),
      excluded_products: excluded_products(offer_code)
    )
      pagination, offer_codes = fetch_offer_codes
      presenter = Checkout::DiscountsPresenter.new(pundit_user:)
      render json: { success: true, offer_codes: offer_codes.map { presenter.offer_code_props(_1) }, pagination: }
    else
      render json: { success: false, error_message: offer_code.errors.full_messages.first }
    end
  end

  def destroy
    offer_code = OfferCode.find_by_external_id!(params[:id])
    authorize [:checkout, offer_code]

    if offer_code.mark_deleted
      render json: { success: true }
    else
      render json: { success: false, error_message: offer_code.errors.full_messages.first }, status: :unprocessable_entity
    end
  end

  private
    def offer_code_params
      params.permit(
        :name, :code, :universal, :max_purchase_count, :amount_cents, :amount_percentage,
        :currency_type, :valid_at, :expires_at, :minimum_quantity, :duration_in_billing_cycles,
        :minimum_amount_cents, :existing_customers_only, :new_customers_only, :once_per_cart, :auto_apply, :sale_label,
        selected_product_ids: [], selected_option_ids: [], ownership_product_ids: [], ownership_option_ids: [], excluded_product_ids: [],
        ownership_duration_tiers: [[:months, :amount_percentage]]
      )
    end

    # Each of these resolves the products for one many-to-many association from the
    # submitted *_ids. On update, a request may omit a key entirely (e.g. a client
    # patching only the name): assigning `by_external_ids(nil)` would resolve to an
    # empty set and silently wipe the saved rows, so when the key is absent we keep
    # whatever is already persisted. The dashboard form always sends every key, so
    # this only guards partial or programmatic updates. On create there is no record
    # to fall back to, so the id list (possibly empty) is always used.
    def selected_products(offer_code = nil)
      return offer_code.products if offer_code && !params.key?(:selected_product_ids)

      current_seller.products.by_external_ids(offer_code_params[:selected_product_ids])
    end

    def ownership_products(offer_code = nil)
      return offer_code.ownership_products if offer_code && !params.key?(:ownership_product_ids)

      current_seller.products.by_external_ids(offer_code_params[:ownership_product_ids])
    end

    # A Variant reaches its product through variant_category; a Sku stores it on link_id. Either
    # scope keeps another seller's option ids from being attached to this code.
    def ownership_variants(offer_code = nil)
      return offer_code.ownership_variants if offer_code && !params.key?(:ownership_option_ids)

      product_ids = current_seller.products.select(:id)
      category_ids = VariantCategory.where(link_id: product_ids).select(:id)
      requested = BaseVariant.by_external_ids(offer_code_params[:ownership_option_ids].to_a)
      requested.where(link_id: product_ids).or(requested.where(variant_category_id: category_ids))
    end

    def selected_options(offer_code = nil)
      product_ids = selected_products(offer_code).map(&:id)
      requested = if offer_code && !params.key?(:selected_option_ids)
        offer_code.variants
      else
        # An option deleted while the form is open must still restrict its product.
        BaseVariant.by_external_ids(offer_code_params[:selected_option_ids].to_a)
      end
      category_ids = VariantCategory.where(link_id: product_ids).select(:id)
      requested.where(link_id: product_ids).or(requested.where(variant_category_id: category_ids))
    end

    def excluded_products(offer_code = nil)
      universal = params.key?(:universal) ? ActiveModel::Type::Boolean.new.cast(offer_code_params[:universal]) : offer_code&.universal?
      return Link.none unless universal
      return offer_code.excluded_products if offer_code && !params.key?(:excluded_product_ids)

      current_seller.products.by_external_ids(offer_code_params[:excluded_product_ids])
    end

    def paged_params
      params.permit(:page, sort: [:key, :direction])
    end

    def clean_params
      params[:currency_type] = nil if params[:currency_type].blank?
      if offer_code_params[:amount_percentage].present?
        params[:amount_cents] = nil
        params[:currency_type] = nil
        params[:once_per_cart] = false
      elsif params.key?(:amount_cents)
        # Only nil the percentage when the client actually submitted a cents amount
        # (a percent→cents conversion). A partial update that sends neither amount
        # must leave the existing percentage untouched, or it silently wipes it.
        params[:amount_percentage] = nil
      end
    end

    def parse_date_times
      offer_code_params[:valid_at] = Time.zone.parse(offer_code_params[:valid_at]) if offer_code_params[:valid_at].present?
      offer_code_params[:expires_at] = Time.zone.parse(offer_code_params[:expires_at]) if offer_code_params[:expires_at].present?
    end

    def handle_range_error
      render json: { success: false, error_message: "The value entered is too large. Please enter a smaller number." }, status: :unprocessable_entity
    end

    def fetch_offer_codes
      # Map user-facing query params to internal params
      params[:sort] = { key: params[:column], direction: params[:sort] } if params[:column].present? && params[:sort].present?

      offer_codes = current_seller.offer_codes
                      .alive
                      .where.not(code: nil)
                      .includes(:products, :ownership_products, :excluded_products, :variants, :ownership_variants)
                      .sorted_by(**paged_params[:sort].to_h.symbolize_keys).order(updated_at: :desc)
      offer_codes = offer_codes.where("name LIKE :query OR code LIKE :query", query: "%#{params[:query]}%") if params[:query].present?
      offer_codes_count = offer_codes.count.is_a?(Hash) ? offer_codes.count.length : offer_codes.count

      # Map invalid page numbers to the closest valid page number
      total_pages = (offer_codes_count / PER_PAGE.to_f).ceil
      page_num = paged_params[:page].to_i
      if page_num <= 0
        page_num = 1
      elsif page_num > total_pages && total_pages != 0
        page_num = total_pages
      end

      begin
        pagination, offer_codes = pagy(offer_codes, page: page_num, limit: PER_PAGE)
      rescue Pagy::OverflowError => e
        pagination, offer_codes = pagy(offer_codes, page: e.pagy.last, limit: PER_PAGE)
      end
      # Only Variant has `variant_category` (a Sku reads its own link_id), so this can't be a nested include.
      options = offer_codes.flat_map { |offer_code| offer_code.variants + offer_code.ownership_variants }
      ActiveRecord::Associations::Preloader.new(records: options.grep(Variant), associations: :variant_category).call

      [PagyPresenter.new(pagination).props, offer_codes]
    end
end
