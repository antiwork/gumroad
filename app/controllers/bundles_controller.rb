# frozen_string_literal: true

class BundlesController < Sellers::BaseController
  include Product::BundlesMarketing

  def show
    bundle = Link.can_be_bundle.find_by_external_id!(params[:id])
    authorize bundle

    redirect_to edit_bundle_product_path(bundle.external_id), status: :moved_permanently
  end

  def create_from_email
    authorize Link, :create?

    bundle = current_seller.products.build(
      name: BUNDLE_NAMES[create_from_email_permitted_params[:type]],
      is_bundle: true,
      native_type: Link::NATIVE_TYPE_BUNDLE,
      price_cents: create_from_email_permitted_params[:price],
      price_currency_type: current_seller.currency_type,
      from_bundle_marketing: true,
      draft: true,
    )
    products = current_seller.products.by_external_ids(create_from_email_permitted_params[:products])
    products.each do |product|
      # A printed copy makes every buyer enter an address, so pick one only when there is nothing else.
      variant = product.alive_variants.min_by.with_index { |version, index| [version.ships_as_printed_edition? ? 1 : 0, index] }
      bundle.bundle_products.build(bundle:, product:, variant:, quantity: 1)
    end

    # The link is the only input, so a validation failure means it is stale
    # (unknown type, price under the currency minimum) rather than a server fault.
    if bundle.save
      redirect_to edit_bundle_product_path(bundle.external_id)
    else
      redirect_to products_path, alert: "This bundle link is no longer valid. Use New product to create a bundle."
    end
  end

  private
    def create_from_email_permitted_params
      params.permit(:type, :price, products: [])
    end
end
