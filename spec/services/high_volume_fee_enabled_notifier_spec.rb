# frozen_string_literal: true

require "spec_helper"

describe HighVolumeFeeEnabledNotifier do
  let(:seller) { create(:user) }

  before do
    Feature.activate_user(:high_volume_seller_fee, seller)
    seller.update!(high_volume_fee_month: Time.current.strftime("%Y-%m"))
  end

  it "queues the notice once and records the month" do
    expect do
      expect(described_class.notify_if_ready(seller.reload)).to be(true)
    end.to have_enqueued_mail(ContactingCreatorMailer, :high_volume_fee_enabled).with(seller.id)

    expect(seller.reload.high_volume_fee_notice_month).to eq(Time.current.strftime("%Y-%m"))
  end

  it "does not queue a second notice in the same month" do
    described_class.notify_if_ready(seller.reload)

    expect do
      expect(described_class.notify_if_ready(seller.reload)).to be(false)
    end.not_to have_enqueued_mail(ContactingCreatorMailer, :high_volume_fee_enabled)
  end

  it "queues a new notice in a later month" do
    described_class.notify_if_ready(seller.reload)

    travel_to(1.month.from_now) do
      seller.update!(high_volume_fee_month: Time.current.strftime("%Y-%m"))

      expect do
        expect(described_class.notify_if_ready(seller.reload)).to be(true)
      end.to have_enqueued_mail(ContactingCreatorMailer, :high_volume_fee_enabled)
    end
  end

  it "does nothing while the flag is off" do
    Feature.deactivate_user(:high_volume_seller_fee, seller)

    expect do
      expect(described_class.notify_if_ready(seller.reload)).to be(false)
    end.not_to have_enqueued_mail(ContactingCreatorMailer, :high_volume_fee_enabled)
    expect(seller.reload.high_volume_fee_notice_month).to be_nil
  end

  it "does nothing while the seller is not eligible this month" do
    seller.update!(high_volume_fee_month: 1.month.ago.strftime("%Y-%m"))

    expect(described_class.notify_if_ready(seller.reload)).to be(false)
  end

  it "does nothing for a suspended seller" do
    seller.update!(user_risk_state: "suspended_for_fraud")

    expect(described_class.notify_if_ready(seller.reload)).to be(false)
  end

  it "gives the claim back when the email cannot be queued" do
    allow(ContactingCreatorMailer).to receive(:high_volume_fee_enabled).and_raise(StandardError, "boom")

    expect(described_class.notify_if_ready(seller.reload)).to be(false)
    expect(seller.reload.high_volume_fee_notice_month).to be_nil
  end
end
