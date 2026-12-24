# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"

describe ImportedCustomersController do
  let(:seller) { create(:named_user) }

  describe "GET index" do
    include_context "with user signed in as admin for seller"

    before do
      @product = create(:product, user: seller)
      35.times do
        create(:purchase, link: @product)
      end
      35.times do
        create(:imported_customer, link_id: @product.id, importing_user: seller)
      end
    end

    it_behaves_like "authorize called for action", :get, :index do
      let(:record) { ImportedCustomer }
    end

    it "returns the correct number of imported customers on first page" do
      get :index, params: { link_id: @product.unique_permalink, page: 0 }
      expect(response.parsed_body["customers"].length).to eq 20
      expect(response.parsed_body["begin_loading_imported_customers"]).to eq true
    end

    it "returns the correct number of imported customers on last page" do
      get :index, params: { link_id: @product.unique_permalink, page: 1 }
      expect(response.parsed_body["customers"].length).to eq 15
      expect(response.parsed_body["begin_loading_imported_customers"]).to eq true
    end

    # `?page[]=1` and `?page[a]=1` arrive as an Array or ActionController::Parameters, where
    # `to_i` does not exist, so the request 500'd. The page is a scalar in every URL the
    # client builds, so a non-scalar is not one to honour.
    { "an array" => ["1"], "a hash" => { "a" => "1" } }.each do |label, shape|
      it "answers the first page when page arrives as #{label}" do
        get :index, params: { link_id: @product.unique_permalink, page: shape }

        expect(response).to be_successful
        expect(response.parsed_body["customers"].length).to eq 20
      end
    end
  end

  describe "DELETE destroy" do
    include_context "with user signed in as admin for seller"

    let(:imported_customer) { create(:imported_customer, importing_user: seller) }

    it_behaves_like "authorize called for action", :delete, :destroy do
      let(:record) { imported_customer }
      let(:request_params) { { id: imported_customer.external_id } }
    end

    # A stale audience table (or a replayed DELETE) can send an id this seller has no
    # imported customer for: `find_by_external_id` returns nil and authorizing nil raises
    # Pundit::NotDefinedError (NilClassPolicy). "Nothing to delete" is a plain failed delete.
    it "answers success: false when the id is not one of the seller's imported customers" do
      delete :destroy, params: { id: "qa-nonexistent-421768" }

      expect(response).to be_successful
      expect(response.parsed_body).to eq("success" => false)
    end

    it "answers success: false when the id belongs to another seller's imported customer" do
      other = create(:imported_customer)

      delete :destroy, params: { id: other.external_id }

      expect(response).to be_successful
      expect(response.parsed_body).to eq("success" => false)
      expect(other.reload.deleted_at).to be_nil
    end

    it "deletes the seller's own imported customer" do
      delete :destroy, params: { id: imported_customer.external_id }

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(true)
      expect(imported_customer.reload.deleted_at).to be_present
    end
  end
end
