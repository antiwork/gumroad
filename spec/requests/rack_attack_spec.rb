# frozen_string_literal: true

require "spec_helper"

describe "Rack::Attack throttle", type: :request do
  def reset_rack_attack!
    Rack::Attack.cache.store.flushdb
    Rack::Attack.reset!
  end

  before do
    allow_any_instance_of(ActionDispatch::Request).to receive(:host).and_return(VALID_REQUEST_HOSTS.first)
  end

  describe "password reset throttle" do
    def password_reset_request(path, ip: "203.0.113.200", body: {}, content_type: "application/json")
      Rack::Attack::Request.new(
        Rack::MockRequest.env_for(
          path,
          method: "POST",
          input: content_type == "application/json" ? body.to_json : body.to_query,
          "CONTENT_TYPE" => content_type,
          "HTTP_CF_CONNECTING_IP" => ip
        )
      )
    end

    def reset_throttled?(request)
      Rack::Attack.configuration.throttled?(request)
    end

    before { reset_rack_attack! }
    after { reset_rack_attack! }

    it "returns 429 for a fourth POST to the routable path" do
      headers = { "CF-Connecting-IP" => "203.0.113.250" }

      travel_to(Time.current) do
        3.times do |i|
          post "/users/forgot_password", params: { user: { email: "nonexistent-rate-limit-probe@example.com" } }, headers: headers, as: :json
          expect(response.status).not_to eq(429), "request #{i + 1} unexpectedly throttled"
        end

        post "/users/forgot_password", params: { user: { email: "nonexistent-rate-limit-probe@example.com" } }, headers: headers, as: :json
        expect(response.status).to eq(429)
      end
    end

    it "does not raise TypeError when json_params contain non-Hash nested values" do
      expect(reset_throttled?(password_reset_request("/users/forgot_password.json", body: { user: "not-a-hash" }))).to be(false)
    end

    it "throttles the web reset path by IP" do
      travel_to(Time.current) do
        3.times { |i| expect(reset_throttled?(password_reset_request("/users/forgot_password"))).to be(false), "request #{i + 1} unexpectedly throttled" }
        expect(reset_throttled?(password_reset_request("/users/forgot_password"))).to be(true)
      end
    end

    it "does not throttle GET, PUT or PATCH on the same path" do
      travel_to(Time.current) do
        %w[GET PUT PATCH].each do |method|
          5.times do |i|
            request = Rack::Attack::Request.new(
              Rack::MockRequest.env_for(
                "/users/forgot_password",
                method:,
                input: { user: { email: "target@example.com" } }.to_json,
                "CONTENT_TYPE" => "application/json",
                "HTTP_CF_CONNECTING_IP" => "203.0.113.201"
              )
            )
            expect(reset_throttled?(request)).to be(false), "#{method} request #{i + 1} unexpectedly throttled"
          end
        end
      end
    end

    describe "when the query string and the body name different recipients" do
      let!(:target) { create(:user, email: "reset-target@example.com") }
      let!(:bystander) { create(:user, email: "reset-bystander@example.com") }

      def reset_with_body_decoy(recipient, ip:, body:, content_type:)
        post "/users/forgot_password?#{{ user: { email: recipient } }.to_query}",
             params: body,
             headers: { "CONTENT_TYPE" => content_type, "CF-Connecting-IP" => ip }
      end

      {
        "a JSON body" => ["application/json", ->(decoy) { { user: { email: decoy } }.to_json }],
        "a form body" => ["application/x-www-form-urlencoded", ->(decoy) { { user: { email: decoy } }.to_query }],
        "a text/plain body holding JSON" => ["text/plain", ->(decoy) { { user: { email: decoy } }.to_json }],
        "a JSON body whose user is not a hash" => ["application/json", ->(_decoy) { { user: "decoy" }.to_json }]
      }.each do |description, (content_type, build_body)|
        it "keys the address budget on the query recipient Rails emails, given #{description}" do
          travel_to(Time.current) do
            4.times do |i|
              reset_with_body_decoy(target.email, ip: "198.51.100.#{10 + i}", body: build_body.call("decoy-#{i}@example.com"), content_type:)
              expect(response).to have_http_status(:see_other), "request #{i + 1} did not reach the query recipient"
            end

            reset_with_body_decoy(target.email, ip: "198.51.100.20", body: build_body.call("decoy-4@example.com"), content_type:)
            expect(response).to have_http_status(:too_many_requests)
            expect(request.env["rack.attack.matched"]).to eq("password_reset/email")
            expect(request.env["rack.attack.match_discriminator"]).to eq("user:#{target.id}")

            reset_with_body_decoy(bystander.email, ip: "198.51.100.21", body: build_body.call(target.email), content_type:)
            expect(response).to have_http_status(:see_other)
          end
        end
      end
    end

    describe "when spellings the users collation matches name one account" do
      let!(:target) { create(:user, email: "strasse-target@example.com") }
      let!(:bystander) { create(:user, email: "strasse-bystander@example.com") }

      { "/users/forgot_password" => VALID_REQUEST_HOSTS.first, "/mobile/forgot_password" => VALID_API_REQUEST_HOSTS.first }.each do |path, host|
        it "shares one budget across accented, sharp-s and zero-width spellings on #{path}" do
          allow_any_instance_of(ActionDispatch::Request).to receive(:host).and_return(host)

          travel_to(Time.current) do
            ["stràsse-target@example.com", "straße-target@example.com", "stras\u200Bse-target@example.com", "STRASSE-Target@example.com"].each_with_index do |email, i|
              post path, params: { user: { email: } }, headers: { "CF-Connecting-IP" => "198.51.100.#{30 + i}" }, as: :json
              expect(response).to have_http_status(:see_other), "#{email.inspect} did not reach the persisted recipient"
            end

            post path, params: { user: { email: target.email } }, headers: { "CF-Connecting-IP" => "198.51.100.40" }, as: :json
            expect(response).to have_http_status(:too_many_requests)
            expect(request.env["rack.attack.matched"]).to eq("password_reset/email")
            expect(request.env["rack.attack.match_discriminator"]).to eq("user:#{target.id}")

            post path, params: { user: { email: bystander.email } }, headers: { "CF-Connecting-IP" => "198.51.100.41" }, as: :json
            expect(response).to have_http_status(:see_other)
          end
        end
      end
    end

    it "looks the account up once per request although every backoff tier evaluates the rule" do
      create(:user, email: "tiers-target@example.com")
      request = password_reset_request("/users/forgot_password", body: { user: { email: "tiers-target@example.com" } })
      user_queries = []
      count_user_queries = ->(*, payload) { user_queries << payload[:sql] if payload[:sql].include?("FROM `users`") }

      ActiveSupport::Notifications.subscribed(count_user_queries, "sql.active_record") do
        expect(reset_throttled?(request)).to be(false)
      end

      expect(Rack::Attack.configuration.throttles.keys.grep(%r{\Apassword_reset/email(/|\z)}).size).to eq(6)
      expect(user_queries.size).to eq(1)
    end

    it "falls back to the IP when user[email] is nested in a shape the controller cannot mail" do
      create(:user, email: "target@example.com")
      rule = Rack::Attack.configuration.throttles["password_reset/email"]

      [
        [{ user: { email: ["target@example.com"] } }, "application/json"],
        [{ user: { email: { address: "target@example.com" } } }, "application/json"],
        [{ user: ["target@example.com"] }, "application/json"],
        [[{ user: { email: "target@example.com" } }], "application/json"],
        [{ "user[email][]" => "target@example.com" }, "application/x-www-form-urlencoded"],
        [{ "user[email][address]" => "target@example.com" }, "application/x-www-form-urlencoded"],
        [{ "user[][email]" => "target@example.com" }, "application/x-www-form-urlencoded"]
      ].each do |body, content_type|
        request = password_reset_request("/users/forgot_password", body:, content_type:)
        expect(rule.block.call(request)).to eq("203.0.113.200"), "#{body.inspect} (#{content_type}) did not fall back to the IP"
      end
    end

    it "shares one IP budget across the format suffix and the mobile API path" do
      travel_to(Time.current) do
        expect(reset_throttled?(password_reset_request("/users/forgot_password"))).to be(false)
        expect(reset_throttled?(password_reset_request("/users/forgot_password.json"))).to be(false)
        expect(reset_throttled?(password_reset_request("/mobile/forgot_password"))).to be(false)
        expect(reset_throttled?(password_reset_request("/mobile/forgot_password.json"))).to be(true)
      end
    end

    it "throttles one target address across rotating IPs" do
      travel_to(Time.current) do
        4.times { |i| expect(reset_throttled?(password_reset_request("/users/forgot_password", ip: "203.0.113.#{100 + i}", body: { user: { email: "target@example.com" } }))).to be(false), "request #{i + 1} unexpectedly throttled" }
        expect(reset_throttled?(password_reset_request("/users/forgot_password", ip: "203.0.113.150", body: { user: { email: "target@example.com" } }))).to be(true)
      end
    end

    it "keeps a separate budget per target address" do
      travel_to(Time.current) do
        4.times { |i| expect(reset_throttled?(password_reset_request("/users/forgot_password", ip: "203.0.113.#{160 + i}", body: { user: { email: "user#{i}@example.com" } }))).to be(false) }
      end
    end

    it "shares one budget across equivalent spellings of the same address" do
      travel_to(Time.current) do
        ["Target@Example.com", "TARGET@EXAMPLE.COM", "target@Example.com", " target@example.com "].each_with_index do |email, i|
          expect(reset_throttled?(password_reset_request("/users/forgot_password", ip: "203.0.113.#{230 + i}", body: { user: { email: email } }))).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        expect(reset_throttled?(password_reset_request("/users/forgot_password", ip: "203.0.113.240", body: { user: { email: "target@example.com" } }))).to be(true)
      end
    end

    it "keys the per-address budget on a form-encoded submission" do
      travel_to(Time.current) do
        4.times { |i| expect(reset_throttled?(password_reset_request("/mobile/forgot_password", ip: "203.0.113.#{180 + i}", body: { "user[email]" => "form@example.com" }, content_type: "application/x-www-form-urlencoded"))).to be(false) }
        expect(reset_throttled?(password_reset_request("/mobile/forgot_password", ip: "203.0.113.199", body: { "user[email]" => "form@example.com" }, content_type: "application/x-www-form-urlencoded"))).to be(true)
      end
    end

    it "does not collapse address-less requests into one shared budget" do
      travel_to(Time.current) do
        4.times { |i| expect(reset_throttled?(password_reset_request("/users/forgot_password", ip: "203.0.113.#{210 + i}", body: { user: {} }))).to be(false) }
      end
    end
  end

  describe "receipt resend throttle" do
    def resend_request(path)
      Rack::Attack::Request.new(Rack::MockRequest.env_for(path, method: "POST", "HTTP_CF_CONNECTING_IP" => "203.0.113.201"))
    end

    before { reset_rack_attack! }
    after { reset_rack_attack! }

    it "throttles resending a purchase's receipt by IP" do
      travel_to(Time.current) do
        2.times { |i| expect(Rack::Attack.configuration.throttled?(resend_request("/purchases/abc/resend_receipt"))).to be(false), "request #{i + 1} unexpectedly throttled" }
        expect(Rack::Attack.configuration.throttled?(resend_request("/purchases/abc/resend_receipt"))).to be(true)
      end
    end

    it "shares one budget with the format-suffixed route" do
      travel_to(Time.current) do
        2.times { |i| expect(Rack::Attack.configuration.throttled?(resend_request("/purchases/abc/resend_receipt"))).to be(false), "request #{i + 1} unexpectedly throttled" }
        expect(Rack::Attack.configuration.throttled?(resend_request("/purchases/abc/resend_receipt.json"))).to be(true)
      end
    end

    it "keeps a separate budget per purchase" do
      travel_to(Time.current) do
        2.times { expect(Rack::Attack.configuration.throttled?(resend_request("/purchases/abc/resend_receipt"))).to be(false) }
        expect(Rack::Attack.configuration.throttled?(resend_request("/purchases/def/resend_receipt"))).to be(false)
      end
    end
  end

  describe "POST /oauth/token device grant throttle with malformed params" do
    it "does not raise when the params parser rejects malformed form params" do
      post "/oauth/token",
           params: "grant_type=#{Rack::Utils.escape(OauthDeviceAuthorization::GRANT_TYPE)}&grant_type[bad]=1",
           headers: { "CONTENT_TYPE" => "application/x-www-form-urlencoded" }

      expect(response.status).not_to eq(500)
    end

    it "throttles JSON device grant polls by IP and device code" do
      reset_rack_attack!

      travel_to(Time.current) do
        120.times do |i|
          request = Rack::Attack::Request.new(
            Rack::MockRequest.env_for(
              i.even? ? "/oauth/token" : "/oauth/token.json",
              method: "POST",
              input: { grant_type: OauthDeviceAuthorization::GRANT_TYPE, device_code: "json-device-code" }.to_json,
              "CONTENT_TYPE" => "application/json",
              "HTTP_CF_CONNECTING_IP" => "203.0.113.40"
            )
          )

          expect(Rack::Attack.configuration.throttled?(request)).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        request = Rack::Attack::Request.new(
          Rack::MockRequest.env_for(
            "/oauth/token.json",
            method: "POST",
            input: { grant_type: OauthDeviceAuthorization::GRANT_TYPE, device_code: "json-device-code" }.to_json,
            "CONTENT_TYPE" => "application/json",
            "HTTP_CF_CONNECTING_IP" => "203.0.113.40"
          )
        )

        expect(Rack::Attack.configuration.throttled?(request)).to be(true)
      end
    ensure
      reset_rack_attack!
    end

    it "throttles JSON content-type device grant polls with query params" do
      reset_rack_attack!

      query = "grant_type=#{Rack::Utils.escape(OauthDeviceAuthorization::GRANT_TYPE)}&device_code=query-device-code"

      travel_to(Time.current) do
        120.times do |i|
          request = Rack::Attack::Request.new(
            Rack::MockRequest.env_for(
              "/oauth/token?#{query}",
              method: "POST",
              input: {}.to_json,
              "CONTENT_TYPE" => "application/json",
              "HTTP_CF_CONNECTING_IP" => "203.0.113.50"
            )
          )

          expect(Rack::Attack.configuration.throttled?(request)).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        request = Rack::Attack::Request.new(
          Rack::MockRequest.env_for(
            "/oauth/token?#{query}",
            method: "POST",
            input: {}.to_json,
            "CONTENT_TYPE" => "application/json",
            "HTTP_CF_CONNECTING_IP" => "203.0.113.50"
          )
        )

        expect(Rack::Attack.configuration.throttled?(request)).to be(true)
      end
    ensure
      reset_rack_attack!
    end

    it "uses query params over JSON body params for the device code throttle key" do
      reset_rack_attack!

      query = "grant_type=#{Rack::Utils.escape(OauthDeviceAuthorization::GRANT_TYPE)}&device_code=query-device-code"

      travel_to(Time.current) do
        120.times do |i|
          request = Rack::Attack::Request.new(
            Rack::MockRequest.env_for(
              "/oauth/token?#{query}",
              method: "POST",
              input: { grant_type: OauthDeviceAuthorization::GRANT_TYPE, device_code: "body-device-code-#{i}" }.to_json,
              "CONTENT_TYPE" => "application/json",
              "HTTP_CF_CONNECTING_IP" => "203.0.113.60"
            )
          )

          expect(Rack::Attack.configuration.throttled?(request)).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        request = Rack::Attack::Request.new(
          Rack::MockRequest.env_for(
            "/oauth/token?#{query}",
            method: "POST",
            input: { grant_type: OauthDeviceAuthorization::GRANT_TYPE, device_code: "body-device-code-over" }.to_json,
            "CONTENT_TYPE" => "application/json",
            "HTTP_CF_CONNECTING_IP" => "203.0.113.60"
          )
        )

        expect(Rack::Attack.configuration.throttled?(request)).to be(true)
      end
    ensure
      reset_rack_attack!
    end

    it "uses query params over form body params for the device code throttle key" do
      reset_rack_attack!

      query = "grant_type=#{Rack::Utils.escape(OauthDeviceAuthorization::GRANT_TYPE)}&device_code=query-device-code"

      travel_to(Time.current) do
        120.times do |i|
          request = Rack::Attack::Request.new(
            Rack::MockRequest.env_for(
              "/oauth/token?#{query}",
              method: "POST",
              input: "grant_type=#{Rack::Utils.escape(OauthDeviceAuthorization::GRANT_TYPE)}&device_code=body-device-code-#{i}",
              "CONTENT_TYPE" => "application/x-www-form-urlencoded",
              "HTTP_CF_CONNECTING_IP" => "203.0.113.70"
            )
          )

          expect(Rack::Attack.configuration.throttled?(request)).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        request = Rack::Attack::Request.new(
          Rack::MockRequest.env_for(
            "/oauth/token?#{query}",
            method: "POST",
            input: "grant_type=#{Rack::Utils.escape(OauthDeviceAuthorization::GRANT_TYPE)}&device_code=body-device-code-over",
            "CONTENT_TYPE" => "application/x-www-form-urlencoded",
            "HTTP_CF_CONNECTING_IP" => "203.0.113.70"
          )
        )

        expect(Rack::Attack.configuration.throttled?(request)).to be(true)
      end
    ensure
      reset_rack_attack!
    end
  end

  describe "throttles with params-based discriminators when the request body is malformed multipart" do
    # Scanners POST `Content-Type: multipart/form-data` with an empty body and no
    # Content-Length. Parsing that body raises Rack::Multipart::EmptyContentError,
    # and any throttle block that touches req.params would previously crash the
    # middleware with a 500 instead of letting the request through to the app.
    def malformed_multipart_request(path)
      env = Rack::MockRequest.env_for(
        path,
        method: "POST",
        "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
        "HTTP_CF_CONNECTING_IP" => "203.0.113.90",
        input: ""
      )
      # No Content-Length header — this is what makes the multipart parser raise
      # EmptyContentError instead of skipping the body.
      env.delete("CONTENT_LENGTH")
      Rack::Attack::Request.new(env)
    end

    before { reset_rack_attack! }
    after { reset_rack_attack! }

    it "does not raise for a params-keyed throttle path (/follow)" do
      expect do
        Rack::Attack.configuration.throttled?(malformed_multipart_request("/follow"))
      end.not_to raise_error
    end

    it "does not raise for the login throttle path (/login.json)" do
      expect do
        Rack::Attack.configuration.throttled?(malformed_multipart_request("/login.json"))
      end.not_to raise_error
    end

    it "does not raise for the sales API pagination throttle path (/api/v2/sales)" do
      expect do
        Rack::Attack.configuration.throttled?(malformed_multipart_request("/api/v2/sales"))
      end.not_to raise_error
    end
  end

  describe "params-based throttles when the query string exceeds Rack's limits" do
    # A query string nested past Rack's param depth limit makes `req.params` raise
    # Rack::QueryParser::QueryLimitError, which would 500 the middleware instead
    # of letting ActionDispatch answer with a 400.
    def too_deeply_nested_request(path, method: "GET")
      Rack::Attack::Request.new(
        Rack::MockRequest.env_for(
          "#{path}?#{('a' + '[b]' * 40)}=1",
          method: method,
          input: "",
          "HTTP_CF_CONNECTING_IP" => "203.0.113.96"
        )
      )
    end

    def over_limit_query_throttled?(request)
      Rack::Attack.configuration.throttled?(request)
    end

    before { reset_rack_attack! }
    after { reset_rack_attack! }

    it "does not raise for a params-keyed throttle path (/follow)" do
      expect do
        over_limit_query_throttled?(too_deeply_nested_request("/follow", method: "POST"))
      end.not_to raise_error
    end

    it "does not raise for the login throttle path (/login.json)" do
      expect do
        over_limit_query_throttled?(too_deeply_nested_request("/login.json", method: "POST"))
      end.not_to raise_error
    end

    it "does not raise for the sales API pagination throttle path (/api/v2/sales)" do
      expect do
        over_limit_query_throttled?(too_deeply_nested_request("/api/v2/sales"))
      end.not_to raise_error
    end

    it "does not raise for the oauth device token throttle path (/oauth/token)" do
      expect do
        over_limit_query_throttled?(too_deeply_nested_request("/oauth/token", method: "POST"))
      end.not_to raise_error
    end

    it "still rate-limits senders on the invalid_params path" do
      travel_to(Time.current) do
        path = "/over-limit-query-probe"

        5.times do |i|
          expect(over_limit_query_throttled?(too_deeply_nested_request(path))).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        expect(over_limit_query_throttled?(too_deeply_nested_request(path))).to be(true)
      end
    end
  end

  describe "GET /api/v2/sales throttle with a nested (JSON:API) page param" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    it "does not raise when page is a nested Hash (page[size]=100)" do
      request = Rack::Attack::Request.new(
        Rack::MockRequest.env_for(
          "/api/v2/sales?page[size]=100",
          method: "GET",
          input: "",
          "HTTP_CF_CONNECTING_IP" => "203.0.113.95"
        )
      )

      expect(Rack::Attack.configuration.throttled?(request)).to be(false)
    end

    it "still throttles a scalar page past the depth limit" do
      travel_to(Time.current) do
        10.times do |i|
          request = Rack::Attack::Request.new(
            Rack::MockRequest.env_for(
              "/api/v2/sales?page=#{i + 11}",
              method: "GET",
              input: "",
              "HTTP_CF_CONNECTING_IP" => "203.0.113.96"
            )
          )

          expect(Rack::Attack.configuration.throttled?(request)).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        over = Rack::Attack::Request.new(
          Rack::MockRequest.env_for(
            "/api/v2/sales?page=21",
            method: "GET",
            input: "",
            "HTTP_CF_CONNECTING_IP" => "203.0.113.96"
          )
        )

        expect(Rack::Attack.configuration.throttled?(over)).to be(true)
      end
    end
  end

  describe "POST /oauth/device/code issuance throttle" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    it "shares one throttle bucket across formatted route variants" do
      travel_to(Time.current) do
        20.times do |i|
          request = Rack::Attack::Request.new(
            Rack::MockRequest.env_for(
              i.even? ? "/oauth/device/code" : "/oauth/device/code.json",
              method: "POST",
              input: "",
              "HTTP_CF_CONNECTING_IP" => "203.0.113.30"
            )
          )

          expect(Rack::Attack.configuration.throttled?(request)).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        request = Rack::Attack::Request.new(
          Rack::MockRequest.env_for(
            "/oauth/device/code.xml",
            method: "POST",
            input: "",
            "HTTP_CF_CONNECTING_IP" => "203.0.113.30"
          )
        )

        expect(Rack::Attack.configuration.throttled?(request)).to be(true)
      end
    end
  end

  describe "GET /oauth/device user code lookup throttle" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    it "throttles repeated lookup attempts from the same IP" do
      travel_to(Time.current) do
        30.times do |i|
          request = Rack::Attack::Request.new(
            Rack::MockRequest.env_for(
              i.even? ? "/oauth/device?user_code=GRD-TEST-#{i.to_s.rjust(4, "0")}" : "/oauth/device.json?user_code=GRD-TEST-#{i.to_s.rjust(4, "0")}",
              method: i.even? ? "GET" : "HEAD",
              input: "",
              "HTTP_CF_CONNECTING_IP" => "203.0.113.10"
            )
          )

          expect(Rack::Attack.configuration.throttled?(request)).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        request = Rack::Attack::Request.new(
          Rack::MockRequest.env_for(
            "/oauth/device.json?user_code=GRD-TEST-OVER",
            method: "HEAD",
            input: "",
            "HTTP_CF_CONNECTING_IP" => "203.0.113.10"
          )
        )

        expect(Rack::Attack.configuration.throttled?(request)).to be(true)
      end
    end
  end

  describe "POST /oauth/device authorization decision throttle" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    it "shares one throttle bucket across formatted route variants" do
      travel_to(Time.current) do
        10.times do |i|
          request = Rack::Attack::Request.new(
            Rack::MockRequest.env_for(
              i.even? ? "/oauth/device" : "/oauth/device.json",
              method: "POST",
              input: "",
              "HTTP_CF_CONNECTING_IP" => "203.0.113.20"
            )
          )

          expect(Rack::Attack.configuration.throttled?(request)).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        request = Rack::Attack::Request.new(
          Rack::MockRequest.env_for(
            "/oauth/device.xml",
            method: "POST",
            input: "",
            "HTTP_CF_CONNECTING_IP" => "203.0.113.20"
          )
        )

        expect(Rack::Attack.configuration.throttled?(request)).to be(true)
      end
    end
  end

  describe "MCP connector OAuth alias throttles" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    def oauth_request(path, ip:, method: "POST")
      Rack::Attack::Request.new(
        Rack::MockRequest.env_for(path, method:, input: "", "HTTP_CF_CONNECTING_IP" => ip)
      )
    end

    it "counts the connector token aliases in the canonical /oauth/token IP bucket" do
      paths = %w[/oauth/token /muse/v1/oauth2/token /claude/v1/oauth2/token.json /chatgpt/v1/oauth2/token]

      travel_to(Time.current) do
        3000.times do |i|
          throttled = Rack::Attack.configuration.throttled?(oauth_request(paths[i % paths.size], ip: "203.0.113.50"))
          expect(throttled).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        expect(Rack::Attack.configuration.throttled?(oauth_request("/chatgpt/v1/oauth2/token.json", ip: "203.0.113.50"))).to be(true)
        expect(Rack::Attack.configuration.throttled?(oauth_request("/oauth/token", ip: "203.0.113.51"))).to be(false)
      end
    end

    it "shares one dynamic registration bucket across the connector aliases" do
      paths = %w[/muse/v1/oauth2/register /claude/v1/oauth2/register /chatgpt/v1/oauth2/register]

      travel_to(Time.current) do
        20.times do |i|
          throttled = Rack::Attack.configuration.throttled?(oauth_request(paths[i % paths.size], ip: "203.0.113.60"))
          expect(throttled).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        expect(Rack::Attack.configuration.throttled?(oauth_request("/claude/v1/oauth2/register.json", ip: "203.0.113.60"))).to be(true)
        expect(Rack::Attack.configuration.throttled?(oauth_request("/claude/v1/oauth2/register", ip: "203.0.113.61"))).to be(false)
        expect(Rack::Attack.configuration.throttled?(oauth_request("/claude/v1/oauth2/register", ip: "203.0.113.60", method: "GET"))).to be(false)
      end
    end
  end

  describe "POST /settings/passkeys registration throttles" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    it "shares one registration-options throttle bucket across formatted route variants" do
      user = create(:user)

      request_for = lambda do |path|
        env = Rack::MockRequest.env_for(path, method: "POST", input: "", "HTTP_CF_CONNECTING_IP" => "203.0.113.80")
        env["warden"] = double(user:)
        Rack::Attack::Request.new(env)
      end

      travel_to(Time.current) do
        10.times do |i|
          request = request_for.call(i.even? ? "/settings/passkeys/registration_options" : "/settings/passkeys/registration_options.json")

          expect(Rack::Attack.configuration.throttled?(request)).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        expect(Rack::Attack.configuration.throttled?(request_for.call("/settings/passkeys/registration_options.xml"))).to be(true)
      end
    end

    it "shares one credential-create throttle bucket across formatted route variants" do
      user = create(:user)

      request_for = lambda do |path|
        env = Rack::MockRequest.env_for(path, method: "POST", input: "", "HTTP_CF_CONNECTING_IP" => "203.0.113.81")
        env["warden"] = double(user:)
        Rack::Attack::Request.new(env)
      end

      travel_to(Time.current) do
        10.times do |i|
          request = request_for.call(i.even? ? "/settings/passkeys" : "/settings/passkeys.json")

          expect(Rack::Attack.configuration.throttled?(request)).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        expect(Rack::Attack.configuration.throttled?(request_for.call("/settings/passkeys.xml"))).to be(true)
      end
    end
  end

  describe "itch.io import throttle" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    let(:request_for) do
      lambda do |user, path, method = "POST"|
        env = Rack::MockRequest.env_for(path, method:, input: "", "HTTP_CF_CONNECTING_IP" => "203.0.113.82")
        env["warden"] = double(user:)
        Rack::Attack::Request.new(env)
      end
    end

    it "shares one bucket for a seller across the requests that read itch.io, and none with another seller" do
      seller = create(:user)
      requests = [["/imports/itch-io", "POST"], ["/imports/itch-io/projects", "GET"], ["/imports/itch-io/projects", "POST"]]

      travel_to(Time.current) do
        10.times do |i|
          request = request_for.call(seller, *requests[i % 3])

          expect(Rack::Attack.configuration.throttled?(request)).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        requests.each { expect(Rack::Attack.configuration.throttled?(request_for.call(seller, *_1))).to be(true) }
        expect(Rack::Attack.configuration.throttled?(request_for.call(create(:user), "/imports/itch-io"))).to be(false)
      end
    end

    it "does not count the key form, a logged-out visitor or another import" do
      seller = create(:user)

      travel_to(Time.current) do
        12.times do
          expect(Rack::Attack.configuration.throttled?(request_for.call(seller, "/imports/itch-io", "GET"))).to be(false)
          expect(Rack::Attack.configuration.throttled?(request_for.call(nil, "/imports/itch-io"))).to be(false)
          expect(Rack::Attack.configuration.throttled?(request_for.call(seller, "/imports/lemon-squeezy"))).to be(false)
        end
        expect(Rack::Attack.configuration.throttled?(request_for.call(seller, "/imports/itch-io"))).to be(false)
      end
    end
  end

  describe "GET / throttle" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    let(:uptime_agent) { "Gumroad-Uptime/1.0 (+https://gumroad.com)" }

    def root_request(user_agent:, ip: "203.0.113.95")
      Rack::Attack::Request.new(
        Rack::MockRequest.env_for("/", method: "GET", "HTTP_CF_CONNECTING_IP" => ip, "HTTP_USER_AGENT" => user_agent)
      )
    end

    # A steady 3 requests a minute, the rate of the uptime checks, inside one 9-hour window.
    def throttled_at_steady_rate?(user_agent, minutes:)
      window = 8**5
      start = Time.zone.at((Time.current.to_i / window + 1) * window)

      minutes.times.any? do |minute|
        travel_to(start + minute.minutes) do
          3.times.map { Rack::Attack.configuration.throttled?(root_request(user_agent:)) }.any?
        end
      end
    end

    it "does not spend a multi-hour budget on the uptime checks" do
      expect(throttled_at_steady_rate?(uptime_agent, minutes: 210)).to be(false)
    end

    it "keeps the multi-hour budget for every other client" do
      expect(throttled_at_steady_rate?("Mozilla/5.0", minutes: 200)).to be(false)
      reset_rack_attack!
      expect(throttled_at_steady_rate?("Mozilla/5.0", minutes: 210)).to be(true)
    end

    it "still limits a burst sent with the uptime User-Agent" do
      travel_to(Time.current) do
        60.times { expect(Rack::Attack.configuration.throttled?(root_request(user_agent: uptime_agent))).to be(false) }
        expect(Rack::Attack.configuration.throttled?(root_request(user_agent: uptime_agent))).to be(true)
      end
    end
  end

  describe "GET /api/mobile/url_redirects/download throttle" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    it "shares one download throttle bucket across formatted route variants of the same file" do
      request_for = lambda do |path|
        Rack::Attack::Request.new(
          Rack::MockRequest.env_for(path, method: "GET", input: "", "HTTP_CF_CONNECTING_IP" => "203.0.113.90")
        )
      end

      travel_to(Time.current) do
        60.times do |i|
          request = request_for.call(i.even? ? "/api/mobile/url_redirects/download/token123/file456" : "/api/mobile/url_redirects/download/token123/file456.json")

          expect(Rack::Attack.configuration.throttled?(request)).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        expect(Rack::Attack.configuration.throttled?(request_for.call("/api/mobile/url_redirects/download/token123/file456.xml"))).to be(true)
      end
    end

    it "counts different files under the same token separately" do
      request_for = lambda do |path|
        Rack::Attack::Request.new(
          Rack::MockRequest.env_for(path, method: "GET", input: "", "HTTP_CF_CONNECTING_IP" => "203.0.113.91")
        )
      end

      travel_to(Time.current) do
        60.times do
          expect(Rack::Attack.configuration.throttled?(request_for.call("/api/mobile/url_redirects/download/token123/file456"))).to be(false)
        end

        expect(Rack::Attack.configuration.throttled?(request_for.call("/api/mobile/url_redirects/download/token123/file456"))).to be(true)
        expect(Rack::Attack.configuration.throttled?(request_for.call("/api/mobile/url_redirects/download/token123/file789"))).to be(false)
      end
    end

    it "does not let POST requests to the same path consume or trip the GET/HEAD download bucket" do
      request_for = lambda do |path, method|
        Rack::Attack::Request.new(
          Rack::MockRequest.env_for(path, method: method, input: "", "HTTP_CF_CONNECTING_IP" => "203.0.113.92")
        )
      end

      travel_to(Time.current) do
        100.times do
          expect(Rack::Attack.configuration.throttled?(request_for.call("/api/mobile/url_redirects/download/token123/file456", "POST"))).to be(false)
        end

        60.times do |i|
          expect(Rack::Attack.configuration.throttled?(request_for.call("/api/mobile/url_redirects/download/token123/file456", "GET"))).to be(false), "GET request #{i + 1} unexpectedly throttled"
        end

        expect(Rack::Attack.configuration.throttled?(request_for.call("/api/mobile/url_redirects/download/token123/file456", "GET"))).to be(true)
      end
    end
  end

  describe "GET /zip/:id folder ZIP poll throttle" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    def zip_request(path, method: "GET", ip: "203.0.113.93")
      Rack::Attack::Request.new(Rack::MockRequest.env_for(path, method:, input: "", "HTTP_CF_CONNECTING_IP" => ip))
    end

    def throttled?(...) = Rack::Attack.configuration.throttled?(zip_request(...))

    it "lets one download page poll several folders at the page's fastest rate, then throttles the token" do
      travel_to(Time.current) do
        # Four folders polled every two seconds for a minute.
        120.times do |i|
          path = i.even? ? "/zip/token123?folder_id=folder#{i % 4}" : "/zip/token123.json?folder_id=folder#{i % 4}"
          expect(throttled?(path)).to be(false), "poll #{i + 1} unexpectedly throttled"
        end

        expect(throttled?("/zip/token123?folder_id=#{SecureRandom.uuid}")).to be(true)
        expect(throttled?("/zip/token123.json?folder_id=folder0", ip: "203.0.113.94")).to be(true)
        expect(throttled?("/zip/token456?folder_id=folder0")).to be(false)
      end
    end

    it "frees the token again in the next minute" do
      travel_to(Time.current.beginning_of_minute) do
        121.times { throttled?("/zip/token123?folder_id=folder") }
        expect(throttled?("/zip/token123?folder_id=folder")).to be(true)
      end

      travel_to(Time.current.beginning_of_minute + 1.minute) do
        expect(throttled?("/zip/token123?folder_id=folder")).to be(false)
      end
    end

    it "answers a throttled poll with 429" do
      travel_to(Time.current) do
        120.times { throttled?("/zip/token123?folder_id=folder") }

        get "/zip/token123", params: { folder_id: "folder" }, headers: { "CF-Connecting-IP" => "203.0.113.93" }, as: :json

        expect(response).to have_http_status(:too_many_requests)
      end
    end
  end

  describe "PUT /api/v2/products/:id per-token throttle" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    it "throttles past 30 PUTs/min per token even when the source IP rotates" do
      user = create(:user)
      product = create(:product, user: user)
      app = create(:oauth_application, owner: create(:user))
      token = create("doorkeeper/access_token", application: app, resource_owner_id: user.id, scopes: "edit_products").token
      Feature.activate_user(:custom_html_pages, user)

      travel_to(Time.current) do
        30.times do |i|
          put "/api/v2/products/#{product.external_id}",
              params: { access_token: token, custom_html: "<p>#{i}</p>" },
              headers: { "HTTP_CF_CONNECTING_IP" => "10.0.0.#{i + 1}" }
          expect(response.status).not_to eq(429), "request #{i + 1} unexpectedly throttled"
        end

        put "/api/v2/products/#{product.external_id}",
            params: { access_token: token, custom_html: "<p>over</p>" },
            headers: { "HTTP_CF_CONNECTING_IP" => "10.0.0.99" }

        expect(response.status).to eq(429)
      end
    end
  end

  describe "PUT /api/v2/products/:id VIP creators" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    let(:user) { create(:user) }
    let(:product) { create(:product, user:) }
    let(:token) do
      app = create(:oauth_application, owner: create(:user))
      create("doorkeeper/access_token", application: app, resource_owner_id: user.id, scopes: "edit_products").token
    end

    def put_product(access_token, i)
      put "/api/v2/products/#{product.external_id}",
          params: { access_token:, name: "n#{i}" },
          headers: { "HTTP_CF_CONNECTING_IP" => "10.3.0.#{i % 250 + 1}" }
    end

    it "lets a VIP token past 30 PUTs/min but still caps it" do
      allow_any_instance_of(User).to receive(:vip_creator?).and_return(true)

      travel_to(Time.current) do
        150.times do |i|
          put_product(token, i)
          expect(response.status).not_to eq(429), "request #{i + 1} unexpectedly throttled"
        end

        put_product(token, 999)
        expect(response.status).to eq(429)
      end
    end

    it "still throttles a non-VIP token at 30 PUTs/min" do
      travel_to(Time.current) do
        30.times { |i| put_product(token, i) }

        put_product(token, 999)
        expect(response.status).to eq(429)
      end
    end

    it "falls back to the normal limit for a missing or invalid token" do
      allow_any_instance_of(User).to receive(:vip_creator?).and_return(true)

      travel_to(Time.current) do
        30.times { |i| put "/api/v2/products/#{product.external_id}", params: { name: "n#{i}" }, headers: { "HTTP_CF_CONNECTING_IP" => "10.4.0.1" } }
        put "/api/v2/products/#{product.external_id}", params: { name: "x" }, headers: { "HTTP_CF_CONNECTING_IP" => "10.4.0.1" }
        expect(response.status).to eq(429)

        30.times { |i| put_product("bogus-token", i) }
        put_product("bogus-token", 999)
        expect(response.status).to eq(429)
      end
    end
  end

  describe "GET /api/v2/products/comps per-token throttle" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    it "throttles past 30 GETs/min per token even when the source IP rotates" do
      request_for = lambda do |ip|
        env = Rack::MockRequest.env_for(
          "/api/v2/products/comps?taxonomy=design&access_token=token-comps-1",
          method: "GET", input: "", "HTTP_CF_CONNECTING_IP" => ip
        )
        Rack::Attack::Request.new(env)
      end

      travel_to(Time.current) do
        30.times do |i|
          expect(Rack::Attack.configuration.throttled?(request_for.call("10.0.0.#{i + 1}")))
            .to be(false), "request #{i + 1} unexpectedly throttled"
        end

        expect(Rack::Attack.configuration.throttled?(request_for.call("10.0.0.99"))).to be(true)
      end
    end
  end

  describe "POST /api/v2/products/:id/preview_custom_html per-token throttle" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    it "throttles past 60 preview requests/min per token even when the source IP rotates" do
      user = create(:user)
      product = create(:product, user: user)
      app = create(:oauth_application, owner: create(:user))
      token = create("doorkeeper/access_token", application: app, resource_owner_id: user.id, scopes: "edit_products").token
      Feature.activate_user(:custom_html_pages, user)

      travel_to(Time.current) do
        60.times do |i|
          post "/api/v2/products/#{product.external_id}/preview_custom_html",
               params: { access_token: token, custom_html: "<p>#{i}</p>" },
               headers: { "HTTP_CF_CONNECTING_IP" => "10.1.0.#{i + 1}" }
          expect(response.status).not_to eq(429), "request #{i + 1} unexpectedly throttled"
        end

        post "/api/v2/products/#{product.external_id}/preview_custom_html",
             params: { access_token: token, custom_html: "<p>over</p>" },
             headers: { "HTTP_CF_CONNECTING_IP" => "10.1.0.99" }

        expect(response.status).to eq(429)
      end
    end
  end

  describe "PUT /api/v2/user/custom_html per-token throttle" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    it "throttles past 30 PUTs/min per token even when the source IP rotates" do
      user = create(:user)
      app = create(:oauth_application, owner: create(:user))
      token = create("doorkeeper/access_token", application: app, resource_owner_id: user.id, scopes: "edit_profile").token
      Feature.activate_user(:custom_html_pages, user)

      travel_to(Time.current) do
        30.times do |i|
          put "/api/v2/user/custom_html",
              params: { access_token: token, custom_html: "<p>#{i}</p>" },
              headers: { "HTTP_CF_CONNECTING_IP" => "10.2.0.#{i + 1}" }
          expect(response.status).not_to eq(429), "request #{i + 1} unexpectedly throttled"
        end

        put "/api/v2/user/custom_html",
            params: { access_token: token, custom_html: "<p>over</p>" },
            headers: { "HTTP_CF_CONNECTING_IP" => "10.2.0.99" }

        expect(response.status).to eq(429)
      end
    end
  end

  describe "POST /api/v2/user/preview_custom_html per-token throttle" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    it "throttles past 60 preview requests/min per token even when the source IP rotates" do
      user = create(:user)
      app = create(:oauth_application, owner: create(:user))
      token = create("doorkeeper/access_token", application: app, resource_owner_id: user.id, scopes: "edit_profile").token
      Feature.activate_user(:custom_html_pages, user)

      travel_to(Time.current) do
        60.times do |i|
          post "/api/v2/user/preview_custom_html",
               params: { access_token: token, custom_html: "<p>#{i}</p>" },
               headers: { "HTTP_CF_CONNECTING_IP" => "10.3.0.#{i + 1}" }
          expect(response.status).not_to eq(429), "request #{i + 1} unexpectedly throttled"
        end

        post "/api/v2/user/preview_custom_html",
             params: { access_token: token, custom_html: "<p>over</p>" },
             headers: { "HTTP_CF_CONNECTING_IP" => "10.3.0.99" }

        expect(response.status).to eq(429)
      end
    end
  end

  describe "POST /api/v2/media per-token throttle" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    it "throttles past 20 uploads/10min per token even when the source IP rotates" do
      user = create(:user)
      app = create(:oauth_application, owner: create(:user))
      token = create("doorkeeper/access_token", application: app, resource_owner_id: user.id, scopes: "edit_profile").token

      # The controller would run CreatePublicMediaService (which downloads the URL); the throttle
      # fires before the app anyway, but stub the service so under-limit requests stay cheap.
      allow(CreatePublicMediaService).to receive(:new).and_return(
        instance_double(CreatePublicMediaService, process: CreatePublicMediaService::Result.new(success: false, error_message: "stubbed"))
      )

      travel_to(Time.current) do
        20.times do |i|
          post "/api/v2/media",
               params: { access_token: token, url: "https://example.com/#{i}.png" },
               headers: { "HTTP_CF_CONNECTING_IP" => "10.4.0.#{i + 1}" }
          expect(response.status).not_to eq(429), "request #{i + 1} unexpectedly throttled"
        end

        post "/api/v2/media",
             params: { access_token: token, url: "https://example.com/over.png" },
             headers: { "HTTP_CF_CONNECTING_IP" => "10.4.0.99" }

        expect(response.status).to eq(429)
      end
    end
  end

  describe "grouped receipt lookup throttles (gumroad-private#1869)" do
    def lookup_request(path, ip:)
      Rack::Attack::Request.new(
        Rack::MockRequest.env_for(path, method: "GET", input: "", "HTTP_CF_CONNECTING_IP" => ip)
      )
    end

    it "throttles the 4th request from one IP across format suffixes of the same endpoint" do
      reset_rack_attack!

      travel_to(Time.current) do
        ["/charge_data?email=a@example.com", "/charge_data.json?email=a@example.com", "/charge_data.xml?email=a@example.com"].each_with_index do |path, i|
          expect(Rack::Attack.configuration.throttled?(lookup_request(path, ip: "203.0.113.70"))).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        expect(Rack::Attack.configuration.throttled?(lookup_request("/charge_data?email=a@example.com", ip: "203.0.113.70"))).to be(true)
      end
    ensure
      reset_rack_attack!
    end

    it "throttles by recipient email across rotating IPs, both endpoints, and whitespace/case variants" do
      reset_rack_attack!

      travel_to(Time.current) do
        6.times do |i|
          path = i.even? ? "/charge_data?email=victim@example.com" : "/license_key_lookup_data.json?email=%20VICTIM@example.com"
          expect(Rack::Attack.configuration.throttled?(lookup_request(path, ip: "203.0.113.#{71 + i}"))).to be(false), "request #{i + 1} unexpectedly throttled"
        end

        expect(Rack::Attack.configuration.throttled?(lookup_request("/license_key_lookup_data?email=victim@example.com", ip: "203.0.113.80"))).to be(true)
      end
    ensure
      reset_rack_attack!
    end

    it "does not throttle near-miss paths" do
      reset_rack_attack!

      travel_to(Time.current) do
        10.times do
          expect(Rack::Attack.configuration.throttled?(lookup_request("/charge_data/extra?email=a@example.com", ip: "203.0.113.85"))).to be(false)
        end
      end
    ensure
      reset_rack_attack!
    end
  end

  it "counts both PayPal order formats against the same IP limit" do
    throttle = Rack::Attack.configuration.throttles.fetch("paypal_one_time_order/ip")
    %w[/paypal/one_time_order /paypal/one_time_order.json].each do |path|
      request = Rack::Attack::Request.new(Rack::MockRequest.env_for(path, method: "POST", "HTTP_CF_CONNECTING_IP" => "203.0.113.90"))
      expect(throttle.block.call(request)).to eq("203.0.113.90")
    end
  end

  describe "products search throttle" do
    def search_request(method: "GET", path: "/products/search", ip:)
      Rack::Attack::Request.new(
        Rack::MockRequest.env_for(path, method:, input: "", "HTTP_CF_CONNECTING_IP" => ip),
      )
    end

    it "throttles a client repeating one search, across format suffixes of the same path" do
      reset_rack_attack!

      travel_to(Time.current) do
        300.times do |i|
          expect(
            Rack::Attack.configuration.throttled?(
              search_request(path: i.even? ? "/products/search" : "/products/search.json", ip: "203.0.113.90"),
            ),
          ).to be(false)
        end

        expect(Rack::Attack.configuration.throttled?(search_request(ip: "203.0.113.90"))).to be(true)
      end
    ensure
      reset_rack_attack!
    end

    it "counts only GET/HEAD, so another verb's flood cannot spend a client's bucket" do
      reset_rack_attack!

      travel_to(Time.current) do
        301.times do
          expect(
            Rack::Attack.configuration.throttled?(search_request(method: "POST", ip: "203.0.113.93")),
          ).to be(false)
        end
      end
    ensure
      reset_rack_attack!
    end

    it "leaves ordinary browsing on another IP alone" do
      reset_rack_attack!

      travel_to(Time.current) do
        60.times do
          expect(Rack::Attack.configuration.throttled?(search_request(ip: "203.0.113.91"))).to be(false)
        end
      end
    ensure
      reset_rack_attack!
    end
  end

  describe "public API-wide rate limit" do
    before { reset_rack_attack! }
    after { reset_rack_attack! }

    def api_request(path, token: "probe-api-token", ip: "203.0.113.44")
      Rack::Attack::Request.new(
        Rack::MockRequest.env_for(
          path,
          method: "GET",
          "HTTP_CF_CONNECTING_IP" => ip,
          "HTTP_AUTHORIZATION" => "Bearer #{token}",
        )
      )
    end

    def throttled?(request)
      Rack::Attack.configuration.throttled?(request)
    end

    it "spends one bucket per token across every /v2 endpoint and address" do
      travel_to(Time.current) do
        # Interleaved on purpose: a per-path bucket would let this run twice as deep.
        750.times do |i|
          expect(throttled?(api_request("/v2/sales"))).to be(false), "sales request #{i + 1} unexpectedly throttled"
          expect(throttled?(api_request("/api/v2/products"))).to be(false), "products request #{i + 1} unexpectedly throttled"
        end

        expect(throttled?(api_request("/v2/user"))).to be(true)
        # The bucket is the token's, not the address's: the same token from a fresh address is still
        # spent, and another token on the original address is untouched, because one address carries
        # many sellers' tokens (an integration's egress, an office NAT). Address-level limiting is the
        # zone's API backstop — a token string cannot be validated in middleware, so a rule here that
        # trusts it would be free to bypass.
        expect(throttled?(api_request("/v2/user", ip: "203.0.113.47"))).to be(true)
        expect(throttled?(api_request("/v2/user", token: "another-api-token"))).to be(false)
      end
    end

    it "answers a throttled API request with a JSON body and retry-after" do
      request = api_request("/v2/sales")
      epoch = 1_700_000_000
      request.env["rack.attack.match_data"] = { period: 60, epoch_time: epoch }

      status, headers, body = Rack::Attack.configuration.throttled_responder.call(request)

      expect(status).to eq(429)
      expect(headers["content-type"]).to eq("application/json")
      expect(headers["retry-after"]).to eq((60 - (epoch % 60)).to_s)
      expect(JSON.parse(body.first)).to eq(
        "success" => false,
        "message" => "Rate limited. Retry after #{60 - (epoch % 60)} seconds.",
      )
    end

    it "keeps the plain-text body for web requests" do
      request = Rack::Attack::Request.new(Rack::MockRequest.env_for("/l/some-product"))
      request.env["rack.attack.match_data"] = { period: 60, epoch_time: 1_700_000_000 }

      status, headers, body = Rack::Attack.configuration.throttled_responder.call(request)

      expect(status).to eq(429)
      expect(headers["content-type"]).to eq("text/plain")
      expect(body).to eq(["Retry later\n"])
    end
  end
end
