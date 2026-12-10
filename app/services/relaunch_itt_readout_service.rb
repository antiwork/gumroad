# frozen_string_literal: true

# Intent-to-treat read-out for the Relaunch v1 holdout (gp#5125, gp#5668).
#
# The arms are the Marketing::HoldoutAssignment rows for `relaunch_v1`, written by
# RelaunchCohortAssignmentService when the nightly lifecycle pass first reaches a seller and never
# rewritten. Every assigned seller is in the denominator whether or not they ever open the Relaunch
# flow or send anything — that is what intent-to-treat means, and it is why this reads the coin
# rather than the sends.
#
# Each horizon is measured from the seller's OWN assignment, not from a calendar date: the coin is
# frozen seller by seller, so every assignment gets a full window of its own. A horizon counts the
# sellers whose own window has closed and says how many are still short of it. Waiting for the newest
# assignment instead would hold every read off forever: the nightly pass keeps enrolling sellers, so
# the newest assignment is always recent, and a read that never lands reports nothing.
#
# Net GMV is price_cents - fee_cents on purchases that still count as money earned
# (Purchase.counts_towards_volume drops fully refunded and charged-back sales), the same definition
# SellerLifecycleDailyRefreshService writes into seller_lifecycle_daily, so a seller's number here
# agrees with the table the cohort was built from. Per-seller totals are winsorised at the pooled p99
# of the sellers who earned something in the same window, so one very large seller cannot decide the
# read.
class RelaunchIttReadoutService
  PROGRAM = Marketing::HoldoutAssignment::RELAUNCH_V1
  HORIZONS = [30, 90, 180].freeze
  # The pull-forward check (plan section 4): if the holdout catches up inside this window, the
  # 30-day gap was full-price sales pulled into the discount, not new money.
  PULL_FORWARD_DAYS = (31..120)
  # One very large seller must not decide the read: a per-seller total is capped at the pooled p99 of
  # the sellers being compared, so the cap is never arm-specific.
  WINSOR_PERCENTILE = 0.99
  # A stratum is printed only when both arms hold this many sellers: a mean over three people is noise.
  MIN_STRATUM_N = 20
  # Statement budget: a grouped read is bounded by the rows of one batch (gp#5447), and the composite
  # (seller_id, purchase_state, created_at) index keeps a 200-seller IN-list a range read instead of a
  # row-by-row filter over a year of purchases.
  BATCH_SIZE = 200
  GMV_INDEX = "index_purchases_on_seller_id_and_purchase_state_and_created_at"
  NET_GMV = "price_cents - fee_cents"
  # Plan section 6, day 60: intent-to-treat lift per seller per month, treatment minus holdout.
  ARM_THRESHOLDS = { arm_b: 60_00, arm_d: 40_00 }.freeze
  # Arm B is the high-value lapsed arm, arm D the prevention arm: named in the plan, not derived here.
  ARM_NAMES = { arm_b: "Arm B (lapsed 12m+, 1k+)", arm_d: "Arm D (prevention)" }.freeze

  # treatment_live_from: when the Relaunch flow became reachable by the cohort. The days before it
  # dilute every window that contains them, so the read says how many it holds instead of leaving the
  # reader to read a pre-launch gap as lift.
  def initialize(now: Time.current, treatment_live_from: nil)
    @now = now
    @treatment_live_from = treatment_live_from
  end

  def to_h
    return empty_readout if assignments.empty?

    {
      program: PROGRAM,
      as_of: now.utc.iso8601,
      assigned: assignments.size,
      arms: { treatment: treatment_ids.size, holdout: holdout_ids.size },
      cohort_from: earliest_assigned_at&.utc&.iso8601,
      cohort_to: latest_assigned_at&.utc&.iso8601,
      horizons: HORIZONS.index_with { |days| horizon_read(days) },
      pull_forward: pull_forward_read,
    }
  end

  def to_text
    return "Relaunch v1: no seller is assigned to the holdout yet, so there is no read." if assignments.empty?

    data = to_h
    lines = [header(data)]
    readable = data[:horizons].select { |_days, read| read[:readable] }
    young = data[:horizons].reject { |_days, read| read[:readable] }
    if readable.empty?
      lines << not_yet_line(young)
      lines << exposure_line
      return lines.compact.join("\n")
    end

    readable.each { |days, read| lines << horizon_line(days, read) }
    readable.each { |days, read| lines.concat(stratum_lines(days, read)) }
    omitted = readable.values.last[:unprinted_strata]
    lines << "  #{omitted} strata not printed: fewer than #{MIN_STRATUM_N} sellers in an arm." if omitted.positive?
    lines.concat(gate_lines(readable))
    lines << pull_forward_line(data[:pull_forward]) if data[:pull_forward][:readable]
    lines << exposure_line
    lines.compact.join("\n")
  end

  private
    attr_reader :now, :treatment_live_from

    def empty_readout
      { program: PROGRAM, as_of: now.utc.iso8601, assigned: 0, arms: { treatment: 0, holdout: 0 },
        cohort_from: nil, cohort_to: nil,
        horizons: HORIZONS.index_with { |days| { readable: false, days: } },
        pull_forward: { readable: false } }
    end

    def assignments
      @_assignments ||= Marketing::HoldoutAssignment.where(program: PROGRAM)
                                                    .pluck(:user_id, :marketing_holdout, :gmv_band,
                                                           :dormancy_band, :marketing_holdout_assigned_at)
                                                    .map do |user_id, holdout, gmv_band, dormancy_band, assigned_at|
        { user_id:, holdout:, gmv_band:, dormancy_band:, assigned_at: }
      end
    end

    def by_id = @_by_id ||= assignments.index_by { |row| row[:user_id] }
    def treatment_ids = @_treatment_ids ||= assignments.filter_map { |row| row[:user_id] unless row[:holdout] }
    def holdout_ids = @_holdout_ids ||= assignments.filter_map { |row| row[:user_id] if row[:holdout] }
    def earliest_assigned_at = @_earliest_assigned_at ||= assignments.filter_map { |row| row[:assigned_at] }.min
    def latest_assigned_at = @_latest_assigned_at ||= assignments.filter_map { |row| row[:assigned_at] }.max

    # One grouped read per batch over the whole span any seller could have, then each seller's
    # purchases are bucketed against their own assignment in Ruby.
    def purchases_by_seller
      @_purchases_by_seller ||= begin
        rows = Hash.new { |hash, key| hash[key] = [] }
        assignments.map { |row| row[:user_id] }.each_slice(BATCH_SIZE) do |ids|
          Purchase.counts_towards_volume
                  .from("purchases FORCE INDEX (#{GMV_INDEX})")
                  .where(seller_id: ids)
                  .where("purchases.created_at >= ? AND purchases.created_at < ?", earliest_assigned_at, now)
                  .pluck(:seller_id, :created_at, Arel.sql(NET_GMV))
                  .each { |seller_id, created_at, net_cents| rows[seller_id] << [created_at, net_cents.to_i] }
        end
        rows
      end
    end

    # Net GMV per assigned seller over the seller's own days [from, to) after assignment. A seller with
    # no purchase in the window is a zero in the denominator: that is the read.
    def per_seller_net_cents(ids, from:, to:)
      ids.map do |id|
        assigned_at = by_id.fetch(id)[:assigned_at]
        from_at = assigned_at + from.days
        to_at = assigned_at + to.days
        purchases_by_seller[id].sum do |created_at, net_cents|
          created_at >= from_at && created_at < to_at ? net_cents : 0
        end
      end
    end

    # The sellers whose own window has closed. The rest keep counting nothing yet: a seller assigned
    # last night has not had 30 days, and neither does the night after that, so a read that waits for
    # the newest assignment waits forever while the nightly pass keeps enrolling.
    def matured_rows(days)
      @_matured ||= {}
      @_matured[days] ||= assignments.select { |row| row[:assigned_at] + days.days <= now }
    end

    def matured_ids(rows) = [rows.filter_map { |row| row[:user_id] unless row[:holdout] },
                             rows.filter_map { |row| row[:user_id] if row[:holdout] }]

    # When the earliest assignment in an arm that is still short of the horizon will have had it.
    def lands_on(days)
      pending = assignments.reject { |row| row[:assigned_at] + days.days <= now }
      return nil if pending.empty?

      (pending.map { |row| row[:assigned_at] }.min + days.days).utc.to_date.iso8601
    end

    def horizon_read(days)
      matured = matured_rows(days)
      treated, held = matured_ids(matured)
      if treated.empty? || held.empty?
        return { readable: false, days:,
                 days_elapsed: ((now - earliest_assigned_at) / 1.day).floor,
                 waits_on: assignments.size - matured.size,
                 lands_on: lands_on(days) }
      end

      { readable: true, days:, matured: matured.size, waiting: assignments.size - matured.size,
        overall: arm_read(treated, held, from: 0, to: days),
        strata: strata_reads(matured, from: 0, to: days),
        unprinted_strata: unprinted_strata(matured) }
    end

    def strata_reads(rows, from:, to:)
      rows.group_by { |row| [row[:gmv_band], row[:dormancy_band]] }
          .filter_map do |(gmv_band, dormancy_band), group|
        treated, held = matured_ids(group)
        next if treated.size < MIN_STRATUM_N || held.size < MIN_STRATUM_N

        { gmv_band:, dormancy_band:, read: arm_read(treated, held, from:, to:) }
      end
                 .sort_by do |stratum|
        [Marketing::HoldoutAssignment::GMV_BANDS.index(stratum[:gmv_band]) || 9,
         Marketing::HoldoutAssignment::DORMANCY_BANDS.index(stratum[:dormancy_band]) || 9]
      end
    end

    def arm_read(treated, held, from:, to:)
      raw_treatment = per_seller_net_cents(treated, from:, to:)
      raw_holdout = per_seller_net_cents(held, from:, to:)
      # The cap is read off the sellers who earned something. Pooling the zeros in with them puts the
      # p99 below the smallest real sale as soon as fewer than one seller in a hundred sells, which is
      # the normal case in a lapsed window: the cap lands on 0 and every arm reads $0.00, sold counts
      # included. No earner means no cap to apply.
      cap = winsor_cap_cents((raw_treatment + raw_holdout).select(&:positive?))
      t = cap.zero? ? raw_treatment : raw_treatment.map { |cents| [cents, cap].min }
      h = cap.zero? ? raw_holdout : raw_holdout.map { |cents| [cents, cap].min }
      treatment_mean = mean(t)
      holdout_mean = mean(h)
      { treatment_n: t.size, holdout_n: h.size,
        treatment_per_seller_cents: treatment_mean.round,
        holdout_per_seller_cents: holdout_mean.round,
        # Per-seller means, not the ratio of two arm totals: the arms differ ~4:1 in size, so a ratio
        # of totals only restates the allocation.
        lift_per_seller_cents: (treatment_mean - holdout_mean).round,
        lift_percent: holdout_mean.positive? ? (100.0 * (treatment_mean / holdout_mean - 1)).round(1) : nil,
        p_value: welch_p(t, h)&.round(3),
        winsorised_at_cents: cap,
        # Counted on the raw totals: a capped seller still sold, and the cap must not turn a sale into
        # a zero in the sold line.
        treatment_sold: raw_treatment.count(&:positive?), holdout_sold: raw_holdout.count(&:positive?) }
    end

    def pull_forward_read
      to = PULL_FORWARD_DAYS.last
      matured = matured_rows(to)
      treated, held = matured_ids(matured)
      if treated.empty? || held.empty?
        return { readable: false, waiting: assignments.size - matured.size,
                 waits_until: pull_forward_waits_until(to) }
      end

      { readable: true, window: "#{PULL_FORWARD_DAYS.first}-#{to}",
        matured: matured.size, waiting: assignments.size - matured.size,
        overall: arm_read(treated, held, from: PULL_FORWARD_DAYS.first, to:) }
    end

    # The day both arms first hold a seller who has had the window: the check is a gap between them,
    # and one arm alone cannot show one.
    def pull_forward_waits_until(to)
      first_assigned = { false => nil, true => nil }
      assignments.each do |row|
        key = row[:holdout]
        first_assigned[key] = [first_assigned[key], row[:assigned_at]].compact.min
      end
      lands = first_assigned.values.compact.map { |assigned_at| assigned_at + to.days }.max
      lands&.utc&.to_date&.iso8601
    end

    # Nearest rank, no interpolation: the cap is a number one assigned seller actually earned. Under a
    # few hundred values the p99 is the maximum, which leaves the read alone.
    def winsor_cap_cents(values)
      return 0 if values.empty?

      sorted = values.sort
      sorted[(WINSOR_PERCENTILE * sorted.size).ceil.clamp(1, sorted.size) - 1]
    end

    def mean(values) = values.empty? ? 0.0 : values.sum.to_f / values.size

    def variance(values)
      return 0.0 if values.size < 2

      average = mean(values)
      values.sum { |value| (value - average)**2 } / (values.size - 1)
    end

    # Welch's t-test read against the normal: both arms hold hundreds of sellers once a horizon closes,
    # so the t and normal quantiles differ below the precision printed here. Nil when the arms hold no
    # spread to test with.
    def welch_p(a, b)
      return nil if a.size < 2 || b.size < 2

      standard_error = Math.sqrt(variance(a) / a.size + variance(b) / b.size)
      return nil if standard_error.zero?

      z = (mean(a) - mean(b)).abs / standard_error
      2 * (1 - 0.5 * (1 + Math.erf(z / Math.sqrt(2))))
    end

    def header(data)
      "#{PROGRAM} intent-to-treat net GMV per assigned seller: #{number(data[:assigned])} assigned " \
        "(#{number(data[:arms][:treatment])} treatment / #{number(data[:arms][:holdout])} holdout), " \
        "frozen #{data[:cohort_from]} to #{data[:cohort_to]}, read #{data[:as_of]}."
    end

    def horizon_line(days, read)
      overall = read[:overall]
      line = "#{days}d: #{money(overall[:treatment_per_seller_cents])} per assigned seller in treatment " \
             "vs #{money(overall[:holdout_per_seller_cents])} in holdout"
      if overall[:lift_percent]
        line += " (#{signed_money(overall[:lift_per_seller_cents])}, #{format('%+.1f', overall[:lift_percent])}%)"
      end
      line += ", p=#{format('%.2f', overall[:p_value])}" if overall[:p_value]
      line = "#{line}; #{number(overall[:treatment_sold])} of #{number(overall[:treatment_n])} treatment sellers " \
             "sold vs #{number(overall[:holdout_sold])} of #{number(overall[:holdout_n])} holdout, winsorised at " \
             "#{money(overall[:winsorised_at_cents])}."
      # A read over part of the coin says so: the sellers still inside their window are not a zero in it.
      if read[:waiting].positive?
        line += " #{number(read[:waiting])} of #{number(assignments.size)} assigned sellers have not reached " \
                "#{days} days and are not in this read."
      end
      line
    end

    # A window too young for any horizon is one line, not a block of empty cells.
    def not_yet_line(young)
      first = young.values.select { |read| read[:lands_on] }.min_by { |read| read[:lands_on] }
      return "#{number(assignments.size)} assigned sellers are short of 30 days." if first.nil?

      "#{number(first[:waits_on])} of #{number(assignments.size)} assigned sellers have not reached 30 " \
        "days yet; the first read with data lands #{first[:lands_on]}, #{first[:days_elapsed]} days in for " \
        "the oldest assignment."
    end

    def stratum_lines(days, read)
      read[:strata].map do |stratum|
        overall = stratum[:read]
        "  #{days}d #{stratum[:gmv_band]} x #{stratum[:dormancy_band]}: " \
          "#{money(overall[:treatment_per_seller_cents])} vs #{money(overall[:holdout_per_seller_cents])} " \
          "(n=#{number(overall[:treatment_n])}/#{number(overall[:holdout_n])})"
      end
    end

    # Strata that exist in the coin but print nowhere: the same number at every horizon, so it is said once.
    def unprinted_strata(rows)
      rows.group_by { |row| [row[:gmv_band], row[:dormancy_band]] }.count do |_stratum, group|
        treated, held = matured_ids(group)
        treated.size < MIN_STRATUM_N || held.size < MIN_STRATUM_N
      end
    end

    # The plan's day-60 bar, once the longest readable window can answer it: arm B is the high-value
    # lapsed sellers and arm D the prevention arm, each with its own threshold.
    def gate_lines(readable)
      return [] if readable.empty?

      days, = readable.max_by { |horizon, _read| horizon }
      matured = matured_rows(days)
      ARM_THRESHOLDS.filter_map do |arm, threshold|
        treated, held = arm_ids(matured, arm)
        # The floor the strata use: a gate read over a handful of sellers is not a gate result.
        next if treated.size < MIN_STRATUM_N || held.size < MIN_STRATUM_N

        overall = arm_read(treated, held, from: 0, to: days)
        next unless overall[:lift_percent]

        per_month = (overall[:lift_per_seller_cents] * 30.0 / days).round
        "  #{ARM_NAMES[arm]} (#{number(overall[:treatment_n])}/#{number(overall[:holdout_n])}): " \
          "#{per_month >= threshold ? 'meets' : 'under'} its #{money(threshold)}/seller/month gate " \
          "(#{signed_money(per_month)}/seller/month at #{days}d)."
      end
    end

    def arm_ids(rows, arm)
      rows = rows.select do |row|
        case arm
        when :arm_b
          row[:dormancy_band] == "lapsed_12m_plus" && %w[1k_10k at_least_10k].include?(row[:gmv_band])
        when :arm_d
          row[:dormancy_band] == "prevention"
        end
      end
      [rows.filter_map { |row| row[:user_id] unless row[:holdout] },
       rows.filter_map { |row| row[:user_id] if row[:holdout] }]
    end

    def pull_forward_line(read)
      overall = read[:overall]
      line = "Pull-forward check, days #{read[:window]}: #{money(overall[:treatment_per_seller_cents])} per " \
             "assigned seller in treatment vs #{money(overall[:holdout_per_seller_cents])} in holdout"
      line += " (#{format('%+.1f', overall[:lift_percent])}%)" if overall[:lift_percent]
      "#{line}; if the holdout catches up here, the 30-day gap was pulled forward, not new money."
    end

    def exposure_line
      return nil if treatment_live_from.nil?

      # A seller's window only carries the program from the day the flow went live: what came before it
      # is pre-launch, and a window that holds those days reads lower than the program can. Each
      # assignment has its own window, so this is the mean over the sellers in the 30-day read.
      matured = matured_rows(HORIZONS.min)
      return nil if matured.empty?

      days = matured.sum do |row|
        assigned_at = row[:assigned_at]
        window_end = assigned_at + HORIZONS.min.days
        live_from = [treatment_live_from, assigned_at].max
        [(([now, window_end].min - live_from) / 1.day), 0].max
      end / matured.size
      "#{days.round(1)} of the first #{HORIZONS.min} days after each assignment came after the Relaunch " \
        "flow went live, averaged over the #{number(matured.size)} sellers in the #{HORIZONS.min}-day read; " \
        "the rest are pre-launch and are not lift."
    end

    def number(value) = ActiveSupport::NumberHelper.number_to_delimited(value.to_i)
    def money(cents) = "$#{dollars(cents)}"
    def signed_money(cents) = "#{cents.negative? ? '-' : '+'}$#{dollars(cents.abs)}"
    # number_to_delimited takes a delimiter, not a precision: cents -> a dollars string with two places.
    def dollars(cents) = format("%.2f", cents.to_f / 100).then { |text| ActiveSupport::NumberHelper.number_to_delimited(text) }
end
