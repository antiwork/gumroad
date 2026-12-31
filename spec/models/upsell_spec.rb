# frozen_string_literal: true

require "spec_helper"

describe Upsell do
  describe "validations" do
    context "when any products don't belong to the seller" do
      before do
        @upsell = build(:upsell, selected_products: [create(:product)])
      end

      it "adds an error" do
        expect(@upsell.valid?).to eq(false)
        expect(@upsell.errors.full_messages.first).to eq("All offered products must belong to the current seller.")
      end
    end

    context "when all products belong to the seller" do
      before do
        @seller = create(:user)
        @upsell = build(:upsell, selected_products: [create(:product, user: @seller)], seller: @seller)
      end

      it "doesn't add an error" do
        expect(@upsell.valid?).to eq(true)
      end
    end

    context "when the offered product doesn't belong to the seller" do
      before do
        @upsell = build(:upsell, product: create(:product))
      end

      it "adds an error" do
        expect(@upsell.valid?).to eq(false)
        expect(@upsell.errors.full_messages.first).to eq("You can't offer this product. Choose another one.")
      end
    end

    context "when the offered product belongs to the seller" do
      before do
        @seller = create(:user)
        @upsell = build(:upsell, product: create(:product, user: @seller), seller: @seller)
      end

      it "doesn't add an error" do
        expect(@upsell.valid?).to eq(true)
      end
    end

    context "when the offered product is a call" do
      before do
        @seller = create(:user, :eligible_for_service_products)
        @upsell = build(:upsell, product: create(:call_product, user: @seller), seller: @seller)
      end

      it "adds an error" do
        expect(@upsell.valid?).to eq(false)
        expect(@upsell.errors.full_messages.first).to eq("Calls cannot be offered as upsells.")
      end
    end

    context "when the offered variant doesn't belong to the the offered product" do
      before do
        @upsell = build(:upsell, variant: create(:variant))
      end

      it "adds an error" do
        expect(@upsell.valid?).to eq(false)
        expect(@upsell.errors.full_messages.first).to eq("The offered variant must belong to the offered product.")
      end
    end

    context "when the offered variant belongs to the offered product" do
      before do
        @seller = create(:user)
        @product = create(:product, user: @seller)
        @upsell = build(:upsell, product: @product, variant: create(:variant, variant_category: create(:variant_category, link: @product)), seller: @seller)
      end

      it "doesn't add an error" do
        expect(@upsell.valid?).to eq(true)
      end
    end

    context "when the offer code doesn't belong to the seller and the offered product" do
      before do
        @upsell = build(:upsell, offer_code: create(:offer_code))
      end

      it "adds an error" do
        expect(@upsell.valid?).to eq(false)
        expect(@upsell.errors.full_messages.first).to eq("The offer code must belong to the seller and the offered product.")
      end
    end

    context "when the offer code belongs to the seller and the offered product" do
      before do
        @seller = create(:user)
        @product = create(:product, user: @seller)
        @upsell = build(:upsell, product: @product, offer_code: create(:offer_code, user: @seller, products: [@product]), seller: @seller)
      end

      it "doesn't add an error" do
        expect(@upsell.valid?).to eq(true)
      end
    end

    context "when there is more than one upsell variant per selected variant" do
      before do
        @seller = create(:user)
        @product = create(:product, user: @seller)
        @selected_variant = create(:variant, variant_category: create(:variant_category, link: @product))
        @upsell = build(:upsell, seller: @seller, product: @product)
        create_list(:upsell_variant, 2, upsell: @upsell, selected_variant: @selected_variant)
      end

      it "adds an error" do
        expect(@upsell.valid?).to eq(false)
        expect(@upsell.errors.full_messages.first).to eq("The upsell cannot have more than one upsell variant per selected variant.")
      end
    end

    context "when there is only one upsell variant per selected variant" do
      before do
        @seller = create(:user)
        @upsell = build(:upsell, seller: @seller)
        create_list(:upsell_variant, 2, upsell: @upsell)
      end

      it "doesn't add an error" do
        expect(@upsell.valid?).to eq(true)
      end
    end

    context "when there is already an upsell for the product" do
      before do
        @seller = create(:user)
        @product = create(:product, user: @seller)
        @existing_upsell = create(:upsell, seller: @seller, product: @product)
        @upsell = build(:upsell, seller: @seller, product: @product)
      end

      it "adds an error" do
        expect(@upsell.valid?).to eq(false)
        expect(@upsell.errors.full_messages.first).to eq("You can only create one upsell per product.")
      end

      context "when `deleted_at` is set for the upsell" do
        before do
          @upsell.deleted_at = Time.current
        end

        it "doesn't add an error" do
          expect(@upsell.valid?).to eq(true)
        end
      end
    end

    context "when there isn't an upsell for the product" do
      before do
        @seller = create(:user)
        @product = create(:product, user: @seller)
        @existing_cross_sell = create(:upsell, cross_sell: true, seller: @seller, product: @product)
        @upsell = build(:upsell, seller: @seller, product: @product)
      end

      it "doesn't add an error" do
        expect(@upsell.valid?).to eq(true)
      end
    end
  end

  describe "#as_json" do
    let(:seller) { create(:named_seller) }
    let(:product1) { create(:product_with_digital_versions, user: seller, price_cents: 1000) }
    let(:product2) { create(:product_with_digital_versions, user: seller, price_cents: 500) }
    let!(:upsell1) { create(:upsell, product: product1, variant: product1.alive_variants.second, name: "Upsell 1", seller:, cross_sell: true, replace_selected_products: true) }
    let!(:upsell2) { create(:upsell, product: product2, offer_code: create(:offer_code, products: [product2], user: seller), name: "Upsell 2", seller:) }
    let!(:upsell2_variant) { create(:upsell_variant, upsell: upsell2, selected_variant: product2.alive_variants.first, offered_variant: product2.alive_variants.second) }

    before do
      build_list :product, 5 do |product, i|
        product.name = "Product #{i}"
        create_list(:upsell_purchase, 2, upsell: upsell1, selected_product: product)
        upsell1.selected_products << product
      end

      create_list(:upsell_purchase, 20, upsell: upsell2, selected_product: product2, upsell_variant: upsell2_variant)
    end

    it "returns the upsell encoded in an object" do
      expect(upsell1.as_json).to eq(
        {
          description: "This offer will only last for a few weeks.",
          id: upsell1.external_id,
          name: "Upsell 1",
          text: "Take advantage of this excellent offer!",
          cross_sell: true,
          replace_selected_products: true,
          offer_matching_version: false,
          universal: false,
          paused: false,
          discount: nil,
          product: {
            id: product1.external_id,
            currency_type: "usd",
            name: "The Works of Edgar Gumstein",
            variant: {
              id: product1.alive_variants.second.external_id,
              name: "Untitled 2"
            },
          },
          selected_products: [
            { id: upsell1.selected_products[0].external_id, name: "Product 0" },
            { id: upsell1.selected_products[1].external_id, name: "Product 1" },
            { id: upsell1.selected_products[2].external_id, name: "Product 2" },
            { id: upsell1.selected_products[3].external_id, name: "Product 3" },
            { id: upsell1.selected_products[4].external_id, name: "Product 4" },
          ],
          upsell_variants: [],
        })

      expect(upsell2.as_json).to eq(
        {
          description: "This offer will only last for a few weeks.",
          id: upsell2.external_id,
          name: "Upsell 2",
          text: "Take advantage of this excellent offer!",
          cross_sell: false,
          replace_selected_products: false,
          offer_matching_version: false,
          universal: false,
          paused: false,
          discount: {
            cents: 100,
            type: "fixed",
            product_ids: [product2.external_id],
            expires_at: nil,
            minimum_quantity: nil,
            duration_in_billing_cycles: nil,
            minimum_amount_cents: nil,
          },
          product: {
            id: product2.external_id,
            currency_type: "usd",
            name: "The Works of Edgar Gumstein",
            variant: nil,
          },
          selected_products: [],
          upsell_variants: [{
            id: upsell2_variant.external_id,
            selected_variant: {
              id: upsell2_variant.selected_variant.external_id,
              name: upsell2_variant.selected_variant.name,
            },
            offered_variant: {
              id: upsell2_variant.offered_variant.external_id,
              name: upsell2_variant.offered_variant.name,
            },
          }],
        }
      )
    end

    it "includes configured discounts for existing-customer offer codes" do
      offer_code = create(:offer_code, :for_existing_customers, code: "existingupsell", products: [product2], user: seller, amount_cents: nil, amount_percentage: 15, currency_type: nil)
      upsell2.update!(offer_code:)

      expect(upsell2.as_json[:discount]).to include(type: "percent", percents: 15)
    end
  end

  describe "#offered_variant_for" do
    let(:seller) { create(:named_user) }
    let(:offered_product) { create(:product, user: seller) }
    let(:offered_versions) do
      category = create(:variant_category, title: "License", link: offered_product)
      ["Single License", "Studio License"].map { |name| create(:variant, variant_category: category, name:) }
    end
    let(:cross_sell) { create(:upsell, seller:, product: offered_product, cross_sell: true, variant: offered_versions.first) }

    it "returns the configured version when the offer doesn't follow the buyer's selection" do
      expect(cross_sell.offered_variant_for("Studio License")).to eq(offered_versions.first)
    end

    it "returns the offered product's version with the same name when it follows the buyer's selection" do
      cross_sell.update!(offer_matching_version: true)

      expect(cross_sell.offered_variant_for("Studio License")).to eq(offered_versions.second)
    end

    it "returns the configured version when the products share no version name" do
      cross_sell.update!(offer_matching_version: true)

      expect(cross_sell.offered_variant_for("Team License")).to eq(offered_versions.first)
    end

    it "returns the configured version when the buyer selected no version" do
      cross_sell.update!(offer_matching_version: true)

      expect(cross_sell.offered_variant_for(nil)).to eq(offered_versions.first)
    end

    it "ignores same-named versions in categories checkout doesn't offer" do
      cross_sell.update!(offer_matching_version: true)
      hidden_category = create(:variant_category, title: "Seats", link: offered_product)
      create(:variant, variant_category: hidden_category, name: "Team License")

      expect(cross_sell.offered_variant_for("Team License")).to eq(offered_versions.first)
    end

    it "matches an untitled version by the name checkout displays for it" do
      untitled_product = create(:product, user: seller, name: "Brush Pack")
      untitled = create(:variant, variant_category: create(:variant_category, link: untitled_product), name: "Untitled")
      cross_sell = create(:upsell, seller:, product: untitled_product, cross_sell: true, offer_matching_version: true)

      expect(cross_sell.offered_variant_for("Brush Pack")).to eq(untitled)
    end

    it "resolves from the offered product's loaded versions rather than querying per match" do
      cross_sell.update!(offer_matching_version: true)
      offered_product.variants_or_skus.load
      offered_product.variant_categories_alive.load

      queries = []
      subscriber = lambda { |_name, _start, _finish, _id, payload|
        queries << payload[:sql] if payload[:sql] && !payload[:name]&.match?(/SCHEMA|TRANSACTION|CACHE/)
      }

      matched = nil
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        matched = cross_sell.offered_variant_for("Studio License")
      end

      expect(matched).to eq(offered_versions.second)
      expect(queries).to be_empty
    end
  end

  describe "offering an affiliated product" do
    let(:seller) { create(:user) }
    let(:owner) { create(:user, name: "Owner") }
    let(:affiliated_product) { create(:product, user: owner, price_cents: 1000) }
    let!(:affiliate) { create(:direct_affiliate, seller: owner, affiliate_user: seller, affiliate_basis_points: 3000, products: [affiliated_product]) }
    let(:offer_code) { create(:offer_code, user: owner, products: [affiliated_product], code: "half", amount_cents: nil, amount_percentage: 50) }
    let(:upsell) { create(:upsell, seller:, product: affiliated_product, cross_sell: true, offer_code:) }

    before { Feature.activate_user(:affiliate_cross_sells, seller) }

    it "is offerable while the owner keeps the seller as an affiliate for the product" do
      expect(upsell).to be_offerable
      expect(upsell.affiliation).to eq(affiliate)
      expect(upsell.as_json[:affiliate_offer]).to eq(status: "active", seller_name: "Owner", commission_percentage: 30, discount_code: "half")
    end

    it "tells the seller the commission for this product while the offer is live" do
      affiliate.product_affiliates.find_by!(link_id: affiliated_product.id).update!(affiliate_basis_points: 1500)
      expect(upsell.as_json[:affiliate_offer]).to include(status: "active", commission_percentage: 15)

      affiliate.mark_deleted!
      expect(Upsell.find(upsell.id).as_json[:affiliate_offer]).to include(status: "ended", commission_percentage: nil)
    end

    it "tells an affiliate whose product can't be sold right now apart from one who was removed" do
      affiliated_product.unpublish!
      expect(Upsell.find(upsell.id).affiliate_offer_terms).to eq(status: "unavailable", commission_percentage: nil)

      affiliated_product.publish!
      expect(Upsell.find(upsell.id).affiliate_offer_terms).to eq(status: "active", commission_percentage: 30)

      Feature.deactivate_user(:affiliate_cross_sells, seller)
      expect(Upsell.find(upsell.id).affiliate_offer_terms).to eq(status: "unavailable", commission_percentage: nil)
    end

    it "is invalid when the feature is off" do
      Feature.deactivate_user(:affiliate_cross_sells, seller)

      upsell = build(:upsell, seller:, product: affiliated_product, cross_sell: true)
      expect(upsell).not_to be_valid
      expect(upsell.errors.full_messages).to include("You can't offer this product. Choose another one.")
    end

    it "is invalid without an affiliation for that product" do
      expect(build(:upsell, seller:, product: create(:product, user: owner), cross_sell: true)).not_to be_valid
      expect(build(:upsell, seller: create(:user).tap { Feature.activate_user(:affiliate_cross_sells, _1) }, product: affiliated_product, cross_sell: true)).not_to be_valid
    end

    it "is invalid as a version upsell or a content upsell" do
      expect(build(:upsell, seller:, product: affiliated_product, cross_sell: false)).not_to be_valid
      expect(build(:upsell, seller:, product: affiliated_product, cross_sell: true, is_content_upsell: true)).not_to be_valid
    end

    it "stops being offerable when the consent or either account ends" do
      upsell

      expect { affiliate.mark_deleted! }.to change { Upsell.find(upsell.id).offerable? }.from(true).to(false)
      affiliate.mark_undeleted!
      expect { affiliate.products.delete(affiliated_product) }.to change { Upsell.find(upsell.id).offerable? }.from(true).to(false)
      affiliate.products << affiliated_product
      expect { owner.update!(user_risk_state: "suspended_for_fraud") }.to change { Upsell.find(upsell.id).offerable? }.from(true).to(false)
    end

    it "stops being offerable when the owner sells the product only with their own products" do
      Feature.activate_user(:add_on_only_products, owner)
      upsell

      expect { affiliated_product.update!(add_on_only: true) }.to change { Upsell.find(upsell.id).offerable? }.from(true).to(false)
      expect(seller.products_to_cross_sell_as_affiliate).to be_empty

      Feature.deactivate_user(:add_on_only_products, owner)
      expect(seller.products_to_cross_sell_as_affiliate).to include(affiliated_product)
    end

    it "can be paused, resumed and deleted after the affiliation ends" do
      upsell
      affiliate.mark_deleted!
      upsell.reload

      upsell.update!(paused: true)
      upsell.update!(paused: false)
      upsell.mark_deleted!
      expect(upsell).to be_deleted
    end

    it "accepts only the owner's plain codes for the product" do
      codes = [
        create(:offer_code, user: seller, products: [create(:product, user: seller)], code: "mine"),
        create(:offer_code, user: owner, products: [create(:product, user: owner)], code: "elsewhere"),
        create(:offer_code, user: owner, products: [affiliated_product], code: "bulk", minimum_quantity: 2),
        create(:offer_code, user: owner, products: [affiliated_product], code: "spend", minimum_amount_cents: 5000),
        create(:offer_code, user: owner, products: [affiliated_product], code: "newonly", new_customers_only: true),
        create(:offer_code, user: owner, products: [affiliated_product], code: "later", valid_at: 1.day.from_now),
      ]
      codes.each do |code|
        expect(build(:upsell, seller:, product: affiliated_product, cross_sell: true, offer_code: code)).not_to be_valid, "accepted #{code.code}"
      end
      expect(build(:upsell, seller:, product: affiliated_product, cross_sell: true, offer_code: create(:universal_offer_code, user: owner, code: "all"))).to be_valid
    end

    it "refuses a code that discounts only the first payment of a membership" do
      membership = create(:membership_product, user: owner, price_cents: 1000)
      affiliate.products << membership
      first_payment = create(:universal_offer_code, user: owner, code: "first", amount_cents: nil, amount_percentage: 20, duration_in_billing_cycles: 1)
      every_payment = create(:universal_offer_code, user: owner, code: "always", amount_cents: nil, amount_percentage: 20)

      upsell = build(:upsell, seller:, product: membership, cross_sell: true, offer_code: first_payment)
      expect(upsell).not_to be_valid
      expect(upsell.errors.full_messages).to eq(["This discount code can't be used in an upsell. Ask #{owner.display_name} for one with no minimum purchase or other conditions."])

      upsell.offer_code = every_payment
      expect(upsell).to be_valid
      expect(build(:upsell, seller:, product: affiliated_product, cross_sell: true, offer_code: first_payment)).to be_valid
    end

    it "stops redeeming the owner's code once it is deleted, expired or used up" do
      expect(upsell.redeemable_offer_code).to eq(offer_code)

      offer_code.update!(max_purchase_count: 1)
      expect(upsell.redeemable_offer_code(quantity: 2)).to be_nil

      offer_code.update!(valid_at: 2.days.ago, expires_at: 1.day.ago)
      expect(upsell.redeemable_offer_code).to be_nil

      offer_code.update!(valid_at: nil, expires_at: nil)
      offer_code.mark_deleted!
      expect(upsell.redeemable_offer_code).to be_nil
    end

    it "keeps the owner's code an ordinary code" do
      upsell

      expect(offer_code.reload.upsell).to be_nil
      expect(upsell.owned_offer_code).to be_nil
      offer_code.code = ""
      expect(offer_code).not_to be_valid
    end
  end

  describe "#affiliate_offer_terms" do
    let(:seller) { create(:user) }
    let(:requested_product) { create(:product) }
    let!(:affiliate_request) { create(:affiliate_request, seller: requested_product.user, requester: seller, email: seller.email, product: requested_product, affiliate_basis_points: 3000) }
    let!(:upsell) do
      Feature.activate_user(:affiliate_cross_sells, seller)
      create(:upsell, seller:, product: requested_product, cross_sell: true)
    end

    def terms
      Upsell.find(upsell.id).affiliate_offer_terms
    end

    it "follows the owner's answer and the affiliation" do
      expect(terms).to eq(status: "pending", commission_percentage: 30)
      expect(upsell).not_to be_offerable

      affiliate_request.approve!
      expect(terms).to eq(status: "active", commission_percentage: 30)

      affiliate = requested_product.user.direct_affiliates.last
      affiliate.product_affiliates.sole.update!(affiliate_basis_points: 1500)
      expect(terms).to eq(status: "active", commission_percentage: 15)

      affiliate.mark_deleted!
      expect(terms).to eq(status: "ended", commission_percentage: nil)
    end

    it "is declined when the owner ignores the request, and the upsell stays editable" do
      affiliate_request.ignore!
      expect(terms).to eq(status: "declined", commission_percentage: 30)
      expect(Upsell.find(upsell.id).update(name: "Renamed")).to be(true)
    end

    it "does not cover another product of the same owner" do
      expect(build(:upsell, seller:, product: create(:product, user: requested_product.user), cross_sell: true)).not_to be_valid
    end
  end
end
