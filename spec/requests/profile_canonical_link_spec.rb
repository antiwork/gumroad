# frozen_string_literal: true

require "spec_helper"

# The storefront root had no canonical link, so one profile was indexable under
# every query-parameter variant of its root URL (/?recommended_by=search,
# /?sort=..., /?utm_*, /?_gl=...) and Search Console split the profile's
# impressions between those URLs instead of crediting the clean one.
describe "Profile page canonical link", type: :request do
  let(:seller) { create(:named_user) }

  def canonical_href
    Nokogiri::HTML.parse(response.body).at_css('link[rel="canonical"]')&.[]("href")
  end

  it "points the subdomain root at itself" do
    get "http://#{seller.subdomain}/"

    expect(response).to be_successful
    expect(canonical_href).to eq("http://#{seller.subdomain}")
  end

  it "drops referral, sort and analytics query parameters" do
    get "http://#{seller.subdomain}/?recommended_by=search&sort=featured&utm_source=newsletter&_gl=abc"

    expect(response).to be_successful
    expect(canonical_href).to eq("http://#{seller.subdomain}")
  end

  it "points a custom-domain profile at the custom domain, not the subdomain" do
    create(:custom_domain, :verified_with_certificate, user: seller, domain: "canal.example.com")

    get "http://canal.example.com/"

    expect(response).to be_successful
    expect(canonical_href).to eq("http://canal.example.com")
  end

  it "omits the canonical when the profile renders as a modal" do
    get "http://#{seller.subdomain}/?as_modal=true"

    expect(response).to be_successful
    expect(canonical_href).to be_nil
  end
end
