# frozen_string_literal: true

require "spec_helper"

describe SendHighVolumeFeeActivatedEmailJob do
  let(:seller) { create(:user, currency_type: "usd") }

  before do
    # Eligible state set directly: a $20,000 purchase row is rejected by the card-charge
    # validation, and the refresh itself enqueues this job.
    Feature.activate_user(:high_volume_seller_fee, seller)
    seller.high_volume_fee_month = Time.current.strftime("%Y-%m")
    seller.save!(validate: false)
  end

  it "mails a seller who is eligible and has not been told" do
    expect do
      described_class.new.perform(seller.id)
    end.to change { ActionMailer::Base.deliveries.size }.by(1)

    expect(seller.reload.high_volume_fee_notified_at).to be_present
  end

  it "mails once" do
    described_class.new.perform(seller.id)
    notified_at = seller.reload.high_volume_fee_notified_at

    expect do
      described_class.new.perform(seller.id)
    end.not_to change { ActionMailer::Base.deliveries.size }

    expect(seller.reload.high_volume_fee_notified_at).to eq(notified_at)
  end

  it "does not mail a seller whose flag is off" do
    Feature.deactivate_user(:high_volume_seller_fee, seller)

    expect do
      described_class.new.perform(seller.id)
    end.not_to change { ActionMailer::Base.deliveries.size }
  end

  it "gives the marker back when the mail declines" do
    allow(EmailFormatValidator).to receive(:valid?).and_return(false)

    expect do
      described_class.new.perform(seller.id)
    end.not_to change { ActionMailer::Base.deliveries.size }

    expect(seller.reload.high_volume_fee_notified_at).to be_nil
  end
end
