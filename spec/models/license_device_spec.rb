# frozen_string_literal: true

require "spec_helper"

describe LicenseDevice do
  let(:license) { create(:license) }

  describe ".digest" do
    it "never holds the id itself, and differs between two licenses" do
      digest = described_class.digest(license, "serial-123")

      expect(digest).to match(/\A\h{64}\z/)
      expect(described_class.digest(license, "serial-123")).to eq(digest)
      expect(described_class.digest(license, "serial-124")).not_to eq(digest)
      expect(described_class.digest(create(:license), "serial-123")).not_to eq(digest)
    end
  end

  describe "#name" do
    it "is cleaned and cut to the length of the column" do
      expect(create(:license_device, license:, name: "  Jane's \n MacBook ").name).to eq("Jane's MacBook")
      expect(create(:license_device, license:, name: "a" * 300).name.length).to eq(described_class::MAX_NAME_LENGTH)
      expect(create(:license_device, license:, name: " ").name).to be_nil
    end
  end

  describe "#display_name" do
    it "falls back to the start of the digest, so that two devices without a name can be told apart" do
      expect(build(:license_device, name: "MacBook Pro").display_name).to eq("MacBook Pro")
      expect(build(:license_device, name: nil, device_digest: "ab12cd34ef#{"0" * 54}").display_name).to eq("Device AB12CD34")
    end
  end

  describe "#seen!" do
    it "moves the last use at most once an hour" do
      device = create(:license_device, license:, last_seen_at: 59.minutes.ago)

      expect { device.seen! }.not_to change { device.reload.last_seen_at }

      device.update!(last_seen_at: 61.minutes.ago)
      device.seen!
      expect(device.reload.last_seen_at).to be_within(1.minute).of(Time.current)
    end

    it "takes a new name, and keeps the old one when the app sends none" do
      device = create(:license_device, license:, name: "MacBook Pro")

      device.seen!(name: "Studio Mac")
      expect(device.reload.name).to eq("Studio Mac")

      device.seen!(name: nil)
      device.seen!(name: " ")
      expect(device.reload.name).to eq("Studio Mac")
    end
  end
end
