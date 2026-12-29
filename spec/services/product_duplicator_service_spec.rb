# frozen_string_literal: true

require "spec_helper"

describe ProductDuplicatorService do
  let(:seller) { create(:user) }
  let(:s3_url) { "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/specs/magic.mp3" }
  let(:product) do
    product_params = { user: seller, price_cents: 5000, name: "test product",
                       description: "description for test product",
                       is_recurring_billing: true, subscription_duration: "monthly",
                       is_in_preorder_state: true,
                       custom_permalink: "joker", is_adult: "1" }
    create(:product, product_params)
  end
  let!(:product_refund_policy) { create(:product_refund_policy, product:) }

  before do
    product.update!(product_refund_policy_enabled: true)
  end

  it "duplicates the product and marks the duplicate product as draft" do
    file_params = [{ external_id: SecureRandom.uuid, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/pencil.png" },
                   { external_id: SecureRandom.uuid, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/#{seller.external_id}/manual.pdf" }]
    product.save_files!(file_params)

    variant_category = create(:variant_category, title: "sizes", link: product)
    variant_category2 = create(:variant_category, title: "colors", link: product)
    variant = create(:variant, variant_category:, name: "small")
    variant2 = create(:variant, variant_category: variant_category2, name: "red")
    variant3 = create(:variant, variant_category: variant_category2, name: "blue")
    sku = create(:sku, link: product, name: "small - red")
    sku2 = create(:sku, link: product, name: "small - blue")
    variant.skus << sku << sku2
    variant2.skus << sku
    variant3.skus << sku2

    shipping_destination = ShippingDestination.new(country_code: Product::Shipping::ELSEWHERE, one_item_rate_cents: 20, multiple_items_rate_cents: 10)
    shipping_destination2 = ShippingDestination.new(country_code: Compliance::Countries::DEU.alpha2, one_item_rate_cents: 10, multiple_items_rate_cents: 5)
    product.shipping_destinations << shipping_destination << shipping_destination2

    tags = { one: "digital", two: "comic", three: "joker" }
    product.save_tags!(tags)

    offercode = create(:percentage_offer_code, code: "oc1", products: [product], amount_percentage: 50)
    offercode2 = create(:percentage_offer_code, code: "oc2", products: [product], amount_percentage: 100, amount_cents: nil)
    offercode3 = create(:offer_code, code: "oc3", products: [product], amount_cents: 200)
    universal_offer_code = create(:universal_offer_code, code: "uoc1", user: product.user)

    asset = create(:asset_preview_gif, link: product)
    asset2 = create(:asset_preview, link: product)

    preorder_link = create(:preorder_link, link: product, url: s3_url)
    preorder_link.update_attribute(:release_at, 1.month.from_now.round)

    tpa_params = [
      product: product.unique_permalink,
      code: "<span>Third party analytics</span>",
      location: "receipt",
    ]
    ThirdPartyAnalytic.save_third_party_analytics(tpa_params, seller)

    product.save!

    duplicate_product = ProductDuplicatorService.new(product.id).duplicate

    do_not_compare = %w[id name unique_permalink custom_permalink draft purchase_disabled_at created_at updated_at]
    expect(duplicate_product.instance_of?(Link)).to be true
    expect(duplicate_product.unique_permalink).to_not be(nil)
    expect(duplicate_product.custom_permalink).to be(nil)
    expect(duplicate_product.name).to eq "#{product.name} (copy)"
    expect(duplicate_product.draft).to be(true)
    expect(duplicate_product.purchase_disabled_at).to_not be(nil)
    expect(duplicate_product.attributes.except(*do_not_compare)).to eq(product.attributes.except(*do_not_compare))

    do_not_compare = %w[id link_id created_at updated_at]
    expect(duplicate_product.prices.alive.first.attributes.except(*do_not_compare)).to eq(product.prices.alive.first.attributes.except(*do_not_compare))

    expect(duplicate_product.product_files.count).to eq(2)
    expect(duplicate_product.product_files.first.url).to eq(file_params[0][:url])
    expect(duplicate_product.product_files.last.url).to eq(file_params[1][:url])

    expect(duplicate_product.variant_categories.count).to eq(2)
    expect(duplicate_product.variant_categories.first.title).to eq(variant_category.title)
    expect(duplicate_product.variant_categories.last.title).to eq(variant_category2.title)
    expect(duplicate_product.variant_categories.first.variants.count).to eq(1)
    expect(duplicate_product.variant_categories.first.variants.first.name).to eq(variant.name)
    expect(duplicate_product.variant_categories.last.variants.count).to eq(2)
    expect(duplicate_product.variant_categories.last.variants.first.name).to eq(variant2.name)
    expect(duplicate_product.variant_categories.last.variants.last.name).to eq(variant3.name)
    expect(duplicate_product.skus.count).to eq(2)
    expect(duplicate_product.skus.first.name).to eq(sku.name)
    expect(duplicate_product.skus.last.name).to eq(sku2.name)
    expect(duplicate_product.variant_categories.first.variants.first.skus.count).to eq(2)
    expect(duplicate_product.variant_categories.first.variants.first.skus.first.name).to eq(sku.name)
    expect(duplicate_product.variant_categories.first.variants.first.skus.last.name).to eq(sku2.name)
    expect(duplicate_product.variant_categories.last.variants.first.skus.count).to eq(1)
    expect(duplicate_product.variant_categories.last.variants.first.skus.first.name).to eq(sku.name)
    expect(duplicate_product.variant_categories.last.variants.last.skus.count).to eq(1)
    expect(duplicate_product.variant_categories.last.variants.last.skus.first.name).to eq(sku2.name)

    expect(duplicate_product.shipping_destinations.size).to eq(2)
    expect(duplicate_product.shipping_destinations.alive.size).to eq(product.shipping_destinations.alive.size)
    expect(duplicate_product.shipping_destinations.alive.first.country_code).to eq(Product::Shipping::ELSEWHERE)
    expect(duplicate_product.shipping_destinations.alive.last.country_code).to eq(Compliance::Countries::DEU.alpha2)

    expect(duplicate_product.product_taggings.size).to eq(tags.size)
    expect(duplicate_product.tags.size).to eq(tags.size)
    expect(duplicate_product.tags.map(&:name)).to match_array(tags.values)
    # A product's tags come back ordered by the `tags` row each name resolves to, not by the order
    # they were added (see Product::Tags#save_tags!), so the duplicate is compared against the
    # original rather than against the caller's list.
    expect(duplicate_product.tags.map(&:name)).to eq(product.reload.tags.map(&:name))

    expect(duplicate_product.offer_codes.size).to eq(3)
    expect(duplicate_product.product_and_universal_offer_codes.size).to eq(4)
    all_offer_codes = duplicate_product.product_and_universal_offer_codes
    expect(all_offer_codes.first.code).to eq(offercode.code)
    expect(all_offer_codes.first.amount_percentage).to eq(offercode.amount_percentage)
    expect(all_offer_codes.second.code).to eq(offercode2.code)
    expect(all_offer_codes.second.amount_percentage).to eq(offercode2.amount_percentage)
    expect(all_offer_codes.third.code).to eq(offercode3.code)
    expect(all_offer_codes.third.amount_cents).to eq(offercode3.amount_cents)
    expect(all_offer_codes.last.code).to eq(universal_offer_code.code)
    expect(all_offer_codes.last.amount_cents).to eq(universal_offer_code.amount_cents)

    expect(duplicate_product.asset_previews.count).to eq(2)
    expect(duplicate_product.asset_previews.first.guid).to eq(asset.guid)
    expect(duplicate_product.asset_previews.last.guid).to eq(asset2.guid)

    do_not_compare = %w[id link_id created_at updated_at]
    expect(duplicate_product.preorder_link.attributes.except(*do_not_compare)).to eq(product.preorder_link.attributes.except(*do_not_compare))

    expect(duplicate_product.is_recurring_billing).to be(true)
    expect(duplicate_product.subscription_duration).to eq("monthly")

    expect(duplicate_product.third_party_analytics.count).to eq(1)
    expect(duplicate_product.third_party_analytics.first.analytics_code).to eq("<span>Third party analytics</span>")

    expect(duplicate_product.is_adult).to be(true)

    expect(duplicate_product.product_refund_policy_enabled?).to be(true)
    expect(duplicate_product.product_refund_policy.title).to eq(product.product_refund_policy.title)
    expect(duplicate_product.product_refund_policy.fine_print).to eq(product.product_refund_policy.fine_print)
  end

  it "keeps the layout of the original" do
    product.update!(product_layout: "centered")

    expect(described_class.new(product.id).duplicate.product_layout).to eq("centered")
  end

  describe "profile sections" do
    it "duplicates the product's own profile sections and repoints `sections` at the new rows" do
      other_product = create(:product, user: seller)
      products_section = create(:seller_profile_products_section, seller:, product:, header: "Related", shown_products: [other_product.id], add_new_products: false)
      featured_section = create(:seller_profile_featured_product_section, seller:, product:, header: "Featured", featured_product_id: other_product.id)
      product.update!(sections: [products_section.id, featured_section.id], main_section_index: 1)

      duplicate_product = ProductDuplicatorService.new(product.id).duplicate

      expect(duplicate_product.seller_profile_sections.count).to eq(2)
      expect(duplicate_product.sections).not_to include(products_section.id, featured_section.id)

      duplicated_products_section = duplicate_product.seller_profile_sections.find_by(header: "Related")
      expect(duplicated_products_section.shown_products).to eq([other_product.id])
      duplicated_featured_section = duplicate_product.seller_profile_sections.find_by(header: "Featured")
      expect(duplicated_featured_section.featured_product_id).to eq(other_product.id)

      # Order-sensitive: `sections` must preserve the source's order (products section first,
      # featured section second), not just contain the same ids — `main_section_index` is a
      # plain array position into this array.
      expect(duplicate_product.sections).to eq([duplicated_products_section.id, duplicated_featured_section.id])
      expect(duplicate_product.main_section_index).to eq(1)
      expect(duplicate_product.sections[duplicate_product.main_section_index]).to eq(duplicated_featured_section.id)

      # Source product's sections and their scoping are untouched.
      expect(product.reload.sections).to eq([products_section.id, featured_section.id])
      expect(products_section.reload.product_id).to eq(product.id)
    end

    it "does not create profile sections when the product has none" do
      duplicate_product = ProductDuplicatorService.new(product.id).duplicate

      expect(duplicate_product.sections).to eq([])
      expect(duplicate_product.seller_profile_sections.count).to eq(0)
    end
  end

  describe "bundle products" do
    let(:bundle) { create(:product, user: seller, name: "bundle", is_bundle: true, native_type: Link::NATIVE_TYPE_BUNDLE, price_cents: 10_000) }
    let(:first_member) { create(:product, user: seller, name: "first member") }
    let(:second_member) { create(:product, user: seller, name: "second member") }
    let(:license_category) { create(:variant_category, link: second_member, title: "License") }
    let(:license_variant) { create(:variant, variant_category: license_category, name: "Individual License") }

    it "copies the Contents list onto the duplicate, keeping the members, pinned variants, quantities and order" do
      create(:bundle_product, bundle:, product: first_member, quantity: 1, position: 0)
      create(:bundle_product, bundle:, product: second_member, variant: license_variant, quantity: 2, position: 1)

      duplicate_product = described_class.new(bundle.id).duplicate

      expect(duplicate_product.bundle_products.alive.in_order.map { [_1.product, _1.variant, _1.quantity] })
        .to eq([[first_member, nil, 1], [second_member, license_variant, 2]])
    end

    it "does not copy deleted contents" do
      create(:bundle_product, bundle:, product: first_member, position: 0)
      deleted_bundle_product = create(:bundle_product, bundle:, product: second_member, position: 1)
      deleted_bundle_product.mark_deleted!

      duplicate_product = described_class.new(bundle.id).duplicate

      expect(duplicate_product.bundle_products.alive.map(&:product)).to eq([first_member])
    end

    it "copies a membership whose product gained versions after it was added" do
      create(:bundle_product, bundle:, product: first_member, position: 0)
      create_list(:variant, 2, variant_category: create(:variant_category, link: first_member, title: "License"))

      duplicate_product = described_class.new(bundle.id).duplicate

      duplicated_bundle_product = duplicate_product.bundle_products.alive.sole
      expect(duplicated_bundle_product.product).to eq(first_member)
      expect(duplicated_bundle_product.variant).to be_nil
    end
  end

  it "duplicates the product and marks is_duplicating as false" do
    product.update!(is_duplicating: true)

    duplicate_product = ProductDuplicatorService.new(product.id).duplicate

    expect(duplicate_product.is_duplicating).to be false
  end

  it "does not carry the source product's first published date onto the copy" do
    product.update!(first_published_at: 2.days.ago)

    duplicate_product = ProductDuplicatorService.new(product.id).duplicate

    expect(duplicate_product.reload.first_published_at).to be_nil
  end

  it "maintains atomicity and rolls back the transaction if some error occurs in the middle" do
    duplicate_product = nil
    allow_any_instance_of(ProductDuplicatorService).to receive(:duplicate_third_party_analytics).and_raise(RuntimeError)
    expect do
      duplicate_product = ProductDuplicatorService.new(product.id).duplicate
    end.to raise_error(RuntimeError)
    expect(duplicate_product).to be(nil)
    expect(Link.where(name: "#{product.name} (copy)").count).to eq(0)
  end

  it "duplicates released preorder product and sets the new release_at as 1 month from now" do
    preorder_link = create(:preorder_link, link: product, url: s3_url)
    preorder_link.update_attribute(:release_at, 1.day.ago.round)

    duplicate_product = ProductDuplicatorService.new(product.id).duplicate
    expect(duplicate_product).not_to be(nil)
    expect(Link.where(name: "#{product.name} (copy)").count).to eq(1)
    expect(duplicate_product.preorder_link.release_at.to_date).to eq(1.month.from_now.to_date)
  end

  it "does not put membership tiers into an invalid state" do
    product_params = { user: seller, price_cents: 5000, name: "test product",
                       description: "description for test product",
                       is_recurring_billing: true, subscription_duration: "monthly",
                       is_in_preorder_state: true,
                       is_tiered_membership: true }
    product = create(:product, product_params)

    product.variant_categories.alive.first.variants.create!(name: "Second")

    duplicate_product = ProductDuplicatorService.new(product.id).duplicate

    expect(duplicate_product.is_tiered_membership).to eq true
    expect(duplicate_product.variant_categories.alive.size).to eq 1
    expect(duplicate_product.variant_categories.alive.first.variants.pluck(:name)).to eq ["Untitled", "Second"]
  end

  context "duplicating a collab product" do
    before { create(:collaborator, products: [product]) }

    it "does not mark a duplicated collab product as a collab" do
      expect(product.is_collab?).to eq true

      duplicate_product = ProductDuplicatorService.new(product.id).duplicate

      expect(duplicate_product.is_collab?).to eq false
    end
  end

  context "duplicating a product whose source carries row-specific flags" do
    it "does not carry community_chat_enabled onto the copy, because the copy gets no Community" do
      product.update!(community_chat_enabled: true)
      create(:community, resource: product, seller:)

      duplicate_product = ProductDuplicatorService.new(product.id).duplicate

      expect(duplicate_product.reload.community_chat_enabled?).to eq false
      expect(duplicate_product.communities.count).to eq 0
    end

    it "keeps is_unpublished_by_admin on the copy, so duplicating cannot launder a takedown" do
      product.update!(is_unpublished_by_admin: true)

      duplicate_product = ProductDuplicatorService.new(product.id).duplicate

      expect(duplicate_product.reload.is_unpublished_by_admin?).to eq true
      expect { duplicate_product.publish! }.to raise_error(Link::LinkInvalid, Link::UNPUBLISHED_BY_ADMIN_MESSAGE)
    end
  end

  context "duplicating a coffee product" do
    let(:coffee_seller) { create(:user, :eligible_for_service_products) }
    let(:coffee_product) { create(:product, user: coffee_seller, native_type: Link::NATIVE_TYPE_COFFEE) }

    it "raises a validation error when an active coffee product already exists" do
      expect do
        ProductDuplicatorService.new(coffee_product.id).duplicate
      end.to raise_error(ActiveRecord::RecordInvalid, /You can only have one coffee product/)

      expect(coffee_seller.links.where(native_type: Link::NATIVE_TYPE_COFFEE).count).to eq(1)
    end

    it "stores the validation message so the dashboard can surface it" do
      service = ProductDuplicatorService.new(coffee_product.id)
      expect { service.duplicate }.to raise_error(ActiveRecord::RecordInvalid)
      expect(service.recently_failed_error_message).to eq("You can only have one coffee product.")
    end

    it "allows duplicating an archived coffee when no active coffee exists" do
      coffee_product.update!(archived: true)

      duplicate_product = ProductDuplicatorService.new(coffee_product.id).duplicate

      expect(duplicate_product).to be_persisted
      expect(duplicate_product.native_type).to eq(Link::NATIVE_TYPE_COFFEE)
      expect(coffee_seller.links.where(native_type: Link::NATIVE_TYPE_COFFEE).count).to eq(2)
    end
  end

  it "duplicates a product whose variant has a membership price change effective date in the past" do
    variant_category = create(:variant_category, title: "Tier", link: product)
    variant = create(:variant, variant_category:, name: "Premium")
    variant.apply_price_changes_to_existing_memberships = true
    variant.subscription_price_change_effective_date = 3.days.ago.to_date
    variant.subscription_price_change_message = "Price is going up"
    variant.save!(validate: false)

    duplicate_product = ProductDuplicatorService.new(product.id).duplicate

    duplicated_variant = duplicate_product.variant_categories.alive.first.variants.first
    expect(duplicated_variant.name).to eq("Premium")
    expect(duplicated_variant.apply_price_changes_to_existing_memberships).to eq(false)
    expect(duplicated_variant.subscription_price_change_effective_date).to be_nil
    expect(duplicated_variant.subscription_price_change_message).to be_nil
  end

  describe "inventory" do
    let(:product) { create(:product, user: seller, max_purchase_count: 2) }

    it "starts duplicated products with their full inventory" do
      create(:purchase, link: product, quantity: 2)
      expect(product.reload.remaining_for_sale_count).to eq(0)

      duplicate_product = described_class.new(product.id).duplicate

      expect(duplicate_product.sales).to be_empty
      expect(duplicate_product.sales_count_for_inventory).to eq(0)
      expect(duplicate_product.max_purchase_count).to eq(2)
      expect(duplicate_product.remaining_for_sale_count).to eq(2)
      expect(product.reload.sales_count_for_inventory).to eq(2)
      expect(product.remaining_for_sale_count).to eq(0)
    end

    context "with digital versions" do
      let(:product) { create(:product_with_digital_versions, user: seller) }

      it "starts duplicated versions with their full inventory" do
        version = product.alive_variants.first
        version.update!(max_purchase_count: 2)
        create(:purchase, link: product, variant_attributes: [version], quantity: 2)
        expect(version.reload.quantity_left).to eq(0)

        duplicate_product = described_class.new(product.id).duplicate
        duplicated_version = duplicate_product.alive_variants.find_by!(name: version.name)

        expect(duplicated_version.purchases).to be_empty
        expect(duplicated_version.sales_count_for_inventory).to eq(0)
        expect(duplicated_version.max_purchase_count).to eq(2)
        expect(duplicated_version.quantity_left).to eq(2)
        expect(duplicated_version).to be_available
        expect(version.reload.sales_count_for_inventory).to eq(2)
        expect(version.quantity_left).to eq(0)
      end
    end

    context "with membership tiers" do
      let(:product) { create(:membership_product, user: seller) }

      it "starts duplicated tiers with their full inventory" do
        tier = product.default_tier
        tier.update!(max_purchase_count: 2)
        create(:membership_purchase, link: product, tier:, quantity: 2)
        expect(tier.reload.quantity_left).to eq(0)

        duplicate_product = described_class.new(product.id).duplicate
        duplicated_tier = duplicate_product.default_tier

        expect(duplicated_tier.purchases).to be_empty
        expect(duplicated_tier.sales_count_for_inventory).to eq(0)
        expect(duplicated_tier.max_purchase_count).to eq(2)
        expect(duplicated_tier.quantity_left).to eq(2)
        expect(duplicated_tier).to be_available
        expect(tier.reload.sales_count_for_inventory).to eq(2)
        expect(tier.quantity_left).to eq(0)
      end
    end

    context "with physical SKUs" do
      let(:product) { create(:physical_product, user: seller) }

      it "starts duplicated SKUs with their full inventory" do
        sku = product.skus.is_default_sku.sole
        sku.update!(max_purchase_count: 2)
        create(:physical_purchase, link: product, variant_attributes: [sku], quantity: 2)
        expect(sku.reload.quantity_left).to eq(0)

        duplicate_product = described_class.new(product.id).duplicate
        duplicated_sku = duplicate_product.skus.is_default_sku.sole

        expect(duplicated_sku.purchases).to be_empty
        expect(duplicated_sku.sales_count_for_inventory).to eq(0)
        expect(duplicated_sku.max_purchase_count).to eq(2)
        expect(duplicated_sku.quantity_left).to eq(2)
        expect(duplicated_sku).to be_available
        expect(sku.reload.sales_count_for_inventory).to eq(2)
        expect(sku.quantity_left).to eq(0)
      end
    end
  end

  describe "call durations" do
    let(:seller) { create(:user, :eligible_for_service_products) }
    let(:product) { create(:call_product, user: seller, durations: [30, 60]) }

    it "preserves the buyer's duration options when duplicating a call" do
      source_category = product.variant_categories.alive.sole
      product.alive_variants.find_by!(duration_in_minutes: 60).update!(
        description: "An extended consultation",
        price_difference_cents: 500
      )
      source_options = product.options

      duplicate_product = described_class.new(product.id).duplicate

      expect(duplicate_product.options.map { _1.except(:id) }).to eq(source_options.map { _1.except(:id) })
      expect(duplicate_product.variant_categories.alive.sole.title).to eq("Duration")
      expect(duplicate_product.alive_variants.pluck(:duration_in_minutes)).to contain_exactly(30, 60)
      expect(duplicate_product.options.pluck(:id)).not_to include(*source_options.pluck(:id))
      expect(product.reload.variant_categories.alive.sole).to eq(source_category)
      expect(product.options).to eq(source_options)
    end

    [false, true].each do |with_deleted_child|
      it "recovers durations when the first legacy category has #{with_deleted_child ? 'only deleted variants' : 'no variants'}" do
        legacy_product = create(:call_product, :unpublished, user: seller, durations: [])
        shadow_category = legacy_product.variant_categories.alive.sole
        if with_deleted_child
          deleted_child = create(:variant, variant_category: shadow_category, name: "Deleted 15 minutes", duration_in_minutes: 15)
          deleted_child.update_attribute(:deleted_at, Time.current)
        end
        populated_category = create(:variant_category, link: legacy_product, title: "Duration")
        create(:variant, variant_category: populated_category, name: "30 minutes", duration_in_minutes: 30)
        create(:variant, variant_category: populated_category, name: "60 minutes", duration_in_minutes: 60, price_difference_cents: 500)
        deleted_category = create(:variant_category, link: legacy_product, title: "Old durations", deleted_at: Time.current)
        deleted_variant = create(:variant, variant_category: deleted_category, name: "15 minutes", duration_in_minutes: 15, deleted_at: Time.current)
        source_category_ids = legacy_product.variant_categories.alive.pluck(:id)
        source_variant_ids = legacy_product.alive_variants.pluck(:id)
        expect(legacy_product.options).to eq([])

        duplicate_product = described_class.new(legacy_product.id).duplicate

        expect(duplicate_product.options.pluck(:duration_in_minutes)).to eq([30, 60])
        expect(duplicate_product.options.pluck(:price_difference_cents)).to eq([0, 500])
        expect(duplicate_product.variant_categories.alive.sole.title).to eq("Duration")
        copied_deleted_category = duplicate_product.variant_categories.find_by!(title: "Old durations")
        expect(copied_deleted_category).to be_deleted
        expect(copied_deleted_category.variants.sole).to be_deleted
        expect(copied_deleted_category.variants.sole.name).to eq("15 minutes")
        if with_deleted_child
          copied_deleted_child = duplicate_product.base_variants.find_by!(name: "Deleted 15 minutes")
          expect(copied_deleted_child).to be_deleted
          expect(copied_deleted_child.variant_category).to be_deleted
          expect(deleted_child.reload.variant_category).to eq(shadow_category)
          expect(deleted_child).to be_deleted
        end
        expect(shadow_category.reload).to be_alive
        expect(legacy_product.reload.variant_categories.alive.pluck(:id)).to eq(source_category_ids)
        expect(legacy_product.alive_variants.pluck(:id)).to eq(source_variant_ids)
        expect(legacy_product.options).to eq([])
        expect(deleted_category.reload).to be_deleted
        expect(deleted_variant.reload).to be_deleted
      end
    end

    it "keeps an empty duration category when copying an unfinished call draft" do
      empty_product = create(:call_product, :unpublished, user: seller, durations: [])
      source_category = empty_product.variant_categories.alive.sole

      duplicate_product = described_class.new(empty_product.id).duplicate

      expect(duplicate_product.variant_categories.alive.sole.title).to eq("Duration")
      expect(duplicate_product.alive_variants).to be_empty
      expect(duplicate_product.options).to eq([])
      expect(empty_product.reload.variant_categories.alive.sole).to eq(source_category)
    end
  end

  describe "prices" do
    it "handles products with rental prices" do
      product.is_recurring_billing = false
      product.purchase_type = "buy_and_rent"
      product.save!
      create(:price, link: product, price_cents: 300, is_rental: true)

      duplicate_product = ProductDuplicatorService.new(product.id).duplicate

      expect(duplicate_product.prices.size).to eq 2
      expect(duplicate_product.rental_price_cents).to eq 300
      expect(duplicate_product.buy_price_cents).to eq 5000
    end
  end

  describe "asset previews" do
    it "handles asset preview attachments for images" do
      asset_preview = AssetPreview.new(link: create(:product))
      asset_preview.file.attach(fixture_file_upload("test-small.jpg", "image/jpeg"))
      asset_preview.save!
      asset_preview.file.analyze

      duplicate_product = ProductDuplicatorService.new(asset_preview.link.id).duplicate

      expect(duplicate_product.asset_previews.count).to eq(1)
      expect(duplicate_product.asset_previews.first.file.attached?).to eq(true)
      expect(duplicate_product.asset_previews.first.file.analyzed?).to eq(true)
    end

    it "handles asset preview attachments for videos" do
      asset_preview = AssetPreview.new(link: create(:product))
      asset_preview.file.attach(fixture_file_upload("thing.mov", "video/quicktime"))
      asset_preview.save!
      asset_preview.file.analyze

      duplicate_product = ProductDuplicatorService.new(asset_preview.link.id).duplicate

      expect(duplicate_product.asset_previews.count).to eq(1)
      expect(duplicate_product.asset_previews.first.file.attached?).to eq(true)
      expect(duplicate_product.asset_previews.first.file.analyzed?).to eq(true)
    end

    it "ignores deleted asset previews" do
      asset_preview = AssetPreview.new(link: create(:product))
      asset_preview.file.attach(fixture_file_upload("test-small.jpg", "image/jpeg"))
      asset_preview.save!
      asset_preview.file.analyze
      asset_preview.mark_deleted

      duplicate_product = ProductDuplicatorService.new(asset_preview.link.id).duplicate

      expect(duplicate_product.asset_previews.count).to eq(0)
    end

    it "preserves the cover order when duplicating" do
      product = create(:product)
      asset_preview1 = AssetPreview.new(link: product)
      asset_preview1.file.attach(fixture_file_upload("test-small.jpg", "image/jpeg"))
      asset_preview1.save!
      asset_preview1.file.analyze

      asset_preview2 = AssetPreview.new(link: product)
      asset_preview2.file.attach(fixture_file_upload("smilie.png", "image/png"))
      asset_preview2.save!
      asset_preview2.file.analyze

      asset_preview3 = AssetPreview.new(link: product)
      asset_preview3.file.attach(fixture_file_upload("thing.mov", "video/quicktime"))
      asset_preview3.save!
      asset_preview3.file.analyze

      product.reorder_previews({ asset_preview1.guid => 2, asset_preview2.guid => 0, asset_preview3.guid => 1 })

      duplicate_product = ProductDuplicatorService.new(product.id).duplicate

      expect(duplicate_product.asset_previews.count).to eq(3)
      expect(duplicate_product.display_asset_previews.first.file.filename.to_s).to eq("smilie.png")
      expect(duplicate_product.display_asset_previews.second.file.filename.to_s).to eq("thing.mov")
      expect(duplicate_product.display_asset_previews.third.file.filename.to_s).to eq("test-small.jpg")
    end
  end

  describe "thumbnail" do
    it "handles duplication for an image attachment" do
      thumbnail = Thumbnail.new(product: create(:product))
      blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("smilie.png"), filename: "smilie.png")
      blob.analyze
      thumbnail.file.attach(blob)
      thumbnail.save!

      duplicate_product = ProductDuplicatorService.new(thumbnail.product.id).duplicate

      expect(duplicate_product.thumbnail).to_not eq(nil)
      expect(duplicate_product.thumbnail.file.attached?).to eq(true)
      expect(duplicate_product.thumbnail.file.analyzed?).to eq(true)
    end
  end

  describe "rich content" do
    it "duplicates the variant-level rich content ensuring the integrity of the file embeds" do
      product_file1 = create(:product_file, link: product)
      product_file2 = create(:readable_document, link: product)
      product_file3 = create(:listenable_audio, link: product)
      product_file4 = create(:streamable_video, link: product)
      category = create(:variant_category, link: product, title: "Versions")
      version1 = create(:variant, variant_category: category, name: "Version 1")
      version1.product_files << product_file1
      version2 = create(:variant, variant_category: category, name: "Version 2")
      version2.product_files << product_file2
      version2.product_files << product_file3
      version2.product_files << product_file4
      create(:rich_content, entity: version1, description: [
               { "type" => "paragraph", "content" => [{ "text" => "This is Version 1 content", "type" => "text" }] },
               { "type" => "fileEmbed", "attrs" => { "id" => product_file1.external_id, "uid" => "product-file-1-uid" } }
             ])
      create(:rich_content, entity: version2, description: [
               { "type" => "paragraph", "content" => [{ "text" => "This is Version 2 content", "type" => "text" }] },
               { "type" => "fileEmbed", "attrs" => { "id" => product_file2.external_id, "uid" => "product-file-2-uid" } },
               { "type" => "fileEmbedGroup",
                 "attrs" => { "uid" => "folder-uid", "name" => "Folder" },
                 "content" => [
                   { "type" => "fileEmbed", "attrs" => { "id" => product_file3.external_id, "uid" => "product-file-3-uid" } },
                   { "type" => "fileEmbed", "attrs" => { "id" => product_file4.external_id, "uid" => "product-file-4-uid" } }
                 ] }
             ])

      duplicate_product = ProductDuplicatorService.new(product.id).duplicate
      duplicate_product_files = duplicate_product.product_files.alive
      duplicate_product_file1 = duplicate_product_files.find_by(url: product_file1.url)
      duplicate_product_file2 = duplicate_product_files.find_by(url: product_file2.url)
      duplicate_product_file3 = duplicate_product_files.find_by(url: product_file3.url)
      duplicate_product_file4 = duplicate_product_files.find_by(url: product_file4.url)
      duplicate_product_version1 = duplicate_product.alive_variants.find_by(name: "Version 1")
      duplicate_product_version2 = duplicate_product.alive_variants.find_by(name: "Version 2")
      expect(duplicate_product_files.size).to eq(4)
      expect(duplicate_product.alive_variants.size).to eq(2)
      expect(duplicate_product_version1.product_files.alive).to eq([duplicate_product_file1])
      expect(duplicate_product_version2.product_files.alive).to eq([duplicate_product_file2, duplicate_product_file3, duplicate_product_file4])
      expect(duplicate_product_version1.alive_rich_contents.first.description).to eq(
        [
          { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "This is Version 1 content" }] },
          { "type" => "fileEmbed", "attrs" => { "id" => duplicate_product_file1.external_id, "uid" => "product-file-1-uid" } }
        ]
      )
      expect(duplicate_product_version2.alive_rich_contents.first.description).to eq(
        [
          { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "This is Version 2 content" }] },
          { "type" => "fileEmbed", "attrs" => { "id" => duplicate_product_file2.external_id, "uid" => "product-file-2-uid" } },
          { "type" => "fileEmbedGroup",
            "attrs" => { "uid" => "folder-uid", "name" => "Folder" },
            "content" => [
              { "type" => "fileEmbed", "attrs" => { "id" => duplicate_product_file3.external_id, "uid" => "product-file-3-uid" } },
              { "type" => "fileEmbed", "attrs" => { "id" => duplicate_product_file4.external_id, "uid" => "product-file-4-uid" } }
            ] }
        ]
      )
    end

    it "keeps a content page's grid layout" do
      create(:product_rich_content, entity: product, layout: "grid")

      duplicate_product = ProductDuplicatorService.new(product.id).duplicate

      expect(duplicate_product.alive_rich_contents.sole.layout).to eq("grid")
    end

    it "prunes a file embed group whose only child is a stale dead foreign embed" do
      foreign_product = create(:product, user: product.user)
      dead_foreign_file = create(:product_file, link: foreign_product, deleted_at: Time.current)
      paragraph = { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Keep me" }] }
      dead_embed_group = {
        "type" => "fileEmbedGroup",
        "attrs" => { "uid" => SecureRandom.uuid, "name" => "Stale folder" },
        "content" => [
          { "type" => "fileEmbed", "attrs" => { "id" => dead_foreign_file.external_id, "uid" => SecureRandom.uuid } }
        ]
      }
      source = build(:product_rich_content, entity: product, description: [paragraph, dead_embed_group])
      source.save!(validate: false)

      duplicate_product = ProductDuplicatorService.new(product.id).duplicate

      expect(duplicate_product.alive_rich_contents.sole.description).to eq([paragraph])
    end
  end

  describe "error handling" do
    it "stores the error message on failure and re-raises" do
      service = ProductDuplicatorService.new(product.id)
      allow(service).to receive(:post_process_attachments).and_raise(StandardError, "Something broke")

      expect { service.duplicate }.to raise_error(StandardError, "Something broke")
      expect(ProductDuplicatorService.new(product.id).recently_failed_error_message).to eq("Something broke")
    end
  end

  describe "public files" do
    let(:seller) { create(:user) }
    let(:product) { create(:product, user: seller) }
    let(:public_file1) { create(:public_file, :with_audio, resource: product) }
    let(:public_file2) { create(:public_file, :with_audio, resource: product) }
    let(:description) do
      <<~HTML
        <p>Some text</p>
        <public-file-embed id="#{public_file1.public_id}"></public-file-embed>
        <p>Hello world!</p>
        <public-file-embed id="#{public_file2.public_id}"></public-file-embed>
        <p>More text</p>
      HTML
    end

    before do
      product.update!(description:)
    end

    it "duplicates public files and updates their embed IDs in the description" do
      duplicate_product = ProductDuplicatorService.new(product.id).duplicate

      expect(product.reload.description).to eq(description)
      expect(duplicate_product.public_files.count).to eq(2)
      duplicated_file1 = duplicate_product.public_files.alive.find_by(display_name: public_file1.display_name)
      duplicated_file2 = duplicate_product.public_files.alive.find_by(display_name: public_file2.display_name)
      expect(duplicated_file1.file).to be_attached
      expect(duplicated_file1.public_id).not_to eq(public_file1.public_id)
      expect(duplicated_file1.display_name).to eq(public_file1.display_name)
      expect(duplicated_file1.original_file_name).to eq(public_file1.original_file_name)
      expect(duplicated_file1.file_type).to eq(public_file1.file_type)
      expect(duplicated_file1.file_group).to eq(public_file1.file_group)
      expect(duplicated_file2.file).to be_attached
      expect(duplicated_file2.public_id).not_to eq(public_file2.public_id)
      expect(duplicated_file2.display_name).to eq(public_file2.display_name)
      expect(duplicated_file2.original_file_name).to eq(public_file2.original_file_name)
      expect(duplicated_file2.file_type).to eq(public_file2.file_type)
      expect(duplicated_file2.file_group).to eq(public_file2.file_group)
      expect(duplicate_product.description).to eq(description.gsub(public_file1.public_id, duplicated_file1.public_id).gsub(public_file2.public_id, duplicated_file2.public_id))
    end

    it "removes embeds for non-existent public files" do
      public_file1.mark_deleted!

      description_with_invalid_embeds = <<~HTML
        <p>Some text</p>
        <public-file-embed id="#{public_file1.public_id}"></public-file-embed>
        <p>Middle text</p>
        <public-file-embed id="#{public_file2.public_id}"></public-file-embed>
        <public-file-embed id="nonexistent"></public-file-embed>
        <public-file-embed></public-file-embed>
        <p>More text</p>
      HTML
      product.update!(description: description_with_invalid_embeds)

      duplicate_product = ProductDuplicatorService.new(product.id).duplicate

      duplicated_file = duplicate_product.public_files.alive.sole
      expect(duplicated_file.file).to be_attached
      expect(duplicated_file.file.blob).to eq(public_file2.file.blob)
      expect(duplicated_file.display_name).to eq(public_file2.display_name)
      expect(duplicate_product.description.scan(/<public-file-embed/).size).to eq(1)
      expect(duplicate_product.description).to include("<public-file-embed id=\"#{duplicated_file.public_id}\"></public-file-embed>")
    end
  end
end
