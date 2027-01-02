# frozen_string_literal: true

# The devices that use a license key, as the seller sees them.
class LicenseDevicesPresenter
  include Pagy::Backend

  PER_PAGE = 10

  def initialize(license)
    @license = license
  end

  # nil when the seller set no device limit.
  def props(page: 1, per_page: PER_PAGE)
    limit = @license.device_limit
    return unless limit

    # Removed devices stay in this order too. If they moved to the end, removing one would pull a device from the
    # next page into a page that the seller already has.
    devices = @license.license_devices.order(last_seen_at: :desc, id: :desc)
    pagination, devices = pagy(devices, page:, limit: per_page, overflow: :empty_page)
    { limit:, count:, next_page: pagination.next, items: devices.map { device_props(_1) } }
  end

  def count = @license.license_devices.active.count

  def device_props(device)
    {
      id: device.external_id,
      name: device.display_name,
      last_seen_at: device.last_seen_at.iso8601,
      removed: device.removed?,
    }
  end
end
