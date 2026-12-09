# frozen_string_literal: true

require "spec_helper"

describe OmniAuth::Strategies::Instagram do
  let(:app) { ->(_env) { [200, {}, ["ok"]] } }
  let(:strategy) { described_class.new(app, "app-id", "app-secret") }

  def assign_env(user)
    warden = instance_double(Warden::Proxy, user:)
    strategy.instance_variable_set(:@env, { "warden" => warden })
  end

  describe "#instagram_connect_enabled?" do
    it "is false when the flag is off" do
      assign_env(create(:user))

      expect(strategy.send(:instagram_connect_enabled?)).to eq(false)
    end

    it "is true when the signed-in user has the flag" do
      user = create(:user)
      Feature.activate_user(:instagram_connect, user)
      assign_env(user)

      expect(strategy.send(:instagram_connect_enabled?)).to eq(true)
    end

    it "uses the impersonated seller as the flag actor" do
      admin = create(:admin_user)
      seller = create(:user)
      Feature.activate_user(:instagram_connect, seller)
      allow($redis).to receive(:get).with(RedisKey.impersonated_user(admin.id)).and_return(seller.id.to_s)
      assign_env(admin)

      expect(strategy.send(:instagram_connect_enabled?)).to eq(true)
    end
  end

  describe "#authorize_params" do
    let(:session) { {} }

    before do
      stub_const("INSTAGRAM_LOGIN_CONFIG_ID", "login-config")
      stub_const("INSTAGRAM_PUBLISH_CONFIG_ID", "publish-config")
      allow(strategy).to receive(:session).and_return(session)
    end

    it "uses the profile-only configuration by default and asks for no scopes" do
      assign_env(create(:user))

      params = strategy.authorize_params

      expect(params[:config_id]).to eq("login-config")
      expect(params).not_to have_key(:scope)
      expect(session[described_class::CONFIG_SESSION_KEY]).to eq("login-config")
    end

    it "uses the publishing configuration for a seller with Instagram posting enabled" do
      user = create(:user)
      Feature.activate_user(:marketing_instagram_posting, user)
      assign_env(user)

      expect(strategy.authorize_params[:config_id]).to eq("publish-config")
      expect(session[described_class::CONFIG_SESSION_KEY]).to eq("publish-config")
    end

    it "offers Instagram as well as Facebook on Meta's login screen" do
      assign_env(create(:user))

      expect(strategy.authorize_params).to include("prompt" => "login", "override_default_response_type" => "true")
    end
  end

  describe "#request_phase" do
    it "redirects to Social connections when the flag is off for a signed-in user" do
      assign_env(create(:user))

      status, headers, = strategy.request_phase

      expect(status).to eq(302)
      expect(headers["Location"]).to eq("/settings/social_connections")
    end

    it "redirects to login when the flag is off and no user is signed in" do
      assign_env(nil)

      status, headers, = strategy.request_phase

      expect(status).to eq(302)
      expect(headers["Location"]).to eq("/login")
    end
  end

  describe "#callback_phase" do
    let(:session) { {} }
    let(:callback_strategy) { described_class.new(app, "app-id", "app-secret") }
    let(:redirect_uri) { "https://example.com/users/auth/instagram/callback" }
    let(:token_request) do
      stub_request(:post, "https://graph.facebook.com/oauth/access_token")
        .to_return(
          headers: { "Content-Type" => "application/json" },
          body: { access_token: "system-user-token", token_type: "bearer" }.to_json,
        )
    end
    let(:me_request) do
      stub_request(:get, "https://graph.facebook.com/#{INSTAGRAM_API_VERSION}/me")
        .with(query: { fields: "id,client_business_id" }, headers: { "Authorization" => "Bearer system-user-token" })
        .to_return(
          headers: { "Content-Type" => "application/json" },
          body: { id: "system-user-1", client_business_id: "business-1" }.to_json,
        )
    end

    before do
      stub_const("INSTAGRAM_LOGIN_CONFIG_ID", "login-config")
      [strategy, callback_strategy].each do |instance|
        allow(instance).to receive(:full_host).and_return("https://example.com")
        allow(instance).to receive(:instagram_connect_enabled?).and_return(true)
        instance.options.callback_path = "/users/auth/instagram/callback"
      end
      strategy.instance_variable_set(:@env, Rack::MockRequest.env_for("https://example.com/users/auth/instagram").merge("rack.session" => session))
      token_request
      me_request
    end

    it "validates state and uses the authorization redirect URI without callback query parameters" do
      _, headers, = strategy.request_phase
      authorize_params = Rack::Utils.parse_query(URI(headers["Location"]).query)
      expect(authorize_params.fetch("redirect_uri")).to eq(redirect_uri)
      state = authorize_params.fetch("state")
      expect(state).to be_present
      expect(session["omniauth.state"]).to eq(state)

      callback_env = Rack::MockRequest.env_for("#{redirect_uri}?#{Rack::Utils.build_query(code: "authorization-code", state:)}").merge("rack.session" => session)
      callback_strategy.instance_variable_set(:@env, callback_env)

      expect(callback_strategy.callback_phase.first).to eq(200)
      expect(callback_env["omniauth.auth"].uid).to eq("system-user-1")
      expect(callback_env["omniauth.auth"].credentials.token).to eq("system-user-token")
      expect(callback_env["omniauth.auth"].extra.config_id).to eq("login-config")
      expect(callback_env["omniauth.auth"].extra.raw_info["client_business_id"]).to eq("business-1")
      expect(session).not_to have_key("omniauth.state")
      expect(token_request.with(body: hash_including("code" => "authorization-code", "redirect_uri" => redirect_uri))).to have_been_requested.once
    end

    [nil, "mismatched-state"].each do |state|
      it "rejects #{state.nil? ? 'missing' : 'mismatched'} state before token exchange" do
        strategy.request_phase
        callback_env = Rack::MockRequest.env_for("#{redirect_uri}?#{Rack::Utils.build_query(code: "authorization-code", state:)}").merge("rack.session" => session)
        callback_strategy.instance_variable_set(:@env, callback_env)
        allow(OmniAuth.config).to receive(:on_failure).and_return(->(_env) { [401, {}, []] })

        expect(callback_strategy.callback_phase.first).to eq(401)
        expect(callback_env["omniauth.error.type"]).to eq(:csrf_detected)
        expect(callback_env).not_to have_key("omniauth.auth")
        expect(token_request).not_to have_been_requested
      end
    end
  end
end
