# frozen_string_literal: true

require "spec_helper"

describe RecommendedWishlistsService do
  describe ".fetch" do
    let!(:wishlists) do
      5.times.map { |i| create(:wishlist, name: "Recommendable #{i}", recent_follower_count: i, recommendable: true) }
    end

    let(:recommended_products) { create_list(:product, 4) }
    let(:taxonomy) { Taxonomy.last }

    before do
      wishlists.each { create(:wishlist_product, wishlist: _1) }
    end

    it "returns wishlists ordered by recent_follower_count when no additional params are provided" do
      result = described_class.fetch(limit: 4, current_seller: nil)
      expect(result.count).to eq(4)
      expect(result).to eq(wishlists.last(4).reverse)
    end

    it "excludes wishlists owned by the current seller" do
      result = described_class.fetch(limit: 4, current_seller: wishlists.last.user)
      expect(result).to eq(wishlists.first(4).reverse)
    end

    it "prioritizes wishlists with recommended products" do
      wishlists.first(4).each.with_index do |wishlist, i|
        create(:wishlist_product, wishlist: wishlist, product: recommended_products[i])
      end

      result = described_class.fetch(limit: 4, current_seller: nil, curated_product_ids: recommended_products.pluck(:id))
      expect(result).to eq(wishlists.first(4).reverse)
    end

    it "returns nothing if there are no product matches" do
      result = described_class.fetch(limit: 4, current_seller: nil, curated_product_ids: [create(:product).id])
      expect(result).to be_empty
    end

    it "fills remaining slots with non-matching wishlists if not enough matches" do
      create(:wishlist_product, wishlist: wishlists.first, product: recommended_products.second)

      result = described_class.fetch(limit: 4, current_seller: nil, curated_product_ids: recommended_products.pluck(:id))
      expect(result).to eq([wishlists.first, *wishlists.last(3).reverse])
    end

    it "filters wishlists by taxonomy_id" do
      taxonomy_product = create(:product, taxonomy: taxonomy)
      taxonomy_wishlist = create(:wishlist, name: "Taxonomy wishlist", recommendable: true)
      create(:wishlist_product, wishlist: taxonomy_wishlist, product: taxonomy_product)

      result = described_class.fetch(limit: 4, current_seller: nil, taxonomy_id: taxonomy.id)
      expect(result).to eq([taxonomy_wishlist])
    end

    it "returns nothing if there are no taxonomy matches" do
      result = described_class.fetch(limit: 4, current_seller: nil, taxonomy_id: create(:taxonomy).id)
      expect(result).to be_empty
    end

    context "when a wishlist in the window is soft-deleted" do
      # 4,993 rows in production carry `recommendable: true` with a `deleted_at`, set before the flag
      # read `alive?`. `update_column` keeps that state in the test, since a delete would now clear it.
      let(:deleted_wishlist) do
        wishlist = create(:wishlist, name: "Deleted", recent_follower_count: 100, recommendable: true)
        create(:wishlist_product, wishlist:)
        wishlist.update_column(:deleted_at, Time.current)
        wishlist
      end

      before { deleted_wishlist }

      it "leaves it out of the plain limit path" do
        result = described_class.fetch(limit: 5, current_seller: nil)

        expect(result).to eq(wishlists.reverse)
      end

      it "leaves it out of the curated-product branch" do
        # A deleted row with the highest follower count would take the first slot if the join ran over
        # every wishlist; the alive scope must drop it before the curated products are matched.
        create(:wishlist_product, wishlist: deleted_wishlist, product: recommended_products.first)
        create(:wishlist_product, wishlist: wishlists.last, product: recommended_products.second)

        result = described_class.fetch(limit: 2, current_seller: nil, curated_product_ids: recommended_products.pluck(:id))

        expect(result).to eq([wishlists.last, wishlists.second_to_last])
      end

      it "leaves it out of the taxonomy branch" do
        create(:wishlist_product, wishlist: deleted_wishlist, product: create(:product, taxonomy:))

        result = described_class.fetch(limit: 2, current_seller: nil, taxonomy_id: taxonomy.id)

        expect(result).to be_empty
      end

      it "still drops the current seller's own alive wishlists" do
        result = described_class.fetch(limit: 5, current_seller: wishlists.last.user)

        expect(result).to eq(wishlists.first(4).reverse)
      end
    end

    it "ignores a deleted wishlist_product row when matching curated products" do
      # The dead row sits on the wishlist that leads the ORDER BY, so a join over every row would pick it.
      create(:wishlist_product, wishlist: wishlists.last, product: recommended_products.first, deleted_at: Time.current)
      create(:wishlist_product, wishlist: wishlists.first, product: recommended_products.second)

      result = described_class.fetch(limit: 1, current_seller: nil, curated_product_ids: recommended_products.pluck(:id))

      expect(result).to eq([wishlists.first])
    end

    it "ignores a deleted wishlist_product row when matching a taxonomy" do
      create(:wishlist_product, wishlist: wishlists.last, product: create(:product, taxonomy:), deleted_at: Time.current)
      create(:wishlist_product, wishlist: wishlists.first, product: create(:product, taxonomy:))

      result = described_class.fetch(limit: 1, current_seller: nil, taxonomy_id: taxonomy.id)

      expect(result).to eq([wishlists.first])
    end
  end
end
