# frozen_string_literal: true

require "spec_helper"

RSpec.describe Marketing::HoldoutAssignment do
  describe ".for_seller!" do
    let(:seller) { create(:user) }

    { 0 => "zero", 1 => "under_100", 9_999 => "under_100", 10_000 => "at_least_100" }.each do |cents, bucket|
      it "freezes #{cents} cents in the #{bucket} stratum" do
        allow(seller).to receive(:gross_sales_cents_total_as_seller).and_return(cents)
        freeze_time do
          assignment = described_class.for_seller!(seller)
          expect(assignment.program).to eq(described_class::AUTO_MARKETING)
          expect(assignment.prior_sales_bucket).to eq(bucket)
          expect(assignment.marketing_holdout_assigned_at).to eq(Time.current)
          expect(assignment.marketing_holdout).to eq(described_class.bucket_for(seller.id, bucket) < 20)
        end
      end
    end

    it "never reassigns after sales grow or another instance loads the seller" do
      allow(seller).to receive(:gross_sales_cents_total_as_seller).and_return(0)
      original = described_class.for_seller!(seller).attributes
      another_seller = User.find(seller.id)
      expect(another_seller).not_to receive(:gross_sales_cents_total_as_seller)

      travel 1.day do
        expect(described_class.for_seller!(another_seller).attributes).to eq(original)
      end
      expect(described_class.where(user: seller).count).to eq(1)
    end

    it "keeps one coin per program, so Relaunch does not disturb the auto-marketing allocation" do
      allow(seller).to receive(:gross_sales_cents_total_as_seller).and_return(0)

      auto_marketing = described_class.for_seller!(seller)
      relaunch = described_class.for_seller!(seller, program: described_class::RELAUNCH_V1)

      expect(relaunch.id).not_to eq(auto_marketing.id)
      expect(described_class.where(user: seller).pluck(:program))
        .to match_array([described_class::AUTO_MARKETING, described_class::RELAUNCH_V1])
      expect(described_class.for_seller!(seller).id).to eq(auto_marketing.id)
    end

    it "rejects changes and deletion of an assigned cohort" do
      assignment = create(:marketing_holdout_assignment, user: seller)
      expect { assignment.update!(marketing_holdout: true) }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { assignment.destroy! }.to raise_error(ActiveRecord::ReadOnlyRecord)
      expect(assignment.reload.marketing_holdout).to eq(false)
    end

    it "uses the unique seller-and-program index to preserve the winner of a first-assignment race" do
      allow(seller).to receive(:gross_sales_cents_total_as_seller).and_return(0)
      winner = create(:marketing_holdout_assignment, user: seller, marketing_holdout: true)
      allow(described_class).to receive(:find_by).with(user_id: seller.id, program: described_class::AUTO_MARKETING).and_return(nil)

      expect(described_class.for_seller!(seller).attributes).to eq(winner.attributes)
      expect(described_class.where(user: seller).count).to eq(1)
    end

    it "rejects a program it does not know" do
      expect { described_class.for_seller!(seller, program: "receipt_upsell") }
        .to raise_error(ActiveRecord::RecordInvalid, /Program is not included/)
    end
  end

  describe ".bucket_for" do
    it "pins the versioned deterministic hash independently for each sales stratum" do
      expect(described_class.bucket_for(1, "zero")).to eq(22)
      expect(described_class.bucket_for(1, "under_100")).to eq(5)
      expect(described_class.bucket_for(1, "at_least_100")).to eq(16)
    end

    it "gives the same stratum a different coin under another program" do
      expect(described_class.bucket_for(1, "zero", program: described_class::RELAUNCH_V1))
        .not_to eq(described_class.bucket_for(1, "zero"))
    end

    it "allocates approximately 20 percent independently in each stratum" do
      described_class::SALES_BUCKETS.each do |stratum|
        held_out = (1..10_000).count { described_class.bucket_for(_1, stratum) < 20 }
        expect(held_out).to be_between(1_850, 2_150)
      end
    end
  end

  # Relaunch is stratified (plan section 4): the coin has to be independent inside every
  # GMV-band x dormancy-band cell, not just inside the whole cohort.
  describe ".relaunch_bucket_for" do
    it "pins the versioned hash for each combination" do
      expect(described_class.relaunch_bucket_for(1, gmv_band: "under_1k", dormancy_band: "prevention")).to eq(42)
      expect(described_class.relaunch_bucket_for(1, gmv_band: "1k_10k", dormancy_band: "lapsed_6_12m")).to eq(2)
      expect(described_class.relaunch_bucket_for(1, gmv_band: "at_least_10k", dormancy_band: "lapsed_12m_plus")).to eq(17)
    end

    it "allocates approximately 20 percent in every stratum cell" do
      described_class::GMV_BANDS.each do |gmv_band|
        described_class::DORMANCY_BANDS.each do |dormancy_band|
          held_out = (1..2_000).count do
            described_class.relaunch_bucket_for(_1, gmv_band:, dormancy_band:) < described_class::HOLDOUT_PERCENTAGE
          end
          expect(held_out).to be_between(330, 470), "#{gmv_band}/#{dormancy_band} held out #{held_out}"
        end
      end
    end
  end

  describe ".gmv_band_for" do
    it "splits prior-year net GMV at $1,000 and $10,000" do
      expect(described_class.gmv_band_for(0)).to eq("under_1k")
      expect(described_class.gmv_band_for(999_99)).to eq("under_1k")
      expect(described_class.gmv_band_for(1_000_00)).to eq("1k_10k")
      expect(described_class.gmv_band_for(9_999_99)).to eq("1k_10k")
      expect(described_class.gmv_band_for(10_000_00)).to eq("at_least_10k")
      expect(described_class.gmv_band_for(nil)).to eq("under_1k")
      # A refund year can put net GMV below zero; it belongs in the lowest band, not in a new one.
      expect(described_class.gmv_band_for(-500)).to eq("under_1k")
    end
  end

  describe ".dormancy_band_for" do
    let(:now) { Time.zone.parse("2026-12-08 04:10:00") }

    it "bands the quiet period at 60, 180 and 365 days" do
      expect(described_class.dormancy_band_for("dormant", now - 59.days, now:)).to eq("prevention")
      expect(described_class.dormancy_band_for("dormant", now - 60.days, now:)).to eq("dormant_2_6m")
      expect(described_class.dormancy_band_for("dormant", now - 179.days, now:)).to eq("dormant_2_6m")
      expect(described_class.dormancy_band_for("lapsed", now - 180.days, now:)).to eq("lapsed_6_12m")
      expect(described_class.dormancy_band_for("lapsed", now - 364.days, now:)).to eq("lapsed_6_12m")
      expect(described_class.dormancy_band_for("lapsed", now - 365.days, now:)).to eq("lapsed_12m_plus")
    end

    it "puts the prevention arm in its own band whatever the last sale date" do
      expect(described_class.dormancy_band_for("at_risk", now - 10.days, now:)).to eq("prevention")
      expect(described_class.dormancy_band_for("at_risk", nil, now:)).to eq("prevention")
    end

    it "has no band without a sale date" do
      expect(described_class.dormancy_band_for("never_sold", nil, now:)).to be_nil
    end
  end

  describe ".relaunch_holdout?" do
    let(:seller) { create(:user) }

    it "reads as no assignment until the cohort reaches the seller" do
      expect(described_class.relaunch_holdout?(seller)).to eq(false)
    end

    it "reports the frozen relaunch coin and ignores the auto-marketing one" do
      create(:marketing_holdout_assignment, user: seller, marketing_holdout: true)
      expect(described_class.relaunch_holdout?(seller)).to eq(false)

      described_class.for_seller!(seller, program: described_class::RELAUNCH_V1)
      expect(described_class.relaunch_holdout?(seller))
        .to eq(described_class.bucket_for(seller.id, "zero", program: described_class::RELAUNCH_V1) < 20)
    end
  end
end
