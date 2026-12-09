# frozen_string_literal: true

require "spec_helper"

describe "discord integration routes" do
  # Both actions mint or destroy a Discord membership for a purchase, so they must not be
  # reachable by a GET: a GET can be triggered by a link, an image tag or any other
  # cross-site navigation, and Rails skips CSRF verification on safe methods.
  %w[join_server leave_server].each do |action|
    it "routes POST /integrations/discord/#{action} to integrations/discord##{action}" do
      expect(
        Rails.application.routes.recognize_path("http://#{DOMAIN}/integrations/discord/#{action}", method: :post)
      ).to include(controller: "integrations/discord", action:)
    end

    it "does not route GET /integrations/discord/#{action} to integrations/discord##{action}" do
      route = Rails.application.routes.recognize_path("http://#{DOMAIN}/integrations/discord/#{action}", method: :get)
      expect(route[:controller]).not_to eq("integrations/discord")
    end
  end
end
