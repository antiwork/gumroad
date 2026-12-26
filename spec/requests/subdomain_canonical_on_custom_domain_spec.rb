# frozen_string_literal: true

require "spec_helper"

# The subdomain and the custom domain both serve the store. When each declares itself canonical,
# search engines choose, and often choose the subdomain.
describe "Canonical URL of subdomain pages for a seller with a custom domain", type: :request do
  let(:seller) { create(:named_user) }
  let(:product) { create(:product, user: seller, native_type: Link::NATIVE_TYPE_EBOOK) }
  let!(:custom_domain) { create(:custom_domain, :verified_with_certificate, user: seller, domain: "store.example.com") }
  let(:subdomain_url) { "http://#{seller.subdomain}" }
  let(:domain_url) { "http://store.example.com" }

  before do
    custom_domain.set_routability!(true)
    Feature.activate_user(:custom_domain_canonical, seller)
  end

  def document
    Nokogiri::HTML.parse(response.body)
  end

  def canonical_href
    document.at_css('link[rel="canonical"]')&.[]("href")
  end

  def og_url
    document.at_css('meta[property="og:url"]')&.[]("content")
  end

  it "points a product page at the custom domain, structured data included" do
    get "#{subdomain_url}/l/#{product.unique_permalink}"

    expected = "#{domain_url}/l/#{product.unique_permalink}"
    expect(canonical_href).to eq(expected)
    expect(og_url).to eq(expected)
    expect(document.at_css('script[type="application/ld+json"]').text).to include(expected)
  end

  it "points the home page at the custom domain" do
    get "#{subdomain_url}/"

    expect(canonical_href).to eq(domain_url)
  end

  it "points a custom HTML home page at the custom domain" do
    Feature.activate_user(:custom_html_pages, seller)
    seller.update!(custom_html: "<h1>Hello</h1>")

    get "#{subdomain_url}/"

    expect(response.body).to include('id="gumroad-landing-frame"')
    expect(canonical_href).to eq(domain_url)
    expect(og_url).to eq(domain_url)
  end

  it "points a slugged page at the custom domain" do
    seller.pages.create!(slug: "about", title: "About", custom_html: "<h1>About</h1>")

    get "#{subdomain_url}/about"

    expect(canonical_href).to eq("#{domain_url}/about")
    expect(og_url).to eq("#{domain_url}/about")
  end

  it "points a custom HTML product page at the custom domain" do
    Feature.activate_user(:custom_html_pages, seller)
    product.update!(custom_html: "<h1>Landing</h1>")

    get "#{subdomain_url}/l/#{product.unique_permalink}"

    expected = "#{domain_url}/l/#{product.unique_permalink}"
    expect(response.body).to include('id="gumroad-landing-frame"')
    expect(canonical_href).to eq(expected)
    expect(og_url).to eq(expected)
    expect(document.at_css('script[type="application/ld+json"]').text).to include(expected)
  end

  it "points a coffee landing page at the custom domain" do
    seller.update!(created_at: 2.months.ago)
    Feature.activate_user(:custom_html_pages, seller)
    create(:product, user: seller, native_type: Link::NATIVE_TYPE_COFFEE, custom_html: "<h1>Coffee</h1>")

    get "http://#{URI(subdomain_url).host}/coffee"

    expect(response.body).to include('id="gumroad-landing-frame"')
    expect(canonical_href).to eq("#{domain_url}/coffee")
  end

  it "points a slugged page's article data at the custom domain" do
    seller.pages.create!(slug: "about", title: "About", custom_html: "<h1>About</h1>", article_structured_data_enabled: true)

    get "#{subdomain_url}/about"

    article = document.at_css('script[type="application/ld+json"]').text
    expect(article).to include("#{domain_url}/about")
    expect(article).not_to include(seller.subdomain)
  end

  it "keeps the subdomain canonical while the flag is off" do
    Feature.deactivate_user(:custom_domain_canonical, seller)

    get "#{subdomain_url}/l/#{product.unique_permalink}"
    expect(canonical_href).to eq(product.long_url)

    get "#{subdomain_url}/"
    expect(canonical_href).to eq(subdomain_url)
  end

  it "keeps the subdomain canonical when the domain does not route to Gumroad" do
    custom_domain.set_routability!(false)

    get "#{subdomain_url}/l/#{product.unique_permalink}"
    expect(canonical_href).to eq(product.long_url)

    get "#{subdomain_url}/"
    expect(canonical_href).to eq(subdomain_url)
  end

  it "keeps the subdomain canonical after the domain is removed" do
    custom_domain.mark_deleted!

    get "#{subdomain_url}/"

    expect(canonical_href).to eq(subdomain_url)
  end
end
