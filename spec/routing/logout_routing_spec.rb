# frozen_string_literal: true

require "spec_helper"

describe "logout route" do
  # Signing out changes the session, so only DELETE is routed: a GET can be triggered by a
  # link, an image tag or any other cross-site navigation, and Rails skips CSRF verification on
  # safe methods.
  it "routes DELETE /logout to logins#destroy" do
    expect(
      Rails.application.routes.recognize_path("http://#{DOMAIN}/logout", method: :delete)
    ).to include(controller: "logins", action: "destroy")
  end

  it "does not route GET /logout to logins#destroy" do
    route = Rails.application.routes.recognize_path("http://#{DOMAIN}/logout", method: :get)
    expect(route[:controller]).not_to eq("logins")
  end
end
