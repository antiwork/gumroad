# frozen_string_literal: true

require "spec_helper"

describe "help center articles about license devices", type: :view do
  let(:license_keys_article) { "help_center/articles/contents/76-license-keys" }
  let(:sales_article) { "help_center/articles/contents/268-customer-dashboard" }

  it "says nothing about devices while sellers can't limit them" do
    render partial: license_keys_article
    expect(rendered).to include("Gumroad performs no additional license key verification.")
    expect(rendered).not_to match(/device_|device-limit/)

    render partial: sales_article
    expect(rendered).to include("Manage license keys")
    expect(rendered).not_to match(/device-limit|<strong>Devices/)
  end

  it "explains the limit once it is on for everyone" do
    Feature.activate(:license_device_limit)

    render partial: license_keys_article
    expect(rendered).to have_link("Limiting the number of devices", href: "#device-limit")
    expect(rendered).to have_selector("h3#device-limit")

    render partial: sales_article
    expect(rendered).to have_link("limit the number of devices", href: "76-license-keys#device-limit")
  end
end
