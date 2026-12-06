# frozen_string_literal: true

# One-off win-back email for gp#5381. The 5% + $0.50 high-volume rate is now automatic, and Sahil
# asked that we tell every seller who once cleared $20,000 in a calendar month and no longer sells
# here, to try to bring them back.
#
# Two steps, both run by hand from the console:
#
#   ids = Onetime::EmailPastHighVolumeSellers.candidate_seller_ids(from: Date.new(2011, 4, 1))
#   Onetime::EmailPastHighVolumeSellers.process(seller_ids: ids)                       # dry run, counts only
#   Onetime::EmailPastHighVolumeSellers.process(seller_ids: ids, cc: [...], dry_run: false)
#
# The scan is one grouped query per calendar month so no single query covers years of purchases, and
# it can be run in pieces (`from:`/`to:`) and the ids joined. `process` is safe to re-run: a seller is
# emailed once, however many times their id is passed.
module Onetime
  class EmailPastHighVolumeSellers
    INACTIVE_DAYS = 90
    EMAILED_KEY = "onetime:high_volume_fee_reactivation:emailed_seller_ids"

    def self.candidate_seller_ids(from:, to: Date.current)
      ids = Set.new
      month = from.beginning_of_month
      while month <= to
        ReplicaLagWatcher.watch
        ids.merge(
          Purchase.paid
            .where(created_at: month.beginning_of_month.beginning_of_day..month.end_of_month.end_of_day)
            .group(:seller_id)
            .having("SUM(purchases.price_cents) >= ?", User::HIGH_VOLUME_FEE_THRESHOLD_CENTS)
            .pluck(:seller_id)
        )
        month = month.next_month
      end
      ids.to_a.sort
    end

    def self.process(seller_ids:, cc: [], dry_run: true, inactive_days: INACTIVE_DAYS)
      new(cc:, dry_run:, inactive_days:).process(seller_ids)
    end

    def initialize(cc:, dry_run:, inactive_days:)
      @cc = Array(cc)
      @dry_run = dry_run
      @inactive_days = inactive_days
    end

    def process(seller_ids)
      counts = Hash.new(0)
      User.where(id: seller_ids).find_each do |seller|
        counts[outcome_for(seller)] += 1
      end
      puts "#{@dry_run ? "DRY RUN " : ""}#{counts.sort.map { |outcome, count| "#{outcome}=#{count}" }.join(" ")}"
      counts
    end

    private
      def outcome_for(seller)
        return :skipped_account_not_active unless seller.account_active?
        return :skipped_no_usable_email unless EmailFormatValidator.valid?(seller.form_email)
        return :skipped_still_selling if selling_recently?(seller)
        return :skipped_already_emailed if $redis.sismember(EMAILED_KEY, seller.id)
        return :would_email if @dry_run
        # SADD is the claim: only the caller that adds the id sends, so two runs cannot both email.
        return :skipped_already_emailed unless $redis.sadd?(EMAILED_KEY, seller.id)

        begin
          ContactingCreatorMailer.high_volume_fee_reactivation(seller.id, @cc).deliver_later(queue: "low")
        rescue => e
          $redis.srem(EMAILED_KEY, seller.id)
          ErrorNotifier.notify(e, user_id: seller.id)
          return :failed_to_queue
        end
        :emailed
      end

      def selling_recently?(seller)
        seller.sales.paid.where("purchases.created_at >= ?", @inactive_days.days.ago).exists?
      end
  end
end
