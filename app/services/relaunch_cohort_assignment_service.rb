# frozen_string_literal: true

# Freezes the Relaunch v1 treatment/holdout coin for the sellers the nightly lifecycle pass just
# put in the cohort (gp#5125, plan section 4: 20% seller-level holdout, stratified by prior-GMV band
# x dormancy band, frozen at trigger).
#
# The coin is written on the trigger row rather than when a seller first opens Relaunch, so every
# seller the program reaches counts in the intent-to-treat denominator even if they never act. One
# row per seller per program, and an existing row is never rewritten: a seller who later moves
# between strata keeps the coin they were given.
class RelaunchCohortAssignmentService
  PROGRAM = Marketing::HoldoutAssignment::RELAUNCH_V1
  # active sellers are the prevention arm's own business, and never_sold sellers have nothing to
  # relaunch.
  COHORT_STATES = %w[at_risk dormant lapsed].freeze
  # A seller we cannot email is not in the trial: they would sit in an arm without ever meeting the
  # treatment. The nightly pass knows who is confirmed, unbanned and has an audience; the rest of the
  # send gate ($100 lifetime and a completed payout) is applied when the prompt is picked, and a
  # seller who fails that part stays counted, which is what intent-to-treat means.
  # They are assigned on the first night they pass the cheap gate instead.

  # Returns the number of sellers this pass newly assigned.
  def self.call(rows, now: Time.current)
    new(rows, now:).call
  end

  def initialize(rows, now:)
    @rows = rows
    @now = now
  end

  def call
    assignments = rows.filter_map { |row| assignment_for(row) }
    return 0 if assignments.empty?

    # Asked once per batch instead of once per seller, so the nightly pass writes only the sellers
    # that are new to the cohort and the ones already frozen cost nothing but this read.
    assigned = Marketing::HoldoutAssignment.where(program: PROGRAM, user_id: assignments.map { _1[:user_id] })
                                           .pluck(:user_id)
                                           .to_set
    fresh = assignments.reject { |assignment| assigned.include?(assignment[:user_id]) }
    return 0 if fresh.empty?

    # insert_all leaves a row the unique index already holds alone (MySQL: ON DUPLICATE KEY UPDATE
    # id = id), so a race with a concurrent pass never raises and never rewrites a frozen coin.
    Marketing::HoldoutAssignment.insert_all(fresh)
    fresh.size
  end

  private
    attr_reader :rows, :now

    def assignment_for(row)
      state = row.fetch(:state)
      return unless COHORT_STATES.include?(state)

      last_sale_at = row[:last_sale_at]
      return if last_sale_at.nil?
      return if row[:send_eligible] != true
      return unless row.fetch(:reachable_audience_count, 0).to_i.positive?

      prior_year_gmv = row.fetch(:net_gmv_365d_cents, 0).to_i
      gmv_band = Marketing::HoldoutAssignment.gmv_band_for(prior_year_gmv)
      dormancy_band = Marketing::HoldoutAssignment.dormancy_band_for(state, last_sale_at, now:)
      return if dormancy_band.nil?

      {
        user_id: row.fetch(:user_id),
        program: PROGRAM,
        # The prior_sales_bucket column is not null and carries the auto-marketing strata. Relaunch
        # keeps its own bands in the two columns above, and fills this one with the same
        # three-way split of prior-year GMV so a relaunch row still says what the seller was worth.
        prior_sales_bucket: Marketing::HoldoutAssignment.sales_bucket_for(prior_year_gmv),
        gmv_band:,
        dormancy_band:,
        marketing_holdout: Marketing::HoldoutAssignment.relaunch_bucket_for(
          row.fetch(:user_id), gmv_band:, dormancy_band:
        ) < Marketing::HoldoutAssignment::HOLDOUT_PERCENTAGE,
        marketing_holdout_assigned_at: now,
      }
    end
end
