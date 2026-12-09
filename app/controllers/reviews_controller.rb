# frozen_string_literal: true

class ReviewsController < ApplicationController
  share_omnibar_navigation only: :index

  layout "inertia"
  before_action :authenticate_user!
  after_action :verify_authorized

  def index
    authorize ProductReview

    presenter = ReviewsPresenter.new(current_seller)

    render inertia: "Reviews/Index", props: presenter.reviews_props
  end
end
