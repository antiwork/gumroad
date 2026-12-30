# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"
require "shared_examples/with_sorting_and_pagination"
require "inertia_rails/rspec"

describe Products::ArchivedController, inertia: true do
  render_views

  it_behaves_like "inherits from Sellers::BaseController"

  let(:seller) { create(:named_seller) }

  include_context "with user signed in as admin for seller"

  let!(:membership) { create(:membership_product, user: seller, name: "normal_membership") }
  let!(:archived_membership) { create(:membership_product, user: seller, name: "archived_membership", archived: true) }
  let!(:deleted_membership) { create(:membership_product, user: seller, name: "deleted_membership", archived: true, deleted_at: Time.current) }
  let!(:other_membership) { create(:membership_product, name: "other_membership") }

  let!(:product) { create(:product, user: seller, name: "normal_product") }
  let!(:archived_product) { create(:product, user: seller, name: "archived_product", archived: true) }
  let!(:deleted_product) { create(:product, user: seller, name: "deleted_product", archived: true, deleted_at: Time.current) }
  let!(:other_product) { create(:product, name: "other_product") }

  describe "GET index" do
    it_behaves_like "authorize called for action", :get, :index do
      let(:record) { Link }
      let(:policy_klass) { Products::Archived::LinkPolicy }
      let(:policy_method) { :index? }
    end

    it "renders the Products/Archived/Index component with correct props" do
      get :index

      expect(response).to have_http_status(:ok)
      expect(controller.send(:page_title)).to eq("Archived products")
      expect(inertia).to render_component("Products/Archived/Index")
      expect(inertia.props).to include(:can_create_product)
      expect(inertia.props).not_to include(:products_data, :memberships_data)

      request.headers["X-Inertia"] = "true"
      request.headers["X-Inertia-Partial-Data"] = "products_data,memberships_data"
      request.headers["X-Inertia-Partial-Component"] = "Products/Archived/Index"
      get :index

      expect(inertia.props["products_data"]).to include("products", "pagination", "sort")
      expect(inertia.props["memberships_data"]).to include("memberships", "pagination", "sort")
    end

    context "when there are no archived products" do
      before do
        archived_membership.update!(archived: false)
        archived_product.update!(archived: false)
      end

      it "redirects to products page" do
        get :index

        expect(response).to redirect_to(products_url)
      end

      it "does not redirect when a tag is present" do
        get :index, params: { tag: "icons" }

        expect(response).to be_successful
      end

      it "does not redirect when a search query is present" do
        get :index, params: { query: "anything" }

        expect(response).to have_http_status(:ok)
        expect(inertia).to render_component("Products/Archived/Index")
      end
    end

    context "when a search query matches no archived products" do
      it "keeps the seller on the archived page instead of redirecting to the products page" do
        get :index, params: { query: "no-such-archived-product" }

        expect(response).to have_http_status(:ok)
        expect(inertia).to render_component("Products/Archived/Index")
        expect(response.body).to include("no-such-archived-product")
      end
    end
  end

  describe "POST create" do
    it_behaves_like "authorize called for action", :post, :create do
      let(:record) { membership }
      let(:request_params) { { id: membership.unique_permalink } }
      let(:policy_klass) { Products::Archived::LinkPolicy }
      let(:request_format) { :json }
    end

    it "archives and unpublishes the product" do
      expect(membership.purchase_disabled_at).to be_nil

      post :create, params: { id: membership.unique_permalink }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({ "success" => true })
      membership.reload
      expect(membership.archived?).to be(true)
      expect(membership.purchase_disabled_at).to be_present
    end

    context "when the product's stored price is above the $999,999.99 maximum" do
      let!(:over_maximum_product) do
        product = create(:product, user: seller, price_cents: 9_900)
        Price.where(link_id: product.id).update_all(price_cents: 100_000_000)
        product.reload
      end

      it "archives successfully" do
        post :create, params: { id: over_maximum_product.unique_permalink }, as: :json

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq({ "success" => true })
        over_maximum_product.reload
        expect(over_maximum_product.archived?).to be(true)
        expect(over_maximum_product.purchase_disabled_at).to be_present
      end
    end

    context "when archiving a call product without durations" do
      let(:call_product) do
        seller.update_column(:created_at, User::MIN_AGE_FOR_SERVICE_PRODUCTS.ago - 1.day)
        create(:call_product, user: seller)
      end

      before do
        call_product.variant_categories.first.variants.destroy_all
      end

      it "archives successfully" do
        post :create, params: { id: call_product.unique_permalink }, as: :json

        expect(response).to have_http_status(:ok)
        expect(call_product.reload.archived?).to be(true)
      end
    end

    context "when archiving a product with empty variant categories" do
      let(:product_with_versions) { create(:product, user: seller) }

      before do
        create(:variant_category, link: product_with_versions)
      end

      it "archives successfully" do
        post :create, params: { id: product_with_versions.unique_permalink }, as: :json

        expect(response).to have_http_status(:ok)
        expect(product_with_versions.reload.archived?).to be(true)
      end
    end

    it "does not change purchase_disabled_at on an already unpublished product" do
      original_disabled_at = 1.week.ago.floor
      membership.update!(purchase_disabled_at: original_disabled_at)

      post :create, params: { id: membership.unique_permalink }, as: :json

      expect(response).to have_http_status(:ok)
      membership.reload
      expect(membership.archived?).to be(true)
      expect(membership.purchase_disabled_at).to eq(original_disabled_at)
    end
  end

  describe "DELETE destroy" do
    before do
      membership.update!(archived: true)
    end

    it_behaves_like "authorize called for action", :delete, :destroy do
      let(:record) { membership }
      let(:request_params) { { id: membership.unique_permalink } }
      let(:policy_klass) { Products::Archived::LinkPolicy }
      let(:request_format) { :json }
    end

    it "unarchives the product" do
      delete :destroy, params: { id: membership.unique_permalink }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({ "success" => true, "archived_products_count" => seller.archived_products_count })
      expect(membership.reload.archived?).to be(false)
    end

    context "when unarchiving would violate validation" do
      let(:eligible_seller) { create(:user, :eligible_for_service_products) }
      let!(:archived_coffee) { create(:product, user: eligible_seller, native_type: Link::NATIVE_TYPE_COFFEE, archived: true) }
      let!(:active_coffee) { create(:product, user: eligible_seller, native_type: Link::NATIVE_TYPE_COFFEE) }

      before do
        sign_in eligible_seller
      end

      it "returns validation error" do
        delete :destroy, params: { id: archived_coffee.unique_permalink }, as: :json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to eq({ "success" => false, "errors" => ["You can only have one coffee product."] })
        expect(archived_coffee.reload.archived?).to be(true)
      end
    end
  end
end
