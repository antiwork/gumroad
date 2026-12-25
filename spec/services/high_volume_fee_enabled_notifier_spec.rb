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

  context "when the seller is on the annual rate" do
    before do
      Feature.activate_user(:annual_high_volume_seller_fee, seller)
      seller.update!(high_volume_fee_year: Time.current.strftime("%Y"))
    end

    it "queues the annual notice instead of the monthly one, once a year" do
      travel_to(Time.utc(2026, 6, 15)) do
        seller.update!(high_volume_fee_month: "2026-06", high_volume_fee_year: "2026")
        expect { described_class.notify_if_ready(seller.reload) }
          .to have_enqueued_mail(ContactingCreatorMailer, :annual_high_volume_fee_enabled).with(seller.id)
      end

      travel_to(Time.utc(2026, 7, 15)) do
        seller.reload.update!(high_volume_fee_month: "2026-07")
        expect { expect(described_class.notify_if_ready(seller.reload)).to be(false) }.not_to have_enqueued_mail
      end
    end

    it "still queues the annual notice after the monthly one went out this month" do
      seller.update!(high_volume_fee_notice_month: Time.current.strftime("%Y-%m"))

      expect { described_class.notify_if_ready(seller.reload) }
        .to have_enqueued_mail(ContactingCreatorMailer, :annual_high_volume_fee_enabled).with(seller.id)
    end

    it "does not repeat either notice when refunds move the seller between the two rates" do
      travel_to(Time.utc(2026, 6, 15)) do
        seller.update!(high_volume_fee_month: "2026-06", high_volume_fee_year: "2026")
        expect(described_class.notify_if_ready(seller.reload)).to be(true)

        seller.reload.update!(high_volume_fee_year: nil)
        expect { described_class.notify_if_ready(seller.reload) }
          .to have_enqueued_mail(ContactingCreatorMailer, :high_volume_fee_enabled).with(seller.id)

        seller.reload.update!(high_volume_fee_year: "2026")
        expect { expect(described_class.notify_if_ready(seller.reload)).to be(false) }.not_to have_enqueued_mail

        seller.reload.update!(high_volume_fee_year: nil)
        expect { expect(described_class.notify_if_ready(seller.reload)).to be(false) }.not_to have_enqueued_mail
      end
    end

    it "gives the annual claim back when the email cannot be queued" do
      allow(ContactingCreatorMailer).to receive(:annual_high_volume_fee_enabled).and_raise(StandardError, "boom")

      expect(described_class.notify_if_ready(seller.reload)).to be(false)
      expect(seller.reload.high_volume_fee_notice_year).to be_nil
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
