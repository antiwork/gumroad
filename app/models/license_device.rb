# frozen_string_literal: true

# A device that the seller's app linked to a license key through /v2/licenses/verify. Only a digest of the id that
# the app sends is stored, because that id can be a hardware number.
class LicenseDevice < ApplicationRecord
  include ExternalId

  MAX_NAME_LENGTH = 100
  # Apps can verify on every launch, and the seller only needs to know roughly when a device was last used.
  LAST_SEEN_PRECISION = 1.hour

  belongs_to :license

  normalizes :name, with: -> { _1.squish.truncate(MAX_NAME_LENGTH).presence }

  scope :active, -> { where(removed_at: nil) }

  # Includes the license, so that the same device can't be followed from one license to another.
  def self.digest(license, device_id)
    Digest::SHA256.hexdigest("#{license.id}:#{device_id}")
  end

  def self.erase_for_buyer!(purchase_ids:, imported_customer_emails:)
    # Imported customers have licenses without purchases. Read IDs first so the delete does not lock licenses.
    imported_customers = ImportedCustomer.where(email: imported_customer_emails.compact_blank)
    license_ids = License.where(purchase_id: purchase_ids).ids
    license_ids.concat(License.where(imported_customer_id: imported_customers).ids)
    where(license_id: license_ids).delete_all
  end

  def removed? = removed_at?

  def display_name
    name || "Device #{device_digest.first(8).upcase}"
  end

  def seen!(name: nil)
    self.name = name if name.present?
    self.last_seen_at = Time.current if last_seen_at < LAST_SEEN_PRECISION.ago
    save!
  end
end
