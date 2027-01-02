# frozen_string_literal: true

class Api::V2::LicensesController < Api::V2::BaseController
  before_action :clean_params, only: [:verify]
  before_action(only: [:enable, :disable, :decrement_uses_count, :rotate]) { doorkeeper_authorize! :edit_products }
  before_action :fetch_valid_license
  before_action :validate_license_user, only: [:enable, :disable, :decrement_uses_count, :rotate]
  skip_before_action :verify_authenticity_token, only: [:verify]

  # Purchase values we want to include for license API responses
  WHITELIST_PURCHASE_ATTRIBUTES = %i[id created_at variants custom_fields offer_code refunded chargebacked
                                     subscription_ended_at subscription_cancelled_at subscription_failed_at].freeze

  RAISE_ERROR_ON_PRODUCT_PERMALINK_PARAM_AFTER = 30.days

  PRODUCT_PERMALINK_SELLER_NOTIFICATION_INTERVAL = 5.days
  private_constant :PRODUCT_PERMALINK_SELLER_NOTIFICATION_INTERVAL

  def enable
    @license.enable!

    success_with_license
  end

  def disable
    @license.disable!

    success_with_license
  end

  def rotate
    @license.rotate!

    success_with_license
  end

  def verify
    return render json: { success: false, message: "This license key has been disabled." }, status: :not_found if @license.disabled?

    check_device
    return if performed?

    update_license_uses
    success_with_license
  end

  def decrement_uses_count
    @license.with_lock do
      @license.decrement!(:uses) if @license.uses > 0
    end

    success_with_license
  end

  private
    def validate_license_user
      e404_json if @license.link.user != current_resource_owner
    end

    def update_license_uses
      @license.increment!(:uses) if params[:increment_uses_count]
    end

    # Nothing is checked or stored when the app sends no device_id or the seller set no device limit.
    def check_device
      limit = @license.device_limit
      return if limit.nil? || params[:device_id].nil?
      return unless valid_string_params?(:device_id)
      return if params[:device_id].blank?
      return unless valid_string_params?(:device_name)

      device = @license.claim_device(params[:device_id], limit:, name: params[:device_name])
      if device.nil?
        message = "This license key has reached its limit of #{limit} #{"device".pluralize(limit)}. Ask the seller to remove a device."
        render json: { success: false, message:, error_code: "device_limit_reached" }, status: :not_found
      elsif device.removed?
        message = "The seller removed this device from the license key. Ask the seller to allow it again."
        render json: { success: false, message:, error_code: "device_removed" }, status: :not_found
      end
    rescue License::KeyChanged
      license_not_found
    end

    def license_not_found
      render json: { success: false, message: "That license does not exist for the provided product." }, status: :not_found
    end

    def fetch_valid_license
      if params[:product_id].present?
        product = Link.find_by_external_id(params[:product_id])
        @license = product.licenses.find_by(serial: params[:license_key]) if product.present?
      else
        @license = License.find_by(serial: params[:license_key])
        product = @license&.link
      end

      # Force sellers to use product_id param in license verification request
      if params[:product_id].blank? \
        && product.present? \
        && !skip_product_id_check(product)

        # Raise HTTP 500 if the product is created on or after a specific date
        if force_product_id_timestamp.present? && product.created_at > force_product_id_timestamp
          Rails.logger.error("[License Verification Error] product_id missing, responding with HTTP 500 for product: #{product.id}")
          message = "The 'product_id' parameter is required to verify the license for this product. "
          message += "Please set 'product_id' to '#{@license.link.external_id}' in the request."
          return render json: { success: false, message: }, status: :internal_server_error
        end
      end

      # Skip verifying product_permalink when product_id is present
      if @license.blank? || (params[:product_id].blank? && !product.matches_permalink?(params[:product_permalink]))
        license_not_found
      elsif @license.purchase&.is_access_revoked?
        message = "Access to the purchase associated with this license has expired."
        render json: { success: false, message: }, status: :not_found
      end
    end

    def success_with_license
      json = { success: true }.merge(@license.as_json(only: [:uses]))
      if (device_limit = @license.device_limit)
        json.merge!(device_count: @license.license_devices.active.count, device_limit:)
      end
      if @license.purchase.present?
        purchase = @license.purchase
        json[:purchase] = purchase.payload_for_ping_notification.merge(purchase_as_json(purchase))
      elsif @license.imported_customer.present?
        json[:imported_customer] = @license.imported_customer.as_json(without_license_key: true)
      end
      render json:
    end

    def valid_string_params?(*keys)
      key = keys.find { |k| !params[k].nil? && !params[k].is_a?(String) }
      return true unless key

      render json: { success: false, message: "The '#{key}' parameter must be a string." }, status: :bad_request
      false
    end

    def clean_params
      return unless valid_string_params?(:license_key, :product_id, :product_permalink, :id, :link_id)

      # `link_id` and `id` are legacy ways to pass in the product's permalink, no longer documented but used in the wild
      # The order of these parameters matters to properly support legacy requests!
      params[:product_permalink] = params[:id].presence || params[:link_id].presence || params[:product_permalink].presence

      params[:increment_uses_count] = ["false", false].exclude?(params[:increment_uses_count])
    end

    def purchase_as_json(purchase)
      json = purchase.as_json_for_license
      json.keep_if { |key, _| WHITELIST_PURCHASE_ATTRIBUTES.include? key }
      json
    end

    def redis_namespace
      @_redis_namespace ||= Redis::Namespace.new(:license_verifications, redis: $redis)
    end

    class << self
      # Mirrors the last successful read of the key. An unread timestamp must not be
      # indistinguishable from "no enforcement", so the remembered value keeps the product_id
      # requirement in place exactly as the key does; only a process that has never read the key
      # omits it, which is the pre-flag behaviour.
      attr_accessor :last_known_force_product_id_timestamp
    end

    # An unread skip_product_id_check leaves the check unskipped, so the product_id requirement is
    # still enforced — the two flag reads point the same way.
    def skip_product_id_check(product)
      redis_namespace.get("skip_product_id_check_#{product.id}").present?
    rescue *REDIS_TRANSPORT_ERRORS
      false
    end

    def force_product_id_timestamp
      @_force_prouct_id_timestamp ||= begin
        timestamp = $redis.get(RedisKey.force_product_id_timestamp)&.to_datetime
        # Mirrors the last successful read, nil included: a cutoff the operator has removed must not
        # be restored by a later stall.
        self.class.last_known_force_product_id_timestamp = timestamp
        timestamp
      end
    rescue *REDIS_TRANSPORT_ERRORS
      self.class.last_known_force_product_id_timestamp
    end
end
