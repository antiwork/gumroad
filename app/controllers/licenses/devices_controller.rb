# frozen_string_literal: true

class Licenses::DevicesController < Sellers::BaseController
  rescue_from License::DeviceLimitInactive, with: :e404_json

  before_action :set_license
  before_action :set_device, only: [:update, :destroy]

  def index
    devices = @presenter.props(page: [params[:page].to_i, 1].max)
    devices ? render(json: { devices: }) : e404_json
  end

  def update
    if @license.allow_device_again!(@device)
      render_device
    else
      render json: { error: "This license key is at its device limit. Remove another device first." }, status: :unprocessable_entity
    end
  end

  def destroy
    @license.remove_device!(@device)
    render_device
  end

  private
    def set_license
      @license = License.find_by_secure_external_id(params[:license_id], scope: License::MANAGE_SECURE_ID_SCOPE)
      unless @license
        skip_authorization
        return e404_json
      end
      authorize [:audience, @license.purchase], :manage_license?
      @presenter = LicenseDevicesPresenter.new(@license)
    end

    def set_device
      @device = @license.license_devices.find_by_external_id(params[:id])
      e404_json unless @device
    end

    def render_device
      render json: { count: @presenter.count, device: @presenter.device_props(@device) }
    end
end
