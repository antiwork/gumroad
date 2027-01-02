# frozen_string_literal: true

require "spec_helper"

describe LinksController, type: :controller do
  let(:seller) { create(:named_user) }
  let(:product) { create(:product, user: seller, is_licensed: true) }

  before { sign_in seller }

  def save(license_device_limit:)
    post :update, params: {
      id: product.unique_permalink,
      name: product.name,
      price_currency_type: "usd",
      license_device_limit:,
      covers: [],
      files: [],
      variants: [],
      rich_content: [],
    }, as: :json
    product.reload.license_device_limit
  end

  it "saves and clears the device limit, and explains a number that is out of range" do
    expect(save(license_device_limit: 3)).to eq(3)

    expect(save(license_device_limit: 1_001)).to eq(3)
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.body).to include("Devices per license key must be between 1 and 1,000")

    expect(save(license_device_limit: nil)).to be_nil
    expect(response).to be_successful
  end

  it "gives the limit to the editor only while the feature is on" do
    product.update!(license_device_limit: 3)
    edit_props = -> { ProductPresenter.new(product:, pundit_user: SellerContext.new(user: seller, seller:)).edit_props }

    expect(edit_props.call[:product]).not_to have_key(:license_device_limit)

    Feature.activate_user(:license_device_limit, seller)

    expect(edit_props.call[:product]).to include(license_device_limit: 3)
    expect(edit_props.call).not_to have_key(:license_device_limit_help_available)

    Feature.activate(:license_device_limit)
    expect(edit_props.call[:license_device_limit_help_available]).to be(true)
  end
end
