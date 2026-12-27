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

    it "deletes the product inside the bound and queues the section cleanup the delete had to skip" do
      product = create(:product, user: seller)
      section = create(:seller_profile_products_section, seller:, shown_products: [product.id])
      allow(ErrorNotifier).to receive(:notify)
      thread, release = hold_row(SellerProfile.where(seller_id: seller.id))

      began = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      product.delete!
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - began

      expect(elapsed).to be < 10
      expect(product.reload).to be_deleted
      expect(section.reload.shown_products).to eq([product.id])
      expect(RemoveProductFromProfileSectionsJob).to have_enqueued_sidekiq_job(product.id)
      expect { RemoveProductFromProfileSectionsJob.new.perform(product.id) }.to raise_error(User::ProfileSectionsLockTimeout)

      release_holder(thread, release)
      thread = release = nil
      RemoveProductFromProfileSectionsJob.new.perform(product.id)

      expect(section.reload.shown_products).to be_empty
    ensure
      release_holder(thread, release)
    end

    it "uses the latest auto-add setting after acquiring the profile lock" do
      imported = create(:product, user: seller)
      section = create(:seller_profile_products_section, seller:, add_new_products: false)

      Link.transaction do
        expect(section.reload.add_new_products).to be false
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection { SellerProfileProductsSection.find(section.id).update!(add_new_products: true) }
        end.value
        imported.add_to_profile_sections!
      end

      expect(section.reload.shown_products).to eq([imported.id])
    end

    it "skips a section deleted after the import took its snapshot" do
      imported = create(:product, user: seller)
      section = create(:seller_profile_products_section, seller:, add_new_products: true)

      Link.transaction do
        expect(section.reload.add_new_products).to be true
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection { SellerProfileProductsSection.find(section.id).destroy! }
        end.value
        imported.add_to_profile_sections!
      end

      expect(SellerProfileProductsSection.exists?(section.id)).to be false
    end

    it "appends to the order saved after the import took its snapshot" do
      first, second, imported = create_list(:product, 3, user: seller)
      section = create(:seller_profile_products_section, seller:, add_new_products: true, shown_products: [first.id, second.id])

      Link.transaction do
        expect(section.reload.shown_products).to eq([first.id, second.id])
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            User.find(seller.id).with_locked_seller_profile do
              SellerProfileProductsSection.lock.find(section.id).update!(shown_products: [second.id, first.id])
            end
          end
        end.value
        imported.add_to_profile_sections!
      end

      expect(section.reload.shown_products).to eq([second.id, first.id, imported.id])
    end

    it "commits the product and retries the section add if a section is busy" do
      section = create(:seller_profile_products_section, seller:, add_new_products: true)
      allow(ErrorNotifier).to receive(:notify)
      thread, release = hold_row(SellerProfileSection.where(id: section.id))

      product = create(:product, user: seller)

      expect(product).to be_persisted
      expect(AddProductToProfileSectionsJob).to have_enqueued_sidekiq_job(product.id)
      release_holder(thread, release)
      thread = release = nil
      AddProductToProfileSectionsJob.new.perform(product.id)
      expect(section.reload.shown_products).to eq([product.id])
    ensure
      release_holder(thread, release)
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
