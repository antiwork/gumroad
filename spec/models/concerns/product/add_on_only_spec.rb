# frozen_string_literal: true

require "spec_helper"

describe Product::AddOnOnly do
  let(:seller) { create(:user) }
  let(:main) { create(:product, user: seller, name: "Photo course") }
  let(:add_on) { create(:product, user: seller, name: "Workbook", add_on_only: true) }
  let!(:upsell) { create(:upsell, seller:, product: add_on, cross_sell: true, selected_products: [main]) }

  before { Feature.activate_user(:add_on_only_products, seller) }

  describe "#sold_only_as_add_on?" do
    it "needs both the seller's switch and the feature" do
      expect(add_on).to be_sold_only_as_add_on
      expect(main).not_to be_sold_only_as_add_on

      Feature.deactivate_user(:add_on_only_products, seller)
      expect(add_on).not_to be_sold_only_as_add_on
    end
  end

  describe "#can_be_sold_only_as_add_on?" do
    it "leaves out calls and coffee pages, which no upsell can add at checkout" do
      seller = create(:user, :eligible_for_service_products)
      Feature.activate_user(:add_on_only_products, seller)

      expect(create(:product, user: seller)).to be_can_be_sold_only_as_add_on
      expect(create(:membership_product, user: seller)).to be_can_be_sold_only_as_add_on
      expect(create(:call_product, user: seller)).not_to be_can_be_sold_only_as_add_on
      expect(create(:coffee_product, user: seller)).not_to be_can_be_sold_only_as_add_on
    end

    it "is false without the feature" do
      expect(create(:product)).not_to be_can_be_sold_only_as_add_on
    end
  end

  describe "#sold_with_props" do
    it "does not suggest a preorder as a qualifying product" do
      main.update!(is_in_preorder_state: true)
      expect(add_on.sold_with_props).to eq(any: false, products: [])
      expect(add_on).not_to be_available_as_add_on(permalinks: [main.unique_permalink])
    end

    it "lists the products whose upsells offer the add-on" do
      second_main = create(:product, user: seller, name: "Pro package")
      create(:upsell, seller:, product: add_on, cross_sell: true, selected_products: [second_main, main])
      create(:upsell, seller:, product: create(:product, user: seller), cross_sell: true, selected_products: [create(:product, user: seller)])

      expect(add_on.sold_with_props).to eq(
        any: false,
        products: [
          { name: "Photo course", url: main.long_url },
          { name: "Pro package", url: second_main.long_url },
        ]
      )
      expect(add_on.checkout_sold_with_props).to eq(any: false, permalinks: [main.unique_permalink, second_main.unique_permalink])
    end

    it "keeps sold-out products eligible for past buyers but omits them from purchase suggestions" do
      main.update!(max_purchase_count: 1)
      main.update_column(:sales_count_for_inventory_cache, 1)
      expect(add_on.sold_with_props).to eq(any: false, products: [])
      expect(add_on.main_products).to include(main)

      upsell.update!(universal: true, selected_products: [])
      expect(add_on.sold_with_props).to eq(any: false, products: [])
    end

    it "does not count drafts in universal offers" do
      upsell.update!(universal: true, selected_products: [])
      main.update!(draft: true)
      expect(add_on.sold_with_props).to eq(any: false, products: [])
      expect(add_on.available_as_add_on?(permalinks: [main.unique_permalink])).to be(false)
    end

    it "leaves out paused and deleted upsells" do
      upsell.update!(paused: true)
      expect(add_on.sold_with_props).to eq(any: false, products: [])

      upsell.update!(paused: false)
      upsell.mark_deleted!
      expect(add_on.sold_with_props).to eq(any: false, products: [])
    end

    it "leaves out products the buyer can't buy alone" do
      unpublished = create(:product, user: seller, purchase_disabled_at: Time.current)
      archived = create(:product, user: seller, archived: true)
      deleted = create(:product, user: seller, deleted_at: Time.current)
      other_add_on = create(:product, user: seller, add_on_only: true)
      create(:upsell, seller:, product: add_on, cross_sell: true, selected_products: [unpublished, archived, deleted, other_add_on])

      expect(add_on.sold_with_props[:products].pluck(:name)).to eq(["Photo course"])
    end

    it "stands for every other product of the seller when an upsell is on all of them" do
      upsell.update!(universal: true, selected_products: [])

      expect(add_on.sold_with_props).to eq(any: true, products: [])
      expect(add_on.checkout_sold_with_props).to eq(any: true, permalinks: [])

      main.mark_deleted!
      expect(add_on.sold_with_props).to eq(any: false, products: [])

      add_on.update!(add_on_only: false)
      expect(add_on.sold_with_props).to eq(any: false, products: [])
    end

    it "leaves out another seller's upsell" do
      build(:upsell, seller: create(:user), product: add_on, cross_sell: true, universal: true).save!(validate: false)

      expect(add_on.sold_with_props).to eq(any: false, products: [{ name: "Photo course", url: main.long_url }])
    end
  end

  describe "#available_as_add_on?" do
    it "needs a product it is sold with in the order" do
      expect(add_on.available_as_add_on?(permalinks: [main.unique_permalink])).to be(true)
      expect(add_on.available_as_add_on?(permalinks: [create(:product, user: seller).unique_permalink])).to be(false)
      expect(add_on.available_as_add_on?(permalinks: [add_on.unique_permalink])).to be(false)
      expect(add_on.available_as_add_on?(permalinks: [])).to be(false)
    end

    it "takes any other product of the seller when an upsell is on all of them, but no other seller's" do
      upsell.update!(universal: true, selected_products: [])

      expect(add_on.available_as_add_on?(permalinks: [create(:product, user: seller).unique_permalink])).to be(true)
      expect(add_on.available_as_add_on?(permalinks: [create(:product).unique_permalink])).to be(false)
      expect(add_on.available_as_add_on?(permalinks: [create(:product, user: seller, add_on_only: true).unique_permalink])).to be(false)
    end

    it "accepts an offer that can sell the add-on alone" do
      in_post = create(:upsell, seller:, product: add_on, cross_sell: true, is_content_upsell: true)
      replacement = create(:upsell, seller:, product: add_on, cross_sell: true, replace_selected_products: true, selected_products: [main])

      expect(add_on.available_as_add_on?(permalinks: [], accepted_offer: in_post)).to be(true)
      expect(add_on.available_as_add_on?(permalinks: [], accepted_offer: replacement)).to be(true)
      expect(add_on.available_as_add_on?(permalinks: [], accepted_offer: upsell)).to be(false)

      in_post.update!(paused: true)
      expect(add_on.available_as_add_on?(permalinks: [], accepted_offer: in_post)).to be(false)
      expect(add_on.available_as_add_on?(permalinks: [], accepted_offer: create(:upsell, seller:, product: main, cross_sell: true, is_content_upsell: true))).to be(false)
    end

    it "accepts a buyer who already has a product it is sold with" do
      buyer = create(:user)
      expect(add_on.available_as_add_on?(permalinks: [], buyer:)).to be(false)

      create(:free_purchase, link: create(:product, user: seller), purchaser: buyer)
      expect(add_on.available_as_add_on?(permalinks: [], buyer:)).to be(false)

      purchase = create(:free_purchase, link: main, purchaser: buyer)
      expect(add_on.available_as_add_on?(permalinks: [], buyer:)).to be(true)
      expect(add_on.available_as_add_on?(permalinks: [], buyer: create(:user))).to be(false)

      purchase.update!(stripe_refunded: true)
      expect(add_on.available_as_add_on?(permalinks: [], buyer:)).to be(false)
    end

    it "keeps guest purchases after sign-in without using another account on the browser" do
      buyer = create(:user)
      create(:free_purchase, link: main, purchaser: create(:user), browser_guid: "shared")
      expect(add_on.available_as_add_on?(permalinks: [], browser_guid: "shared")).to be(false)
      expect(add_on.available_as_add_on?(permalinks: [], buyer:, browser_guid: "shared")).to be(false)
      create(:free_purchase, link: main, purchaser: nil, browser_guid: "shared")
      expect(add_on.available_as_add_on?(permalinks: [], buyer:, browser_guid: "shared")).to be(true)
    end

    it "knows a guest by the browser" do
      create(:free_purchase, link: main, browser_guid: nil)
      expect(add_on.available_as_add_on?(permalinks: [])).to be(false)

      create(:free_purchase, link: main, browser_guid: "guest-browser")
      expect(add_on.available_as_add_on?(permalinks: [], browser_guid: "guest-browser")).to be(true)
      expect(add_on.available_as_add_on?(permalinks: [], browser_guid: "another-browser")).to be(false)
    end
  end
end
