# frozen_string_literal: true

require "spec_helper"

describe "alternative page routes" do
  %w[lemon-squeezy patreon].each do |competitor|
    it "routes GET /#{competitor}-alternative to home#alternative" do
      expect(
        Rails.application.routes.recognize_path("http://#{DOMAIN}/#{competitor}-alternative", method: :get)
      ).to include(controller: "home", action: "alternative", competitor:)
    end
  end

  it "does not route a competitor without a page to home#alternative" do
    route = Rails.application.routes.recognize_path("http://#{DOMAIN}/substack-alternative", method: :get)
    expect(route).not_to include(controller: "home", action: "alternative")
  rescue ActionController::RoutingError
    # No route at all is also fine.
  end
end
