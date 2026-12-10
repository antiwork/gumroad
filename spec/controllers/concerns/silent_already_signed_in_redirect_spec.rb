# frozen_string_literal: true

require "spec_helper"

# The concern is only ever exercised through a real Devise session controller: it overrides
# Devise's require_no_authentication, which LoginsController prepends as a before_action.
describe SilentAlreadySignedInRedirect, type: :request do
  include Devise::Test::IntegrationHelpers

  before do
    allow_any_instance_of(ActionDispatch::Request).to receive(:host).and_return(VALID_REQUEST_HOSTS.first)
  end

  context "when the visitor is signed out" do
    it "renders the login page instead of bouncing" do
      get "/login"

      expect(response).to be_successful
    end
  end

  context "when the visitor already holds a session" do
    let(:user) { create(:user) }

    before { sign_in user }

    it "bounces to the signed-in home" do
      get "/login"

      expect(response).to redirect_to("/dashboard")
    end

    it "keeps a next on one of our own subdomains, host included" do
      stub_const("ROOT_DOMAIN", "test.gumroad.com")

      get "/login", params: { next: "http://seller.test.gumroad.com/l/custom-permalink" }

      expect(response).to redirect_to("http://seller.test.gumroad.com/l/custom-permalink")
    end

    it "keeps only the path of a next on a custom domain, which is not a subdomain we serve" do
      stub_const("ROOT_DOMAIN", "test.gumroad.com")

      get "/login", params: { next: "https://shop.example.com/l/custom-permalink" }

      expect(response).to redirect_to("/l/custom-permalink")
    end

    it "keeps only the path of a next on a host we do not control" do
      stub_const("ROOT_DOMAIN", "test.gumroad.com")

      get "/login", params: { next: "https://evil.example.com/l/custom-permalink" }

      expect(response).to redirect_to("/l/custom-permalink")
    end
  end
end
