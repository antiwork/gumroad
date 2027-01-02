# frozen_string_literal: true

class License < ApplicationRecord
  class KeyChanged < StandardError; end
  class DeviceLimitInactive < StandardError; end

  MANAGE_SECURE_ID_SCOPE = "manage_license"

  # Re-minted on every page load, so a TTL only ever costs a click from a tab left open past it.
  # Without one the token survives rotate! and disable!, and only a key rotation revokes a leak.
  MANAGE_TOKEN_TTL = 1.week

  # Sellers set this by hand from the customer page, so the ceiling only has to be high enough that
  # no real activation count reaches it while still keeping a typo out of the search index.
  MAX_SELLER_SETTABLE_USES = 1_000_000

  has_paper_trail only: %i[disabled_at serial]

  include FlagShihTzu
  include ExternalId
  include SecureExternalId

  validates_numericality_of :uses, greater_than_or_equal_to: 0
  validates_presence_of :serial

  belongs_to :link, optional: true
  belongs_to :purchase, optional: true
  belongs_to :imported_customer, optional: true
  has_many :license_devices

  before_validation :generate_serial, on: :create
  after_commit :update_purchase_search_index, on: :update

  has_flags 1 => :DEPRECATED_is_pregenerated,
            :column => "flags",
            :flag_query_mode => :bit_operator,
            check_for_column: false

  def generate_serial
    return if serial.present?

    self.serial = SecureRandom.uuid.upcase.delete("-").scan(/.{8}/).join("-")
  end

  def disabled?
    disabled_at?
  end

  def disable!
    self.disabled_at = Time.current
    save!
  end

  def enable!
    self.disabled_at = nil
    save!
  end

  # Serializes concurrent writers of the column against each other. It does NOT make a caller's
  # idea of the current count safe — the value here overwrites whatever /v2/licenses/verify has
  # incremented in the meantime, which is what the seller asked for when they typed an exact
  # number. Relative changes must go through #adjust_uses! instead.
  def set_uses!(value)
    with_lock { update!(uses: value) }
  end

  # Reads the count inside the lock so a concurrent /v2/licenses/verify increment is preserved
  # rather than overwritten. The ceiling only applies while the count is inside the seller-editable
  # range: verify increments without a ceiling, so a count already above it is real activation and
  # clamping would silently delete some of it.
  def adjust_uses!(delta)
    with_lock do
      current = uses.to_i
      target = current + delta
      target = target.clamp(0, MAX_SELLER_SETTABLE_USES) if current <= MAX_SELLER_SETTABLE_USES
      update!(uses: [target, 0].max)
    end
  end

  def reset_uses!
    set_uses!(0)
  end

  # Frees the slots too, because the new key has not been used on any device yet. A device that the
  # seller removed stays removed.
  def rotate!
    with_lock do
      license_devices.active.delete_all
      self.serial = nil
      generate_serial
      save!
    end
  end

  # How many devices can use this key, or nil for any number. Each seat or copy of the purchase adds
  # the same number again.
  def device_limit
    limit_per_seat = link&.enforced_license_device_limit
    limit_per_seat * [purchase&.quantity.to_i, 1].max if limit_per_seat
  end

  # Finds the device, or links it when a slot is free. Returns nil when every slot is taken. A device
  # that the seller removed comes back as removed, so it can't take a new slot.
  def claim_device(device_id, limit:, name: nil)
    verified_serial = serial
    device_digest = LicenseDevice.digest(self, device_id)
    device = license_devices.find_by(device_digest:) || with_lock do
      # A rotation between verification and this lock must leave the new key's slots free.
      raise KeyChanged if serial != verified_serial

      license_devices.find_by(device_digest:) ||
        (license_devices.create!(device_digest:, name:, last_seen_at: Time.current) if license_devices.active.count < limit)
    end
    device.seen!(name:) if device && !device.removed?
    device
  end

  # Returns false when every slot is taken.
  def allow_device_again!(device)
    with_device_limit do |limit|
      next false if license_devices.active.where.not(id: device.id).count >= limit

      device.update!(removed_at: nil)
    end
  end

  def remove_device!(device)
    with_device_limit do
      device.update!(removed_at: Time.current) unless device.removed?
    end
  end

  def increment!(attribute, by = 1, touch: nil)
    super.tap do
      enqueue_purchase_search_index_update(["license_uses"]) if attribute.to_s == "uses"
    end
  end

  private
    def with_device_limit
      with_lock do
        # The editor can change the limit while the seller manages devices in another tab.
        link&.lock!
        limit = device_limit
        raise DeviceLimitInactive unless limit

        yield limit
      end
    end

    def update_purchase_search_index
      fields = []
      fields << "license_serial" if previous_changes.key?("serial")
      fields << "license_uses" if previous_changes.key?("uses")
      enqueue_purchase_search_index_update(fields)
    end

    def enqueue_purchase_search_index_update(fields)
      return if purchase_id.blank? || fields.blank?

      ElasticsearchIndexerWorker.perform_in(2.seconds, "update", {
                                              "record_id" => purchase_id,
                                              "class_name" => "Purchase",
                                              "fields" => fields
                                            })
    end
end
