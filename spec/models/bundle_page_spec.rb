# frozen_string_literal: true

require "spec_helper"

describe "The page of a bundle with its own files" do
  let(:bundle) { create(:product, :bundle) }
  let(:purchase) { create(:purchase, link: bundle, is_bundle_purchase: true) }

  describe Link do
    describe "#has_bundle_page?" do
      it "needs a file of the bundle itself and the seller's flag" do
        expect(bundle.has_bundle_page?).to be(false)

        own_file = create(:product_file, link: bundle)
        expect(bundle.has_bundle_page?).to be(false)

        Feature.activate_user(:bundle_pages, bundle.user)
        expect(bundle.has_bundle_page?).to be(true)

        own_file.mark_deleted!
        expect(bundle.has_bundle_page?).to be(false)
      end

      it "leaves out a product that is not a bundle" do
        product = create(:product_file, link: create(:product)).link
        Feature.activate_user(:bundle_pages, product.user)

        expect(product.has_bundle_page?).to be(false)
      end
    end
  end

  describe Purchase do
    describe "#purchase_response" do
      it "lists the bundle's products in the order the seller gave them" do
        purchase.create_artifacts_and_send_receipt!
        first, second = bundle.bundle_products.to_a
        first.update!(position: 1)
        second.update!(position: 0)

        expect(purchase.reload.purchase_response[:bundle_products].map { _1[:id] }).to eq([second, first].map { _1.product.external_id })
      end
    end

    describe "#opens_bundle_page?" do
      it "is true for a purchase of a bundle with a page, and not for one without" do
        expect(purchase.opens_bundle_page?).to be(false)

        create(:product_file, link: bundle)
        Feature.activate_user(:bundle_pages, bundle.user)

        expect(purchase.opens_bundle_page?).to be(true)
        expect(create(:purchase, link: bundle).opens_bundle_page?).to be(false)
      end

      it "is true for a purchase made before the product became a bundle" do
        purchase.update_columns(created_at: 1.year.ago)

        expect(purchase.opens_bundle_page?).to be(true)
      end
    end

    describe "#purchase_info" do
      it "tells the checkout whether the bundle has a page to open" do
        purchase.create_artifacts_and_send_receipt!
        expect(purchase.purchase_info).to include(has_bundle_page: false)

        create(:product_file, link: bundle)
        Feature.activate_user(:bundle_pages, bundle.user)
        expect(purchase.purchase_info).to include(has_bundle_page: true)
        expect(create(:purchase).purchase_info).not_to have_key(:has_bundle_page)
      end
    end
  end
end
