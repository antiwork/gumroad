# frozen_string_literal: true

require "spec_helper"

describe RecommendedProducts::CheckoutService do
  let(:recommender_model_name) { RecommendedProductsService::MODEL_SALES }
  let(:products) { create_list(:product, 5) }

  let(:seller1) { create(:user) }
  let(:product1) { create(:product, user: seller1) }
  let(:seller2) { create(:user) }
  let(:product2) { create(:product, user: seller2) }
  let(:seller_with_no_recommendations) { create(:user, recommendation_type: User::RecommendationType::NO_RECOMMENDATIONS) }
  let(:product3) { create(:product, user: seller_with_no_recommendations) }

  let(:purchaser) { create(:user) }
  let!(:purchase) { create(:purchase, purchaser:, link: product2) }

  before do
    products.first.update!(user: seller1)
    index_model_records(Link)
  end

  describe ".fetch_for_cart" do
    it "initializes with the correct arguments" do
      expect(RecommendedProducts::CheckoutService).to receive(:new).with(
        purchaser:,
        cart_product_ids: [product1.id, product3.id],
        recommender_model_name:,
        recommended_by: RecommendationType::GUMROAD_MORE_LIKE_THIS_RECOMMENDATION,
        target: Product::Layout::PROFILE,
        limit: 5,
        recommendation_type: nil,
      ).and_call_original
      described_class.fetch_for_cart(
        purchaser:,
        cart_product_ids: [product1.id, product3.id],
        recommender_model_name:,
        limit: 5
      )
    end

    it "raises a limit below one to one, so a negative one never reaches take" do
      expect(RecommendedProducts::CheckoutService).to receive(:new).with(hash_including(limit: 1)).and_call_original

      expect do
        described_class.fetch_for_cart(
          purchaser:,
          cart_product_ids: [product1.id],
          recommender_model_name:,
          limit: -1
        )
      end.not_to raise_error
    end

    it "caps a limit above the search result window" do
      expect(RecommendedProducts::CheckoutService).to receive(:new).with(hash_including(limit: Link::MAX_RESULT_WINDOW)).and_call_original

      described_class.fetch_for_cart(
        purchaser:,
        cart_product_ids: [product1.id],
        recommender_model_name:,
        limit: Link::MAX_RESULT_WINDOW + 1
      )
    end
  end

  describe ".fetch_for_receipt" do
    it "initializes with the correct arguments" do
      expect(RecommendedProducts::CheckoutService).to receive(:new).with(
        purchaser:,
        cart_product_ids: [purchase.link.id],
        recommender_model_name:,
        recommended_by: RecommendationType::GUMROAD_RECEIPT_RECOMMENDATION,
        target: Product::Layout::PROFILE,
        limit: 5
      ).and_call_original
      described_class.fetch_for_receipt(
        purchaser:,
        receipt_product_ids: [purchase.link.id],
        recommender_model_name:,
        limit: 5
      )
    end
  end

  describe "#result" do
    it "passes user IDs for seller with recommendations turned on whose products are in the cart" do
      expect(RecommendedProductsService).to receive(:fetch).with(
        model: RecommendedProductsService::MODEL_SALES,
        ids: [product1.id, product3.id, product2.id],
        exclude_ids: [product1.id, product3.id, product2.id],
        number_of_results: RecommendedProducts::BaseService::NUMBER_OF_RESULTS,
        user_ids: [seller1.id],
      ).and_return(Link.where(id: products.first.id))
      product_infos = described_class.fetch_for_cart(
        purchaser:,
        cart_product_ids: [product1.id, product3.id],
        recommender_model_name:,
        limit: 5
      )

      expect(product_infos.map(&:product)).to eq([products.first])
      expect(product_infos.map(&:recommended_by).uniq).to eq([RecommendationType::GUMROAD_MORE_LIKE_THIS_RECOMMENDATION])
      expect(product_infos.map(&:recommender_model_name).uniq).to eq([recommender_model_name])
      expect(product_infos.map(&:target).uniq).to eq([Product::Layout::PROFILE])
    end

    it "searches for paid creator products first" do
      allow_any_instance_of(RecommendedProducts::CheckoutService).to receive(:search_products).and_call_original
      expect_any_instance_of(RecommendedProducts::CheckoutService).to receive(:search_products).with(
        sort: ProductSortKey::FEATURED,
        user_id: [seller1.id],
        is_alive_on_profile: true,
        exclude_ids: [product1.id, product3.id, product2.id],
        size: 5 * RecommendedProducts::CheckoutService::FREE_RESULTS_HEADROOM,
        min_price: RecommendedProducts::CheckoutService::PAID_MIN_PRICE
      ).and_call_original
      described_class.fetch_for_cart(
        purchaser:,
        cart_product_ids: [product1.id, product3.id],
        recommender_model_name:,
        limit: 5,
        prefer_paid_products: true
      )
    end

    context "when the recommendations mix free and paid products" do
      let(:seller) { create(:user) }
      let(:cart_product) { create(:product, user: seller, price_cents: 100) }
      let!(:free_product) { create(:product, user: seller, price_cents: 0) }
      let!(:paid_product) { create(:product, user: seller, price_cents: 500) }

      before do
        index_model_records(Link)
      end

      it "gives the slot to the paid product instead of the free one" do
        allow(RecommendedProductsService).to receive(:fetch).and_return(Link.where(id: [free_product.id, paid_product.id]))

        product_infos = described_class.fetch_for_cart(
          purchaser:,
          cart_product_ids: [cart_product.id],
          recommender_model_name:,
          limit: 1,
          prefer_paid_products: true
        )

        expect(product_infos.map(&:product)).to eq([paid_product])
      end

      it "uses the free product to fill a slot no paid product can take" do
        allow(RecommendedProductsService).to receive(:fetch).and_return(Link.where(id: [free_product.id, paid_product.id]))

        product_infos = described_class.fetch_for_cart(
          purchaser:,
          cart_product_ids: [cart_product.id],
          recommender_model_name:,
          limit: 2,
          prefer_paid_products: true
        )

        expect(product_infos.map(&:product)).to eq([paid_product, free_product])
      end

      it "still recommends free products when the creator has nothing paid to show" do
        paid_product.update!(price_cents: 0)
        index_model_records(Link)
        allow(RecommendedProductsService).to receive(:fetch).and_return(Link.where(id: free_product.id))

        product_infos = described_class.fetch_for_cart(
          purchaser:,
          cart_product_ids: [cart_product.id],
          recommender_model_name:,
          limit: 1,
          prefer_paid_products: true
        )

        expect(product_infos.map(&:product)).to eq([free_product])
      end

      it "searches for a paid product when co-purchases already fill the row with free ones" do
        free_products = create_list(:product, 2, user: seller, price_cents: 0)
        index_model_records(Link)
        allow(RecommendedProductsService).to receive(:fetch).and_return(Link.where(id: free_products.map(&:id)))

        product_infos = described_class.fetch_for_cart(
          purchaser:,
          cart_product_ids: [cart_product.id],
          recommender_model_name:,
          limit: 2,
          prefer_paid_products: true
        )

        expect(product_infos.map(&:product).first).to eq(paid_product)
        expect(product_infos.length).to eq(2)
      end

      it "stops searching for paid products once a window comes back short" do
        free_products = create_list(:product, 2, user: seller, price_cents: 0)
        index_model_records(Link)
        allow(RecommendedProductsService).to receive(:fetch).and_return(Link.where(id: free_products.map(&:id)))
        searches = []
        allow_any_instance_of(described_class).to receive(:search_creator_featured).and_wrap_original do |method, **options|
          searches << options
          method.call(**options)
        end

        product_infos = described_class.fetch_for_cart(
          purchaser:,
          cart_product_ids: [cart_product.id],
          recommender_model_name:,
          limit: 2,
          prefer_paid_products: true
        )

        expect(searches.count { _1[:min_price] }).to eq(1)
        expect(product_infos.map(&:product).first).to eq(paid_product)
      end

      it "caps the limit and the paid search window at the search result limit" do
        allow(RecommendedProductsService).to receive(:fetch).and_return(Link.none)

        product_infos = described_class.fetch_for_cart(
          purchaser:,
          cart_product_ids: [cart_product.id],
          recommender_model_name:,
          limit: Link::MAX_RESULT_WINDOW * 2,
          prefer_paid_products: true
        )

        expect(product_infos.map(&:product).first).to eq(paid_product)
      end

      it "treats a fully discounted product as free" do
        discounted = create(:product, user: seller, price_cents: 500)
        offer_code = create(:offer_code, products: [discounted], user: seller, amount_percentage: 100, amount_cents: nil)
        discounted.update!(default_offer_code: offer_code)
        later_paid = create(:product, user: seller, price_cents: 700)
        index_model_records(Link)
        allow(RecommendedProductsService).to receive(:fetch).and_return(Link.where(id: [discounted.id, later_paid.id]))

        product_infos = described_class.fetch_for_cart(
          purchaser:,
          cart_product_ids: [cart_product.id],
          recommender_model_name:,
          limit: 1,
          prefer_paid_products: true
        )

        expect(product_infos.map(&:product)).to eq([later_paid])
      end

      it "searches past fully discounted products for a paid one" do
        # A fully discounted product keeps its list price, so the paid-only search returns it. These
        # are newer than the paid product, which is where the featured order looks first, so one
        # search window can hold only free results. The row must still find the paid product.
        3.times do |index|
          discounted = create(:product, user: seller, price_cents: 500)
          offer_code = create(:offer_code, products: [discounted], user: seller, amount_percentage: 100, amount_cents: nil)
          discounted.update!(default_offer_code: offer_code, created_at: Time.current + (index + 1).minutes)
        end
        index_model_records(Link)
        allow(RecommendedProductsService).to receive(:fetch).and_return(Link.where(id: [free_product.id]))

        product_infos = described_class.fetch_for_cart(
          purchaser:,
          cart_product_ids: [cart_product.id],
          recommender_model_name:,
          limit: 1,
          prefer_paid_products: true
        )

        expect(product_infos.map(&:product)).to eq([paid_product])
      end

      context "when the seller ranks free products alongside paid ones" do
        before do
          Feature.activate_user(:checkout_free_product_ranking, seller)
          seller.update!(recommend_free_products: true)
        end

        def row(cart_products: [cart_product], limit: 1)
          described_class.fetch_for_cart(
            purchaser:,
            cart_product_ids: cart_products.map(&:id),
            recommender_model_name:,
            limit:,
            prefer_paid_products: true
          ).map(&:product)
        end

        it "keeps the co-purchase order" do
          allow(RecommendedProductsService).to receive(:fetch).and_return(Link.in_order_of(:id, [free_product.id, paid_product.id]))

          expect(row).to eq([free_product])
          expect(row(limit: 2)).to eq([free_product, paid_product])
        end

        it "keeps the featured order when there are no co-purchases" do
          free_product.update!(created_at: 1.minute.from_now)
          index_model_records(Link)
          allow(RecommendedProductsService).to receive(:fetch).and_return(Link.none)

          expect(row).to eq([free_product])
        end

        it "keeps paid products first while the feature is off" do
          Feature.deactivate_user(:checkout_free_product_ranking, seller)
          allow(RecommendedProductsService).to receive(:fetch).and_return(Link.in_order_of(:id, [free_product.id, paid_product.id]))

          expect(row).to eq([paid_product])
        end

        it "still holds back the free products of another seller in the cart" do
          other_cart_product = create(:product, user: seller2)
          other_free = create(:product, user: seller2, price_cents: 0)
          index_model_records(Link)
          allow(RecommendedProductsService).to receive(:fetch).and_return(Link.in_order_of(:id, [other_free.id, free_product.id, paid_product.id]))

          expect(row(cart_products: [cart_product, other_cart_product], limit: 2)).to eq([free_product, paid_product])
        end
      end

      it "leaves the receipt recommendations in their co-purchase order" do
        allow(RecommendedProductsService).to receive(:fetch).and_return(Link.in_order_of(:id, [free_product.id, paid_product.id]))

        product_infos = described_class.fetch_for_receipt(
          purchaser:,
          receipt_product_ids: [cart_product.id],
          recommender_model_name:,
          limit: 1
        )

        expect(product_infos.map(&:product)).to eq([free_product])
      end
    end

    describe "affiliate recommendations" do
      let(:recommendable_product) { create(:product, :recommendable) }
      let!(:affiliate) do
        create(
          :direct_affiliate,
          seller: recommendable_product.user,
          products: [recommendable_product],
          affiliate_user: seller1
        )
      end

      context "when at least one of the creators has direct affiliate recommendations turned on" do
        before do
          seller1.update!(recommendation_type: User::RecommendationType::DIRECTLY_AFFILIATED_PRODUCTS)
        end

        it "returns the user's products and products that are directly affiliated and recommendable" do
          expect(RecommendedProductsService).to receive(:fetch).with(
            model: RecommendedProductsService::MODEL_SALES,
            ids: [product1.id, product3.id, product2.id],
            exclude_ids: [product1.id, product3.id, product2.id],
            number_of_results: RecommendedProducts::BaseService::NUMBER_OF_RESULTS,
            user_ids: nil,
          ).and_return(Link.where(id: [product2.id, recommendable_product.id]))
          product_infos = described_class.fetch_for_cart(
            purchaser:,
            cart_product_ids: [product1.id, product3.id],
            recommender_model_name:,
            limit: 5
          )
          expect(product_infos.map(&:product)).to eq([recommendable_product, products.first])
          expect(product_infos.first.affiliate_id).to eq(affiliate.external_id_numeric)
          expect(product_infos.map(&:source)).to eq([RecommendedProducts::ProductInfo::CO_PURCHASE, RecommendedProducts::ProductInfo::CREATOR_FEATURED])
          expect(product_infos.map(&:recommended_by).uniq).to eq([RecommendationType::GUMROAD_MORE_LIKE_THIS_RECOMMENDATION])
          expect(product_infos.map(&:recommender_model_name).uniq).to eq([recommender_model_name])
          expect(product_infos.map(&:target).uniq).to eq([Product::Layout::PROFILE])
        end
      end

      context "when at least one of the creators has Gumroad affiliate recommendations turned on" do
        before do
          seller1.update!(recommendation_type: User::RecommendationType::GUMROAD_AFFILIATES_PRODUCTS)
        end

        it "returns the user's products and products that are recommendable" do
          expect(RecommendedProductsService).to receive(:fetch).with(
            model: RecommendedProductsService::MODEL_SALES,
            ids: [product1.id, product3.id, product2.id],
            exclude_ids: [product1.id, product3.id, product2.id],
            number_of_results: RecommendedProducts::BaseService::NUMBER_OF_RESULTS,
            user_ids: nil,
          ).and_return(Link.where(id: [products.first.id, products.second.id, recommendable_product.id]))
          product_infos = described_class.fetch_for_cart(
            purchaser:,
            cart_product_ids: [product1.id, product3.id],
            recommender_model_name:,
            limit: 5
          )
          expect(product_infos.map(&:product)).to eq([products.first, recommendable_product])
          expect(product_infos.second.affiliate_id).to eq(affiliate.external_id_numeric)
          expect(product_infos.map(&:recommended_by).uniq).to eq([RecommendationType::GUMROAD_MORE_LIKE_THIS_RECOMMENDATION])
          expect(product_infos.map(&:recommender_model_name).uniq).to eq([recommender_model_name])
          expect(product_infos.map(&:target).uniq).to eq([Product::Layout::PROFILE])
        end
      end
    end

    context "when a NSFW product is returned by the service" do
      let!(:nsfw_product) { create(:product, :recommendable, is_adult: true) }

      before do
        allow(RecommendedProductsService).to receive(:fetch).and_return(Link.where(id: nsfw_product.id))
      end

      context "when there are NSFW products in the cart" do
        let(:cart_product) do
          create(
            :product,
            user: create(:user, recommendation_type: User::RecommendationType::GUMROAD_AFFILIATES_PRODUCTS),
            is_adult: true
          )
        end
        it "includes that product in the results" do
          product_infos = described_class.fetch_for_cart(
            purchaser:,
            cart_product_ids: [cart_product.id],
            recommender_model_name:,
            limit: 5
          )
          expect(product_infos.first.product).to eq(nsfw_product)
          expect(product_infos.map(&:recommended_by).uniq).to eq([RecommendationType::GUMROAD_MORE_LIKE_THIS_RECOMMENDATION])
          expect(product_infos.map(&:recommender_model_name).uniq).to eq([recommender_model_name])
          expect(product_infos.map(&:target).uniq).to eq([Product::Layout::PROFILE])
        end
      end

      context "when there aren't NSFW products in the cart" do
        let(:cart_product) do
          create(
            :product,
            user: create(:user, recommendation_type: User::RecommendationType::GUMROAD_AFFILIATES_PRODUCTS)
          )
        end

        context "when providing affiliate recommendations" do
          it "excludes the product from the results" do
            product_infos = described_class.fetch_for_cart(
              purchaser:,
              cart_product_ids: [cart_product.id],
              recommender_model_name:,
              limit: 5
            )
            expect(product_infos).to eq([])
          end
        end

        context "when not providing affiliate recommendations" do
          let(:cart_product) { create(:product, user: nsfw_product.user) }

          it "includes that product in the results" do
            product_infos = described_class.fetch_for_cart(
              purchaser:,
              cart_product_ids: [cart_product.id],
              recommender_model_name:,
              limit: 5
            )
            expect(product_infos.first.product).to eq(nsfw_product)
            expect(product_infos.map(&:recommended_by).uniq).to eq([RecommendationType::GUMROAD_MORE_LIKE_THIS_RECOMMENDATION])
            expect(product_infos.map(&:recommender_model_name).uniq).to eq([recommender_model_name])
            expect(product_infos.map(&:target).uniq).to eq([Product::Layout::PROFILE])
          end
        end
      end

      context "when the product is not visible" do
        let(:product) { create(:product, :recommendable) }
        let(:banned_product) { create(:product, :recommendable, banned_at: Time.current) }
        let(:deleted_product) { create(:product, :recommendable, deleted_at: Time.current) }
        let(:purchase_disabled_product) { create(:product, :recommendable, purchase_disabled_at: Time.current) }
        let(:not_shown_on_profile_product) { create(:product, :recommendable, archived: true) }

        it "doesn't include that product in the results" do
          allow(RecommendedProductsService).to receive(:fetch).and_return(
            Link.where(
              id: [product.id, banned_product.id, deleted_product.id, purchase_disabled_product.id, not_shown_on_profile_product.id]
            )
          )
          product_infos = described_class.fetch_for_cart(
            purchaser:,
            cart_product_ids: [create(:product, user: create(:user, recommendation_type: User::RecommendationType::GUMROAD_AFFILIATES_PRODUCTS)).id],
            recommender_model_name:,
            limit: 5
          )
          expect(product_infos.map(&:product)).to eq([product])
          expect(product_infos.map(&:recommended_by).uniq).to eq([RecommendationType::GUMROAD_MORE_LIKE_THIS_RECOMMENDATION])
          expect(product_infos.map(&:recommender_model_name).uniq).to eq([recommender_model_name])
          expect(product_infos.map(&:target).uniq).to eq([Product::Layout::PROFILE])
        end

        context "when the recommendation model returns fewer than the limit" do
          let!(:additional_product1) { create(:product, user: seller1) }
          let!(:additional_product2) { create(:product, user: seller1, archived: true) }
          let!(:additional_product3) { create(:product, user: seller1, deleted_at: Time.current) }

          before do
            index_model_records(Link)
          end

          it "fills out the results with the users' products" do
            expect(RecommendedProductsService).to receive(:fetch).with(
              {
                model: RecommendedProductsService::MODEL_SALES,
                ids: [product1.id, product2.id],
                exclude_ids: [product1.id, product2.id],
                number_of_results: RecommendedProducts::BaseService::NUMBER_OF_RESULTS,
                user_ids: [seller1.id],
              }
            ).and_return(Link.where(id: products.first.id))
            product_infos = described_class.fetch_for_cart(
              purchaser:,
              cart_product_ids: [product1.id],
              recommender_model_name:,
              limit: 5
            )
            expect(product_infos.map(&:product)).to eq([products.first, additional_product1])
            expect(product_infos.map(&:source)).to eq([RecommendedProducts::ProductInfo::CO_PURCHASE, RecommendedProducts::ProductInfo::CREATOR_FEATURED])
          end
        end

        context "when a bundle is one of the associated products" do
          let!(:bundle) { create(:product, :bundle) }

          it "excludes the bundle's products from the results" do
            expect(RecommendedProductsService).to receive(:fetch).with(
              exclude_ids: [bundle.id, purchase.link.id, *bundle.bundle_products.pluck(:product_id)],
              ids: [bundle.id, purchase.link.id],
              model: RecommendedProductsService::MODEL_SALES,
              number_of_results: RecommendedProducts::BaseService::NUMBER_OF_RESULTS,
              user_ids: [bundle.user.id],
            ).and_call_original
            described_class.fetch_for_cart(
              purchaser:,
              cart_product_ids: [bundle.id],
              recommender_model_name:,
              limit: 5
            )
          end
        end
      end
    end
  end
end
