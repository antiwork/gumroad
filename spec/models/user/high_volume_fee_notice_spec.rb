# frozen_string_literal: true

require "spec_helper"

describe User do
  describe "high-volume fee notice" do
    let(:seller) { create(:user) }
    let(:this_month) { Time.current.strftime("%Y-%m") }

    describe "#refresh_high_volume_fee_eligibility!" do
      # A real purchase cannot carry the $20k threshold (there is a $5,000 product price cap), so the
      # sum the refresh reads is stubbed on the instance the refresh runs on.
      def stub_month_to_date_gross(seller, cents)
        allow(seller).to receive(:reload).and_return(seller)
        allow(seller).to receive(:month_to_date_gross_sales_cents).and_return(cents)
      end

      it "queues the notice when a seller on the rate first becomes eligible this month" do
        Feature.activate_user(:high_volume_seller_fee, seller)
        stub_month_to_date_gross(seller, User::HIGH_VOLUME_FEE_THRESHOLD_CENTS)

        expect { seller.refresh_high_volume_fee_eligibility! }
          .to change { HighVolumeFeeEnabledEmailJob.jobs.size }.by(1)
        expect(HighVolumeFeeEnabledEmailJob).to have_enqueued_sidekiq_job(seller.id)
      end

      it "does not queue the notice while the rate is off for the seller" do
        stub_month_to_date_gross(seller, User::HIGH_VOLUME_FEE_THRESHOLD_CENTS)

        expect { seller.refresh_high_volume_fee_eligibility! }
          .not_to change { HighVolumeFeeEnabledEmailJob.jobs.size }
        expect(HighVolumeFeeEnabledEmailJob).not_to have_enqueued_sidekiq_job(seller.id)
      end

      it "does not queue the notice again for a seller already marked eligible this month" do
        Feature.activate_user(:high_volume_seller_fee, seller)
        seller.update!(high_volume_fee_month: this_month)
        stub_month_to_date_gross(seller, User::HIGH_VOLUME_FEE_THRESHOLD_CENTS)

        expect { seller.refresh_high_volume_fee_eligibility! }
          .not_to change { HighVolumeFeeEnabledEmailJob.jobs.size }
        expect(HighVolumeFeeEnabledEmailJob).not_to have_enqueued_sidekiq_job(seller.id)
      end

      it "clears eligibility and queues nothing when the month's sales fall back under the threshold" do
        Feature.activate_user(:high_volume_seller_fee, seller)
        seller.update!(high_volume_fee_month: this_month)
        stub_month_to_date_gross(seller, User::HIGH_VOLUME_FEE_THRESHOLD_CENTS - 1)

        expect { expect(seller.refresh_high_volume_fee_eligibility!).to be(false) }
          .not_to change { HighVolumeFeeEnabledEmailJob.jobs.size }
        expect(HighVolumeFeeEnabledEmailJob).not_to have_enqueued_sidekiq_job(seller.id)
        expect(seller.reload.high_volume_fee_month).to be_nil
      end
    end

    describe "#claim_high_volume_fee_notice!" do
      it "is spent exactly once for the month" do
        expect(seller.claim_high_volume_fee_notice!).to be(true)
        expect(seller.reload.high_volume_fee_notice_month).to eq(this_month)
        expect(seller.reload.claim_high_volume_fee_notice!).to be(false)
      end

      it "is available again in the next month" do
        seller.claim_high_volume_fee_notice!

        travel_to(1.month.from_now) do
          expect(seller.reload.claim_high_volume_fee_notice!).to be(true)
        end
      end
    end

    describe "#release_high_volume_fee_notice_claim!" do
      it "drops the marker so the seller can still be told" do
        seller.claim_high_volume_fee_notice!
        seller.release_high_volume_fee_notice_claim!

        expect(seller.reload.high_volume_fee_notice_month).to be_nil
        expect(seller.claim_high_volume_fee_notice!).to be(true)
      end
    end
  end
end
