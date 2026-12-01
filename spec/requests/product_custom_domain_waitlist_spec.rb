# frozen_string_literal: true

require "spec_helper"

# The native "Notify me" form on a product page posts to /follow. A product-owned
# custom domain (a CustomDomain carrying a product and no user) matches
# ProductCustomDomainConstraint, not UserCustomDomainConstraint, so the route has
# to be drawn inside that block too. Without it the form's POST 404s and the page
# shows "Something went wrong" while the same page works on the gumroad.com host.
describe "waitlist signup on a product-owned custom domain", type: :request do
  let(:seller) { create(:user, username: "waitlistseller", user_risk_state: "compliant") }
  let!(:product) { create(:product, user: seller, waitlist_enabled: true, purchase_disabled_at: Time.current) }
  let!(:custom_domain) { create(:custom_domain, :with_product, product:, domain: "waitlist-product.example.com") }

  it "accepts the native waitlist form's POST on the product's own domain" do
    expect do
      post "http://waitlist-product.example.com/follow",
           params: { seller_id: seller.external_id, product_id: product.external_id, email: "fan@example.com" },
           headers: { "Accept" => "application/json" }
    end.to change { WaitlistEntry.count }.by(1)

    expect(response).to be_successful
    expect(response.parsed_body["success"]).to be(true)
  end
end
