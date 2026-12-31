# frozen_string_literal: true

describe Checkout::UpsellsPresenter do
  describe "#upsells_props" do
    let(:seller) { create(:named_seller) }
    let(:product1) { create(:product_with_digital_versions, user: seller, price_cents: 1000) }
    let(:product2) { create(:product_with_digital_versions, user: seller, price_cents: 500) }
    let!(:upsell1) { create(:upsell, product: product1, variant: product1.alive_variants.second, name: "Upsell 1", seller:, cross_sell: true, replace_selected_products: true) }
    let!(:upsell2) { create(:upsell, product: product2, offer_code: create(:offer_code, products: [product2], user: seller), name: "Upsell 2", seller:) }
    let!(:upsell2_variant) { create(:upsell_variant, upsell: upsell2, selected_variant: product2.alive_variants.first, offered_variant: product2.alive_variants.second) }
    let(:presenter) { described_class.new(pundit_user: SellerContext.new(user: seller, seller:), upsells: seller.upsells.order(updated_at: :desc), pagination: nil) }
    let(:checkout_presenter) { CheckoutPresenter.new(logged_in_user: seller, ip: nil) }

    before do
      create(:product, user: seller, deleted_at: Time.current)

      build_list :product, 5 do |product, i|
        product.name = "Product #{i}"
        create_list(:upsell_purchase, 2, upsell: upsell1, selected_product: product)
        upsell1.selected_products << product
      end

      create_list(:upsell_purchase, 20, upsell: upsell2, selected_product: product2, upsell_variant: upsell2_variant)
    end

    it "returns the correct props" do
      expect(presenter.upsells_props)
        .to eq({
                 pages: ["discounts", "form", "upsells"],
                 pagination: nil,
                 can_offer_other_sellers_products: false,
                 can_reorder: false,
                 upsells: [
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
                       product_ids: [product2.external_id],
                       type: "fixed",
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
                         name: upsell2_variant.offered_variant.name
                       },
                     }],
                   },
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
                         name: "Untitled 2",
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
                   },
                 ],
                 products: [
                   {
                     id: product1.external_id,
                     name: product1.name,
                     has_multiple_versions: true,
                     native_type: product1.native_type
                   },
                   {
                     id: product2.external_id,
                     name: product2.name,
                     has_multiple_versions: true,
                     native_type: product2.native_type
                   }
                 ]
               })
    end

    it "lets the seller reorder the upsells while the feature is on" do
      Feature.activate_user(:checkout_upsell_order, seller)

      expect(presenter.upsells_props[:can_reorder]).to be(true)
    end

    it "checks version counts for all products in one query" do
      versioned_products = create_list(:product_with_digital_versions, 3, user: seller)
      versionless_product = create(:product, user: seller)
      single_version_product = create(:product, user: seller)
      create(:variant, variant_category: create(:variant_category, link: single_version_product), name: "Untitled 1")
      variant_queries = []
      callback = lambda do |*, payload|
        sql = payload[:sql]
        variant_queries << sql if sql.include?("FROM `base_variants`") && sql.include?("variant_categories")
      end

      props = nil
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        props = presenter.upsells_props
      end

      version_flags = props[:products].to_h { |product| [product[:id], product[:has_multiple_versions]] }
      expect(version_flags.keys).to match_array([product1, product2, *versioned_products, versionless_product, single_version_product].map(&:external_id))
      expect(version_flags.values_at(*[product1, product2, *versioned_products].map(&:external_id))).to all(be true)
      expect(version_flags[versionless_product.external_id]).to be false
      expect(version_flags[single_version_product.external_id]).to be false
      expect(variant_queries.size).to eq(1), variant_queries.join("\n")
    end

    it "lists affiliated products with their seller while the feature is on" do
      owner = create(:user, name: "Owner")
      affiliated_product = create(:product, user: owner)
      create(:direct_affiliate, seller: owner, affiliate_user: seller, products: [affiliated_product])

      expect(presenter.upsells_props[:products].map { _1[:id] }).not_to include(affiliated_product.external_id)

      Feature.activate_user(:affiliate_cross_sells, seller)
      expect(presenter.upsells_props[:products].select { _1[:affiliate_offer] })
        .to eq([{ id: affiliated_product.external_id, name: affiliated_product.name, has_multiple_versions: false, native_type: "digital", affiliate_offer: { seller_name: "Owner", commission_percentage: 3 } }])
    end

    it "lists the commission each affiliated product pays" do
      Feature.activate_user(:affiliate_cross_sells, seller)
      owner = create(:user)
      default_rate, product_rate = create_list(:product, 2, user: owner)
      affiliate = create(:direct_affiliate, seller: owner, affiliate_user: seller, affiliate_basis_points: 1000, products: [default_rate, product_rate])
      affiliate.product_affiliates.find_by!(product: product_rate).update!(affiliate_basis_points: 1250)
      same_rate = create(:product)
      all_products_affiliate = create(:direct_affiliate, seller: same_rate.user, affiliate_user: seller, affiliate_basis_points: 4000, apply_to_all_products: true, products: [same_rate])
      all_products_affiliate.product_affiliates.first.update!(affiliate_basis_points: 500)

      queries = []
      callback = lambda do |_name, _started, _finished, _unique_id, payload|
        queries << payload[:sql] if payload[:sql].include?("affiliate_basis_points")
      end
      props = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { presenter.upsells_props }

      commissions = props[:products].select { _1[:affiliate_offer] }.to_h { [_1[:id], _1[:affiliate_offer][:commission_percentage]] }
      expect(commissions).to eq(
        default_rate.external_id => affiliate.basis_points(product_id: default_rate.id) / 100,
        product_rate.external_id => affiliate.basis_points(product_id: product_rate.id) / 100.0,
        same_rate.external_id => all_products_affiliate.basis_points(product_id: same_rate.id) / 100,
      )
      expect(commissions.values).to eq([10, 12.5, 40])
      expect(queries.size).to eq(1), queries.join("\n")
    end
  end
end
