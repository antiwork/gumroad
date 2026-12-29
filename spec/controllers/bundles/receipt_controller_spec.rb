# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe Bundles::ReceiptController, inertia: true do
  let(:seller) { create(:named_seller) }
  let(:bundle) { create(:product, :bundle, user: seller, draft: false) }

  include_context "with user signed in as admin for seller"

  before { Feature.activate_user(:bundle_combined_receipt, seller) }

  describe "GET edit" do
    it_behaves_like "authorize called for action", :get, :edit do
      let(:policy_klass) { LinkPolicy }
      let(:record) { bundle }
      let(:request_params) { { bundle_id: bundle.external_id } }
    end

    it "renders the Bundles/Receipt/Edit Inertia component" do
      get :edit, params: { bundle_id: bundle.external_id }

      expect(response).to be_successful
      expect(inertia.component).to eq("Bundles/Receipt/Edit")
      expect(controller.send(:page_title)).to eq(bundle.name)
      expect(inertia.props[:id]).to eq(bundle.external_id)
      expect(inertia.props[:combined_receipt_enabled]).to eq(false)
    end

    it "redirects to the product tab when the feature is off" do
      Feature.deactivate_user(:bundle_combined_receipt, seller)

      get :edit, params: { bundle_id: bundle.external_id }

      expect(response).to redirect_to(edit_bundle_product_path(bundle.external_id))
    end
  end

  describe "PUT update" do
    it_behaves_like "authorize called for action", :put, :update do
      let(:policy_klass) { LinkPolicy }
      let(:record) { bundle }
      let(:request_params) { { bundle_id: bundle.external_id } }
    end

    it "saves the receipt settings" do
      put :update, params: { bundle_id: bundle.external_id, combined_receipt_enabled: true, custom_receipt_text: "Welcome", custom_view_content_button_text: "Start here" }

      expect(response).to redirect_to(edit_bundle_receipt_path(bundle.external_id))
      expect(flash[:notice]).to eq("Changes saved!")
      expect(bundle.reload).to have_attributes(combined_receipt_enabled: true, custom_receipt_text: "Welcome", custom_view_content_button_text: "Start here")
    end

    it "clears the setting and the texts" do
      bundle.update!(combined_receipt_enabled: true, custom_receipt_text: "Welcome", custom_view_content_button_text: "Start here")

      put :update, params: { bundle_id: bundle.external_id, combined_receipt_enabled: false, custom_receipt_text: "", custom_view_content_button_text: "" }

      expect(bundle.reload).to have_attributes(combined_receipt_enabled: false, custom_receipt_text: nil, custom_view_content_button_text: nil)
    end

    it "saves and goes to the tab the seller opened" do
      put :update, params: { bundle_id: bundle.external_id, custom_receipt_text: "Welcome", redirect_to: edit_bundle_share_path(bundle.external_id) }

      expect(response).to redirect_to(edit_bundle_share_path(bundle.external_id))
      expect(bundle.reload.custom_receipt_text).to eq("Welcome")
    end

    it "shows the validation error and saves nothing when the button text is too long" do
      put :update, params: { bundle_id: bundle.external_id, combined_receipt_enabled: true, custom_view_content_button_text: "a" * (Product::Validations::MAX_VIEW_CONTENT_BUTTON_TEXT_LENGTH + 1) }

      expect(response).to redirect_to(edit_bundle_receipt_path(bundle.external_id))
      expect(flash[:alert]).to be_present
      expect(bundle.reload.combined_receipt_enabled).to eq(false)
    end

    it "saves the changes and unpublishes" do
      put :update, params: { bundle_id: bundle.external_id, custom_receipt_text: "Welcome", unpublish: true }

      expect(response).to redirect_to(edit_bundle_content_path(bundle.external_id))
      expect(flash[:notice]).to eq("Unpublished!")
      expect(bundle.reload.published?).to eq(false)
      expect(bundle.custom_receipt_text).to eq("Welcome")
    end

    it "saves nothing when the feature is off" do
      Feature.deactivate_user(:bundle_combined_receipt, seller)

      put :update, params: { bundle_id: bundle.external_id, combined_receipt_enabled: true }

      expect(response).to redirect_to(edit_bundle_product_path(bundle.external_id))
      expect(bundle.reload.combined_receipt_enabled).to eq(false)
    end
  end
end
