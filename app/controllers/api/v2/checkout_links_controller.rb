# frozen_string_literal: true

class Api::V2::CheckoutLinksController < Api::V2::BaseController
  # Read scopes, because this only builds a URL from public product data and saves nothing.
  before_action { doorkeeper_authorize!(*Doorkeeper.configuration.public_api_read_scopes.concat([:view_public])) }

  def create
    link = Checkout::LinkBuilder.new(
      seller: current_resource_owner,
      **%i[products codes clear_cart url_params].index_with { normalize_params_recursively(params[_1]) }
    )
    url = link.url
    return render_response(false, message: link.error) if url.nil?

    render_response(true, url:)
  end
end
