# frozen_string_literal: true

require "spec_helper"

# The embed documents of custom HTML pages must stay out of Google as pages of their own, while
# their text still counts for the outer page that frames them.
describe "X-Robots-Tag on custom HTML embeds", type: :request do
  let(:framed_only) { "googlebot: noindex, indexifembedded" }
  let(:html) { "<section><h1>Seller page</h1></section>" }
  let(:seller) { create(:compliant_user, username: "robotsseller", custom_html: html) }
  let(:product) { create(:product, user: seller, custom_html: html) }

  before do
    Feature.activate_user(:custom_html_pages, seller)
    create(:user_page, pageable: seller, slug: "support", title: "Support", custom_html: html)
  end

  def robots_header(path)
    get "http://#{seller.subdomain}#{path}"
    expect(response).to be_successful
    response.headers["X-Robots-Tag"]
  end

  it "lets Google index the embeds only as part of the page that frames them" do
    expect(robots_header("/landing/embed")).to eq(framed_only)
    expect(robots_header("/support/landing/embed")).to eq(framed_only)
    expect(robots_header("/l/#{product.unique_permalink}/landing/embed")).to eq(framed_only)
  end

  it "leaves the outer pages indexable" do
    expect(robots_header("/")).to be_nil
    expect(robots_header("/support")).to be_nil
    expect(robots_header("/l/#{product.unique_permalink}")).to be_nil
  end

  it "keeps the plain noindex on an unproven seller's profile and page embeds" do
    seller.update!(user_risk_state: "not_reviewed")

    expect(robots_header("/landing/embed")).to eq("noindex")
    expect(robots_header("/support/landing/embed")).to eq("noindex")
  end

  it "keeps a custom HTML product that is excluded from search out of every index, framed or not" do
    product.update!(exclude_from_search: true)

    expect(robots_header("/l/#{product.unique_permalink}")).to eq("noindex")
    expect(robots_header("/l/#{product.unique_permalink}/landing/embed")).to eq("noindex")
  end
end
