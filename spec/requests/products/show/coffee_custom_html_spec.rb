# frozen_string_literal: true

require "spec_helper"

# /coffee is a coffee product's canonical URL (the product's short link redirects
# there), so a published custom landing page has to render on both surfaces, and the
# custom page's buy button — which arrives as /l/:permalink?wanted=true — must still
# reach the standard coffee page instead of bouncing back to the page it came from.
describe "Coffee product custom landing page", type: :request do
  let(:seller) { create(:user, :eligible_for_service_products) }
  let!(:coffee) do
    create(:product, user: seller, native_type: Link::NATIVE_TYPE_COFFEE,
                     custom_html: "<main><h1>Coffee landing</h1></main>")
  end

  before do
    Feature.activate_user(:custom_html_pages, seller)
    host! URI.parse(seller.subdomain_with_protocol).host
  end

  it "serves the custom landing page at /coffee" do
    get "/coffee"

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("gumroad-landing-frame")
    expect(response.body).to include(%(src="/l/#{coffee.unique_permalink}/landing/embed"))
  end

  it "serves the custom landing page at the short link" do
    get "/l/#{coffee.unique_permalink}"

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("gumroad-landing-frame")
  end

  # /coffee is the product's canonical URL, so a discounted link arrives here after the short
  # link redirects; the frame has to price the page with that code too.
  it "carries a discount code from /coffee into the landing frame" do
    get "/coffee", params: { code: "COFFEE5" }

    expect(response.body).to include(%(src="/l/#{coffee.unique_permalink}/landing/embed?code=COFFEE5"))
  end

  it "serves the landing iframe the wrapper embeds" do
    get "/l/#{coffee.unique_permalink}/landing/embed"

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Coffee landing")
  end

  it "sends the custom page's buy button to the standard coffee page, not back to the custom page" do
    get "/l/#{coffee.unique_permalink}", params: { wanted: "true" }

    expect(response).to redirect_to("/coffee?wanted=true")

    follow_redirect!

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("gumroad-landing-frame")
  end

  it "honours the ?native=true escape hatch from the short link" do
    get "/l/#{coffee.unique_permalink}", params: { native: "true" }
    follow_redirect!

    expect(response.body).not_to include("gumroad-landing-frame")
  end

  it "shows a buyer who just paid the confirmation, on the standard coffee page" do
    get "/coffee", params: { purchase_email: "buyer@example.com" }
    follow_redirect!

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("gumroad-landing-frame")
    expect(response.body).to include("Your purchase was successful! We sent a receipt to buyer@example.com.")
  end

  [["the seller's own HTML page", true], ["the standard page", false]].each do |page_type, custom_html_on|
    it "reports a sale from #{page_type} on the first page view after checkout, and not after a reload" do
      Feature.deactivate_user(:custom_html_pages, seller) unless custom_html_on
      seller.update!(google_analytics_id: "G-1234567")
      purchase = create(:purchase, link: coffee, seller:)
      create(:url_redirect, purchase:, link: coffee)

      host! DOMAIN
      get "/d/#{purchase.url_redirect.token}", params: { purchase_email: purchase.email }
      follow_redirect!
      follow_redirect!
      page_url = request.fullpath

      expect(page_url).to eq(custom_html_on ? "/coffee?native=true" : "/coffee")
      expect(finished_purchase_on_page["id"]).to eq(purchase.external_id)
      expect(finished_purchase_on_page.dig("seller_analytics", "purchase_event", "purchase_external_id")).to eq(purchase.external_id)

      get page_url

      expect(response).to have_http_status(:ok)
      expect(finished_purchase_on_page).to be_nil
    end
  end

  def finished_purchase_on_page
    document = Nokogiri::HTML(response.body)
    payload = document.at_css("[data-page]")
    json = payload["data-page"].start_with?("{") ? payload["data-page"] : payload.text
    JSON.parse(json).fetch("props").fetch("finished_purchase")
  end

  it "keeps serving the standard coffee page when the feature is off" do
    Feature.deactivate_user(:custom_html_pages, seller)

    get "/coffee"

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("gumroad-landing-frame")
  end

  it "serves the native coffee page with waitlist props when the custom page cannot collect signups" do
    coffee.update!(waitlist_enabled: true, purchase_disabled_at: Time.current)

    get "/coffee", headers: { "X-Inertia" => "true" }

    expect(response).to have_http_status(:ok)
    body = JSON.parse(response.body)
    expect(body["component"]).to eq("Users/Coffee")
    expect(body.dig("props", "product", "waitlist")).to be_present
  end
end
