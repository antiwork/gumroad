# frozen_string_literal: true

require "spec_helper"

# gumroad-private#5975: a ?wanted=true link (a custom HTML page's buy button, or a seller's own
# link) sent a returning member straight to checkout, so SubscriptionChoiceModal never offered
# "Start a new subscription" vs "Resume subscription".
describe LinksController, type: :controller do
  let(:seller) { create(:user) }
  let(:product) { create(:membership_product, user: seller, custom_html: "<section><h1>Landing</h1></section>") }
  let(:tier) { product.tiers.first }
  let(:buyer) { create(:user) }

  before do
    Feature.activate_user(:custom_html_pages, seller)
    @request.host = URI.parse(seller.subdomain_with_protocol).host
  end

  def buy(**extra)
    get :show, params: { id: product.unique_permalink, wanted: "true", option: tier.external_id, code: "SAVE" }.merge(extra)
  end

  def redirect_query
    expect(response).to be_redirect
    Rack::Utils.parse_query(URI.parse(response.location).query)
  end

  [true, false].each do |lapsed|
    it "sends a signed-in #{lapsed ? "lapsed" : "active"} member to the product page with the choice opened" do
      purchase = create(:membership_purchase, link: product, purchaser: buyer, email: buyer.email, tier:)
      purchase.subscription.update!(cancelled_at: 1.day.ago, deactivated_at: 1.day.ago) if lapsed
      sign_in buyer

      buy

      # The route puts the code in the path (/l/:id/:code); the redirect keeps the path as it came.
      expect(URI.parse(response.location).path).to eq("/l/#{product.unique_permalink}/SAVE")
      expect(redirect_query).to eq("native" => "true", "subscription_choice" => "true", "option" => tier.external_id)
    end
  end

  it "renders the standard page, not the custom landing page, at the URL it redirects to" do
    create(:membership_purchase, link: product, purchaser: buyer, email: buyer.email, tier:)
    sign_in buyer

    get :show, params: { id: product.unique_permalink, native: "true", subscription_choice: "true", option: tier.external_id }

    expect(response).to be_successful
    expect(response.body).not_to include(%(src="/l/#{product.unique_permalink}/landing/embed"))
  end

  it "goes to checkout once the member chose a new subscription" do
    create(:membership_purchase, link: product, purchaser: buyer, email: buyer.email, tier:)
    sign_in buyer

    buy(force_new_subscription: "true")

    expect(response.location).to include("/checkout")
    expect(redirect_query).to include("force_new_subscription" => "true", "product" => product.unique_permalink)
  end

  it "still goes to checkout for a signed-in buyer with no membership" do
    sign_in buyer

    buy

    expect(response.location).to include("/checkout")
  end

  it "still goes to checkout for a signed-out visitor" do
    buy

    expect(response.location).to include("/checkout")
  end
end
