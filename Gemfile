# frozen_string_literal: true

source "https://rubygems.org"

ruby file: ".ruby-version"

gem "rails", "8.1.4.1"
gem "rake", "13.4.2"
gem "sentry-ruby"
gem "sentry-rails"

install_if -> { ENV["BUNDLE_GEMS__CONTRIBSYS__COM"] } do
  source "https://gems.contribsys.com/" do
    gem "sidekiq-pro", "~> 7.2"
  end
end

group :development, :test do
  gem "bundler"
  gem "dotenv-rails", "~> 2.8"
  gem "knapsack_pro", "~> 10.0"
  gem "pry-byebug", "~> 3.12"
  gem "pry-rails", "~> 0.3", require: "pry-rails/console"
  gem "rubocop", "~> 1.79", require: false
  gem "rubocop-rails", "~> 2.32", require: false
  gem "rubocop-performance", "~> 1.25", require: false
  gem "rubocop-rspec", "~> 3.6", require: false
  gem "rubocop-rake", "~> 0.7", require: false
  gem "active_record_query_trace", "~> 1.8"
  gem "shoulda-matchers", "~> 6.0"
  gem "spring", "~> 4.0"
  gem "spring-commands-rspec", "~> 1.0"
end

group :test do
  gem "capybara", "~> 3.38"
  gem "factory_bot_rails", "~> 6.4"
  gem "faker", "~> 3.1"
  # Pin minitest to 5.x. Rails 7.1's test runner is not compatible with
  # Minitest 6.x APIs, and the rubygems index has a stub `minitest 6.0.6`
  # with no actual code (just metadata + a `bin/minitest` script) that
  # bundler happily resolves to for any `>= 5.x` constraint from transitive
  # deps, which breaks `require "minitest/mock"` and friends.
  gem "minitest", "~> 5.25"
  # Mocha powers the Minitest + fixtures suite's mocking (test/). It's loaded
  # only from test/test_helper.rb (require: false here) so it can't interfere
  # with the RSpec suite's rspec-mocks. RSpec's `allow_any_instance_of` has no
  # equivalent in minitest/mock; Mocha's `.any_instance.stubs` maps to it 1:1,
  # which the model-spec ports (#5801) rely on heavily.
  gem "mocha", "~> 2.1", require: false
  gem "rspec", "~> 3.12"
  gem "rspec-github", "~> 2.4.0", require: false
  gem "rspec-rails", "~> 6.0"
  gem "rspec-retry", "~> 0.6"
  gem "rspec_junit_formatter", "~> 0.6"
  gem "rspec-sidekiq", "~> 5.0"
  gem "rails-controller-testing", "~> 1.0"
  gem "vcr", "~> 6.1"
  gem "webmock", "~> 3.18", require: "webmock/rspec"
  gem "json_matchers", "~> 0.11", require: "json_matchers/rspec"
  gem "capybara_accessible_selectors", github: "citizensadvice/capybara_accessible_selectors",
                                       ref: "161b8c5b1a0a5408af914d7544956372e9da2c9e"
  # For puffing-billy. The last release, 1.2.7, does not compile on Ruby 4.1; master does.
  gem "eventmachine", github: "eventmachine/eventmachine", ref: "e4f55083c576148e97c50cfdb6714b32eff224f6"
  gem "puffing-billy", "~> 4.0.0", require: "billy/capybara/rspec"
  gem "super_diff", "~> 0.12.0", require: false
  gem "test-prof", "~> 1.3", require: false
end

group :deployer do
  gem "byebug", "~> 13.0"
  gem "colorize", "~> 1.0"
  gem "dotenv", "~> 2.8"
end

gem "acme-client", "~> 2.0"
gem "actionpack-action_caching", "~> 1.2"
gem "actionpack-cloudflare", "~> 1.1", group: %i[staging production] # Verify that this works after upgrading the Rails gem version
gem "activerecord-mysql-index-hint", "~> 0.0"
gem "active_model_otp", "~> 2.3"
gem "after_commit_everywhere", "~> 1.3"
gem "active_hash", "~> 3.3"
gem "alterity", "~> 1.4"
gem "ancestry", "~> 4.2"
gem "apple_id", "~> 1.5"
# AWS SDK Gems
gem "aws-sdk-s3", "~> 1.117"
gem "aws-sdk-sqs", "~> 1.69"
gem "aws-sdk-autoscaling", "~> 1.84"
gem "aws-sdk-mediaconvert", "~> 1.96"
gem "aws-sdk-sns", "~> 1.57"
gem "aws-sdk-dynamodb", "~> 1.100"
# End AWS SDK Gems
gem "bootsnap", "~> 1.15", require: false
gem "braintree", "~> 4.9"
gem "builder", "~> 3.2"
gem "cgi", "~> 0.5"
gem "closure_tree", "~> 7.4"
gem "countries", "~> 6.0"
gem "csv", "~> 3.3"
gem "devise", "~> 4.8"
gem "devise-pwned_password", "~> 0.1"
gem "discordrb", "~> 3.4"
gem "doorkeeper", "5.7.1"
gem "elasticsearch", "7.11.2"
gem "elasticsearch-api", "7.11.2"
gem "elasticsearch-dsl", "0.1.10"
gem "elasticsearch-model", "7.1.1"
gem "elasticsearch-rails", "7.1.1"
gem "elasticsearch-transport", "7.11.2"
gem "epub-parser", "~> 0.4"
gem "benchmark", "~> 0.4"
gem "ostruct", "~> 0.6"
gem "flag_shih_tzu", "~> 0.3"
gem "flipper", "~> 1.3.0"
gem "flipper-redis", "~> 1.3.0"
gem "flipper-ui", "~> 1.3.0"
gem "friendly_id", "~> 5.5"
gem "googleauth", "~> 1.7"
gem "google-apis-androidpublisher_v3", "~> 0.64"
gem "htmlentities", "~> 4.3"
gem "http", "~> 5.2"
gem "http_accept_language", "~> 2.1"
gem "httparty", "~> 0.21"
gem "ibandit", "~> 1.26"
gem "image_processing", "~> 1.14"
gem "inertia_rails", "~> 3.15"
gem "mini_magick", "~> 5.1"
gem "jbuilder", "~> 2.11"
gem "js-routes", "~> 2.2"
gem "json", "~> 2.6"
gem "json-schema", "~> 5.0"
gem "kaminari", "~> 1.2"
gem "koala", "~> 3.3"
gem "lograge", "~> 0.12"
gem "maxmind-geoip2", "~> 1.1"
gem "mime-types", "~> 3.4"
gem "money", "~> 6.16"
gem "mysql2", ">= 0.5.6"
# Makara replacement: statement-level primary/replica split on Rails 7.2.
# Only used when database.yml sets adapter: mysql2_proxy (USE_DB_WORKER_REPLICAS).
# Pinned to 0.11.x: pre-1.0, and its SQL matchers decide primary vs. replica, so a
# minor bump can silently re-route queries. spec/config/mysql2_proxy_semantics_spec.rb
# asserts on its internals and would go quietly stale rather than fail.
#
# Do NOT widen this to the gem's own railtie. It pulls in Railties::RackMiddleware,
# which unconditionally inserts a middleware that round-trips the stickiness window
# through an `arpa_context` cookie, and that cookie is *read back as trusted input*:
# Middleware::COOKIE_READER JSON-parses whatever the client sent into Context, whose
# timestamps decide primary vs. replica. A far-future value forces every read in the
# request onto the primary (a cheap lever for loading the primary at will); a 0 forces
# reads onto the replica even immediately after that request's own write, defeating
# read-your-own-write. It is also set without `secure` or `same_site`, and a Set-Cookie
# on product and marketing pages makes Cloudflare bypass the edge cache (gp#1252).
# We need none of it: stickiness is per-thread here and web has no reading pool at all.
# Rakefile loads the gem's rake helper on its own.
gem "active_record_proxy_adapters", "~> 0.11.1", require: "active_record_proxy_adapters/railties/mysql2"
# 2.0.1 appends to unfrozen string literals, which Ruby 3.4 deprecates and --enable-frozen-string-literal rejects; 2.0.2 fixes that.
# Kept to the 2.0 series: a new minor has not been checked against frozen string literals, so move to 2.1 only after verifying it.
gem "nanoid", "~> 2.0.2"
gem "nokogiri", "~> 1.19"
gem "omniauth-apple", "~> 1.3"
gem "omniauth-google-oauth2", "~> 1.1", ">= 1.1.1"
gem "omniauth-rails_csrf_protection", "~> 1.0"
# Update to a normal release once https://github.com/isaacsanders/omniauth-stripe-connect/issues/67 is fixed
gem "omniauth-stripe-connect", github: "isaacsanders/omniauth-stripe-connect", ref: "468dd9acaccdbba38a38cdbcdf7f10c17be25e89"
gem "omniauth-twitter", "~> 1.4"
gem "twitter", "~> 8.0"
gem "paper_trail", "~> 17.0"
gem "paypal-sdk-merchant", "~> 1.117"
gem "paypal-checkout-sdk", "~> 1.0"
gem "pdf-reader", "~> 2.11"
gem "pdfkit", "~> 0.8"
gem "pagy", "~> 9.0.0"
gem "phony", "~> 2.20"
gem "prawn", "~> 2.4"
gem "premailer-rails", "~> 1.12"
gem "private_address_check", "~> 0.5"
gem "puma", "6.6.0"
gem "pundit", "~> 2.3"
gem "public_suffix", "~> 5.0"
gem "rack-attack", "~> 6.6"
gem "rack-cors", "~> 2.0"
gem "rack-mini-profiler", "~> 4.0", require: false
gem "rack-ssl", "~> 1.4"
gem "rack-timeout", "~> 0.6", require: "rack/timeout/base"
gem "rack-utf8_sanitizer", "~> 1.8"
gem "ratelimit", "~> 1.0"
gem "redcarpet", "~> 3.5"
gem "redis", "~> 5.0"
gem "redis-namespace", "~> 1.10"
gem "resend", "~> 0.16"
gem "rinku", "~> 2.0", require: "rails_rinku"
gem "rqrcode", "~> 2.2"
gem "rpush", "~> 9.1"
gem "rpush-redis", "~> 1.2"
gem "ruby-limiter", "~> 2.2"
gem "ruby-oembed", "~> 0.16", require: "oembed"
gem "rubyzip", "~> 3.4"
gem "sassc", "~> 2.4"
gem "secure_headers", "~> 7.3"
gem "selenium-webdriver", "~> 4.35"
gem "sendgrid-ruby", "~> 6.6"
gem "vite_rails", "~> 3.0"
gem "sidekiq-cron", "~> 1.9"
gem "suo", "~> 0.4"
gem "sidekiq", "~> 7.3", ">= 7.3.4"
gem "sidekiq-unique-jobs", "~> 8.0"
gem "sitemap_generator", "~> 6.3"
gem "ssrf_filter", "~> 1.5.0"
gem "stackprof", "~> 0.2"
gem "state_machines-activerecord", "~> 0.8"
gem "streamio-ffmpeg", "~> 3.0"
gem "stripe", "~> 12.0"
gem "taxjar-ruby", "~> 3.0", require: "taxjar"
# Temporal has no gem for Ruby 4.1 yet: https://github.com/temporalio/sdk-ruby/issues/741
# Restoring this line turns app/temporal, its specs and its worker back on.
# gem "temporalio", "~> 1.13"
gem "typhoeus", "~> 1.4"
gem "valvat", "~> 1.2"
gem "warden", "~> 1.2"
gem "webauthn", "~> 3.4"
gem "rouge", "~> 4.0"
gem "ruby-openai", "~> 7.0"
gem "anycable-rails", "~> 1.5"
gem "psych", "~> 5.2.3"

group :development do
  gem "derailed_benchmarks", "~> 2.1"
  gem "bullet"
end
