# frozen_string_literal: true

require "spec_helper"
require "timeout"

# Pins the fail-fast half of the editor save's row lock (antiwork/gumroad-private#2583).
# A save that arrives while another save of the same product holds the `links` row must
# answer the retryable 409 within the bound — not park its Puma thread and DB connection
# on `@product.lock!` for MySQL's 50s default and then answer the same 409 anyway.
describe LinksController, type: :controller do
  let(:save_params) { { id: product.unique_permalink, name: product.name } }

  describe "with a concurrent save holding the product's row lock" do
    # The holder has to see a committed `links` row, so this group cannot run inside
    # the fixture transaction. Cleanup is explicit for the same reason.
    self.use_transactional_tests = false

    let(:seller) { create(:user) }
    let(:product) { create(:product, user: seller) }

    before { sign_in seller }

    after do
      Price.where(link_id: product&.id).delete_all
      Link.where(id: product&.id).delete_all
      User.where(id: seller&.id).delete_all
    end

    it "answers the retryable 409 inside the bound instead of waiting out the server's lock timeout" do
      # Materialized here, on this example's connection: a record first touched inside the
      # holder thread is created on that thread's connection instead.
      product

      lock_taken = Queue.new
      release = Queue.new
      holder = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ActiveRecord::Base.transaction do
            Link.where(id: product.id).lock.pluck(:id)
            lock_taken << true
            release.pop
          end
        end
      end
      Timeout.timeout(15) { lock_taken.pop }

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      patch :update, params: save_params, as: :json
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["error_code"]).to eq("product_save_busy")
      # The bound is the thing under test: MySQL's default is 50s, and a save that waits
      # it out is the shape this exists to prevent. Generous, so a slow CI box is not the
      # failure — an unbounded wait still blows past it by an order of magnitude.
      expect(elapsed).to be < 15
    ensure
      release << true if defined?(release) && release
      if holder && !holder.join(10)
        holder.kill
        holder.join
      end
    end

    it "answers the retryable 409 inside the bound when a permalink claim finds the seller row held" do
      product

      lock_taken = Queue.new
      release = Queue.new
      holder = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ActiveRecord::Base.transaction do
            User.where(id: seller.id).lock.pluck(:id)
            lock_taken << true
            release.pop
          end
        end
      end
      Timeout.timeout(15) { lock_taken.pop }

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      patch :update, params: save_params.merge(custom_permalink: "claimed-slug"), as: :json
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["error_code"]).to eq("product_save_busy")
      expect(elapsed).to be < 15
      expect(product.reload.custom_permalink).to be_blank
    ensure
      release << true if defined?(release) && release
      if holder && !holder.join(10)
        holder.kill
        holder.join
      end
    end

    it "answers the retryable 409 inside the bound, writing nothing, when the seller's profile row is held" do
      product
      profile = seller.seller_profile.tap(&:save!)

      lock_taken = Queue.new
      release = Queue.new
      holder = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ActiveRecord::Base.transaction do
            SellerProfile.where(id: profile.id).lock.pluck(:id)
            lock_taken << true
            release.pop
          end
        end
      end
      Timeout.timeout(15) { lock_taken.pop }

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      patch :update, params: save_params.merge(name: "Renamed while busy"), as: :json
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["error_code"]).to eq("product_save_busy")
      expect(response.headers["Retry-After"]).to be_present
      expect(elapsed).to be < 15
      expect(product.reload.name).not_to eq("Renamed while busy")
    ensure
      release << true if defined?(release) && release
      if holder && !holder.join(10)
        holder.kill
        holder.join
      end
      SellerProfile.where(seller_id: seller.id).delete_all
    end

    it "answers the retryable 409, without counting contention, when the permalink moves while the save waits" do
      allow_any_instance_of(Link).to receive(:lock_for_permalink_claim!).and_raise(Link::PermalinkChangedDuringLock)
      expect_any_instance_of(described_class).not_to receive(:report_editor_save_lock_contention)

      patch :update, params: save_params.merge(custom_permalink: "claimed-slug"), as: :json

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["error_code"]).to eq("product_save_busy")
      expect(response.headers["Retry-After"]).to be_present
    end

    it "does not take the seller row when the request repeats the stored permalink" do
      product.update!(custom_permalink: "kept-slug")
      statements = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql].to_s }

      begin
        patch :update, params: save_params.merge(custom_permalink: "kept-slug"), as: :json
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      expect(response).to have_http_status(:success)
      expect(statements.grep(/FROM `users`.*FOR UPDATE/m)).to be_empty
    end

    it "restores the session's lock wait timeout, so the pooled connection hands it to no one else" do
      previous = ActiveRecord::Base.connection.select_value("SELECT @@SESSION.innodb_lock_wait_timeout")

      patch :update, params: save_params, as: :json

      expect(response).to have_http_status(:success)
      expect(ActiveRecord::Base.connection.select_value("SELECT @@SESSION.innodb_lock_wait_timeout")).to eq(previous)
    end
  end

  describe "the bound's blast radius" do
    let(:seller) { create(:user) }
    let!(:product) { create(:product, user: seller) }

    before { sign_in seller }

    # The save's own lock wait is the only one inside the bound: every later write in the
    # transaction must queue on the server's timeout, not on a bound chosen for the lock.
    it "sets the bound for the row lock and lifts it there, leaving the rest of the save at the server's default" do
      previous = ActiveRecord::Base.connection.select_value("SELECT @@SESSION.innodb_lock_wait_timeout")
      statements = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
        statements << payload[:sql].to_s
      end

      begin
        patch :update, params: save_params, as: :json
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      expect(response).to have_http_status(:success)
      set_indexes = statements.each_index.select { |i| statements[i].start_with?("SET SESSION innodb_lock_wait_timeout") }
      lock_taken = statements.index { |sql| sql.include?("FOR UPDATE") }

      expect(set_indexes.size).to eq(2)
      expect(lock_taken).to be_present
      # Before the lock is taken, so the wait it starts is the bounded one.
      expect(set_indexes.first).to be < lock_taken
      expect(statements[set_indexes.first]).to eq("SET SESSION innodb_lock_wait_timeout = #{LinksController::EDITOR_SAVE_LOCK_WAIT_TIMEOUT_SECONDS}")
      # On the statement right after it, so no write in the save runs at the bound; the
      # value restored is the one the session actually had, not the constant.
      expect(set_indexes.last).to eq(lock_taken + 1)
      expect(statements[set_indexes.last]).to eq("SET SESSION innodb_lock_wait_timeout = #{previous}")
    end
  end
end
