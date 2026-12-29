# frozen_string_literal: false

require "spec_helper"
require "inertia_rails/rspec"

describe Purchases::ProductController, type: :controller, inertia: true do
  let(:purchase) { create(:purchase) }
  let(:product) { purchase.link }
  let(:seller) { product.user }

  describe "GET show" do
    it "renders the Inertia component with all required props" do
      get :show, params: { purchase_id: purchase.external_id }

      expect(response).to be_successful
      expect_inertia.to render_component "Purchases/Product/Show"

      expect(inertia.props[:custom_styles]).to eq(seller.seller_profile.custom_styles.to_s)
      expect(inertia.props[:product][:id]).to eq(product.external_id)
      expect(inertia.props[:product][:name]).to eq(product.name)
      expect(inertia.props[:product][:long_url]).to eq(product.long_url)
      expect(inertia.props[:product][:currency_code]).to eq(product.price_currency_type.downcase)
      expect(inertia.props[:product][:price_cents]).to eq(product.price_cents)

      expect(inertia.props[:product][:seller][:name]).to eq(seller.display_name)
    end

    it "does not show a membership length choice the seller added after the purchase", :versioning do
      product = travel_to(1.hour.ago) { create(:membership_product, duration_in_months: 12) }
      Feature.activate_user(:membership_length_choice, product.user)
      purchase = travel_to(30.minutes.ago) do
        create(:membership_purchase, link: product, subscription: create(:subscription, link: product, charge_occurrence_count: 12))
      end
      product.update!(membership_length_choice_enabled: true, membership_renews_by_default: true)

      get :show, params: { purchase_id: purchase.external_id }

      expect(inertia.props[:product][:duration_in_months]).to eq(12)
      expect(inertia.props[:product][:membership_length_choice]).to be_nil
    end

    it "404s for an invalid purchase id" do
      expect do
        get :show, params: { purchase_id: "1234" }
      end.to raise_error(ActionController::RoutingError)
    end

    it "adds X-Robots-Tag response header to avoid page indexing" do
      get :show, params: { purchase_id: purchase.external_id }

      expect(response).to be_successful
      expect(response.headers["X-Robots-Tag"]).to eq("noindex")
    end
  end
end
