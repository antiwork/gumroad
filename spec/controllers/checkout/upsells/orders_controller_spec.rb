# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"

describe Checkout::Upsells::OrdersController do
  it_behaves_like "inherits from Sellers::BaseController"

  let(:seller) { create(:named_seller) }
  let(:product) { create(:product_with_digital_versions, user: seller) }
  let!(:version_upgrade) { create(:upsell, seller:, product:) }
  let!(:add_on) { create(:upsell, seller:, cross_sell: true, selected_products: [product]) }
  let!(:replacement) { create(:upsell, seller:, cross_sell: true, replace_selected_products: true, selected_products: [product]) }
  let!(:deleted_upsell) { create(:upsell, seller:, cross_sell: true, deleted_at: Time.current) }
  let!(:content_upsell) { create(:upsell, seller:, cross_sell: true, is_content_upsell: true) }
  let!(:other_sellers_upsell) { create(:upsell, cross_sell: true) }

  include_context "with user signed in as marketing for seller"

  before { Feature.activate_user(:checkout_upsell_order, seller) }

  describe "GET show" do
    def listed_ids
      get :show, as: :json
      response.parsed_body["upsells"].pluck("id")
    end

    it_behaves_like "authorize called for action", :get, :show do
      let(:policy_klass) { Checkout::UpsellPolicy }
      let(:policy_method) { :reorder? }
      let(:record) { Upsell }
      let(:request_format) { :json }
    end

    it "lists the seller's checkout upsells in the order checkout uses by default" do
      expect(listed_ids).to eq([replacement, add_on, version_upgrade].map(&:external_id))
    end

    it "lists the upsells the seller placed first, then the others in the default order" do
      seller.update!(checkout_upsell_order: [version_upgrade.id])

      expect(listed_ids).to eq([version_upgrade, replacement, add_on].map(&:external_id))
    end

    it "does not run more queries for more upsells" do
      get :show, as: :json
      queries = count_queries { get :show, as: :json }

      create_list(:upsell, 2, seller:, cross_sell: true, selected_products: [product])

      expect(count_queries { get :show, as: :json }).to eq(queries)
      expect(response.parsed_body["upsells"].size).to eq(5)
    end

    it "404s while the feature is off" do
      Feature.deactivate_user(:checkout_upsell_order, seller)

      expect { get :show, as: :json }.to raise_error(ActionController::RoutingError)
    end
  end

  describe "PUT update" do
    it_behaves_like "authorize called for action", :put, :update do
      let(:policy_klass) { Checkout::UpsellPolicy }
      let(:policy_method) { :reorder? }
      let(:record) { Upsell }
      let(:request_params) { { upsell_ids: [add_on.external_id] } }
      let(:request_format) { :json }
    end

    it "saves the order" do
      new_order = [add_on, version_upgrade, replacement]

      put :update, params: { upsell_ids: new_order.map(&:external_id) }, as: :json

      expect(response).to have_http_status(:no_content)
      expect(seller.reload.checkout_upsell_order).to eq(new_order.map(&:id))
    end

    it "leaves out everything that is not a checkout upsell of the seller" do
      upsells = [other_sellers_upsell, version_upgrade, deleted_upsell, content_upsell, add_on, version_upgrade]

      put :update, params: { upsell_ids: ["unknown", *upsells.map(&:external_id)] }, as: :json

      expect(seller.reload.checkout_upsell_order).to eq([version_upgrade.id, add_on.id])
    end

    it "keeps the saved order when the request has none" do
      seller.update!(checkout_upsell_order: [add_on.id])

      expect { put :update, as: :json }.to raise_error(ActionController::ParameterMissing)
      expect(seller.reload.checkout_upsell_order).to eq([add_on.id])
    end

    it "404s while the feature is off" do
      Feature.deactivate_user(:checkout_upsell_order, seller)

      expect { put :update, params: { upsell_ids: [add_on.external_id] }, as: :json }.to raise_error(ActionController::RoutingError)
      expect(seller.reload.checkout_upsell_order).to eq([])
    end
  end
end
