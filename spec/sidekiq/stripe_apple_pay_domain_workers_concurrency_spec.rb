# frozen_string_literal: true

require "spec_helper"

# The two workers run on their own connections, so they cannot share the fixture transaction;
# cleanup is explicit.
describe DeleteStripeApplePayDomainWorker, "while the username's new holder registers the host" do
  self.use_transactional_tests = false

  let(:domain) { "reusedseller.gumroad.dev" }
  let!(:previous_holder) { create(:user) }
  let!(:new_holder) { create(:user) }

  before do
    StripeApplePayDomain.create!(user: previous_holder, domain:, stripe_id: "apwc_previous")
    allow(Rails.env).to receive(:test?).and_return(false)
  end

  after do
    user_ids = [previous_holder.id, new_holder.id]
    StripeApplePayDomain.where(domain:).delete_all
    Affiliate.where(affiliate_user_id: user_ids).delete_all
    RefundPolicy.where(seller_id: user_ids).delete_all
    SellerProfile.where(seller_id: user_ids).delete_all
    User.where(id: user_ids).delete_all
  end

  def connection_id
    ActiveRecord::Base.connection.select_value("SELECT CONNECTION_ID()").to_i
  end

  # sys.innodb_lock_waits reads an innodb_trx snapshot InnoDB refreshes only after 0.1s unread, so
  # polling faster can keep returning the answer from before the wait began.
  def lock_wait_poll_seconds
    0.15
  end

  def waiting_on_row_lock?(waiting_process_id, blocking_process_id, table: "stripe_apple_pay_domains")
    ActiveRecord::Base.connection.uncached do
      ActiveRecord::Base.connection.select_value(<<~SQL.squish).to_i.positive?
        SELECT COUNT(*) FROM sys.innodb_lock_waits
        WHERE waiting_pid = #{waiting_process_id.to_i}
          AND blocking_pid = #{blocking_process_id.to_i}
          AND locked_table = CONCAT('`', DATABASE(), '`.`#{table}`')
      SQL
    end
  end

  def on_own_connection(connection_ids, &block)
    Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        connection_ids << connection_id
        block.call
      end
    end
  end

  def during_rename(rollback: false, &block)
    ids = Queue.new
    worker = nil
    previous_holder.with_lock do
      previous_holder.update!(username: "renamedseller")
      worker = on_own_connection(ids, &block)
      worker_id = ids.pop(timeout: 10) || raise("the worker never got a connection")
      deadline = 10.seconds.from_now
      until waiting_on_row_lock?(worker_id, connection_id, table: "users")
        raise "the worker did not wait for the rename" unless worker.alive? && Time.current < deadline
        sleep lock_wait_poll_seconds
      end
      raise ActiveRecord::Rollback if rollback
    end
  ensure
    worker&.value
  end

  it "waits for the rename to commit before registering the new domain" do
    expected_domain = Subdomain.from_username("renamedseller")
    expect(Stripe::ApplePayDomain).to receive(:create).with(domain_name: expected_domain).and_return(double(id: "apwc_new"))
    expect(StripeConnectPaymentMethodDomainRegistration).to receive(:register).with(user: previous_holder, domain: expected_domain)

    during_rename { CreateStripeApplePayDomainWorker.new.perform(previous_holder.id) }
  ensure
    StripeApplePayDomain.where(domain: expected_domain).delete_all
  end

  it "keeps the old domain after a rollback" do
    previous_holder.update!(username: "reusedseller")
    allow(Subdomain).to receive(:from_username).with("reusedseller").and_return(domain)
    allow(Subdomain).to receive(:from_username).with("renamedseller").and_call_original
    expect(Stripe::ApplePayDomain).not_to receive(:delete)
    expect(StripeConnectPaymentMethodDomainRegistration).not_to receive(:disable)

    during_rename(rollback: true) { described_class.new.perform(previous_holder.id, domain) }

    expect(StripeApplePayDomain.exists?(domain:)).to be(true)
  end

  it "makes the takeover wait for an in-flight delete and then register the host afresh" do
    stripe_calls = Queue.new
    deleting = Queue.new
    release_delete = Queue.new
    allow(Stripe::ApplePayDomain).to receive(:delete) do |stripe_id|
      stripe_calls << [:delete, stripe_id]
      deleting << true
      release_delete.pop(timeout: 10)
      double(deleted: true)
    end
    allow(Stripe::ApplePayDomain).to receive(:create) do |domain_name:|
      stripe_calls << [:create, domain_name]
      double(id: "apwc_new_holder")
    end

    connection_ids = Queue.new
    delete_job = on_own_connection(connection_ids) { described_class.new.perform(previous_holder.id, domain) }
    delete_process_id = connection_ids.pop(timeout: 10) || raise("the delete never got a connection")
    deleting.pop(timeout: 10) || raise("the delete never reached Stripe")

    create_job = on_own_connection(connection_ids) do
      CreateStripeApplePayDomainWorker.new.perform(new_holder.id, domain)
    end
    create_process_id = connection_ids.pop(timeout: 10) || raise("the create never got a connection")
    deadline = 10.seconds.from_now
    create_waited = false
    until create_waited || !create_job.alive? || Time.current > deadline
      sleep lock_wait_poll_seconds
      create_waited = waiting_on_row_lock?(create_process_id, delete_process_id)
    end
    release_delete << true
    [delete_job, create_job].each { |job| job.join(10) || raise("a worker did not finish") }
    [delete_job, create_job].each(&:value)

    aggregate_failures do
      expect(create_waited).to be(true)
      expect(Array.new(stripe_calls.size) { stripe_calls.pop }).to eq([[:delete, "apwc_previous"], [:create, domain]])
      expect(StripeApplePayDomain.where(domain:).pluck(:user_id, :stripe_id)).to eq([[new_holder.id, "apwc_new_holder"]])
    end
  ensure
    release_delete&.push(true)
    [delete_job, create_job].compact.each do |job|
      next if job.join(1)
      job.kill
      job.join
    end
  end

  it "registers the host afresh when the previous holder's delete reached Stripe but lost every response" do
    registered = Set["apwc_previous"]
    domains_url = "https://api.stripe.com/v1/apple_pay/domains"
    stub_request(:delete, "#{domains_url}/apwc_previous").to_return do
      registered.delete("apwc_previous")
      raise Net::ReadTimeout
    end
    stub_request(:get, %r{\A#{domains_url}/apwc_\w+\z}).to_return do |request|
      stripe_id = request.uri.path.split("/").last
      if registered.include?(stripe_id)
        { status: 200, body: { id: stripe_id, object: "apple_pay_domain", domain_name: domain }.to_json }
      else
        { status: 404, body: { error: { code: "resource_missing", type: "invalid_request_error", param: "domain",
                                        message: "No such apple_pay_domain: '#{stripe_id}'" } }.to_json }
      end
    end
    stub_request(:post, domains_url).with(body: { domain_name: domain }).to_return do
      registered << "apwc_new_holder"
      { status: 200, body: { id: "apwc_new_holder", object: "apple_pay_domain", domain_name: domain }.to_json }
    end
    previous_row_id = StripeApplePayDomain.find_by!(domain:).id

    expect { described_class.new.perform(previous_holder.id, domain) }.to raise_error(Stripe::APIConnectionError)
    CreateStripeApplePayDomainWorker.new.perform(new_holder.id, domain)
    described_class.new.perform(previous_holder.id, domain)

    rows = StripeApplePayDomain.where(domain:)
    aggregate_failures do
      expect(rows.pluck(:user_id, :stripe_id)).to eq([[new_holder.id, "apwc_new_holder"]])
      expect(rows.sole.id).not_to eq(previous_row_id)
      expect(registered).to eq(Set["apwc_new_holder"])
      expect(a_request(:delete, "#{domains_url}/apwc_new_holder")).not_to have_been_made
    end
  end
end
