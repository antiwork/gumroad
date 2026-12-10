# frozen_string_literal: true

require "spec_helper"

describe RelaunchIttReadoutService do
  let(:assigned_at) { Time.zone.parse("2026-12-09 04:10:00") }
  let(:now) { assigned_at + 200.days }

  # An assigned seller with the bands the nightly cohort writes, and the coin the caller wants.
  def assign!(holdout:, gmv_band: "1k_10k", dormancy_band: "lapsed_12m_plus", at: assigned_at)
    seller = create(:user)
    create(:marketing_holdout_assignment, user: seller,
                                          program: Marketing::HoldoutAssignment::RELAUNCH_V1,
                                          marketing_holdout: holdout,
                                          gmv_band:,
                                          dormancy_band:,
                                          marketing_holdout_assigned_at: at)
    seller
  end

  # A successful sale of `price_cents` `days_after` the seller's assignment. The factory computes the
  # fee, so the service's net agrees with what the seller really earned.
  def sell!(seller, price_cents:, days_after:)
    link = create(:product, user: seller, price_cents:)
    purchase = create(:purchase, link:)
    purchase.update_columns(created_at: assigned_at + days_after.days)
    purchase
  end

  def net_of(purchase) = purchase.price_cents - purchase.fee_cents

  def read(**kwargs) = described_class.new(now:, **kwargs)

  # The purchase factory needs a live Stripe merchant account to charge through; the lifecycle spec
  # creates the same global one, so a test database left without it fails the same way here.
  before do
    MerchantAccount.find_or_create_by!(
      user_id: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id
    ) { _1.charge_processor_alive_at = Time.current }
  end

  describe "the intent-to-treat denominator" do
    it "counts a seller who never sold again as a zero rather than dropping them from the arm" do
      treated = assign!(holdout: false)
      assign!(holdout: true)
      treated_sale = sell!(treated, price_cents: 5_000, days_after: 10)

      overall = read.to_h[:horizons][30][:overall]

      expect(overall[:treatment_n]).to eq(1)
      expect(overall[:holdout_n]).to eq(1)
      expect(overall[:treatment_per_seller_cents]).to eq(net_of(treated_sale))
      expect(overall[:holdout_per_seller_cents]).to eq(0)
    end

    it "measures each seller from their own assignment, not from one calendar date" do
      early = assign!(holdout: false)
      late_at = assigned_at + 20.days
      late = assign!(holdout: false, at: late_at)
      assign!(holdout: true)
      early_sale = sell!(early, price_cents: 9_000, days_after: 25)
      # 25 days after the EARLY assignment, but 35 after this seller's own: outside its 30-day window.
      late_purchase = create(:purchase, link: create(:product, user: late, price_cents: 9_000))
      late_purchase.update_columns(created_at: late_at + 35.days)

      horizons = read.to_h[:horizons]

      # Both sellers count in the 30-day denominator, and only the early sale is inside either window.
      expect(horizons[30][:overall][:treatment_n]).to eq(2)
      expect(horizons[30][:overall][:treatment_per_seller_cents]).to be_within(1).of(net_of(early_sale) / 2.0)
      expect(horizons[30][:overall][:treatment_sold]).to eq(1)
    end

    it "leaves a fully refunded sale out of net GMV" do
      seller = assign!(holdout: false)
      assign!(holdout: true)
      keep = sell!(seller, price_cents: 4_000, days_after: 5)
      refunded = sell!(seller, price_cents: 4_000, days_after: 6)
      refunded.update_columns(stripe_refunded: true)

      expect(read.to_h[:horizons][30][:overall][:treatment_per_seller_cents]).to eq(net_of(keep))
    end

    # The nightly lifecycle pass enrolls new sellers every night, so the newest assignment is always
    # recent. A read that waited for it would never land, which is what this pins.
    it "reads the sellers whose own window has closed and says how many are still short of it" do
      assign!(holdout: false)
      assign!(holdout: true)
      assign!(holdout: false, at: assigned_at + 4.days)

      horizons = described_class.new(now: assigned_at + 31.days).to_h[:horizons]

      expect(horizons[30][:readable]).to eq(true)
      expect(horizons[30][:matured]).to eq(2)
      expect(horizons[30][:waiting]).to eq(1)
      expect(horizons[30][:overall][:treatment_n]).to eq(1)
      expect(horizons[30][:overall][:holdout_n]).to eq(1)
      expect(described_class.new(now: assigned_at + 31.days).to_text).to include(
        "1 of 3 assigned sellers have not reached 30 days and are not in this read"
      )
    end

    it "keeps reading while a seller enrolled last night is still short of the horizon" do
      treated = Array.new(described_class::MIN_STRATUM_N) { assign!(holdout: false) }
      Array.new(described_class::MIN_STRATUM_N) { assign!(holdout: true) }
      treated.each { |seller| sell!(seller, price_cents: 2_000, days_after: 5) }
      assign!(holdout: true, at: now - 1.day)

      overall = read.to_h[:horizons][30]

      expect(overall[:readable]).to eq(true)
      expect(overall[:overall][:treatment_n]).to eq(described_class::MIN_STRATUM_N)
      expect(overall[:overall][:holdout_n]).to eq(described_class::MIN_STRATUM_N)
      expect(overall[:overall][:treatment_sold]).to eq(described_class::MIN_STRATUM_N)
      expect(overall[:waiting]).to eq(1)
    end
  end

  describe "a window that is too young" do
    let(:now) { assigned_at + 5.days }

    it "prints one line, not a metric block with empty cells" do
      assign!(holdout: false)
      assign!(holdout: true)

      text = read.to_text

      expect(text.lines.size).to eq(2)
      expect(text).to include("have not reached 30 days yet")
      expect(text).to include((assigned_at + 30.days).to_date.iso8601)
      expect(text).not_to include("per assigned seller in treatment vs")
    end
  end

  describe "the arms" do
    it "reports the split and the cohort span" do
      assign!(holdout: false)
      assign!(holdout: true)

      data = read.to_h

      expect(data[:assigned]).to eq(2)
      expect(data[:arms]).to eq(treatment: 1, holdout: 1)
      expect(data[:cohort_from]).to eq(assigned_at.utc.iso8601)
    end

    it "says there is no read when nothing is assigned yet" do
      expect(described_class.new(now:).to_text).to include("no seller is assigned to the holdout yet")
    end

    it "winsorises a single very large seller at the pooled p99 so they cannot decide the read" do
      treated = Array.new(99) { assign!(holdout: false) }
      holdout = Array.new(25) { assign!(holdout: true) }
      treated.each { |seller| sell!(seller, price_cents: 1_000, days_after: 5) }
      holdout.each { |seller| sell!(seller, price_cents: 1_000, days_after: 5) }
      whale = assign!(holdout: false)
      whale_sale = sell!(whale, price_cents: 400_000, days_after: 5)

      overall = read.to_h[:horizons][30][:overall]

      expect(overall[:winsorised_at_cents]).to be < net_of(whale_sale)
      expect(overall[:treatment_per_seller_cents]).to be < (net_of(whale_sale) / 100.0)
    end

    # A lapsed window is mostly zeros: fewer than one seller in a hundred sells. A cap read over the
    # zeros lands on 0 and wipes out every sale in both arms, so the cap is read off the earners.
    it "keeps the money when almost no seller in the window sold" do
      treated = Array.new(200) { assign!(holdout: false) }
      Array.new(50) { assign!(holdout: true) }
      first = sell!(treated.first, price_cents: 3_000, days_after: 5)

      overall = read.to_h[:horizons][30][:overall]

      expect(overall[:winsorised_at_cents]).to eq(net_of(first))
      expect(overall[:treatment_per_seller_cents]).to be_positive
      expect(overall[:treatment_sold]).to eq(1)
      expect(overall[:holdout_sold]).to eq(0)
    end

    it "calls the read off a sale even when the cap trims the seller" do
      Array.new(99) { assign!(holdout: false) }.each { |seller| sell!(seller, price_cents: 1_000, days_after: 5) }
      Array.new(25) { assign!(holdout: true) }.each { |seller| sell!(seller, price_cents: 1_000, days_after: 5) }
      whale = assign!(holdout: false)
      whale_sale = sell!(whale, price_cents: 400_000, days_after: 5)

      overall = read.to_h[:horizons][30][:overall]

      # The cap trims the whale's dollars but must not hide that they sold.
      expect(overall[:winsorised_at_cents]).to be < net_of(whale_sale)
      expect(overall[:treatment_sold]).to eq(100)
    end
  end

  describe "the pull-forward check" do
    it "needs a seller in each arm to reach 120 days" do
      # Only treatment has matured at 120 days: a pull-forward gap needs both arms.
      assign!(holdout: false)
      assign!(holdout: true, at: assigned_at + 30.days)

      pull_forward = described_class.new(now: assigned_at + 120.days).to_h[:pull_forward]

      expect(pull_forward[:readable]).to eq(false)
      expect(pull_forward[:waiting]).to eq(1)
      expect(pull_forward[:waits_until]).to eq((assigned_at + 150.days).to_date.iso8601)
      # Once the holdout seller has had their 120 days, the check reads.
      expect(read.to_h[:pull_forward][:readable]).to eq(true)
    end

    it "reads days 31 to 120 once they have passed" do
      assign!(holdout: false)
      assign!(holdout: true)

      pull_forward = read.to_h[:pull_forward]

      expect(pull_forward[:readable]).to eq(true)
      expect(pull_forward[:window]).to eq("31-120")
    end
  end

  describe "strata" do
    it "prints a stratum only when both arms hold at least #{described_class::MIN_STRATUM_N} sellers" do
      Array.new(3) { assign!(holdout: false, dormancy_band: "dormant_2_6m", gmv_band: "under_1k") }
      Array.new(3) { assign!(holdout: true, dormancy_band: "dormant_2_6m", gmv_band: "under_1k") }
      Array.new(described_class::MIN_STRATUM_N) { assign!(holdout: false) }
      Array.new(described_class::MIN_STRATUM_N) { assign!(holdout: true) }

      strata_read = read.to_h[:horizons][30]

      expect(strata_read[:strata].map { |stratum| stratum[:dormancy_band] }).to eq(["lapsed_12m_plus"])
      expect(strata_read[:strata].first[:read][:treatment_n]).to eq(described_class::MIN_STRATUM_N)
      expect(strata_read[:strata].first[:read][:holdout_n]).to eq(described_class::MIN_STRATUM_N)
      expect(described_class.new(now:).to_text).to include("1 strata not printed")
    end
  end

  describe "the arm gates" do
    it "says nothing about a gate until both arms hold #{described_class::MIN_STRATUM_N} sellers" do
      Array.new(3) { assign!(holdout: false, dormancy_band: "prevention", gmv_band: "under_1k") }
      Array.new(3) { assign!(holdout: true, dormancy_band: "prevention", gmv_band: "under_1k") }

      expect(read.to_text).not_to include("/seller/month gate")
    end

    it "reads the gate over the longest readable window once both arms are that large" do
      treated = Array.new(described_class::MIN_STRATUM_N) { assign!(holdout: false, dormancy_band: "prevention", gmv_band: "under_1k") }
      held = Array.new(described_class::MIN_STRATUM_N) { assign!(holdout: true, dormancy_band: "prevention", gmv_band: "under_1k") }
      treated.each { |seller| sell!(seller, price_cents: 10_000, days_after: 5) }
      held.each { |seller| sell!(seller, price_cents: 1_000, days_after: 5) }

      expect(read.to_text).to include("Arm D (prevention) (#{described_class::MIN_STRATUM_N}/" \
                                      "#{described_class::MIN_STRATUM_N}):").and include("/seller/month gate")
    end
  end

  describe "the exposure line" do
    it "says how much of each window ran before the flow went live" do
      assign!(holdout: false)
      assign!(holdout: true)
      live_from = assigned_at + 10.days

      text = described_class.new(now:, treatment_live_from: live_from).to_text

      expect(text).to include("20.0 of the first 30 days after each assignment came after the Relaunch " \
                              "flow went live, averaged over the 2 sellers in the 30-day read")
    end

    it "averages the window over the sellers in the read, not just the oldest one" do
      assign!(holdout: false)
      assign!(holdout: true)
      # Assigned 20 days later, so every one of this seller's first 30 days is after the flow went live.
      assign!(holdout: false, at: assigned_at + 20.days)
      live_from = assigned_at + 20.days

      text = described_class.new(now: assigned_at + 60.days, treatment_live_from: live_from).to_text

      # 10 live days for the two oldest sellers, 30 for the newest: (10 + 10 + 30) / 3.
      expect(text).to include("16.7 of the first 30 days after each assignment came after the Relaunch " \
                              "flow went live, averaged over the 3 sellers in the 30-day read")
    end

    it "is left out when the caller does not know when the flow went live" do
      assign!(holdout: false)
      assign!(holdout: true)

      expect(read.to_text).not_to include("came after the Relaunch flow went live")
    end
  end
end
