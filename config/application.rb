# frozen_string_literal: true

require_relative "boot"

require "rails/all"
require "action_cable/engine"

require "socket"
require_relative "../lib/catch_bad_request_errors"
require_relative "../lib/secure_cookies_on_https"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

if Rails.env.development? || Rails.env.test?
  Dotenv::Railtie.load
end

require_relative "domain"
# Must run after Dotenv (it reads the *_REDIS_HOST vars .env.test sets) and before
# anything connects: config/redis.rb below, plus the sidekiq, rpush and rack_attack
# initializers. Rewrites those vars so concurrent test runs get separate databases.
require_relative "test_redis_isolation"
TestRedisIsolation.install!
require_relative "redis"
require_relative "../lib/utilities/global_config"

module Gumroad
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1
    # Same five headers load_defaults inherits from 7.1; restated so SecureHeaders strips them
    # from the object ActionDispatch::Response aliases. Must live here, not an initializer: since
    # 8.0.5 the response class loads before initializers run, so a later assignment is ignored
    # (rails#58145).
    config.action_dispatch.default_headers = {
      "X-Frame-Options" => "SAMEORIGIN",
      "X-XSS-Protection" => "0",
      "X-Content-Type-Options" => "nosniff",
      "X-Permitted-Cross-Domain-Policies" => "none",
      "Referrer-Policy" => "strict-origin-when-cross-origin"
    }
    # action_on_path_relative_redirect is deliberately NOT pinned back to :log. It is a security
    # check, and 8.1's :raise is the behaviour we want.
    # Audit embedded JSON consumers before removing response escaping. Rails 8.1 deprecates
    # setting this true, so it warns at boot; the alternative is shipping the behaviour change.
    config.action_controller.escape_json_responses = true
    # Verify older embedded JavaScript consumers before emitting literal separators.
    config.active_support.escape_js_separators_in_json = true
    # Audit keyless query models before raising on implicit finder order.
    config.active_record.raise_on_missing_required_finder_order_columns = false
    # Compare template cache dependencies before switching the render parser.
    config.action_view.render_tracker = :regex
    # Check form/autofill behaviour before changing hidden-field markup.
    config.action_view.remove_hidden_field_autocomplete = false
    # No to_time_preserves_timezone pin: 8.1 removes DateAndTime::Compatibility.preserve_timezone
    # and leaves a deprecated no-op accessor. Inert for us either way — config.time_zone is unset,
    # so Time.zone is UTC and offset and zone resolve identically.
    # Verify conditional download responses before changing ETag precedence.
    config.action_dispatch.strict_freshness = false
    # Opts out of the Rails 8 ReDoS ceiling until regex-heavy validators are audited
    # (gumroad-private#2509). Must follow load_defaults: the framework sets it with `||= 1`,
    # so pinning nil beforehand would be overwritten rather than preserved.
    Regexp.timeout = nil
    # Audit duplicate-instance purchase callbacks before changing the recipient.
    config.active_record.run_commit_callbacks_on_first_saved_instances_in_transaction = true
    # Verify SQL log consumers before switching to SQLCommenter.
    config.active_record.query_log_tags_format = :legacy
    # Audit required associations without database foreign keys before skipping parent checks.
    config.active_record.belongs_to_required_validates_foreign_key = true
    # Prove purchase inventory/email callback ordering before reversing it.
    config.active_record.run_after_transaction_callbacks_in_order_defined = false
    # Compare seller HTML rendering before adopting the HTML5 sanitizer.
    config.action_view.sanitizer_vendor = Rails::HTML4::Sanitizer
    # Verify thumbnail delivery before serving WebP variants without conversion.
    config.active_storage.web_image_content_types = %w[image/png image/jpeg image/gif]
    # Reconcile existing future-dated migrations before enabling timestamp validation.
    config.active_record.validate_migration_timestamps = false
    # Audit manual requires before removing autoload paths from $LOAD_PATH.
    config.add_autoload_paths_to_load_path = true
    # Measure canary RSS before enabling YJIT on memory-limited workers.
    config.yjit = false
    config.active_support.cache_format_version = 7.1
    config.active_storage.variant_processor = :mini_magick

    # Keys for the encrypted tax IDs and bank account numbers. These settings override what Rails
    # reads from credentials, so the names nest under the active_record_encryption: block that
    # bin/rails db:encryption:init prints; development and test set them in .env.
    config.active_record.encryption.primary_key = GlobalConfig.get("ACTIVE_RECORD_ENCRYPTION__PRIMARY_KEY")
    config.active_record.encryption.key_derivation_salt = GlobalConfig.get("ACTIVE_RECORD_ENCRYPTION__KEY_DERIVATION_SALT")

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    # config.autoload_lib(ignore: %w(assets currency json_schema tasks))

    config.to_prepare do
      Devise::Mailer.helper MailerHelper
      Devise::Mailer.layout "email"
      DeviseController.respond_to :html, :json
      Doorkeeper::ApplicationsController.layout "application"
      Doorkeeper::AuthorizationsController.layout "application"
    end

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")

    # These classes subclass Temporal's, so they cannot load while the Gemfile leaves the gem out.
    Rails.autoloaders.main.ignore(root.join("app/temporal")) unless Gem.loaded_specs.key?("temporalio")

    config.eager_load_paths += %w[./lib/utilities]
    config.eager_load_paths += %w[./lib/validators]
    config.eager_load_paths += %w[./lib/errors]
    config.eager_load_paths += Dir[Rails.root.join("app", "business", "**/")]

    config.middleware.insert_before(ActionDispatch::Cookies, Rack::SSL, exclude: ->(env) { env["HTTP_HOST"] != DOMAIN || Rails.env.test? || Rails.env.development? })
    config.middleware.insert_before(ActionDispatch::Cookies, SecureCookiesOnHttps)

    config.action_view.sanitized_allowed_tags = ["div", "p", "a", "u", "strong", "b", "em", "i", "br"]
    config.action_view.sanitized_allowed_attributes = ["href", "class", "target"]

    # Configure the default encoding used in templates for Ruby 1.9.
    config.encoding = "utf-8"

    if Rails.env.development? || Rails.env.test?
      logger = ActiveSupport::Logger.new("log/#{Rails.env}.log", "weekly")
      logger.formatter = config.log_formatter
    else
      logger = Logger.new(STDOUT)
      config.lograge.enabled = true
      # Skips the backtrace for rescued 4xx errors; controller 404s still get a lograge line with status and error.
      config.action_dispatch.log_rescued_responses = false
    end

    config.logger = ActiveSupport::TaggedLogging.new(logger)

    config.middleware.insert 0, Rack::UTF8Sanitizer

    initializer "catch_bad_request_errors.middleware" do
      config.middleware.insert_after Rack::Attack, ::CatchBadRequestErrors
    end

    config.generators do |g|
      g.helper_specs false
      g.stylesheets false
      g.test_framework :rspec, fixture: true, views: false
      g.fixture_replacement :factory_bot, dir: "spec/support/factories"
      g.orm :active_record
    end

    config.active_job.queue_adapter = :sidekiq

    # Use our subclass of ActionMailer::MailDeliveryJob for `deliver_later`
    # so transient SMTP timeouts are retried with backoff instead of being
    # reported to Sentry on every attempt. See app/jobs/mail_delivery_job.rb.
    config.action_mailer.delivery_job = "MailDeliveryJob"

    config.hosts = nil

    config.active_storage.queues.purge = :low

    config.flipper.strict = false
    config.flipper.test_help = false
  end
end
