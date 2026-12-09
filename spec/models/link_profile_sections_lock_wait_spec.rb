# frozen_string_literal: true

require "spec_helper"
require "timeout"

# Pins the product-create half of the seller_profiles lock contention: the `after_create` section
# write takes the seller's profile row inside whatever transaction the caller opened.
describe Link, "the profile row lock the after_create section write takes" do
  describe "with the seller_profiles row held by another connection" do
    # The holder thread has to see committed rows, so these examples cannot run inside the fixture
    # transaction. Cleanup is explicit for the same reason.
    self.use_transactional_tests = false

    let(:seller) { create(:user) }
    let!(:profile) { seller.seller_profile.tap(&:save!) }

    after do
      Price.where(link_id: Link.where(user_id: seller&.id).select(:id)).delete_all
      SellerProfileSection.where(seller_id: seller&.id).delete_all
      Link.where(user_id: seller&.id).delete_all
      SellerProfile.where(seller_id: seller&.id).delete_all
      User.where(id: seller&.id).delete_all
    end

    def hold_row(relation)
      locked = Queue.new
      release = Queue.new
      thread = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ActiveRecord::Base.transaction do
            relation.lock.pluck(:id)
            locked << true
            release.pop
          end
        end
      end
      Timeout.timeout(15) { locked.pop }
      [thread, release]
    end

    def release_holder(thread, release)
      release << true if release
      return unless thread
      return if thread.join(10)

      thread.kill
      thread.join
    end

    it "does not spend the server's lock timeout on the create, and reports the dropped section add" do
      section = create(:seller_profile_products_section, seller:, add_new_products: true)
      reported = []
      allow(ErrorNotifier).to receive(:notify) { |exception, **context| reported << [exception, context] }
      thread, release = hold_row(SellerProfile.where(seller_id: seller.id))

      began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      product = create(:product, user: seller)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - began

      expect(product).to be_persisted
      # MySQL's default is 50s, so an unbounded wait blows past this by an order of magnitude.
      expect(elapsed).to be < 10
      # The add is what the create drops when the wait runs out; the queued job below is what re-adds it.
      expect(section.reload.shown_products).to be_empty

      lock_reports = reported.select { |exception, _| exception.is_a?(ActiveRecord::LockWaitTimeout) }
      expect(lock_reports.size).to eq(1)
      expect(lock_reports.first.last).to include(product_id: product.id, seller_id: seller.id, profile_sections_lock_timeout: true)
      # gp#5572: until the retry was queued this drop was final, so an MCP-created draft never
      # reached the seller's profile and nothing put it there later.
      expect(AddProductToProfileSectionsJob).to have_enqueued_sidekiq_job(product.id)
    ensure
      release_holder(thread, release)
    end

    it "re-adds the product to the sections the create had to skip once the row is free" do
      section = create(:seller_profile_products_section, seller:, add_new_products: true)
      opted_out = create(:seller_profile_products_section, seller:, add_new_products: false)
      allow(ErrorNotifier).to receive(:notify)
      thread, release = hold_row(SellerProfile.where(seller_id: seller.id))

      product = create(:product, user: seller)
      expect(section.reload.shown_products).to be_empty

      release_holder(thread, release)
      thread = release = nil

      AddProductToProfileSectionsJob.new.perform(product.id)

      expect(section.reload.shown_products).to eq([product.id])
      # The retry honors the same seller-facing toggle the create-time add does.
      expect(opted_out.reload.shown_products).to be_empty
    ensure
      release_holder(thread, release)
    end

    it "keeps a lost wait on the retry raising, so Sidekiq runs the add again instead of dropping it" do
      create(:seller_profile_products_section, seller:, add_new_products: true)
      allow(ErrorNotifier).to receive(:notify)
      thread, release = hold_row(SellerProfile.where(seller_id: seller.id))
      product = create(:product, user: seller)

      expect { AddProductToProfileSectionsJob.new.perform(product.id) }.to raise_error(User::ProfileSectionsLockTimeout)
    ensure
      release_holder(thread, release)
    end

    it "leaves a write behind the lock raising, so the caller's transaction rolls back instead of committing without it" do
      section = create(:seller_profile_products_section, seller:, add_new_products: true)
      original = ActiveRecord::Base.connection.select_value("SELECT @@SESSION.innodb_lock_wait_timeout")
      # The section write keeps the session's own timeout, so shorten that rather than run the
      # server's 50s out: the point is which wait ran out, not how long it took.
      ActiveRecord::Base.connection.execute("SET SESSION innodb_lock_wait_timeout = 1")
      thread, release = hold_row(SellerProfileSection.where(id: section.id))

      expect { create(:product, user: seller) }.to raise_error(ActiveRecord::LockWaitTimeout)
      expect(Link.where(user_id: seller.id)).to be_empty
    ensure
      release_holder(thread, release)
      ActiveRecord::Base.connection.execute("SET SESSION innodb_lock_wait_timeout = #{original}") if original
    end
  end

  describe "the bound's blast radius" do
    let(:seller) { create(:user) }
    let!(:profile) { seller.seller_profile.tap(&:save!) }

    it "bounds the wait for the profile row only, leaving the section writes behind it at the server's default" do
      create(:seller_profile_products_section, seller:, add_new_products: true)
      previous = ActiveRecord::Base.connection.select_value("SELECT @@SESSION.innodb_lock_wait_timeout")
      statements = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
        statements << payload[:sql].to_s
      end

      begin
        create(:product, user: seller)
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      set_indexes = statements.each_index.select { |i| statements[i].start_with?("SET SESSION innodb_lock_wait_timeout") }
      lock_taken = statements.index { |sql| sql.include?("FOR UPDATE") }
      section_write = statements.index { |sql| sql.match?(/UPDATE .?seller_profile_sections/) }

      expect(set_indexes.size).to eq(2)
      expect(lock_taken).to be_present
      expect(section_write).to be_present
      # Before the lock is taken, so the wait it starts is the bounded one.
      expect(set_indexes.first).to be < lock_taken
      expect(statements[set_indexes.first]).to eq("SET SESSION innodb_lock_wait_timeout = #{Link::PROFILE_SECTIONS_LOCK_WAIT_TIMEOUT_SECONDS}")
      # Lifted before the section writes, which are not the wait this bound was chosen for.
      expect(set_indexes.last).to be < section_write
      expect(statements[set_indexes.last]).to eq("SET SESSION innodb_lock_wait_timeout = #{previous}")
    end

    it "does not list the product twice when a retry runs for a product that is already shown" do
      product = create(:product, user: seller)
      section = create(:seller_profile_products_section, seller:, shown_products: [product.id])

      AddProductToProfileSectionsJob.new.perform(product.id)

      expect(section.reload.shown_products).to eq([product.id])
    end

    it "restores the session's lock wait timeout, so the pooled connection hands it to no one else" do
      previous = ActiveRecord::Base.connection.select_value("SELECT @@SESSION.innodb_lock_wait_timeout")

      create(:product, user: seller)

      expect(ActiveRecord::Base.connection.select_value("SELECT @@SESSION.innodb_lock_wait_timeout")).to eq(previous)
    end
  end
end
