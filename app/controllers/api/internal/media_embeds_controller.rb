# frozen_string_literal: true

class Api::Internal::MediaEmbedsController < Api::Internal::BaseController
  before_action :authenticate_user!

  def show
    render json: { embed: MediaEmbeds::Resolver.resolve(params.require(:url)) }
  end
end
