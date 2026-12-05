# frozen_string_literal: true

require "spec_helper"

# The flag can be turned on after a seller is already past the threshold, which is the order support
# uses when a seller asks. The notice has to fire from that moment, not from the next sale.
describe Flipper::HighVolumeFeeEnrollNotifier do
  let(:seller) { create(:user) }

  before { seller.update!(high_volume_fee_month: Time.current.strftime("%Y-%m")) }

  it "queues the notice when the flag is turned on for an eligible seller" do
    expect do
      Feature.activate_user(:high_volume_seller_fee, seller)
    end.to have_enqueued_mail(ContactingCreatorMailer, :high_volume_fee_enabled).with(seller.id)
  end

  it "does not queue the notice for a seller who is not eligible this month" do
    seller.update!(high_volume_fee_month: nil)

    expect do
      Feature.activate_user(:high_volume_seller_fee, seller)
    end.not_to have_enqueued_mail(ContactingCreatorMailer, :high_volume_fee_enabled)
  end

  it "does not queue the notice for a different flag" do
    expect do
      Feature.activate_user(:store_discover_searches, seller)
    end.not_to have_enqueued_mail(ContactingCreatorMailer, :high_volume_fee_enabled)
  end

  it "returns the flag change even when the notice raises" do
    allow(HighVolumeFeeEnabledNotifier).to receive(:notify_if_ready).and_raise(StandardError, "boom")
    allow(ErrorNotifier).to receive(:notify)

    expect(Feature.activate_user(:high_volume_seller_fee, seller)).to be_truthy
    expect(Feature.active?(:high_volume_seller_fee, seller.reload)).to be(true)
    expect(ErrorNotifier).to have_received(:notify)
  end
end
