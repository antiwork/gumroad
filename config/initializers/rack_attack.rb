# frozen_string_literal: true

require "digest"

class Rack::Attack
  redis_url    = ENV.fetch("RACK_ATTACK_REDIS_HOST")
  redis_client = Redis.new(url: "redis://#{redis_url}")
  Rack::Attack.cache.store = Rack::Attack::StoreProxy::RedisProxy.new(redis_client)

  # Clients need the remaining time of the matched bucket: the exponential-backoff tiers can
  # hold a request far longer than the base window.
  Rack::Attack.throttled_response_retry_after_header = true

  # API clients read the JSON envelope, so a throttled `/v2` call answers in JSON with the same
  # retry-after math as the default responder. Web requests keep its plain-text body.
  default_throttled_responder = Rack::Attack.configuration.throttled_responder
  Rack::Attack.throttled_responder = lambda do |req|
    next default_throttled_responder.call(req) unless req.path.match?(%r{\A/(?:api/)?v2/})

    match_data = req.env["rack.attack.match_data"] || {}
    period = match_data[:period].to_i
    retry_after = period.positive? ? period - (match_data[:epoch_time].to_i % period) : 60
    [
      429,
      { "content-type" => "application/json", "retry-after" => retry_after.to_s },
      [{ success: false, message: "Rate limited. Retry after #{retry_after} seconds." }.to_json],
    ]
  end

  class Request < ::Rack::Request
    # When the server is behind a load balancer
    def remote_ip
      @remote_ip ||= (env["HTTP_CF_CONNECTING_IP"] || env["action_dispatch.remote_ip"] || ip).to_s
    end

    def localhost?
      remote_ip == "127.0.0.1" || remote_ip == "::1"
    end

    # Our uptime checks. Anyone can send this User-Agent, so it must never skip a throttle:
    # it only picks the rule without the multi-hour tiers for `/`.
    def uptime_check?
      user_agent.to_s.start_with?("Gumroad-Uptime/")
    end

    def json_params
      @json_params ||= begin
        JSON.parse(body.read) rescue {}
      ensure
        body.rewind
      end
    end

    # `throttle_with_exponential_backoff` re-runs a rule's block once per tier.
    def memoize(key)
      @memoized ||= {}
      return @memoized[key] if @memoized.key?(key)

      @memoized[key] = yield
    end
  end

  def self.matches_path?(path:, request:)
    if path.is_a?(Regexp)
      request.path.match?(path)
    else
      request.path == path
    end
  end

  # Resolved only after the path and method match, so unrelated requests never pay for the lookup.
  def self.scoped?(path:, method:, request:, only_if:)
    return true if only_if.nil?

    matches_path?(path:, request:) &&
      (method.blank? || request.request_method.to_s.upcase == method.to_s.upcase) &&
      only_if.call(request)
  end

  # OAuth token -> owner is cached by token digest, so most requests skip the DB.
  def self.vip_token?(token)
    return false if token.blank?

    Rails.cache.fetch("rack_attack:vip_token:#{Digest::SHA256.hexdigest(token)}", expires_in: 10.minutes) do
      access_token = Doorkeeper::AccessToken.by_token(token)
      owner = User.find_by(id: access_token.resource_owner_id) if access_token&.accessible? && access_token.resource_owner_id.present?
      !!owner&.vip_creator?
    end
  rescue StandardError => e
    Rails.logger.warn("Rack::Attack VIP lookup failed: #{e.class}")
    false
  end

  def self.throttle_identifier(path:, method:, request:, identifier:)
    identifier = path.is_a?(Regexp) ? "#{request.path}:#{identifier}" : identifier

    if matches_path?(path:, request:)
      return if method.present? && request.request_method.to_s.upcase != method.to_s.upcase

      identifier
    end
  end

  def self.throttle_name(prefix:, path:, method:)
    name = "#{prefix}:#{path}"

    method.present? ? "#{name}:#{method}" : name
  end

  def self.throttle_with_exponential_backoff(name:, requests:, period:, max_level: 5, &block_proc)
    block = Proc.new do |req|
      block_proc.call(req)
    rescue Rack::QueryParser::InvalidParameterError, Rack::QueryParser::QueryLimitError, TypeError, Rack::Multipart::EmptyContentError
      # Malformed requests (bad form encoding, an empty multipart body, or a query
      # string nested past Rack's depth/param limits) make `req.params` raise.
      # Scanners and broken clients send these, so skip this rule rather than
      # 500ing the middleware; the "invalid_params" throttle below still
      # rate-limits the senders.
      nil
    end

    throttle(name, limit: requests, period:, &block)

    rpm = (requests / period.to_f) * 60

    (2..max_level).each do |level|
      throttle("#{name}/#{level}", limit: (rpm * level), period: (8**level).seconds, &block)
    end
  end

  # Throttle by both IP and request parameters
  def self.throttle_by_ip_and_params(path:, requests:, period:, throttle_params:, method: nil)
    block_proc = proc { |req| throttle_identifier(path:, method:, request: req, identifier: "#{req.remote_ip}:#{throttle_params.call(req)}") }
    name = throttle_name(prefix: "/ip/params", path:, method:)

    throttle_with_exponential_backoff(name:, requests:, period:, max_level: 6, &block_proc)
  end

  # Throttle by request parameters
  def self.throttle_by_params(path:, requests:, period:, throttle_params:, method: nil, only_if: nil, name_prefix: "/params")
    block_proc = proc do |req|
      next unless scoped?(path:, method:, request: req, only_if:)

      throttle_identifier(path:, method:, request: req, identifier: "#{throttle_params.call(req)}")
    end
    name = throttle_name(prefix: name_prefix, path:, method:)

    throttle_with_exponential_backoff(name:, requests:, period:, max_level: 6, &block_proc)
  end

  # Throttle by IP with exponential backoff
  def self.throttle_by_ip(path:, requests:, period:, max_level: 5, method: nil, only_if: nil, name_prefix: "/ip")
    block_proc = proc do |req|
      next unless scoped?(path:, method:, request: req, only_if:)

      throttle_identifier(path:, method:, request: req, identifier: req.remote_ip)
    end
    name = throttle_name(prefix: name_prefix, path:, method:)

    throttle_with_exponential_backoff(name:, requests:, period:, max_level:, &block_proc)
  end

  # Throttle by IP without exponential backoff
  def self.throttle_by_ip_for_period(path:, requests:, period:, method: nil)
    name = throttle_name(prefix: "/ip/period", path:, method:)

    throttle(name, limit: requests, period:) do |req|
      throttle_identifier(path:, method:, request: req, identifier: req.remote_ip)
    end
  end

  # Throttle requests containing invalid params
  # Throttle rate: 5rpm, 30 requests/3 days, max 35 requests/24 days
  throttle_with_exponential_backoff(
    name: "invalid_params",
    requests: 5,
    period: 60.seconds,
    max_level: 7
  ) do |req|
    req.params # test that params are valid

    false
  rescue Rack::QueryParser::InvalidParameterError, Rack::QueryParser::QueryLimitError, Rack::Multipart::EmptyContentError
    "#{req.path}:#{req.remote_ip}"
  end

  # Disable throttling for frequently used paths in staging
  if Rails.env.production?
    throttle_by_ip path: "/login", method: :post,           requests: 3,  period: 20.seconds # Initial: 9rpm,   Max: 45  requests/9 hours
    throttle_by_ip path: "/login.json",                     requests: 3,  period: 20.seconds # Initial: 9rpm,   Max: 45  requests/9 hours
    throttle_by_ip path: "/signup",                         requests: 3,  period: 20.seconds # Initial: 9rpm,   Max: 45  requests/9 hours
    throttle_by_ip path: "/signup.json",                    requests: 3,  period: 20.seconds # Initial: 9rpm,   Max: 45  requests/9 hours
    throttle_by_ip path: "/follow", method: :post,          requests: 3,  period: 20.seconds # Initial: 9rpm,   Max: 45  requests/9 hours
    throttle_by_ip path: "/follow_from_embed_form",         requests: 3,  period: 20.seconds # Initial: 9rpm,   Max: 45  requests/9 hours
    throttle_by_ip path: "/users/auth/facebook",            requests: 3,  period: 20.seconds # Initial: 9rpm,   Max: 45  requests/9 hours

    # Don't allow spammer to send confirmation emails to many random emails
    throttle_by_ip path: "/settings", requests: 3, period: 20.seconds, method: :put # Initial: 9rpm, Max: 45 requests/9 hours

    # Creating a brand account sends a Devise confirmation email to whatever
    # address is submitted, so without a limit a flag-enabled creator could use
    # it to send unsolicited email to arbitrary addresses. Same rate as the
    # other email-sending endpoints above. Both the plain and .json paths are
    # throttled because the route accepts a format suffix (same reason /login
    # and /login.json each have an entry).
    throttle_by_ip path: "/sellers/brand_accounts",      requests: 3, period: 20.seconds, method: :post # Initial: 9rpm, Max: 45 requests/9 hours
    throttle_by_ip path: "/sellers/brand_accounts.json", requests: 3, period: 20.seconds, method: :post # Initial: 9rpm, Max: 45 requests/9 hours
  end

  # The uptime checks fetch several storefront root pages every minute from one address. That is far
  # below the per-minute limit, but it spends the 9-hour budget in a few hours, and the checks then
  # report a working site as down. They keep the 30-second limit and skip the longer tiers.
  throttle_by_ip path: "/",                               requests: 60, period: 30.seconds, only_if: ->(req) { !req.uptime_check? } # Initial: 120rpm, Max: 600 requests/9 hours
  throttle_by_ip path: "/",                               requests: 60, period: 30.seconds, max_level: 1, only_if: :uptime_check?.to_proc, name_prefix: "/ip/uptime" # 120rpm, no backoff tiers
  throttle_by_ip path: "/api/mobile/purchases/index.json", requests: 60, period: 30.seconds # Initial: 120rpm, Max: 600 requests/9 hours
  throttle_by_ip path: "/mobile/purchases/index.json",    requests: 60, period: 30.seconds # Initial: 120rpm, Max: 600 requests/9 hours
  throttle_by_ip path: "/discover",                       requests: 60, period: 30.seconds # Initial: 120rpm, Max: 600 requests/9 hours
  throttle_by_ip path: "/discover_search",                requests: 60, period: 30.seconds # Initial: 120rpm, Max: 600 requests/9 hours
  throttle_by_ip path: "/offer_codes/compute_discount",   requests: 60, period: 30.seconds # Initial: 120rpm, Max: 600 requests/9 hours
  throttle_by_ip path: "/purchases",                      requests: 40, period: 60.seconds # Initial: 40rpm,  Max: 200 requests/9 hours
  throttle_by_ip path: "/stripe/setup_intents",           requests: 40, period: 60.seconds # Initial: 40rpm,  Max: 200 requests/9 hours
  throttle_with_exponential_backoff(name: "paypal_one_time_order/ip", requests: 20, period: 60.seconds) do |req|
    req.remote_ip if req.post? && req.path.match?(%r{\A/+paypal/+one_time_order(?:\.[^/]+)?/*\z})
  end
  throttle_by_ip path: "/settings/credit_card",           requests: 3,  period: 20.seconds # Initial: 9rpm,   Max: 45  requests/9 hours
  # Keyed per (token, file), not per token: one purchase legitimately fans out across every
  # file in a bundle or course, so a per-token counter would 429 a buyer part-way through a
  # large product. max_level: 1 keeps a stuck client from earning the multi-hour backoff tiers.
  # The file capture stops at a dot so `.json`/`.xml` format variants share one bucket —
  # route segments never contain dots, so anything after one is a format suffix.
  # GET/HEAD only: this route never serves other verbs, and matching every method let an
  # unauthenticated POST flood exhaust a buyer's own download bucket.
  throttle_with_exponential_backoff(name: "mobile_url_redirect_download/token", requests: 60, period: 60.seconds, max_level: 1) do |req|
    next unless %w[GET HEAD].include?(req.request_method)

    m = req.path.match(%r{\A/(?:api/)?mobile/url_redirects/download/(?<token>[^/]+)/(?<file>[^/.]+)})
    "#{m[:token]}/#{m[:file]}" if m
  end

  # Each poll for a folder ZIP that is not built yet can enqueue its build. Keyed per download-page
  # token, so asking for folders that do not exist shares the bucket. A page polls a folder at most
  # every two seconds, which leaves room for several folders at once.
  throttle_with_exponential_backoff(name: "url_redirect_download_archive/token", requests: 120, period: 60.seconds, max_level: 1) do |req|
    next unless %w[GET HEAD].include?(req.request_method)

    req.path[%r{\A/zip/([^/.]+)}, 1]
  end

  throttle_by_ip_for_period path: "/purchases", requests: 50, period: 1.hour

  # Help Center contact form. Each submission emails the support inbox, so an unthrottled IP
  # could flood support and burn email reputation. `max_level: 1` skips the backoff tiers,
  # which with a 1-minute base period would derive limits stricter than the base and block
  # legit retries. Match by regex (like the OAuth device-flow throttles below) so a format
  # suffix (`/help/contact.xml`) doesn't bypass the limit, keyed on IP alone so every suffix
  # shares one counter.
  throttle_with_exponential_backoff(name: "help_center_contact/ip", requests: 3, period: 60.seconds, max_level: 1) do |req|
    req.remote_ip if req.path.match?(%r{\A/help/contact(?:\.[^/]+)?\z}) && req.post?
  end

  # Same shape as the help-center form: each submission emails the seller and the buyer.
  # The token segment differs per purchase, so key on IP only.
  PURCHASE_REFUND_REQUEST_POSTS_PER_MINUTE = 3
  throttle_with_exponential_backoff(name: "purchase_refund_request/ip", requests: PURCHASE_REFUND_REQUEST_POSTS_PER_MINUTE, period: 1.minute, max_level: 1) do |req|
    req.remote_ip if req.path.match?(%r{\A/purchases/[^/]+/refund_request(?:\.[^/]+)?\z}) && req.post?
  end

  # Each hit that matches purchases sends a grouped receipt email to the given address,
  # unauthenticated. Throttle by IP and, separately, by target email — the harm is to the
  # RECIPIENT, so an abuser rotating IPs must not be able to mailbomb one buyer
  # (gumroad-private#1869). Every route accepts a format suffix (`.json`, `.xml`, ...) —
  # match by regex like the throttles around this one so every suffix shares one counter
  # instead of each format getting its own budget. Lives outside the production-only block
  # above deliberately: like the help-center rule, an email-abuse limit belongs in staging too.
  GROUPED_RECEIPT_LOOKUP_PATHS = %w[/charge_data /license_key_lookup_data /paypal_charge_data].index_with do |path|
    /\A#{Regexp.escape(path)}(?:\.[^\/]+)?\z/
  end.freeze
  GROUPED_RECEIPT_LOOKUP_PATHS.each do |path, path_regexp|
    throttle_with_exponential_backoff(name: "/ip:#{path}", requests: 3, period: 20.seconds) do |req|
      req.remote_ip if req.path.match?(path_regexp)
    end
  end
  # One shared per-recipient budget across both grouped-receipt endpoints — they send the
  # same email, so separate budgets would double the ceiling. Initial: 6rpm, Max: 36
  # requests/3 days — roomy enough for a buyer retrying a lookup, still a hard ceiling on
  # emails one address can be sent (the mailer's 24h send-once claim bounds duplicates).
  # Strip before keying: purchases.email compares under a PAD SPACE collation, so
  # "a@b.com " matches the victim's rows while landing in a fresh throttle bucket.
  throttle_with_exponential_backoff(name: "/params:grouped_receipt:email", requests: 6, period: 60.seconds, max_level: 6) do |req|
    if req.path.match?(GROUPED_RECEIPT_LOOKUP_PATHS["/charge_data"]) || req.path.match?(GROUPED_RECEIPT_LOOKUP_PATHS["/license_key_lookup_data"])
      req.params["email"].to_s.strip.downcase.presence
    end
  end

  throttle_with_exponential_backoff(name: "oauth_device_code/ip", requests: 20, period: 60.seconds) do |req|
    req.remote_ip if req.path.match?(%r{\A/oauth/device/code(?:\.[^/]+)?\z}) && req.post?
  end
  throttle_with_exponential_backoff(name: "oauth_device_authorization_lookup/ip", requests: 30, period: 60.seconds) do |req|
    if req.path.match?(%r{\A/oauth/device(?:\.[^/]+)?\z}) && ["GET", "HEAD"].include?(req.request_method)
      req.remote_ip
    end
  end
  throttle_with_exponential_backoff(name: "oauth_device_authorization_decision/ip", requests: 10, period: 60.seconds) do |req|
    req.remote_ip if req.path.match?(%r{\A/oauth/device(?:\.[^/]+)?\z}) && req.post?
  end
  # The MCP connector aliases route to the same tokens controller as /oauth/token. Keyed on IP
  # alone (not the `throttle_by_ip` regex form, which keys per path) so all four share one bucket.
  throttle_with_exponential_backoff(name: "oauth_token/ip", requests: 3000, period: 60.seconds) do |req|
    req.remote_ip if req.path.match?(%r{\A(?:/oauth/token|/(?:muse|claude|chatgpt|cursor|antigravity)/v1/oauth2/token)(?:\.[^/]+)?\z})
  end
  # Anonymous dynamic client registration inserts an oauth_applications row per call.
  # Initial: 20rpm, Max: 100 requests/9 hours (per IP, shared across the connector aliases)
  throttle_with_exponential_backoff(name: "oauth_dynamic_registration/ip", requests: 20, period: 60.seconds) do |req|
    req.remote_ip if req.path.match?(%r{\A/(?:muse|claude|chatgpt|cursor|antigravity)/v1/oauth2/register(?:\.[^/]+)?\z}) && req.post?
  end
  throttle("oauth_device_token/ip/device_code", limit: 120, period: 60.seconds) do |req|
    if req.path.match?(%r{\A/oauth/token(?:\.[^/]+)?\z}) && req.post?
      body_params = req.media_type&.include?("json") ? req.json_params : req.POST
      request_params = body_params.is_a?(Hash) ? body_params.merge(req.GET) : req.GET
      if request_params["grant_type"] == "urn:ietf:params:oauth:grant-type:device_code"
        "#{req.remote_ip}:#{Digest::SHA256.hexdigest(request_params["device_code"].to_s)}"
      end
    end
  rescue Rack::QueryParser::InvalidParameterError, Rack::QueryParser::QueryLimitError, TypeError, Rack::Multipart::EmptyContentError
    nil
  end

  # Spammers have been abusing follower's endpoints. This degrades our email reputation since we send confirmation email to each follower.
  # The following rules impose stricter and per-creator rate-limiting to prevent spammers from creating followers through a distributed attack.
  # Please see https://git.io/JfiDY for more information.
  #
  # Initial: 3rpm, Max: 18 requests/3 days (per creator, per IP)
  throttle_by_ip_and_params path: "/follow",
                            requests: 3,
                            method: :post,
                            period: 60.seconds,
                            throttle_params: Proc.new { |req| req.params["seller_id"] }

  # Initial: 3rpm, Max: 18 requests/3 days (per creator, per IP)
  throttle_by_ip_and_params path: "/follow_from_embed_form",
                            requests: 3,
                            period: 60.seconds,
                            throttle_params: Proc.new { |req| req.params["seller_id"] }

  # Catalogue slices for the gumroad:products bridge on custom profile pages
  # (gumroad-private#1691). Seller is identified by request host or /:username prefix, both
  # part of the identifier here. 30/min covers the largest real catalogue (1,430 products =
  # 14 pages) in one burst while bounding a hostile page's loop; each slice is served from
  # the profile-data cache after the first read.
  throttle_by_ip_and_params path: %r{\A/(?:[^/]+/)?landing/products\z},
                            requests: 30,
                            method: :get,
                            period: 60.seconds,
                            throttle_params: Proc.new { |req| req.host }

  # A repeating search must be refused by us, well under the zone-wide edge limit that otherwise blocks
  # the whole IP. Keyed on IP alone so every format suffix shares one bucket; GET/HEAD only, since a
  # flood of other verbs is rejected by routing anyway but would still spend the bucket.
  # Initial: 300rpm, Max: 1500 requests/9 hours
  throttle_with_exponential_backoff(name: "products_search/ip", requests: 300, period: 60.seconds) do |req|
    if %w[GET HEAD].include?(req.request_method) && req.path.match?(%r{\A/products/search(?:\.[^/]+)?\z})
      req.remote_ip
    end
  end

  # Initial: 10rpm, Max: 60 requests/3 days (per user)
  throttle_by_params path: "/two-factor",
                     requests: 10,
                     method: :post,
                     period: 60.seconds,
                     throttle_params: Proc.new { |req| req.params["user_id"] }

  # Initial: 10rpm, Max: 60 requests/3 days (per user)
  throttle_by_params path: "/two-factor/resend_authentication_token",
                     requests: 10,
                     method: :post,
                     period: 60.seconds,
                     throttle_params: Proc.new { |req| req.params["user_id"] }

  # Initial: 10rpm, Max: 60 requests/3 days (per user)
  throttle_by_params path: "/two-factor/verify",
                     requests: 10,
                     period: 60.seconds,
                     throttle_params: Proc.new { |req| req.params["user_id"] }

  # Initial: 10rpm, Max: 60 requests/3 days (per user)
  throttle_by_params path: "/two-factor/switch_to_email",
                     requests: 10,
                     method: :post,
                     period: 60.seconds,
                     throttle_params: Proc.new { |req| req.params["user_id"] }

  # Initial: 10rpm, Max: 60 requests/3 days (per user)
  throttle_by_params path: "/two-factor/switch_to_recovery",
                     requests: 10,
                     method: :post,
                     period: 60.seconds,
                     throttle_params: Proc.new { |req| req.params["user_id"] }

  # Initial: 10rpm, Max: 60 requests/3 days (per user)
  throttle_by_params path: "/two-factor/switch_to_authenticator",
                     requests: 10,
                     method: :post,
                     period: 60.seconds,
                     throttle_params: Proc.new { |req| req.params["user_id"] }

  # Initial: 10rpm, Max: 60 requests/3 days (per user)
  throttle_by_params path: "/settings/totp/confirm",
                     requests: 10,
                     method: :post,
                     period: 60.seconds,
                     throttle_params: Proc.new { |req| req.env["warden"]&.user&.id }

  # Initial: 10rpm, Max: 60 requests/3 days (per user)
  throttle_with_exponential_backoff(name: "/params:/settings/passkeys/registration_options:POST", requests: 10, period: 60.seconds, max_level: 6) do |req|
    req.env["warden"]&.user&.id if req.path.match?(%r{\A/settings/passkeys/registration_options(?:\.[^/]+)?\z}) && req.post?
  end

  # Initial: 10rpm, Max: 60 requests/3 days (per user)
  throttle_with_exponential_backoff(name: "/params:/settings/passkeys:POST", requests: 10, period: 60.seconds, max_level: 6) do |req|
    req.env["warden"]&.user&.id if req.path.match?(%r{\A/settings/passkeys(?:\.[^/]+)?\z}) && req.post?
  end

  # Each execute is one outbound post as the seller. Initial: 5rpm, Max: 30 requests/3 days (per user)
  throttle_with_exponential_backoff(name: "/params:/products/:id/marketing_actions/:id/execute:POST", requests: 5, period: 60.seconds, max_level: 6) do |req|
    req.env["warden"]&.user&.id if req.path.match?(%r{\A/products/[^/]+/marketing_actions/[^/]+/execute(?:\.[^/]+)?\z}) && req.post?
  end

  # Each request reads the seller's itch.io account again: the profile, every project and one public page.
  # The form itself (GET /imports/itch-io) reads nothing. Initial: 10rpm, Max: 60 requests/3 days (per user)
  throttle_with_exponential_backoff(name: "/params:/imports/itch-io", requests: 10, period: 60.seconds, max_level: 6) do |req|
    next unless req.path.match?(%r{\A/imports/itch-io(?:/projects)?(?:\.[^/]+)?/?\z})

    req.env["warden"]&.user&.id if req.post? || req.path.include?("/projects")
  end

  # Passkey login is unauthenticated, so throttle by IP. Initial: 10rpm, Max: 60 requests/3 days (per IP)
  throttle_with_exponential_backoff(name: "/ip:/login/passkey/options:POST", requests: 10, period: 60.seconds, max_level: 6) do |req|
    req.remote_ip if req.path.match?(%r{\A/login/passkey/options(?:\.[^/]+)?\z}) && req.post?
  end

  # Initial: 10rpm, Max: 60 requests/3 days (per IP)
  throttle_with_exponential_backoff(name: "/ip:/login/passkey:POST", requests: 10, period: 60.seconds, max_level: 6) do |req|
    req.remote_ip if req.path.match?(%r{\A/login/passkey(?:\.[^/]+)?\z}) && req.post?
  end

  # A reset request emails whatever address is submitted, unauthenticated, so an unthrottled
  # endpoint is a mailbomb that burns our email reputation. Both the web form and the mobile
  # API reach `user/passwords#create`; regex-matched and keyed on IP alone so a format suffix
  # (`.json`, `.xml`) shares one budget instead of buying a second.
  PASSWORD_RESET_PATH = %r{\A/(?:users|mobile)/forgot_password(?:\.[^/]+)?\z}

  # Initial: 9rpm, Max: 45 requests/9 hours
  throttle_with_exponential_backoff(name: "password_reset/ip", requests: 3, period: 20.seconds) do |req|
    req.remote_ip if req.path.match?(PASSWORD_RESET_PATH) && req.post?
  end

  # One budget per account the controller would email, so rotating IPs can't mailbomb an inbox. Keyed
  # on the account because the column collation matches spellings a Ruby fold can't (accents, ß/ss,
  # zero-width characters), and `user[email]` is read the way Rails does: body per its content type,
  # query string wins. Prefixed so a submitted string can't land in an account's or an IP's bucket.
  # Initial: 4rpm, Max: 24 requests/9 hours
  throttle_with_exponential_backoff(name: "password_reset/email", requests: 4, period: 60.seconds, max_level: 6) do |req|
    next unless req.path.match?(PASSWORD_RESET_PATH) && req.post?

    req.memoize(:password_reset_recipient) do
      body_params = req.media_type&.include?("json") ? req.json_params : req.POST
      request_params = body_params.is_a?(Hash) ? body_params.merge(req.GET) : req.GET
      user_params = request_params["user"]
      email = user_params["email"] if user_params.is_a?(Hash) && user_params["email"].is_a?(String)
      user_id = User.alive.by_email(email).first&.id if EmailFormatValidator.valid?(email)
      address = email.to_s.strip.downcase.presence

      if user_id
        "user:#{user_id}"
      elsif address
        "email:#{address}"
      else
        req.remote_ip
      end
    end
  end

  # Throttle requests to Sales API with slow pagination; a non-scalar `page`
  # (JSON:API `page[size]=`) is treated as page 0 so it cannot crash with a 500.
  throttle("/api/v2/sales", limit: 10, period: 1.second) do |req|
    page = req.params["page"]
    page_number = page.is_a?(Integer) || page.is_a?(String) ? page.to_i : 0
    req.remote_ip if req.path.ends_with?("/v2/sales") && page_number > 10
  rescue Rack::QueryParser::InvalidParameterError, Rack::QueryParser::QueryLimitError, TypeError, Rack::Multipart::EmptyContentError, NoMethodError
    nil
  end

  # Throttle POST /login by the submitted login param, so a botnet can't dodge the by-IP
  # login throttle by rotating IPs against one account. Trade-off: an attacker who knows a
  # victim's login can also throttle that victim's own login attempts.
  throttle("logins/login", limit: 3, period: 20.seconds) do |req|
    if req.path == "/login.json" && req.post?
      # return the login if present, nil otherwise
      req.params["user"] && req.params["user"]["login"].presence
    end
  rescue Rack::QueryParser::InvalidParameterError, Rack::QueryParser::QueryLimitError, TypeError, Rack::Multipart::EmptyContentError
    nil
  end

  # Throttle POST requests to /:username/affiliate_requests
  #
  # Initial: 10rpm, Max: 50 requests/9 hours
  throttle_by_ip path: /\A\/[[:alnum:]]+\/affiliate_requests\z/,
                 method: :post,
                 requests: 10,
                 period: 60.seconds

  # Throttle comment requests on posts
  #
  # Initial: 5rpm, Max: 25 requests/9 hours (per post, per IP)
  throttle_by_ip path: /\A\/posts\/.+\/comments\z/,
                 method: :post,
                 requests: 5,
                 period: 60.seconds

  # Initial: 5rpm, Max: 25 requests/9 hours (per post, per IP)
  throttle_by_ip path: /\A\/posts\/.+\/comments\/.+\z/,
                 method: :put,
                 requests: 5,
                 period: 60.seconds

  # Throttle requests to resend receipts
  # Initial: 2rpm, Max: 20 requests/9 hours (per purchase, per IP). Keyed on the path without its
  # format suffix: `throttle_by_ip`'s regexp form keys on the whole path, so `/resend_receipt.json`
  # would land in its own bucket and bypass the limit.
  throttle_with_exponential_backoff(name: "/ip:resend_receipt", requests: 2, period: 60.seconds) do |req|
    m = req.path.match(%r{\A(/(?:purchases|service_charges)/[^/]+/resend_receipt)(?:\.[^/]+)?\z})
    "#{m[1]}:#{req.remote_ip}" if m && req.post?
  end

  # Throttle community chat messages
  # 60 requests per 60 seconds (per community, per IP)
  throttle_by_ip_for_period path: /\A\/communities\/[^\/]+\/chat_messages\z/,
                            method: :post,
                            requests: 60,
                            period: 60.seconds

  # Throttle AI product details generation requests
  # 10 requests per 60 seconds (per IP)
  throttle_by_ip_for_period path: "/internal/ai_product_details_generations",
                            method: :post,
                            requests: 10,
                            period: 60.seconds

  # The re-auth code for a scheduled Relaunch send is checked here, so it is throttled like the login one.
  # 10 requests per 60 seconds (per IP)
  throttle_by_ip_for_period path: "/internal/relaunch",
                            method: :post,
                            requests: 10,
                            period: 60.seconds

  # Throttle media embed lookups, which fetch the pages sellers paste
  # 60 requests per 60 seconds (per IP)
  throttle_by_ip_for_period path: "/internal/media_embed",
                            method: :get,
                            requests: 60,
                            period: 60.seconds

  # Throttle ACME challenge requests
  # 120 requests per 60 seconds (per IP)
  throttle_by_ip_for_period path: /\A\/\.well-known\/acme-challenge\//,
                            requests: 120,
                            period: 60.seconds

  # Initial: 10rpm, Max: 50 requests/9 hours
  throttle_by_ip path: /\A\/(api\/)?v2\/products(\.\w+)?\z/, method: :post, requests: 10, period: 60.seconds

  # A comps call aggregates over the whole public index, so it is pricier than a product read.
  # Initial: 30rpm, Max: 150 requests/9 hours
  throttle_by_ip path: /\A\/(api\/)?v2\/products\/comps(\.\w+)?\z/, method: :get, requests: 30, period: 60.seconds

  # Per-token layer on top of the per-IP rules above. Blocks the IP-rotation
  # bypass and gives token-level attribution when an agent goes off the rails.
  v2_product_token = Proc.new do |req|
    req.params["access_token"].presence || req.env["HTTP_AUTHORIZATION"].to_s[/\Abearer\s+(\S+)/i, 1]
  end
  # Product writes: VIP creators (large API uploads place one file per PUT) get a higher
  # ceiling, still capped. The VIP rules sit in their own buckets; non-VIP limits are unchanged.
  # Initial: 30rpm, Max: 150 requests/9 hours (per IP); 30rpm, Max: 180 requests/3 days (per token)
  # VIP initial: 150rpm, Max: 750 requests/9 hours (per IP); 150rpm, Max: 900 requests/3 days (per token)
  v2_product_write_path = /\A\/(api\/)?v2\/products\/[^\/]+(\.\w+)?\z/
  vip_product_writer = Proc.new { |req| req.memoize(:vip_product_writer) { vip_token?(v2_product_token.call(req)) } }
  non_vip_product_writer = Proc.new { |req| !vip_product_writer.call(req) }
  %i[put patch].each do |verb|
    throttle_by_ip path: v2_product_write_path, method: verb, requests: 30, period: 60.seconds, only_if: non_vip_product_writer
    throttle_by_params path: v2_product_write_path, method: verb, requests: 30, period: 60.seconds, throttle_params: v2_product_token, only_if: non_vip_product_writer
    throttle_by_ip path: v2_product_write_path, method: verb, requests: 150, period: 60.seconds, only_if: vip_product_writer, name_prefix: "/vip/ip"
    throttle_by_params path: v2_product_write_path, method: verb, requests: 150, period: 60.seconds, throttle_params: v2_product_token, only_if: vip_product_writer, name_prefix: "/vip/params"
  end
  throttle_by_params path: /\A\/(api\/)?v2\/products\/comps(\.\w+)?\z/, method: :get, requests: 30, period: 60.seconds, throttle_params: v2_product_token

  # Preview is a non-mutating dry run intended for iteration, so it gets a
  # higher ceiling than PUT/PATCH. Same per-IP + per-token layering.
  # Initial: 60rpm, Max: 300 requests/9 hours
  throttle_by_ip path: /\A\/(api\/)?v2\/products\/[^\/]+\/preview_custom_html(\.\w+)?\z/, method: :post, requests: 60, period: 60.seconds
  throttle_by_params path: /\A\/(api\/)?v2\/products\/[^\/]+\/preview_custom_html(\.\w+)?\z/, method: :post, requests: 60, period: 60.seconds, throttle_params: v2_product_token

  # Profile custom HTML mirrors the product custom_html limits: the agent-driven
  # PUT (publish) and the CPU-heavy preview sanitizer need the same per-IP +
  # per-token ceilings. The token extractor above is generic, so it's reused.
  # Initial: 30rpm, Max: 150 requests/9 hours
  throttle_by_ip path: /\A\/(api\/)?v2\/user\/custom_html(\.\w+)?\z/, method: :put, requests: 30, period: 60.seconds
  throttle_by_ip path: /\A\/(api\/)?v2\/user\/custom_html(\.\w+)?\z/, method: :patch, requests: 30, period: 60.seconds
  throttle_by_params path: /\A\/(api\/)?v2\/user\/custom_html(\.\w+)?\z/, method: :put, requests: 30, period: 60.seconds, throttle_params: v2_product_token
  throttle_by_params path: /\A\/(api\/)?v2\/user\/custom_html(\.\w+)?\z/, method: :patch, requests: 30, period: 60.seconds, throttle_params: v2_product_token

  # Initial: 60rpm, Max: 300 requests/9 hours
  throttle_by_ip path: /\A\/(api\/)?v2\/user\/preview_custom_html(\.\w+)?\z/, method: :post, requests: 60, period: 60.seconds
  throttle_by_params path: /\A\/(api\/)?v2\/user\/preview_custom_html(\.\w+)?\z/, method: :post, requests: 60, period: 60.seconds, throttle_params: v2_product_token

  # Media uploads: each POST can synchronously download up to 10 MB from a remote URL
  # (CreatePublicMediaService), making this one of the priciest v2 endpoints — unthrottled,
  # it ties up workers and bandwidth. 20/10min is plenty for a creator (or an AI agent)
  # building a page. Keyed by OAuth token (IP-keyed fallback for tokenless probes) so
  # rotating IPs doesn't bypass it. Matches both `/api/v2/media` and `/v2/media` prefixes,
  # mirroring the products/custom_html throttles above.
  #
  # `max_level: 1` skips the backoff tiers: with a 10-minute base period the derived rpm is
  # 2, so level 2 would allow only 4 requests/64s — stricter than the base limit.
  v2_media_path = /\A\/(api\/)?v2\/media(\.\w+)?\z/
  throttle_by_ip path: v2_media_path, method: :post, requests: 20, period: 10.minutes, max_level: 1
  throttle_with_exponential_backoff(name: "media_uploads/token", requests: 20, period: 10.minutes, max_level: 1) do |req|
    if req.path.match?(v2_media_path) && req.post?
      token = req.params["access_token"].presence || req.env["HTTP_AUTHORIZATION"].to_s[/\Abearer\s+(\S+)/i, 1]
      token.presence
    end
  end

  # The public API's own rate limit: 1500 requests/minute per access token. The edge used to cap `/v2`
  # per IP (6000/hour, plus an hour-long ban on the address) and a CLI customer-list export — one
  # request per 10 sales — tripped it, taking the seller's browser down with it (coconut#568).
  #
  # `max_level: 1` skips the backoff tiers on purpose: theirs are a volume budget over 8^N-second
  # windows, and a bulk export is exactly a long, high-volume read, so they would re-create the
  # lockout this replaces. Holding the rate is the protection.
  #
  # Address-level limiting is deliberately not here: the middleware cannot tell a real token from a
  # made-up string without a lookup, so an IP rule that trusts the token is free to bypass, and one
  # that counts authenticated traffic charges every seller behind an integration's or an office's
  # address to a shared budget. The zone's API backstop counts every `/v2` request per IP instead
  # (gumroad-private#4747).
  # Initial: 1500rpm, no backoff tiers
  v2_api_path = %r{\A/(?:api/)?v2/}
  throttle_with_exponential_backoff(name: "v2_api/token", requests: 1500, period: 60.seconds, max_level: 1) do |req|
    v2_product_token.call(req) if req.path.match?(v2_api_path)
  end

  # Do not throttle for health check requests
  safelist("allow from localhost", &:localhost?)
end

# Log blocked events

ActiveSupport::Notifications.subscribe(/throttle.rack_attack/) do |_name, _start, _finish, _request_id, payload|
  req = payload[:request]
  if req.env["rack.attack.match_type"] == :throttle
    request_headers = { "CF-RAY" => req.env["HTTP_CF_RAY"], "X-Amzn-Trace-Id" => req.env["HTTP_X_AMZN_TRACE_ID"] }
    Rails.logger.info "[Rack::Attack][Blocked] remote_ip: \"#{req.remote_ip}\", path: \"#{req.path}\", headers: #{request_headers.inspect}"
  end
end
