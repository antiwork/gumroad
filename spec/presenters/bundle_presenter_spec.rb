# frozen_string_literal: true

describe BundlePresenter do
  include Rails.application.routes.url_helpers

  describe ".bundle_product" do
    let(:product) { create(:product_with_digital_versions, quantity_enabled: true) }

    it "returns the correct props" do
      props = ProductPresenter.card_for_web(product:).merge({
                                                              is_quantity_enabled: true,
                                                              price_cents: 100,
                                                              quantity: 2,
                                                              url: product.long_url,
                                                              created_at: product.created_at.iso8601,
                                                              variants: {
                                                                selected_id: product.alive_variants.first.external_id,
                                                                list: [
                                                                  {
                                                                    description: "",
                                                                    id: product.alive_variants.first.external_id,
                                                                    name: "Untitled 1",
                                                                    price_difference: 0
                                                                  },
                                                                  {
                                                                    description: "",
                                                                    id: product.alive_variants.second.external_id,
                                                                    name: "Untitled 2",
                                                                    price_difference: 0
                                                                  }
                                                                ],
                                                              }
                                                            })
      expect(described_class.bundle_product(product:, quantity: 2, selected_variant_id: product.alive_variants.first.external_id)).to eq(props)
    end

    context "when the product has SKUs enabled" do
      before do
        product.update!(skus_enabled: true, skus: [build(:sku)])
      end

      it "returns the correct props" do
        expect(described_class.bundle_product(product:)[:variants]).to eq(
          {
            list: [
              {
                description: "",
                id: product.skus.first.external_id,
                name: "Large",
                price_difference: 0,
              }
            ],
            selected_id: product.skus.first.external_id,
          }
        )
      end
    end
  end

  describe "#shared_props" do
    let(:seller) { create(:named_seller, :eligible_for_service_products) }
    let(:bundle) { create(:product, :bundle, user: seller, name: "Bundle", description: "I am a bundle!", custom_permalink: "bundle") }

    it "returns shared props with minimal bundle data" do
      presenter = described_class.new(bundle:)
      props = presenter.send(:shared_props)

      expect(props.keys).to match_array([:bundle, :id, :unique_permalink, :is_bundle])
      expect(props[:bundle]).to include(:name, :description, :custom_permalink, :is_published)
      expect(props[:id]).to eq(bundle.external_id)
      expect(props[:unique_permalink]).to eq(bundle.unique_permalink)
      expect(props[:is_bundle]).to eq(true)
      expect(props).not_to include(:currency_type, :thumbnail, :taxonomies, :products_count)
    end

    it "includes the default offer code when one is set" do
      presenter = described_class.new(bundle:)
      expect(presenter.send(:shared_props)[:bundle][:default_offer_code]).to be_nil

      offer_code = create(:offer_code, user: seller, products: [bundle], name: "Launch sale")
      bundle.update!(default_offer_code: offer_code)

      props = described_class.new(bundle: bundle.reload).send(:shared_props)
      expect(props[:bundle][:default_offer_code]).to eq(
        id: offer_code.external_id,
        code: offer_code.code,
        name: "Launch sale",
        discount: offer_code.configured_discount_for_display,
      )
    end
  end

  describe "#edit_product_props" do
    let(:seller) { create(:named_seller, :eligible_for_service_products) }
    let(:bundle) { create(:product, :bundle, user: seller) }

    it "has the layout only when the seller can choose one and no custom page replaces the product page" do
      layout_props = -> { described_class.new(bundle: Link.find(bundle.id)).edit_product_props[:bundle].slice(:product_layout) }
      expect(layout_props.call).to eq({})

      Feature.activate_user(:product_layouts, seller)
      expect(layout_props.call).to eq(product_layout: "classic")

      Feature.activate_user(:custom_html_pages, seller)
      bundle.update!(custom_html: "<p>My own page</p>")
      expect(layout_props.call).to eq({})
    end

    it "includes shared props plus product-specific props" do
      presenter = described_class.new(bundle:)
      props = presenter.edit_product_props

      expect(props).to include(:bundle, :id, :unique_permalink, :is_bundle)
      expect(props).to include(:currency_type, :thumbnail, :refund_policies, :seller_refund_policy_enabled, :seller_refund_policy)
      expect(props).to include(:sales_count_for_inventory, :ratings)
      expect(props[:currency_type]).to eq(bundle.price_currency_type)
    end

    it "tells the preview to hide item strikethroughs only when the seller has the flag" do
      expect(described_class.new(bundle:).edit_product_props[:bundle]).not_to have_key(:hide_bundle_item_strikethrough)

      Feature.activate_user(:hide_bundle_item_strikethrough, bundle.user)
      expect(described_class.new(bundle:).edit_product_props[:bundle][:hide_bundle_item_strikethrough]).to eq(true)
    end

    it "enables the description image gallery only when the seller has the flag" do
      expect(described_class.new(bundle:).edit_product_props).not_to have_key(:description_image_gallery_enabled)

      Feature.activate_user(:description_image_gallery, bundle.user)
      expect(described_class.new(bundle:).edit_product_props[:description_image_gallery_enabled]).to eq(true)
    end

    it "leaves the bundle's own files to the Content tab only when the seller has the flag" do
      expect(described_class.new(bundle:).edit_product_props[:bundle]).not_to have_key(:page_enabled)

      Feature.activate_user(:bundle_pages, bundle.user)
      expect(described_class.new(bundle:).edit_product_props[:bundle][:page_enabled]).to eq(true)
    end

    it "lists the files the bundle itself still carries, so the editor can remove them" do
      file = create(
        :product_file,
        link: bundle,
        url: "#{S3_BASE_URL}specs/vol-1.zip",
        display_name: "vol-1.zip",
        size: 139.megabytes
      )

      expect(described_class.new(bundle:).edit_product_props[:bundle][:retained_files]).to eq(
        [
          {
            id: file.external_id,
            name: "vol-1.zip",
            filetype: "zip",
            size: "139 MB",
          }
        ]
      )
    end

    it "omits files that are no longer attached to the bundle" do
      create(:product_file, link: bundle, deleted_at: Time.current)

      expect(described_class.new(bundle:).edit_product_props[:bundle][:retained_files]).to eq([])
    end
  end

  describe "#edit_content_props" do
    let(:seller) { create(:named_seller, :eligible_for_service_products) }
    let(:bundle) { create(:product, :bundle, user: seller) }

    before do
      create(:bundle_product, bundle:, product: create(:product, user: seller), quantity: 1, position: 0)
      bundle.reload
    end

    it "includes shared props plus content-specific props" do
      presenter = described_class.new(bundle: bundle.reload)
      props = presenter.edit_content_props

      expect(props).to include(:bundle, :id, :unique_permalink, :is_bundle)
      expect(props).to include(:products_count, :has_outdated_purchases)
      expect(props[:products_count]).to be_a(Integer)
      expect(props[:has_outdated_purchases]).to be_in([true, false])
      expect(props).not_to include(:currency_type, :thumbnail, :taxonomies, :refund_policies)
    end

    it "takes uploads into the signed-in seller's folder only when the bundle's seller has the flag" do
      expect(described_class.new(bundle:).edit_content_props).not_to have_key(:file_uploads)

      Feature.activate_user(:bundle_pages, seller)
      collaborator = create(:user)
      upload_folder = ->(as) { described_class.new(bundle:).edit_content_props(pundit_user: SellerContext.new(user: as, seller: as))[:file_uploads][:user_id] }

      expect(described_class.new(bundle:).edit_content_props[:file_uploads]).to eq(
        aws_access_key_id: AWS_ACCESS_KEY, s3_url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}", user_id: seller.external_id
      )
      expect([seller, collaborator].map(&upload_folder)).to eq([seller.external_id, collaborator.external_id])
    end

    it "shows the text the bundle's page still has only when the seller has the flag" do
      text = [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Hello!" }] }]
      create(:product_rich_content, entity: bundle, description: text)
      props = -> { described_class.new(bundle: Link.find(bundle.id)).edit_content_props }

      expect(described_class.new(bundle:).edit_content_props.keys).not_to include(:page_text, :page_preview)

      Feature.activate_user(:bundle_pages, seller)
      expect(props.call).to include(page_text: { type: "doc", content: text }, page_preview: [[{ text: { type: "doc", content: text } }]])

      bundle.update!(is_bundle: false)
      expect(props.call).to include(page_text: nil, page_preview: [[{ text: { type: "doc", content: text } }]])
    end

    it "offers to email buyers only to an account that can email them" do
      Feature.activate_user(:bundle_pages, seller)
      can_email = ->(user, as_seller = user) { described_class.new(bundle:).edit_content_props(pundit_user: SellerContext.new(user:, seller: as_seller))[:can_email_buyers] }
      support = create(:team_membership, seller:, role: TeamMembership::ROLE_SUPPORT).user

      create(:refunded_purchase, link: bundle)
      expect(can_email.(seller)).to eq(false)

      create(:purchase, link: bundle)
      expect(can_email.(seller)).to eq(true)
      expect([can_email.(create(:user)), can_email.(support, seller)]).to eq([false, false])
      expect(described_class.new(bundle:).edit_content_props[:can_email_buyers]).to eq(false)
    end

    it "still offers earlier buyers when the bundle purchases are current" do
      create(:purchase, link: bundle, created_at: 1.year.ago)
      create(:purchase, link: bundle, is_bundle_purchase: true)
      bundle.update!(has_outdated_purchases: false)

      expect(described_class.new(bundle:).edit_content_props).to include(has_outdated_purchases: true, has_bundle_purchases: false, has_pre_bundle_purchases: true)
    end

    context "when an update skipped earlier customers" do
      let!(:skipped) { create_list(:purchase, 12, link: bundle, created_at: 1.year.ago) }

      def skipped_buyers(user: seller, as_seller: seller)
        described_class.new(bundle:).edit_content_props(pundit_user: SellerContext.new(user:, seller: as_seller))[:skipped_buyers].call
      end

      before { Bundle::SkippedPurchases.new(bundle).replace("shipping" => skipped.first(2).map(&:id), "email" => skipped.drop(2).map(&:id)) }

      it "groups the customers by reason, lists the first few and counts the rest" do
        expect(skipped_buyers[:count]).to eq(12)
        expect(skipped_buyers[:groups]).to match([
                                                   include(reason: "shipping", count: 2),
                                                   include(reason: "email", count: 10, buyers: skipped[2, 5].map { { id: _1.external_id, label: _1.email } }),
                                                 ])
      end

      it "drops customers the update can no longer reach" do
        [*skipped.first(5), skipped.last].each { _1.update!(is_access_revoked: true) }

        expect(skipped_buyers[:count]).to eq(6)
        expect(skipped_buyers[:groups]).to match([include(reason: "email", count: 6, buyers: skipped[5, 5].map { { id: _1.external_id, label: _1.email } })])
      end

      it "still counts customers beyond the ones it tracks" do
        stub_const("Bundle::SkippedPurchases::MAX_TRACKED_PER_REASON", 2)
        Bundle::SkippedPurchases.new(bundle).replace("email" => skipped.first(3).map(&:id))
        skipped.first(2).each { _1.update!(is_access_revoked: true) }

        expect(skipped_buyers).to eq(count: 1, groups: [{ reason: "email", count: 1, buyers: [] }])
      end

      it "gives a collaborator the count without anyone's email" do
        collaborator = create(:collaborator, seller:, products: [bundle]).affiliate_user

        expect(skipped_buyers(user: collaborator, as_seller: collaborator)).to eq(count: 12, groups: [])
      end
    end

    context "when the bundle is flagged as having outdated purchases" do
      before { bundle.update!(has_outdated_purchases: true) }

      it "offers the update for earlier customers when only purchases from before the bundle exist" do
        create(:purchase, link: bundle, created_at: 1.year.ago)

        expect(described_class.new(bundle:).edit_content_props).to include(has_outdated_purchases: true, has_bundle_purchases: false, has_pre_bundle_purchases: true)
      end

      it "offers the update without earlier customers when every purchase is a bundle purchase" do
        create(:purchase, link: bundle, is_bundle_purchase: true)

        expect(described_class.new(bundle:).edit_content_props).to include(has_outdated_purchases: true, has_bundle_purchases: true, has_pre_bundle_purchases: false)
      end

      it "reports both kinds of customers" do
        create(:purchase, link: bundle, is_bundle_purchase: true)
        create(:purchase, link: bundle, created_at: 1.year.ago)

        expect(described_class.new(bundle:).edit_content_props).to include(has_outdated_purchases: true, has_bundle_purchases: true, has_pre_bundle_purchases: true)
      end

      it "does not count refunded purchases, recurring charges or a new sale that is not flagged yet" do
        create(:refunded_purchase, link: bundle, created_at: 1.year.ago)
        recurring_charge = create(:purchase, link: bundle, created_at: 1.year.ago)
        recurring_charge.update_columns(subscription_id: create(:subscription, link: bundle).id)
        create(:purchase, link: bundle, created_at: 1.day.from_now)

        expect(described_class.new(bundle:).edit_content_props).to include(has_outdated_purchases: false, has_bundle_purchases: false, has_pre_bundle_purchases: false)
      end
    end
  end

  describe "#edit_receipt_props" do
    let(:seller) { create(:named_seller) }
    let(:bundle) { create(:product, :bundle, user: seller, custom_receipt_text: "Thanks!", custom_view_content_button_text: "Start") }

    it "returns the receipt settings of the bundle" do
      expect(described_class.new(bundle:).edit_receipt_props).to include(
        id: bundle.external_id,
        unique_permalink: bundle.unique_permalink,
        combined_receipt_enabled: false,
        custom_receipt_text: "Thanks!",
        custom_receipt_text_max_length: Product::Validations::MAX_CUSTOM_RECEIPT_TEXT_LENGTH,
        custom_view_content_button_text: "Start",
        custom_view_content_button_text_max_length: Product::Validations::MAX_VIEW_CONTENT_BUTTON_TEXT_LENGTH
      )
    end

    it "offers the Receipt tab only when the feature is on" do
      expect(described_class.new(bundle:).edit_product_props[:bundle]).not_to have_key(:receipt_tab_enabled)

      Feature.activate_user(:bundle_combined_receipt, seller)

      expect(described_class.new(bundle:).edit_product_props[:bundle][:receipt_tab_enabled]).to eq(true)
    end
  end

  describe "#edit_share_props" do
    let(:seller) { create(:named_seller, :eligible_for_service_products) }
    let(:bundle) { create(:product, :bundle, user: seller) }

    it "includes shared props plus share-specific props" do
      presenter = described_class.new(bundle:)
      props = presenter.edit_share_props

      expect(props).to include(:bundle, :id, :unique_permalink, :is_bundle)
      expect(props).to include(:taxonomies, :profile_sections)
      expect(props).to include(:currency_type, :sales_count_for_inventory, :ratings)
      expect(props).to include(:seller_refund_policy_enabled, :seller_refund_policy)
      expect(props).not_to include(:thumbnail, :refund_policies, :products_count)
    end
  end
end
