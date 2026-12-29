# frozen_string_literal: true

require "test_helper"

class WebWorkerWarmupTest < ActiveSupport::TestCase
  setup do
    # The real call would drop the connection that holds this test's transaction.
    @handler = ActiveRecord::Base.connection_handler
    @handler.stubs(:clear_all_connections!)
    $stdout.stubs(:syswrite)
  end

  test "a model's first use after the warm-up needs no schema query" do
    models = [Link, User, Purchase]
    models.each(&:reset_column_information)

    WebWorkerWarmup.run

    assert models.all?(&:attribute_methods_generated?)
    assert_no_queries(include_schema: true) { models.each(&:new) }
  end

  test "skips models without a table, so the missing-table retry never delays the boot" do
    ActionMailbox::InboundEmail.expects(:define_attribute_methods).never
    ActionMailbox::InboundEmail.stubs(:table_exists?).returns(false)

    WebWorkerWarmup.run
  end

  test "closes the master's connections of every role" do
    @handler.expects(:clear_all_connections!).with(:all)

    WebWorkerWarmup.run
  end

  test "reports a failure and lets the boot go on" do
    error = ActiveRecord::ConnectionNotEstablished.new("no database")
    Link.stubs(:table_exists?).raises(error)
    ErrorNotifier.expects(:notify).with(error)
    @handler.expects(:clear_all_connections!).with(:all)

    assert_nothing_raised { WebWorkerWarmup.run }
  end

  test "renders product pages of recently bought products" do
    product = purchases(:successful_purchase).link
    requests = stub_app(status: 200)

    WebWorkerWarmup.run

    assert_equal WebWorkerWarmup::PRODUCT_PAGES, requests.size
    assert_equal [product.long_url], requests.map { |env| Rack::Request.new(env).url }.uniq
    assert_equal ["127.0.0.1"], requests.map { |env| env["REMOTE_ADDR"] }.uniq
  end

  test "does not render an unpublished product" do
    purchases(:successful_purchase).link.update_columns(purchase_disabled_at: Time.current)
    requests = stub_app(status: 200)

    WebWorkerWarmup.run

    assert_empty requests
  end

  test "stops at the first server error" do
    requests = stub_app(status: 500)

    WebWorkerWarmup.run

    assert_equal 1, requests.size
  end

  test "a page that hangs does not hold the boot" do
    Timeout.stubs(:timeout).with(WebWorkerWarmup::PRODUCT_PAGES_MAX_SECONDS).raises(Timeout::Error)
    ErrorNotifier.expects(:notify).never

    assert_nothing_raised { WebWorkerWarmup.run }
  end

  private
    def stub_app(status:)
      requests = []
      Rails.application.stubs(:call).with { |env| requests << env }.returns([status, {}, []])
      requests
    end
end
