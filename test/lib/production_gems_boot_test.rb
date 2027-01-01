# frozen_string_literal: true

require "test_helper"
require "open3"

# Production has no test gems, and some of those load files that the app uses but
# never requires. Every other test misses such a require: it only shows when the
# new production servers crash at boot.
class ProductionGemsBootTest < ActiveSupport::TestCase
  BOOT = <<~RUBY
    require "./config/environment"
    abort "A test gem is loaded, so this boot proves nothing" if Gem.loaded_specs.key?("webmock")
    abort "The app code is not loaded, so this boot proves nothing" unless Rails.application.config.eager_load
  RUBY

  test "the whole app loads with only the gems that production has" do
    env = {
      "RAILS_ENV" => "production",
      "BUNDLE_WITHOUT" => "development:test",
      "DATABASE_NAME" => ActiveRecord::Base.connection_db_config.database,
      "SECRET_KEY_BASE" => "test",
      "MEMCACHE_SERVERS" => "localhost:11211",
      "REVISION" => "test",
    }
    output, status = Open3.capture2e(env, "bundle", "exec", "ruby", "-e", BOOT, chdir: Rails.root.to_s)

    assert status.success?, output
  end
end
