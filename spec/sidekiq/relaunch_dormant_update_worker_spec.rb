# frozen_string_literal: true

require "spec_helper"

describe RelaunchDormantUpdateWorker do
  let(:now) { Time.utc(2027, 1, 4, 17) }

  def lifecycle(seller, **attrs)
    SellerLifecycleDaily.create!({
      user_id: seller.id, state: "dormant", send_eligible: true,
      reachable_audience_count: 412, last_sale_at: now - 200.days, computed_at: now,
    }.merge(attrs))
  end

  it "asks the service for every seller the nightly pass calls relaunchable and reachable" do
    dormant = create(:user)
    lapsed = create(:user)
    lifecycle(dormant)
    lifecycle(lapsed, state: "lapsed")

    # Excluded by the nightly row itself, so the worker never asks about them.
    lifecycle(create(:user), state: "at_risk")
    lifecycle(create(:user), send_eligible: false)

    allow(RelaunchDormantUpdateService).to receive(:call)

    described_class.new.perform

    expect(RelaunchDormantUpdateService).to have_received(:call).with(dormant)
    expect(RelaunchDormantUpdateService).to have_received(:call).with(lapsed)
    expect(RelaunchDormantUpdateService).to have_received(:call).twice
  end

  it "survives a lifecycle row whose seller is gone" do
    orphan = create(:user)
    lifecycle(orphan)
    orphan.delete

    expect { described_class.new.perform }.not_to raise_error
  end

  it "leaves the send decisions to the service, so it can run twice" do
    seller = create(:user)
    lifecycle(seller)
    create(:marketing_holdout_assignment,
           user: seller,
           program: Marketing::HoldoutAssignment::RELAUNCH_V1,
           prior_sales_bucket: "at_least_100",
           gmv_band: "1k_10k",
           dormancy_band: "lapsed_6_12m",
           marketing_holdout: false)
    Feature.activate_user(:relaunch, seller)
    travel_to(now) do
      expect { described_class.new.perform }.to change { LifecycleEmailDelivery.where(user_id: seller.id).count }.by(1)
      expect { described_class.new.perform }.not_to change { LifecycleEmailDelivery.where(user_id: seller.id).count }
    end
  end
end
