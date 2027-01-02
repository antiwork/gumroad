# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe Library::WelcomesController, type: :controller, inertia: true do
  it_behaves_like "inherits from Sellers::BaseController"

  let(:buyer) { create(:user) }

  describe "GET show" do
    context "when signed in" do
      before { sign_in buyer }

      it_behaves_like "authorize called for action", :get, :show do
        let(:record) { Purchase }
        let(:policy_klass) { PurchasePolicy }
        let(:policy_method) { :index? }
      end

      it "shows the products that are already in the library" do
        purchase = create(:purchase, purchaser: buyer, email: buyer.email)

        get :show

        expect(response).to be_successful
        expect(inertia).to render_component("Library/Welcome")
        expect(inertia.props[:products]).to eq([{ id: purchase.external_id, thumbnail_url: nil, native_type: "digital" }])
        expect(inertia.props[:ready]).to eq(true)
      end

      it "says that the library is not ready while a purchase still has to join it" do
        create(:purchase, purchaser: buyer, email: buyer.email)
        create(:purchase, purchaser: nil, email: buyer.email)

        get :show

        expect(inertia.props[:ready]).to eq(false)
      end

      it "opens the library when there is nothing to build" do
        create(:refunded_purchase, purchaser: buyer, email: buyer.email)

        get :show

        expect(response).to redirect_to library_url
      end

      it "leaves an unconfirmed account to the library" do
        create(:purchase, purchaser: buyer, email: buyer.email)
        buyer.update!(confirmed_at: nil)

        get :show

        expect(response).to redirect_to library_url
      end
    end

    it "asks a visitor to log in" do
      get :show

      expect(response).to redirect_to login_url(next: library_welcome_path)
    end
  end
end
