# frozen_string_literal: true

# Redirects the usernames sellers changed before username_redirects existed. The names come from the
# change history, which DeleteOldVersionsRecordsWorker trims, and from the store addresses Stripe still
# holds. Run it before anything refreshes those addresses (SyncStripeBusinessProfileUrlJob).
# Safe to run again: a name that is in use or already redirected is skipped.
#
#   Onetime::BackfillUsernameRedirects.process                  # lists the names, writes nothing
#   Onetime::BackfillUsernameRedirects.process(dry_run: false)
module Onetime
  class BackfillUsernameRedirects
    BATCH_SIZE = 1_000
    STRIPE_PAGE_SIZE = 100
    STORE_ADDRESS = %r{\A(?:https?://)?([a-z0-9-]*[a-z][a-z0-9-]*)\.#{Regexp.escape(URI("#{PROTOCOL}://#{ROOT_DOMAIN}").host)}(?:[:/?#]|\z)}i

    def self.process(dry_run: true, batch_size: BATCH_SIZE)
      new.process(dry_run:, batch_size:)
    end

    def process(dry_run: true, batch_size: BATCH_SIZE)
      counts = Hash.new(0)
      @kept_per_seller = Hash.new { |hash, seller_id| hash[seller_id] = UsernameRedirect.where(seller_id:).count }

      # Newest first, so a seller over the limit keeps the names they used last. Stripe's have no date and go last.
      former_usernames(batch_size).sort_by { |_username, rename| -rename[:version_id] }.each_slice(batch_size) do |renames|
        ReplicaLagWatcher.watch
        ApplicationRecord.connected_to(role: :writing) do
          renames.each do |username, rename|
            outcome = redirect(username, dry_run:, **rename)
            counts[outcome] += 1
            puts "[#{self.class.name}] username=#{username} seller=#{rename[:seller_id]} #{outcome}"
          end
        end
      end

      puts "[#{self.class.name}] done dry_run=#{dry_run} #{counts}"
      counts
    end

    private
      # Each name with the account that left it last.
      def former_usernames(batch_size)
        renames = {}
        User.in_batches(of: batch_size) do |sellers|
          ReplicaLagWatcher.watch
          PaperTrail::Version.where(item_type: "User", item_id: sellers.ids)
            .where("object_changes LIKE ?", "%\"username\"%")
            .pluck(:id, :item_id, :created_at, :object_changes).each do |version_id, seller_id, left_at, changes|
              username = PaperTrail.serializer.load(changes)["username"]&.first
              next if username.blank? || renames.dig(username, :version_id).to_i > version_id

              renames[username] = { version_id:, seller_id:, left_at: }
            end
        end
        each_username_in_stripe do |username, merchant_account|
          # The seller still had the name when the account was created.
          renames[username] ||= { version_id: 0, seller_id: merchant_account.user_id, left_at: merchant_account.created_at }
        end
        renames
      end

      def each_username_in_stripe
        Stripe::Account.list(limit: STRIPE_PAGE_SIZE).auto_paging_each.each_slice(STRIPE_PAGE_SIZE) do |stripe_accounts|
          subdomains = stripe_accounts.to_h do |stripe_account|
            [stripe_account.id, stripe_account.to_hash.dig(:business_profile, :url).to_s.strip[STORE_ADDRESS, 1]&.downcase]
          end.compact

          MerchantAccount.alive.charge_processor_alive.stripe.where(charge_processor_merchant_id: subdomains.keys)
            .includes(:user).order(id: :desc).each do |merchant_account|
              subdomain = subdomains[merchant_account.charge_processor_merchant_id]
              username = subdomain.tr("-", "_")
              # Sellers type the address of a Stripe Connect account themselves.
              next if merchant_account.is_a_stripe_connect_account? || !merchant_account.user&.alive?
              next if DENYLIST.include?(subdomain) || username == merchant_account.user.username

              yield username, merchant_account
            end
        end
      end

      def redirect(username, seller_id:, left_at:, dry_run:, **)
        return :reserved if DENYLIST.include?(username)
        return :in_use if User.exists?(username:)
        return :already_redirected if UsernameRedirect.exists?(username:)
        seller = User.find(seller_id)
        return :closed_account unless seller.alive?
        return :no_product_or_post unless UsernameRedirect.kept_for?(seller)
        return :over_limit if @kept_per_seller[seller_id] >= UsernameRedirect::MAX_PER_SELLER

        UsernameRedirect.create!(seller_id:, username:, updated_at: left_at) unless dry_run
        @kept_per_seller[seller_id] += 1
        :redirected
      end
  end
end
