# frozen_string_literal: true

# The Creator Desk alarm (gp#5126): which of the top 1,000 sellers are going quiet.
# Reads seller_lifecycle_daily (gp#5125) and writes nothing.
#
# A seller is flagged on any of three signals:
#   gmv_drop       trailing-30-day net GMV is 30% or more below their trailing-90-day monthly average
#   no_new_product no product created in the last 180 days
#   audience_silent no installment published in the last 60 days (or ever)
# Membership churn is not in the lifecycle table yet, so it is not an alarm signal here.
class CreatorDeskAlarmService
  TOP_N = 1_000
  PRODUCT_AGE = 180.days
  SILENCE = 60.days

  Alarm = Struct.new(:user_id, :rank, :net_gmv_365d_cents, :signals, keyword_init: true)

  def self.call(now: Time.current)
    new(now: now).call
  end

  def initialize(now: Time.current)
    @now = now
  end

  # Alarms for the flagged sellers among the top TOP_N by trailing-365-day net GMV, best seller first.
  def call
    top = SellerLifecycleDaily.where(send_eligible: true).where.not(state: %w[never_sold lapsed])
                              .order(net_gmv_365d_cents: :desc, user_id: :asc).limit(TOP_N).to_a
    newest_product = Link.visible.where(user_id: top.map(&:user_id)).group(:user_id).maximum(:created_at)

    top.each_with_index.filter_map do |row, index|
      signals = signals_for(row, newest_product[row.user_id])
      next if signals.empty?

      Alarm.new(user_id: row.user_id, rank: index + 1, net_gmv_365d_cents: row.net_gmv_365d_cents, signals: signals)
    end
  end

  private
    attr_reader :now

    def signals_for(row, newest_product_at)
      signals = []
      signals << :gmv_drop if gmv_dropped?(row)
      signals << :no_new_product if newest_product_at.nil? || newest_product_at < now - PRODUCT_AGE
      signals << :audience_silent if row.last_installment_sent_at.nil? || row.last_installment_sent_at < now - SILENCE
      signals
    end

    # Integer cross-multiplication, so "exactly 30% down" is exact instead of a float rounding call:
    # net_30 <= net_90 / 3 * 0.7 is net_30 * 30 <= net_90 * 7.
    def gmv_dropped?(row)
      row.net_gmv_90d_cents.positive? && row.net_gmv_30d_cents * 30 <= row.net_gmv_90d_cents * 7
    end
end
