# frozen_string_literal: true

FactoryBot.define do
  factory :license_device do
    license
    device_digest { LicenseDevice.digest(license, SecureRandom.uuid) }
    name { "MacBook Pro" }
    last_seen_at { Time.current }
  end
end
