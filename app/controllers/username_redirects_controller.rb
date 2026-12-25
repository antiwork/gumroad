# frozen_string_literal: true

class UsernameRedirectsController < ApplicationController
  def show
    seller = Subdomain.find_renamed_seller_by_request(request) || e404
    redirect_to "#{seller.subdomain_with_protocol}#{request.fullpath}", status: :moved_permanently, allow_other_host: true
  end
end
