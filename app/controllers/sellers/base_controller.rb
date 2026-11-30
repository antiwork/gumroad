# frozen_string_literal: true

class Sellers::BaseController < ApplicationController
  share_omnibar_navigation

  include RequireAccountEmail

  before_action :authenticate_user!
  after_action :verify_authorized
end
