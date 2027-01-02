# frozen_string_literal: true

require "spec_helper"

describe LicenseDevicesPresenter do
  let(:product) { create(:product, license_device_limit: 2) }
  let(:license) { create(:license, link: product, purchase: create(:purchase, link: product)) }

  before { Feature.activate_user(:license_device_limit, product.user) }

  it "pages through every device by last use, and keeps a removed device in its place" do
    stub_const("#{described_class}::PER_PAGE", 2)
    oldest_device = create(:license_device, license:, last_seen_at: 3.days.ago)
    removed_device = create(:license_device, license:, name: nil, last_seen_at: 2.days.ago, removed_at: Time.current)
    newest_device = create(:license_device, license:, name: "Studio Mac", last_seen_at: 1.day.ago)
    presenter = described_class.new(license)

    expect(presenter.props).to eq(
      limit: 2,
      count: 2,
      next_page: 2,
      items: [
        { id: newest_device.external_id, name: "Studio Mac", last_seen_at: newest_device.last_seen_at.iso8601, removed: false },
        { id: removed_device.external_id, name: removed_device.display_name, last_seen_at: removed_device.last_seen_at.iso8601, removed: true },
      ]
    )
    expect(presenter.props(page: 2)).to include(count: 2, next_page: nil, items: [include(id: oldest_device.external_id)])
    expect(presenter.props(page: 3)).to include(count: 2, next_page: nil, items: [])
  end

  it "is nil without a limit" do
    product.update!(license_device_limit: nil)

    expect(described_class.new(license).props).to be_nil
  end
end
