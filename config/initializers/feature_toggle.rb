# frozen_string_literal: true

require_relative "../../lib/flipper/adapters/redis_fail_open"

# Flipper builds a DSL per thread; fallback values and reporting are shared per process.
redis_flag_state = Flipper::Adapters::RedisFailOpen::State.new
Flipper.configure do |config|
  config.adapter { Flipper::Adapters::RedisFailOpen.new(Flipper::Adapters::Redis.new($redis), state: redis_flag_state) }
end

Rails.application.config.flipper.preload = false

Flipper::UI.configuration.application_breadcrumb_href = "/"
Flipper::UI.configuration.cloud_recommendation = false
Flipper::UI.configuration.fun = false

# Flipper UI uses <script> tags to load external JS and CSS.
# FlipperCSP adds domains to existing Content Security Policy for a single route
class FlipperCSP
  def initialize(app)
    @app = app
  end

  def call(env)
    SecureHeaders.append_content_security_policy_directives(
      Rack::Request.new(env),
      {
        script_src: %w(code.jquery.com cdnjs.cloudflare.com cdn.jsdelivr.net),
        style_src: %w(cdn.jsdelivr.net)
      }
    )
    @app.call(env)
  end
end

require_relative "../../lib/flipper/actor_resolution"
require_relative "../../lib/flipper/closed_tier_discover_refresh"
require_relative "../../lib/flipper/high_volume_fee_enroll_notifier"
