# frozen_string_literal: true

ENV["RAILS_ENV"] = "test"
BUILDING_ON_CI = !ENV["CI"].nil?

require File.expand_path("../config/environment", __dir__)

require "capybara/rails"
require "capybara/rspec"
require "rspec/rails"
require "paper_trail/frameworks/rspec"
require "pundit/rspec"
require "faker"
Dir.glob(Rails.root.join("spec", "support", "**", "*.rb")).each { |f| require f }

JsonMatchers.schema_root = "spec/support/schemas"

KnapsackPro::Adapters::RSpecAdapter.bind

# Load TestProf only when one of its profilers is explicitly requested through an
# environment variable, e.g. FPROF=1 or EVENT_PROF=factory.create. When none of
# these are set the gem is never required, so normal test runs are unaffected.
require "test_prof" if ENV["FPROF"] || ENV["EVENT_PROF"] || ENV["TEST_RUBY_PROF"] || ENV["TEST_STACK_PROF"] || ENV["TAG_PROF"]

ActiveRecord::Migration.maintain_test_schema!

# Capybara settings
Capybara.test_id = "data-testid"
Capybara.default_max_wait_time = 10
Capybara.app_host = "#{PROTOCOL}://#{DOMAIN}"
Capybara.server = :puma
Capybara.server_port = URI(Capybara.app_host).port
Capybara.threadsafe = true
Capybara.enable_aria_label = true
Capybara.enable_aria_role = true

FactoryBot.definition_file_paths << Rails.root.join("spec", "support", "factories")
Braintree::Configuration.logger = Logger.new(File::NULL)
PayPal::SDK.logger = Logger.new(File::NULL)

unless BUILDING_ON_CI
  # super_diff error formatting doesn't work well on CI, and for flaky Capybara specs it can potentially obfuscate the actual error
  require "super_diff/rspec-rails"
  SuperDiff.configure { |config| config.actual_color = :green }
end

# NOTE Add only valid errors here. Do not add errors we should handle and fix on specs themselves
JSErrorReporter.set_global_ignores [
  /Warning: %s: Support for defaultProps will be removed from function components in a future major release/,
  /(Component closed|Object|zoid destroyed all components)\n\t \(https:\/\/www.paypal.com\/sdk\/js/,
  /The method FB.getLoginStatus can no longer be called from http pages/,
  /The user aborted a request./,
]

def configure_vcr
  VCR.configure do |config|
    config.cassette_library_dir = File.join(Rails.root, "spec", "support", "fixtures", "vcr_cassettes")
    config.hook_into :webmock
    config.ignore_hosts "gumroad-specs.s3.amazonaws.com", "s3.amazonaws.com", "codeclimate.com", "redis", "elasticsearch", "minio", "dynamodb"
    config.ignore_hosts "api.knapsackpro.com"
    config.ignore_hosts "googlechromelabs.github.io"
    config.ignore_hosts "storage.googleapis.com"
    config.ignore_localhost = true
    config.configure_rspec_metadata!
    config.debug_logger = $stdout if ENV["VCR_DEBUG"]
    config.default_cassette_options[:record] = BUILDING_ON_CI ? :none : :once
    # The Stripe client sends the recording machine's hostname and `uname` in this
    # header. That metadata is irrelevant to replaying the interaction, so scrub it
    # before the cassette is written to avoid checking workstation details into the repo.
    # Stripe adds fraudulent refunds to Radar's blocklist, which includes the shared test cards.
    config.before_http_request(:recordable?) do |request|
      if request.uri.include?("api.stripe.com/v1/refunds") && request.body.to_s.include?("reason=fraudulent")
        raise "Refusing a live Stripe refund with reason=fraudulent: it would blocklist the shared test card."
      end
    end
    config.before_record do |interaction|
      if interaction.request.headers["X-Stripe-Client-User-Agent"]
        interaction.request.headers["X-Stripe-Client-User-Agent"] = ["<STRIPE_CLIENT_USER_AGENT>"]
      end
      # The credentials, and the token that Lulu gives for them.
      if interaction.request.uri.start_with?("https://api.sandbox.lulu.com/")
        interaction.request.headers["Authorization"] = ["<LULU_AUTHORIZATION>"]
        interaction.response.body = interaction.response.body.sub(/"access_token":\s*"[^"]*"/, '"access_token":"<LULU_ACCESS_TOKEN>"')
      end
    end
    config.filter_sensitive_data("<AWS_ACCOUNT_ID>") { GlobalConfig.get("AWS_ACCOUNT_ID") }
    config.filter_sensitive_data("<AWS_ACCESS_KEY_ID>") { GlobalConfig.get("AWS_ACCESS_KEY_ID") }
    config.filter_sensitive_data("<STRIPE_PLATFORM_ACCOUNT_ID>") { GlobalConfig.get("STRIPE_PLATFORM_ACCOUNT_ID") }
    config.filter_sensitive_data("<STRIPE_API_KEY>") { GlobalConfig.get("STRIPE_API_KEY") }
    config.filter_sensitive_data("<STRIPE_CONNECT_CLIENT_ID>") { GlobalConfig.get("STRIPE_CONNECT_CLIENT_ID") }
    config.filter_sensitive_data("<PAYPAL_USERNAME>") { GlobalConfig.get("PAYPAL_USERNAME") }
    config.filter_sensitive_data("<PAYPAL_PASSWORD>") { GlobalConfig.get("PAYPAL_PASSWORD") }
    config.filter_sensitive_data("<PAYPAL_SIGNATURE>") { GlobalConfig.get("PAYPAL_SIGNATURE") }
    config.filter_sensitive_data("<DROPBOX_API_KEY>") { GlobalConfig.get("DROPBOX_API_KEY") }
    config.filter_sensitive_data("<SENDGRID_GUMROAD_TRANSACTIONS_API_KEY>") { GlobalConfig.get("SENDGRID_GUMROAD_TRANSACTIONS_API_KEY") }
    config.filter_sensitive_data("<SENDGRID_GR_CREATORS_API_KEY>") { GlobalConfig.get("SENDGRID_GR_CREATORS_API_KEY") }
    config.filter_sensitive_data("<SENDGRID_GR_CUSTOMERS_LEVEL_2_API_KEY>") { GlobalConfig.get("SENDGRID_GR_CUSTOMERS_LEVEL_2_API_KEY") }
    config.filter_sensitive_data("<SENDGRID_GUMROAD_FOLLOWER_CONFIRMATION_API_KEY>") { GlobalConfig.get("SENDGRID_GUMROAD_FOLLOWER_CONFIRMATION_API_KEY") }
    config.filter_sensitive_data("<BRAINTREE_API_PRIVATE_KEY>") { GlobalConfig.get("BRAINTREE_API_PRIVATE_KEY") }
    config.filter_sensitive_data("<BRAINTREE_MERCHANT_ID>") { GlobalConfig.get("BRAINTREE_MERCHANT_ID") }
    config.filter_sensitive_data("<BRAINTREE_PUBLIC_KEY>") { GlobalConfig.get("BRAINTREE_PUBLIC_KEY") }
    config.filter_sensitive_data("<BRAINTREE_MERCHANT_ACCOUNT_ID_FOR_SUPPLIERS>") { GlobalConfig.get("BRAINTREE_MERCHANT_ACCOUNT_ID_FOR_SUPPLIERS") }
    config.filter_sensitive_data("<PAYPAL_CLIENT_ID>") { GlobalConfig.get("PAYPAL_CLIENT_ID") }
    config.filter_sensitive_data("<PAYPAL_CLIENT_SECRET>") { GlobalConfig.get("PAYPAL_CLIENT_SECRET") }
    config.filter_sensitive_data("<PAYPAL_MERCHANT_EMAIL>") { GlobalConfig.get("PAYPAL_MERCHANT_EMAIL") }
    config.filter_sensitive_data("<PAYPAL_PARTNER_CLIENT_ID>") { GlobalConfig.get("PAYPAL_PARTNER_CLIENT_ID") }
    config.filter_sensitive_data("<PAYPAL_PARTNER_MERCHANT_ID>") { GlobalConfig.get("PAYPAL_PARTNER_MERCHANT_ID") }
    config.filter_sensitive_data("<PAYPAL_PARTNER_MERCHANT_EMAIL>") { GlobalConfig.get("PAYPAL_PARTNER_MERCHANT_EMAIL") }
    config.filter_sensitive_data("<PAYPAL_BN_CODE>") { GlobalConfig.get("PAYPAL_BN_CODE") }
    config.filter_sensitive_data("<VATSTACK_API_KEY>") { GlobalConfig.get("VATSTACK_API_KEY") }
    config.filter_sensitive_data("<IRAS_API_ID>") { GlobalConfig.get("IRAS_API_ID") }
    config.filter_sensitive_data("<IRAS_API_SECRET>") { GlobalConfig.get("IRAS_API_SECRET") }
    config.filter_sensitive_data("<TAXJAR_API_KEY>") { GlobalConfig.get("TAXJAR_API_KEY") }
    config.filter_sensitive_data("<TAX_ID_PRO_API_KEY>") { GlobalConfig.get("TAX_ID_PRO_API_KEY") }
    config.filter_sensitive_data("<CIRCLE_API_KEY>") { GlobalConfig.get("CIRCLE_API_KEY") }
    config.filter_sensitive_data("<OPEN_EXCHANGE_RATES_APP_ID>") { GlobalConfig.get("OPEN_EXCHANGE_RATES_APP_ID") }
    config.filter_sensitive_data("<UNSPLASH_CLIENT_ID>") { GlobalConfig.get("UNSPLASH_CLIENT_ID") }
    config.filter_sensitive_data("<DISCORD_BOT_TOKEN>") { GlobalConfig.get("DISCORD_BOT_TOKEN") }
    config.filter_sensitive_data("<DISCORD_CLIENT_ID>") { GlobalConfig.get("DISCORD_CLIENT_ID") }
    config.filter_sensitive_data("<ZOOM_CLIENT_ID>") { GlobalConfig.get("ZOOM_CLIENT_ID") }
    config.filter_sensitive_data("<GCAL_CLIENT_ID>") { GlobalConfig.get("GCAL_CLIENT_ID") }
    config.filter_sensitive_data("<OPENAI_ACCESS_TOKEN>") { GlobalConfig.get("OPENAI_ACCESS_TOKEN") }
    config.filter_sensitive_data("<IOS_CONSUMER_APP_APPLE_LOGIN_IDENTIFIER>") { GlobalConfig.get("IOS_CONSUMER_APP_APPLE_LOGIN_IDENTIFIER") }
    config.filter_sensitive_data("<IOS_CREATOR_APP_APPLE_LOGIN_TEAM_ID>") { GlobalConfig.get("IOS_CREATOR_APP_APPLE_LOGIN_TEAM_ID") }
    config.filter_sensitive_data("<IOS_CREATOR_APP_APPLE_LOGIN_IDENTIFIER>") { GlobalConfig.get("IOS_CREATOR_APP_APPLE_LOGIN_IDENTIFIER") }
    config.filter_sensitive_data("<GOOGLE_CLIENT_ID>") { GlobalConfig.get("GOOGLE_CLIENT_ID") }
    config.filter_sensitive_data("<RPUSH_CONSUMER_FCM_FIREBASE_PROJECT_ID>") { GlobalConfig.get("RPUSH_CONSUMER_FCM_FIREBASE_PROJECT_ID") }
    config.filter_sensitive_data("<CLOUDFRONT_KEYPAIR_ID>") { GlobalConfig.get("CLOUDFRONT_KEYPAIR_ID") }
  end
end

configure_vcr

def prepare_mysql
  ActiveRecord::Base.connection.execute("SET SESSION information_schema_stats_expiry = 0")
end

DB_CORRUPTION_PATTERN = /SAVEPOINT.*does not exist|Lost connection|gone away/i
BROWSER_CORRUPTION_PATTERN = /unpack1|no such window|invalid session id/i

def reset_db_connection(example)
  return unless example.exception&.message&.match?(DB_CORRUPTION_PATTERN)

  Rails.logger.warn("[RSpec retry] DB corruption detected: #{example.exception.message}. Reconnecting.")
  pool = ActiveRecord::Base.connection_pool
  pool.disconnect!
  prepare_mysql
rescue StandardError => e
  Rails.logger.warn("[RSpec retry] Pool disconnect failed: #{e.class}: #{e.message}")
end

def browser_session_corrupted?(exception)
  return false unless exception
  return true if exception.is_a?(Selenium::WebDriver::Error::NoSuchWindowError)
  return true if exception.is_a?(Selenium::WebDriver::Error::InvalidSessionIdError)
  return true if exception.is_a?(Errno::ECONNREFUSED)
  return true if exception.is_a?(NoMethodError) && exception.message.include?("unpack1")
  return true if exception.is_a?(Capybara::ElementNotFound) && exception.message.include?("Upload still in progress")

  msg = exception.message
  msg = "#{msg} #{exception.cause.message}" if exception.cause
  msg.match?(BROWSER_CORRUPTION_PATTERN)
end

def force_browser_restart!
  return unless Capybara.current_session.driver.is_a?(Capybara::Selenium::Driver)

  begin
    Capybara.current_session.driver.quit
  rescue StandardError
    nil
  end
  Capybara.reset_sessions!
rescue StandardError => e
  Rails.logger.warn("[RSpec] Browser restart failed: #{e.class}: #{e.message}")
end

def reset_browser_session(example)
  return unless browser_session_corrupted?(example.exception)

  Rails.logger.warn("[RSpec retry] Browser session corrupted: #{example.exception.class}: #{example.exception.message}. Restarting driver.")
  force_browser_restart!
end

FLAKY_SPECS_LOG_PATH = Rails.root.join("log", "flaky_specs.log").freeze

def record_flaky_spec(example)
  exception = example.exception
  return unless exception

  metadata = example.metadata
  location = metadata[:location] || "#{metadata[:file_path]}:#{metadata[:line_number]}"
  entry = {
    timestamp: Time.now.utc.iso8601,
    location: location,
    description: example.full_description,
    exception_class: exception.class.name,
    exception_message: exception.message.to_s[0, 500],
    attempt: metadata[:retry_attempts].to_i + 1,
    build: ENV["GITHUB_RUN_ID"] || ENV["KNAPSACK_PRO_CI_NODE_BUILD_ID"],
    shard: ENV["KNAPSACK_PRO_CI_NODE_INDEX"] || ENV["CI_NODE_INDEX"],
  }
  File.open(FLAKY_SPECS_LOG_PATH, "a") { |f| f.puts(entry.to_json) }
rescue StandardError => e
  Rails.logger.warn("[RSpec retry] Failed to record flaky spec: #{e.class}: #{e.message}")
end

# Harden teardown_fixtures so that a corrupted SAVEPOINT doesn't skip pool
# unlock and connection cleanup. Without this, a single SAVEPOINT failure
# poisons every subsequent retry because lock_thread is never reset and
# clear_active_connections! is never called.
# Rails 7.2 tracks fixture transactions per pool (`@fixture_connection_pools`,
# `pin_connection!` / `unpin_connection!`) rather than per connection.
module ResilientFixtureTeardown
  def teardown_fixtures
    if run_in_transaction?
      ActiveSupport::Notifications.unsubscribe(@connection_subscriber) if @connection_subscriber
      pools = @fixture_connection_pools || []
      clean = pools.map do |pool|
        pool.unpin_connection!
      rescue StandardError => e
        Rails.logger.warn("[RSpec] fixture unpin failed: #{e.message}")
        discard_pinned_connections(pool)
        false
      end
      invalidate_already_loaded_fixtures unless clean.all?
      pools.clear
      teardown_shared_connection_pool
    else
      ActiveRecord::FixtureSet.reset_cache
      invalidate_already_loaded_fixtures
    end

    ActiveRecord::Base.connection_handler.clear_active_connections!(:all)
  end

  private
    # unpin_connection! clears @pinned_connection *before* it rolls back, so a failure
    # inside it leaves the connection pinned, thread-locked and never checked in — and
    # the next example's pin_connection! finds it through the thread's lease and opens a
    # transaction on top of the unknown state. Its transaction state is unrecoverable at
    # this point, so throw the connection away and let the pool make a fresh one.
    def discard_pinned_connections(pool)
      pool.connections.each do |connection|
        next unless connection.pinned

        connection.pinned = false
        connection.lock_thread = nil
        pool.remove(connection)
        connection.disconnect!
      end
    rescue StandardError => e
      Rails.logger.warn("[RSpec] fixture connection discard failed: #{e.message}")
    end
end
ActiveRecord::TestFixtures.prepend(ResilientFixtureTeardown) if BUILDING_ON_CI

RSpec.configure do |config|
  config.include Capybara::DSL
  config.include ErrorResponses
  config.mock_with :rspec
  config.file_fixture_path = "#{::Rails.root}/spec/support/fixtures"
  config.infer_base_class_for_anonymous_controllers = false
  config.infer_spec_type_from_file_location!
  config.include Devise::Test::ControllerHelpers, type: :controller
  config.include Devise::Test::ControllerHelpers, type: :helper
  config.include FactoryBot::Syntax::Methods
  config.pattern = "**/*_spec.rb"
  config.raise_errors_for_deprecations!
  config.use_transactional_fixtures = true
  config.filter_run_when_matching :focus
  config.filter_run_excluding benchmark: true unless config.inclusion_filter.rules.key?(:benchmark)
  config.example_status_persistence_file_path = Rails.root.join("tmp", "rspec_status.txt").to_s
  config.include ActiveSupport::Testing::TimeHelpers

  if BUILDING_ON_CI
    # show retry status in spec process
    config.verbose_retry = true
    # show exception that triggers a retry if verbose_retry is set to true
    config.display_try_failure_messages = true
    config.default_retry_count = 1
    config.around(:each, type: :system) do |example|
      example.metadata[:retry] ||= 3
      example.run
    end
    config.retry_callback = proc do |example|
      reset_db_connection(example)
      reset_browser_session(example)
      record_flaky_spec(example)
    end
  end

  config.before(:suite) do
    # Routes load lazily outside CI, and Devise builds its mappings from them, so a
    # controller spec run on its own would sign in before any mapping exists.
    Rails.application.reload_routes_unless_loaded
    # Disable webmock while cleanup, see also https://github.com/teamcapybara/capybara#gotchas
    WebMock.allow_net_connect!(net_http_connect_on_start: true)
    [
      Thread.new { prepare_mysql },
      Thread.new { ElasticsearchSetup.prepare_test_environment },
      Thread.new { DynamodbSetup.prepare_test_environment },
      Thread.new do
        routes_dir = Rails.root.join("app", "javascript", "utils")
        routes_file = routes_dir.join("routes.js")
        unless routes_file.exist?
          JsRoutes.generate!(routes_file)
          JsRoutes.definitions!(routes_dir.join("routes.d.ts"))
        end
      end
    ].each(&:join)

    # Build Vite assets up front so :js system specs don't race autoBuild
    # against Capybara.default_max_wait_time on the first admin request.
    ViteRuby.commands.build if ViteRuby.instance.config.manifest_paths.empty?
  end

  # Stub SsrfFilter globally to allow localhost/minio in tests. SsrfFilter hands back the raw
  # Net::HTTPResponse, so unwrap HTTParty's wrapper — callers branch on `is_a?(Net::HTTPOK)` and
  # read `content_type` off the response itself.
  # Use `skip_ssrf_stub: true` metadata to opt-out (e.g., for SSRF protection tests)
  config.before(:each) do |example|
    unless example.metadata[:skip_ssrf_stub]
      allow(SsrfFilter).to receive(:get) do |url, **_args|
        HTTParty.get(url.to_s).response
      end
    end
  end

  config.after(:each) do |example|
    RSpec::Mocks.space.proxy_for(SsrfFilter).reset if example.metadata[:skip_ssrf_stub]
  end

  # ResourceSubscription.valid_post_url? now does a real DNS lookup so it can reject a hostname
  # that RESOLVES to a private/loopback/link-local address (DNS rebinding), not just one whose
  # literal string matches "localhost". Existing specs construct post_urls from placeholder
  # domains that either don't resolve or (in at least one case) resolve to 127.0.0.1 as a parked
  # domain — neither is the thing under test in those specs. Stub resolution to a fixed public
  # address by default; specs actually exercising the SSRF guard opt out with
  # `skip_resource_subscription_dns_stub: true` and stub `.resolve_addresses` themselves per hostname.
  config.before(:each) do |example|
    unless example.metadata[:skip_resource_subscription_dns_stub]
      allow(ResourceSubscription).to receive(:resolve_addresses).and_return([IPAddr.new("93.184.216.34")])
    end
  end

  # Top up the shared Stripe test account only for the examples that actually
  # spend it, and only once per process. This deliberately runs per example
  # rather than in `before(:suite)`: in CI the suite runs through knapsack_pro's
  # queue mode, which loads spec files in batches from inside the suite hooks, so
  # nothing is loaded yet when a suite hook fires and a suite-level check would
  # never see the tagged examples. See StripeBalanceEnforcer for the full story.
  config.before(:each, :spend_stripe_balance) do
    StripeBalanceEnforcer.ensure_sufficient_balance_once
  end

  config.before(:suite) do
    examples = RSpec.world.filtered_examples.values.flatten
    feature_specs = examples.select { |ex| ex.metadata[:type] == :feature }

    next if feature_specs.empty?

    feature_spec_files = feature_specs.map { |ex| ex.metadata[:example_group][:file_path] }.uniq

    raise <<~ERROR
      FEATURE SPECS ARE NO LONGER ALLOWED

      Found #{feature_specs.count} feature spec(s) in #{feature_spec_files.count} file(s):
      #{feature_spec_files.map { |file| "  • #{file}" }.join("\n")}

      ACTION REQUIRED:
      Please convert these to system specs by changing:
        type: :feature  ->  type: :system
    ERROR
  end

  config.before(:all) do |example|
    $spec_example_start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    print "#{example.class.description}: "
  end
  config.after(:all) do
    spec_example_duration = Process.clock_gettime(Process::CLOCK_MONOTONIC) - $spec_example_start
    puts " [#{spec_example_duration.round(2)}s]"
  end

  # Differences between before/after and around: https://relishapp.com/rspec/rspec-core/v/3-0/docs/hooks/around-hooks
  # tldr: before/after will share state with the example, needed for some plugins
  config.before(:each) do
    Sidekiq.redis(&:flushdb)
    $redis.flushdb
    %i[
      store_discover_searches
      seller_refund_policy_new_users_enabled
      paypal_payout_fee
      disable_braintree_sales
    ].each do |feature|
      Feature.activate(feature)
    end
    @request.host = DOMAIN if @request.respond_to?(:host=) # @request only valid for controller specs.
    PostSendgridApi.mails.clear
  end

  config.after(:each) do |example|
    capture_state_on_failure(example)
    begin
      Capybara.reset_sessions!
    rescue Selenium::WebDriver::Error::NoSuchWindowError,
           Selenium::WebDriver::Error::InvalidSessionIdError,
           Errno::ECONNREFUSED => e
      Rails.logger.warn("[RSpec] Browser session corrupted during reset: #{e.class}: #{e.message}. Restarting driver.")
      force_browser_restart!
    rescue NoMethodError => e
      raise unless e.message.include?("unpack1")

      Rails.logger.warn("[RSpec] Browser session corrupted during reset: #{e.class}: #{e.message}. Restarting driver.")
      force_browser_restart!
    end
    WebMock.allow_net_connect!
  end

  config.around(:each) do |example|
    if example.metadata[:sidekiq_inline]
      Sidekiq::Testing.inline!
    else
      Sidekiq::Testing.fake!
    end
    example.run
  end

  config.around(:each) do |example|
    if example.metadata[:enforce_product_creation_limit]
      example.run
    else
      Link.bypass_product_creation_limit do
        example.run
      end
    end
  end

  config.around(:each, :elasticsearch_wait_for_refresh) do |example|
    actions = [:index, :update, :update_by_query, :delete]
    actions.each do |action|
      Elasticsearch::API::Actions.send(:alias_method, action, :"#{action}_and_wait_for_refresh")
    end
    example.run
    actions.each do |action|
      Elasticsearch::API::Actions.send(:alias_method, action, :"original_#{action}")
    end
  end

  config.around(:each, :freeze_time) do |example|
    freeze_time do
      example.run
    end
  end

  config.around(:each) do |example|
    Thread.current[:_rspec_example_metadata] = example.metadata
    config.instance_variable_set(:@curr_file_path, example.metadata[:example_group][:file_path])
    options = %w[caching js] # delegate all the before- and after- hooks for these values to metaprogramming "setup" and "teardown" methods, below
    options.each { |opt| send("setup_#{opt}".to_sym, example.metadata[opt.to_sym]) }
    stub_webmock
    example.run
    options.each { |opt| send("teardown_#{opt}".to_sym, example.metadata[opt.to_sym]) }
    Rails.cache.clear
    travel_back
  ensure
    Thread.current[:_rspec_example_metadata] = nil
  end

  config.around(:each, :shipping) do |example|
    vcr_turned_on do
      only_matching_vcr_request_from(["taxjar"]) do
        VCR.use_cassette("ShippingScenarios/#{example.description}", allow_playback_repeats: example.metadata[:js]) do
          # Debug flaky specs.
          puts "*" * 100
          puts example.full_description
          puts example.location
          puts "VCR recording: #{VCR.current_cassette&.recording?}"
          puts "VCR name: #{VCR.current_cassette&.name}"
          puts "*" * 100
          example.run
        end
      end
    end
  end

  config.around(:each, :taxjar) do |example|
    vcr_turned_on do
      only_matching_vcr_request_from(["taxjar"]) do
        VCR.use_cassette("Taxjar/#{example.description}", allow_playback_repeats: example.metadata[:js]) do
          example.run
        end
      end
    end
  end

  config.after(:each, type: :system, js: true) do
    JSErrorReporter.instance.report_errors!(self)
    JSErrorReporter.instance.reset!
  end

  # checkout page fetches Braintree client token for PayPal button rendering.
  # but we don't use paypal in system tests for checkout, so we don't need to generate a real token.
  config.before(:each, type: :system, js: true) do
    allow(Braintree::ClientToken).to receive(:generate).and_return("dummy_braintree_client_token")
  end

  config.before(:each) do
    # Needs to be a valid URL that returns 200 OK when accessed externally, otherwise requests to Stripe will error out.
    allow_any_instance_of(User).to receive(:business_profile_url).and_return("https://vipul.gumroad.com/")
  end

  # Subscribe Preview Generation boots up a new webdriver instance and uploads to S3 for each run.
  # This breaks CI because it collides with Capybara and spams S3, since it runs on User model changes.
  # The job and associated code is tested separately instead.
  config.before(:each) do
    allow_any_instance_of(User).to receive(:generate_subscribe_preview).and_return(true)
  end

  config.around(realistic_error_responses: true) do |example|
    respond_without_detailed_exceptions(&example)
  end
end

def ignore_js_error(string_or_regex)
  JSErrorReporter.instance.add_ignore_error string_or_regex
end

def capture_state_on_failure(example)
  return if example.exception.blank?

  suppress(Capybara::NotSupportedByDriverError) do
    save_path = example.metadata[:example_group][:location]
    Capybara.page.save_page("#{save_path}.html")
    Capybara.page.save_screenshot "#{save_path}.png"
  end
end

def find_and_click(selector, options = {})
  expect(page).to have_selector(selector, **options)
  page.find(selector, **options).click
end

def expect_alert_message(text)
  expect(page).to have_selector("[role=alert]", text:)
end

def expect_404_response(response)
  expect(response).to have_http_status(:not_found)
  expect(response.parsed_body["success"]).to eq(false)
  expect(response.parsed_body["error"]).to eq("Not found")
end

# Around filters for "setup" and "teardown" depending on test/suite options
def setup_caching(val = false)
  ActionController::Base.perform_caching = val
end

def setup_js(val = false)
  if val
    metadata = Thread.current[:_rspec_example_metadata] || {}
    # Opt-in escape hatch for specific flaky JS specs that still rely on VCR cassettes (e.g. TaxJar rate-of-the-day).
    VCR.turn_off! unless metadata[:force_vcr_on]
    # See also https://github.com/teamcapybara/capybara#gotchas
    WebMock.allow_net_connect!(net_http_connect_on_start: true)
  else
    VCR.turn_on!
    WebMock.disable_net_connect!(allow_localhost: true, allow: ["api.knapsackpro.com"])
  end
end

def teardown_caching(val = false)
  ActionController::Base.perform_caching = !val
end

def teardown_js(val = false)
  if val
    WebMock.disable_net_connect!(allow_localhost: true, allow: ["api.knapsackpro.com"])
    stub_webmock
  end
end

def run_with_log_level(log_level)
  previous_log_level = Rails.logger.level
  Rails.logger.level = log_level
  yield
ensure
  Rails.logger.level = previous_log_level
end

def vcr_turned_on
  prev_vcr_on = VCR.turned_on?
  VCR.turn_on! unless prev_vcr_on
  begin
    yield
  ensure
    VCR.turn_off! unless prev_vcr_on
  end
end

def only_matching_vcr_request_from(hosts)
  hooks = VCR.request_ignorer.hooks[:ignore_request]

  VCR.configure do |c|
    c.ignore_request do |request|
      !hosts.any? { |host| request.uri.match?(host) }
    end
  end

  added_hook = hooks.last

  begin
    yield
  ensure
    hooks.delete(added_hook)
    configure_vcr
  end
end

def stub_pwned_password_check
  @pwned_password_request_stub = WebMock.stub_request(:get, %r{api\.pwnedpasswords\.com/range/.+})
end

def stub_webmock
  stub_pwned_password_check
end

def with_real_pwned_password_check
  WebMock.remove_request_stub(@pwned_password_request_stub)

  begin
    yield
  ensure
    stub_pwned_password_check
  end
end

RSpec.configure do |config|
  config.include Devise::Test::IntegrationHelpers, type: :system
  config.include CapybaraHelpers, type: :system
  config.include ProductFileListHelpers, type: :system
  config.include ProductCardHelpers, type: :system
  config.include ProductRowHelpers, type: :system
  config.include ProductVariantsHelpers, type: :system
  config.include PreviewBoxHelpers, type: :system
  config.include ProductWantThisHelpers, type: :system
  config.include CheckoutHelpers, type: :system
  config.include RichTextEditorHelpers, type: :system
  config.include VideoPlayerHelpers, type: :system
  config.include DiscoverHelpers, type: :system
  config.include MockTableHelpers
  config.include QueryCountHelpers
  config.include SecureHeadersHelpers, type: :system
  config.include ElasticsearchHelpers
  config.include ProductPageViewHelpers
  config.include SalesRelatedProductsInfosHelpers
end
RSpec::Sidekiq.configure do |config|
  config.warn_when_jobs_not_processed_by_sidekiq = false
end

RSpec::Mocks.configuration.allow_message_expectations_on_nil = true
