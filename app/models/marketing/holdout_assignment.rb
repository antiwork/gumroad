# frozen_string_literal: true

# A seller's frozen treatment/holdout coin for one marketing program (gp#5125).
#
# The row is written the first time a program reaches a seller and never changes afterwards: moving
# a seller between arms mid-test invalidates every readout taken after the move. One row per seller
# per program, so the Relaunch cohort does not disturb the auto-marketing allocation.
class Marketing::HoldoutAssignment < ApplicationRecord
  AUTO_MARKETING = "auto_marketing"
  RELAUNCH_V1 = "relaunch_v1"
  PROGRAMS = [AUTO_MARKETING, RELAUNCH_V1].freeze

  SALES_BUCKETS = %w[zero under_100 at_least_100].freeze
  SALES_THRESHOLD_CENTS = 100_00
  HOLDOUT_PERCENTAGE = 20

  # Relaunch is stratified by prior-GMV band crossed with dormancy band (plan section 4), so a $5k
  # lapsed seller and a $150 lapsed seller are each held out at 20% instead of the coin following
  # whichever segment happens to be larger.
  GMV_BANDS = %w[under_1k 1k_10k at_least_10k].freeze
  DORMANCY_BANDS = %w[prevention dormant_2_6m lapsed_6_12m lapsed_12m_plus].freeze
  ONE_THOUSAND_CENTS = 1_000_00
  TEN_THOUSAND_CENTS = 10_000_00
  # The plan's trigger lines: 60 days quiet is the prevention arm, 180 is dormant/lapsed, and a year
  # is the long-lapsed band the arm B sellers come from.
  DORMANT_AFTER = 60.days
  LAPSED_AFTER = 180.days
  LONG_LAPSED_AFTER = 365.days

  belongs_to :user

  validates :program, inclusion: { in: PROGRAMS }
  validates :prior_sales_bucket, inclusion: { in: SALES_BUCKETS }
  validates :gmv_band, inclusion: { in: GMV_BANDS }, allow_nil: true
  validates :dormancy_band, inclusion: { in: DORMANCY_BANDS }, allow_nil: true
  validates :marketing_holdout, inclusion: { in: [true, false] }
  validates :marketing_holdout_assigned_at, presence: true

  scope :for_program, ->(program) { where(program:) }

  # Freeze both the stratum and assignment before the seller can see treatment.
  def self.for_seller!(seller, program: AUTO_MARKETING)
    find_by(user_id: seller.id, program:) ||
      create_or_find_by!(user_id: seller.id, program:) do |assignment|
        assignment.prior_sales_bucket = sales_bucket_for(seller.gross_sales_cents_total_as_seller)
        assignment.marketing_holdout = bucket_for(seller.id, assignment.prior_sales_bucket, program:) < HOLDOUT_PERCENTAGE
        assignment.marketing_holdout_assigned_at = Time.current
      end
  end

  def self.sales_bucket_for(sales_cents)
    if sales_cents <= 0
      "zero"
    elsif sales_cents < SALES_THRESHOLD_CENTS
      "under_100"
    else
      "at_least_100"
    end
  end

  def self.gmv_band_for(prior_year_net_gmv_cents)
    cents = prior_year_net_gmv_cents.to_i
    if cents < ONE_THOUSAND_CENTS
      "under_1k"
    elsif cents < TEN_THOUSAND_CENTS
      "1k_10k"
    else
      "at_least_10k"
    end
  end

  def self.dormancy_band_for(state, last_sale_at, now: Time.current)
    return "prevention" if state == "at_risk"
    return if last_sale_at.nil?

    quiet_for = now - last_sale_at
    if quiet_for >= LONG_LAPSED_AFTER
      "lapsed_12m_plus"
    elsif quiet_for >= LAPSED_AFTER
      "lapsed_6_12m"
    elsif quiet_for >= DORMANT_AFTER
      "dormant_2_6m"
    else
      "prevention"
    end
  end

  # Versioned per program, so adding a program never reshuffles the sellers already frozen under
  # another one.
  def self.bucket_for(seller_id, prior_sales_bucket, program: AUTO_MARKETING)
    Digest::SHA256.hexdigest("#{program}:v1:#{prior_sales_bucket}:#{seller_id}").to_i(16) % 100
  end

  def self.relaunch_bucket_for(seller_id, gmv_band:, dormancy_band:)
    Digest::SHA256.hexdigest("#{RELAUNCH_V1}:v1:#{gmv_band}:#{dormancy_band}:#{seller_id}").to_i(16) % 100
  end

  # Whether the nightly pass has frozen a Relaunch coin for this seller at all: the cohort is the set
  # of sellers the pass reached, so this says "in the trial" without reading the arm.
  def self.relaunch_cohort?(seller)
    exists?(user_id: seller.id, program: RELAUNCH_V1)
  end

  # Treatment/holdout for a seller the Relaunch cohort has not reached reads as no assignment rather
  # than as treatment: the cohort is decided by SellerLifecycleDaily, and this only reports the coin.
  def self.relaunch_holdout?(seller)
    find_by(user_id: seller.id, program: RELAUNCH_V1)&.marketing_holdout == true
  end

  def readonly? = persisted?
end
