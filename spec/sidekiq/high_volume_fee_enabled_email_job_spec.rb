# frozen_string_literal: true

describe HighVolumeFeeEnabledEmailJob do
  let(:seller) { create(:user) }

  before do
    Feature.activate_user(:high_volume_seller_fee, seller)
    seller.update!(high_volume_fee_month: Time.current.strftime("%Y-%m"))
  end

  it "queues the notice for the seller" do
    expect do
      described_class.new.perform(seller.id)
    end.to have_enqueued_mail(ContactingCreatorMailer, :high_volume_fee_enabled).with(seller.id)
  end

  it "does nothing for a seller that no longer exists" do
    expect { described_class.new.perform(0) }.not_to raise_error
  end
end
