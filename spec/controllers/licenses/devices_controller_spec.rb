# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"

describe Licenses::DevicesController do
  it_behaves_like "inherits from Sellers::BaseController"

  let(:seller) { create(:named_seller) }
  let(:product) { create(:product, user: seller, is_licensed: true, license_device_limit: 1) }
  let(:license) { create(:license, link: product, purchase: create(:purchase, link: product)) }
  let(:device) { create(:license_device, license:, name: "MacBook Pro") }
  let(:license_id) { license.secure_external_id(scope: License::MANAGE_SECURE_ID_SCOPE) }

  before { Feature.activate_user(:license_device_limit, seller) }

  include_context "with user signed in as admin for seller"

  it_behaves_like "authorize called for controller", Audience::PurchasePolicy do
    let(:record) { license.purchase }
    let(:policy_method) { :manage_license? }
    let(:request_params) { { license_id:, id: device.external_id } }
  end

  describe "GET index" do
    it "answers with one page of the devices of the key" do
      stub_const("LicenseDevicesPresenter::PER_PAGE", 1)
      older_device = create(:license_device, license:, name: "Studio iMac", last_seen_at: 1.day.ago)
      device

      get :index, params: { license_id:, page: 2 }

      expect(response).to be_successful
      expect(response.parsed_body["devices"]).to match(
        "limit" => 1,
        "count" => 2,
        "next_page" => nil,
        "items" => [{ "id" => older_device.external_id, "name" => "Studio iMac", "last_seen_at" => older_device.last_seen_at.iso8601, "removed" => false }]
      )
    end

    it "answers 404 once the product has no device limit" do
      product.update!(license_device_limit: nil)

      get :index, params: { license_id: }

      expect(response).to have_http_status(:not_found)
    end
  end

  it "refuses changes from stale tabs when the feature or the product limit is off" do
    params = { license_id:, id: device.external_id }
    Feature.deactivate_user(:license_device_limit, seller)
    delete(:destroy, params:)
    expect(response).to have_http_status(:not_found)
    expect(device.reload).not_to be_removed

    Feature.activate_user(:license_device_limit, seller)
    product.update!(license_device_limit: nil)
    device.update!(removed_at: 1.day.ago)
    put(:update, params:)
    expect(response).to have_http_status(:not_found)
    expect(device.reload).to be_removed
  end

  it "rechecks the limit if the seller clears it while a device change is in flight" do
    allow(controller).to receive(:set_device).and_wrap_original do |load_device|
      load_device.call
      product.update!(license_device_limit: nil)
    end

    device.update!(removed_at: 1.day.ago)
    put :update, params: { license_id:, id: device.external_id }
    expect(response).to have_http_status(:not_found)
    expect(device.reload).to be_removed
  end

  describe "DELETE destroy" do
    it "removes the device and answers with it and the new count" do
      delete :destroy, params: { license_id:, id: device.external_id }

      expect(response).to be_successful
      expect(device.reload).to be_removed
      expect(response.parsed_body).to eq(
        "count" => 0,
        "device" => { "id" => device.external_id, "name" => "MacBook Pro", "last_seen_at" => device.last_seen_at.iso8601, "removed" => true }
      )
    end

    it "keeps the time of the first removal" do
      device.update!(removed_at: 1.day.ago)

      expect { delete :destroy, params: { license_id:, id: device.external_id } }.not_to change { device.reload.removed_at }
      expect(response).to be_successful
    end
  end

  describe "PUT update" do
    before { device.update!(removed_at: 1.day.ago) }

    it "allows a removed device again" do
      put :update, params: { license_id:, id: device.external_id }

      expect(response).to be_successful
      expect(device.reload).not_to be_removed
      expect(response.parsed_body).to include("count" => 1, "device" => include("removed" => false))
    end

    it "explains why it can't when every slot is taken" do
      create(:license_device, license:)

      put :update, params: { license_id:, id: device.external_id }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to eq("error" => "This license key is at its device limit. Remove another device first.")
      expect(device.reload).to be_removed
    end
  end

  it "answers 404 for a device of another license, and for an id that is not a manage token" do
    delete :destroy, params: { license_id:, id: create(:license_device).external_id }
    expect(response).to have_http_status(:not_found)

    get :index, params: { license_id: license.id }
    expect(response).to have_http_status(:not_found)

    delete :destroy, params: { license_id: license.id, id: device.external_id }
    expect(response).to have_http_status(:not_found)
    expect(device.reload).not_to be_removed
  end
end
