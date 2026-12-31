# frozen_string_literal: true

require "spec_helper"
require "shared_examples/sellers_base_controller_concern"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe Bundles::ContentController, inertia: true do
  let(:seller) { create(:named_seller, :eligible_for_service_products) }
  let(:bundle) { create(:product, :bundle, user: seller, price_cents: 2000) }

  include_context "with user signed in as admin for seller"

  describe "GET edit" do
    it "renders the Bundles/Content/Edit Inertia component with expected props" do
      get :edit, params: { bundle_id: bundle.external_id }
      expect(response).to be_successful
      expect(inertia.component).to eq("Bundles/Content/Edit")
      expect(controller.send(:page_title)).to eq(bundle.name)

      expect(inertia.props[:id]).to eq(bundle.external_id)
      expect(inertia.props[:unique_permalink]).to eq(bundle.unique_permalink)
      expect(inertia.props[:bundle][:name]).to eq(bundle.name)
      expect(inertia.props[:bundle][:price_cents]).to eq(bundle.price_cents)
      expect(inertia.props[:bundle][:products]).to be_an(Array)
      expect(inertia.props[:products_count]).to be_a(Integer)
    end
  end

  describe "PUT update" do
    let(:product) { create(:product, user: seller) }
    let(:versioned_product) { create(:product_with_digital_versions, user: seller) }
    let!(:purchase) { create(:purchase, link: bundle, is_bundle_purchase: true) }

    it_behaves_like "authorize called for action", :put, :update do
      let(:policy_klass) { LinkPolicy }
      let(:record) { bundle }
      let(:request_params) { { bundle_id: bundle.external_id } }
    end

    before { index_model_records(Purchase) }

    it "uses the printed edition's shipping settings after converting a physical product" do
      Feature.activate_user(:printed_editions, seller)
      original = create(:physical_product, user: seller)
      original.shipping_destinations << create(:shipping_destination, country_code: "CA", one_item_rate_cents: 9_00)
      product.shipping_destinations << create(:shipping_destination, country_code: "US", one_item_rate_cents: 5_00)
      paperback = create(:variant, variant_category: create(:variant_category, link: product), is_printed_edition: true)

      put :update, params: {
        bundle_id: original.external_id,
        products: [{ product_id: product.external_id, variant_id: paperback.external_id, quantity: 1, position: 0 }],
      }

      expect(original.reload).to be_is_bundle
      expect(original.printed_bundle_products.sole.variant).to eq(paperback)
      expect(original.shippable_country_codes).to eq(["US"])
      expect(original.shipping_cents_to("US", quantity: 1, printed_edition: true)).to eq(5_00)
      expect(original.bundle_products_for_earlier_buyers).to be_empty
    end

    it "updates bundle products and redirects" do
      expect do
        put :update, params: {
          bundle_id: bundle.external_id,
          products: [
            {
              product_id: bundle.bundle_products.first.product.external_id,
              variant_id: nil,
              quantity: 3,
            },
            {
              product_id: product.external_id,
              quantity: 1,
            },
            {
              product_id: versioned_product.external_id,
              variant_id: versioned_product.alive_variants.first.external_id,
              quantity: 2,
            }
          ]
        }
        bundle.reload
      end.to change { bundle.has_outdated_purchases }.from(false).to(true)

      expect(response).to redirect_to(edit_bundle_content_path(bundle.external_id))
      expect(flash[:notice]).to eq("Changes saved!")

      deleted_bundle_products = bundle.bundle_products.deleted
      expect(deleted_bundle_products.first.deleted_at).to be_present

      new_bundle_products = bundle.bundle_products.alive
      expect(new_bundle_products.first.product).to eq(bundle.bundle_products.first.product)
      expect(new_bundle_products.first.variant).to be_nil
      expect(new_bundle_products.first.bundle).to eq(bundle)
      expect(new_bundle_products.first.quantity).to eq(3)
      expect(new_bundle_products.first.deleted_at).to be_nil

      expect(new_bundle_products.second.product).to eq(product)
      expect(new_bundle_products.second.variant).to be_nil
      expect(new_bundle_products.second.bundle).to eq(bundle)
      expect(new_bundle_products.second.quantity).to eq(1)
      expect(new_bundle_products.second.deleted_at).to be_nil

      expect(new_bundle_products.third.product).to eq(versioned_product)
      expect(new_bundle_products.third.variant).to eq(versioned_product.alive_variants.first)
      expect(new_bundle_products.third.bundle).to eq(bundle)
      expect(new_bundle_products.third.quantity).to eq(2)
      expect(new_bundle_products.third.deleted_at).to be_nil
    end

    it "returns an error instead of raising when products is keyed by index" do
      expect do
        put :update, params: {
          bundle_id: bundle.external_id,
          products: {
            "0" => { product_id: product.external_id, quantity: 1 }
          }
        }
      end.to_not change { bundle.reload.bundle_products.alive.count }

      expect(response).to redirect_to(edit_bundle_content_path(bundle.external_id))
      expect(flash[:alert]).to eq("Products must be an array.")
    end

    it "does not raise when a keyed products param arrives for a bundle with no products yet" do
      converting_product = create(:product, user: seller, price_cents: 2000, is_bundle: true, native_type: Link::NATIVE_TYPE_BUNDLE)

      put :update, params: {
        bundle_id: converting_product.external_id,
        products: { "0" => { product_id: product.external_id, quantity: 1 } }
      }

      expect(response).to redirect_to(edit_bundle_content_path(converting_product.external_id))
      expect(flash[:alert]).to eq("Products must be an array.")
      expect(converting_product.reload.bundle_products.count).to eq(0)
    end

    it "keeps a supplied redirect on the Gumroad host" do
      put :update, params: {
        bundle_id: bundle.external_id,
        redirect_to: "https://evil.example/phish",
        products: [{ product_id: bundle.bundle_products.first.product.external_id, quantity: 1 }]
      }

      expect(response).to redirect_to("/phish")
    end

    context "adding a call to a bundle" do
      let(:call_product) { create(:call_product, user: seller) }

      it "does not make any changes to the bundle and returns an error" do
        expect do
          put :update, params: {
            bundle_id: bundle.external_id,
            products: [
              {
                product_id: call_product.external_id,
                variant_id: call_product.variants.first.external_id,
                quantity: 1
              },
              { product_id: product.external_id, quantity: 1, },
            ]
          }
          bundle.reload
        end.to_not change { bundle.bundle_products.count }

        expect(response).to redirect_to(edit_bundle_content_path(bundle.external_id))
        expect(flash[:alert]).to eq("Validation failed: A call product cannot be added to a bundle")
      end
    end

    context "when adding a product with a single alive variant and no variant_id" do
      let(:product_with_single_alive_variant) { create(:product_with_digital_versions, user: seller) }

      before do
        product_with_single_alive_variant.alive_variants.last.mark_deleted!
      end

      it "updates bundle products successfully" do
        put :update, params: {
          bundle_id: bundle.external_id,
          products: [
            {
              product_id: product_with_single_alive_variant.external_id,
              quantity: 1,
            }
          ]
        }

        expect(response).to redirect_to(edit_bundle_content_path(bundle.external_id))
        expect(flash[:notice]).to eq("Changes saved!")

        updated_bundle_product = bundle.reload.bundle_products.alive.find_by(product_id: product_with_single_alive_variant.id)
        expect(updated_bundle_product).to be_present
        expect(updated_bundle_product.variant).to be_nil
      end
    end

    context "when there is a validation error" do
      let(:published_bundle) do
        bundle = create(:product, :bundle, user: seller, price_cents: 2000, draft: false)
        create(:bundle_product, bundle: bundle, product: product)
        bundle.reload
      end

      it "returns the error message when published bundle has no products" do
        put :update, params: {
          bundle_id: published_bundle.external_id,
          products: []
        }

        expect(response).to redirect_to(edit_bundle_content_path(published_bundle.external_id))
        expect(flash[:alert]).to eq("Bundles must have at least one product.")
      end
    end

    it "does not publish a bundle Gumroad has put on a sales hold" do
      bundle.hold_sales!(seller:, held_by: create(:admin_user))

      put :update, params: {
        bundle_id: bundle.external_id,
        products: [{ product_id: bundle.bundle_products.first.product.external_id, quantity: 1 }],
        publish: true
      }

      expect(response).to redirect_to(edit_bundle_content_path(bundle.external_id))
      expect(flash[:alert]).to eq(Link::UNPUBLISHED_BY_ADMIN_MESSAGE)
      expect(bundle.reload.purchase_disabled_at).to be_present
    end

    context "when the product is not a bundle" do
      let(:product) { create(:product, user: seller) }
      let(:member_product) { bundle.bundle_products.first.product }

      def convert(product, to: member_product)
        put :update, params: {
          bundle_id: product.external_id,
          products: [{ product_id: to.external_id, quantity: 1 }]
        }
      end

      context "when its only membership belongs to a deleted bundle" do
        let(:deleted_bundle) { create(:product, :bundle, user: seller) }
        let!(:stale_membership) { create(:bundle_product, bundle: deleted_bundle, product:) }

        before { deleted_bundle.delete! }

        # The seller has no route to a deleted bundle's editor, so the membership it left behind can
        # never be released; treating it as a live one blocks the conversion permanently.
        it "converts the product to a bundle" do
          convert(product)

          expect(response).to redirect_to(edit_bundle_content_path(product.external_id))
          expect(flash[:notice]).to eq("Changes saved!")
          expect(product.reload.is_bundle).to eq(true)
          expect(product.native_type).to eq(Link::NATIVE_TYPE_BUNDLE)
        end
      end

      context "when its membership belongs to a live bundle" do
        let!(:membership) { create(:bundle_product, bundle:, product:) }

        it "refuses the conversion" do
          convert(product)

          expect(flash[:alert]).to eq("This product cannot be converted to a bundle because it is already part of a bundle.")
          expect(product.reload.is_bundle).to eq(false)
        end
      end
    end
  end

  describe "PUT update_purchases_content" do
    it "updates the purchases content and redirects" do
      bundle.update!(has_outdated_purchases: true)
      put :update_purchases_content, params: { bundle_id: bundle.external_id }
      expect(bundle.reload.has_outdated_purchases).to be(false)
      expect(response).to redirect_to(edit_bundle_content_path(bundle.external_id))
      expect(flash[:notice]).to eq("Queued an update to the content of all outdated purchases.")
      expect(UpdateBundlePurchasesContentJob).to have_enqueued_sidekiq_job(bundle.id, false)
    end

    it "lets the seller include earlier buyers after a normal update" do
      create(:purchase, link: bundle, created_at: 1.year.ago)
      bundle.update!(has_outdated_purchases: false)

      put :update_purchases_content, params: { bundle_id: bundle.external_id, include_pre_bundle_purchases: true }

      expect(UpdateBundlePurchasesContentJob).to have_enqueued_sidekiq_job(bundle.id, true)
    end

    it "does not treat an unknown option as consent" do
      bundle.update!(has_outdated_purchases: true)
      put :update_purchases_content, params: { bundle_id: bundle.external_id, include_pre_bundle_purchases: "no" }
      expect(UpdateBundlePurchasesContentJob).to have_enqueued_sidekiq_job(bundle.id, false)
    end

    it "includes customers from before the bundle when the seller chooses to" do
      bundle.update!(has_outdated_purchases: true)
      put :update_purchases_content, params: { bundle_id: bundle.external_id, include_pre_bundle_purchases: true }
      expect(UpdateBundlePurchasesContentJob).to have_enqueued_sidekiq_job(bundle.id, true)
    end
  end

  describe "POST remove_text" do
    let(:request_params) { { bundle_id: bundle.external_id } }

    before do
      Feature.activate_user(:bundle_pages, seller)
      create(:product_rich_content, entity: bundle)
    end

    it_behaves_like "authorize called for action", :post, :remove_text do
      let(:policy_klass) { LinkPolicy }
      let(:record) { bundle }
    end

    it "removes the text of the bundle's page" do
      post :remove_text, params: request_params

      expect(response).to be_successful
      expect(response.parsed_body).to eq("success" => true)
      expect(bundle.reload.alive_rich_contents).to be_empty
    end

    {
      "the seller has no bundle pages" => -> { Feature.deactivate_user(:bundle_pages, seller) },
      "the product is not a bundle" => -> { bundle.update!(is_bundle: false) },
    }.each do |reason, change|
      it "keeps the text when #{reason}" do
        instance_exec(&change)

        expect { post :remove_text, params: request_params }.to raise_error(ActionController::RoutingError)

        expect(bundle.reload.alive_rich_contents).to be_present
      end
    end
  end
end
