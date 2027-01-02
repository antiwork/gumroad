# frozen_string_literal: true

require "spec_helper"

describe ProductPresenter do
  include Rails.application.routes.url_helpers
  include PreorderHelper
  include ProductsHelper

  describe ".cached_sales_count" do
    it "uses the provided latest sale id without querying sales" do
      product = instance_double(
        Link,
        should_show_sales_count?: true,
        cache_key: "links/1-#{SecureRandom.hex}",
        price_cents: 100,
        successful_sales_count: 7,
      )

      expect(product).not_to receive(:sales)

      expect(described_class.cached_sales_count(product, latest_sale_id: 123)).to eq(7)
    end

    it "leaves the count out, and does not cache that, when search is too slow" do
      product = instance_double(Link, should_show_sales_count?: true, cache_key: "links/1-#{SecureRandom.hex}", price_cents: 100)
      allow(product).to receive(:successful_sales_count).and_raise(WebSearchLimits::BudgetExceeded)
      expect(described_class.cached_sales_count(product, latest_sale_id: 123)).to be_nil

      allow(product).to receive(:successful_sales_count).and_return(7)
      expect(described_class.cached_sales_count(product, latest_sale_id: 123)).to eq(7)
    end
  end

  describe ".new_page_props" do
    let(:new_seller) { create(:named_seller) }
    let(:existing_seller) { create(:user) }

    before do
      create(:product, user: existing_seller)
    end

    it "returns well-formed props with show_orientation_text true for new users with no products" do
      props = described_class.new_page_props(current_seller: new_seller)
      release_at_date = displayable_release_at_date(1.month.from_now, new_seller.timezone)

      expect(props).to match(
        {
          current_seller_currency_code: "usd",
          native_product_types: ["digital", "course", "ebook", "membership", "bundle"],
          service_product_types: ["commission", "call", "coffee"],
          release_at_date:,
          show_orientation_text: true,
          eligible_for_service_products: false,
          ai_generation_enabled: false,
          ai_promo_dismissed: false,
        }
      )
    end

    it "returns well-formed props with show_orientation_text false for existing users with products" do
      props = described_class.new_page_props(current_seller: existing_seller)
      release_at_date = displayable_release_at_date(1.month.from_now, existing_seller.timezone)

      expect(props).to match(
        {
          current_seller_currency_code: "usd",
          native_product_types: ["digital", "course", "ebook", "membership", "bundle"],
          service_product_types: ["commission", "call", "coffee"],
          release_at_date:,
          show_orientation_text: false,
          eligible_for_service_products: false,
          ai_generation_enabled: false,
          ai_promo_dismissed: false,
        }
      )
    end

    context "physical products are enabled" do
      before { allow(existing_seller).to receive(:can_create_physical_products?).and_return(true) }

      it "includes physical in the native product types" do
        expect(described_class.new_page_props(current_seller: existing_seller)[:native_product_types]).to include("physical")
      end
    end

    context "user is eligible for service products" do
      let(:existing_seller) { create(:user, :eligible_for_service_products) }

      it "sets eligible_for_service_products to true" do
        expect(described_class.new_page_props(current_seller: existing_seller)[:eligible_for_service_products]).to eq(true)
      end
    end
  end

  describe "product layout" do
    let(:seller) { create(:named_user) }
    let(:product) { create(:product, user: seller, product_layout: "side") }
    let(:request) { instance_double(ActionDispatch::Request, host: "test.gumroad.com", host_with_port: "test.gumroad.com:1234", protocol: "http", remote_ip: "0.0.0.0", params: {}, cookie_jar: {}) }
    let(:presenter) { described_class.new(product:, request:, pundit_user: SellerContext.logged_out) }

    it "reaches the editor and the product page only when the seller has product layouts" do
      expect(presenter.edit_props[:product]).not_to have_key(:product_layout)
      expect(presenter.product_props(seller_custom_domain_url: nil)[:product]).not_to have_key(:product_layout)

      Feature.activate_user(:product_layouts, seller)
      expect(presenter.edit_props[:product][:product_layout]).to eq("side")
      expect(presenter.product_props(seller_custom_domain_url: nil)[:product][:product_layout]).to eq("side")
    end
  end

  describe "#edit_props receipt From preview" do
    it "quotes a seller name containing an RFC 5322 special" do
      seller = create(:named_user, name: "Smith, John")
      product = create(:product, user: seller)
      request = instance_double(ActionDispatch::Request, host: "test.gumroad.com", host_with_port: "test.gumroad.com:1234", protocol: "http", remote_ip: "0.0.0.0", params: {}, cookie_jar: {})

      props = described_class.new(product:, request:).edit_props

      expect(props[:receipt_email_from]).to eq(%("Smith, John" <noreply@#{CUSTOMERS_MAIL_DOMAIN}>))
    end
  end

  describe "#product_props" do
    let(:request) { instance_double(ActionDispatch::Request, host: "test.gumroad.com", host_with_port: "test.gumroad.com:31337", protocol: "http", cookie_jar: {}, params: {}, remote_ip: "0.0.0.0") }
    let(:buyer) { create(:user) }
    let(:pundit_user) { SellerContext.new(user: buyer, seller: buyer) }
    let(:product) { create(:product) }
    let!(:purchase) { create(:purchase, link: product, purchaser: buyer) }

    it "returns properties from the page presenter" do
      expect(ProductPresenter::ProductProps).to receive(:new).with(product:).and_call_original

      expect(described_class.new(product:, request:, pundit_user:).product_props(recommended_by: "discover", seller_custom_domain_url: nil)).to eq(
        {
          product: {
            id: product.external_id,
            price_cents: 100,
            **ProductPresenter::InstallmentPlanProps.new(product:).props,
            covers: [],
            currency_code: Currency::USD,
            buyer_currency_display: {
              product_id: product.external_id,
              buyer_currency_shown: "usd",
              product_currency: "usd",
              buyer_local_price_cents: nil,
              rate: nil,
              display_mode: "default"
            },
            custom_view_content_button_text: nil,
            custom_button_text_option: nil,
            description_html: "This is a collection of works spanning 1984 — 1994, while I spent time in a shack in the Andes.",
            pwyw: nil,
            is_sales_limited: false,
            is_recurring_billing: false,
            is_tiered_membership: false,
            is_legacy_subscription: false,
            long_url: short_link_url(product.unique_permalink, host: product.user.subdomain_with_protocol),
            main_cover_id: nil,
            name: product.name,
            permalink: product.unique_permalink,
            preorder: nil,
            duration_in_months: nil,
            quantity_remaining: nil,
            ratings: {
              count: 0,
              average: 0,
              percentages: [0, 0, 0, 0, 0],
            },
            seller: {
              avatar_url: ActionController::Base.helpers.image_url("gumroad-default-avatar-5.png"),
              id: product.user.external_id,
              name: product.user.username,
              profile_url: product.user.profile_url(recommended_by: "discover"),
              is_verified: false,
            },
            collaborating_user: nil,
            is_compliance_blocked: false,
            is_published: true,
            is_physical: false,
            attributes: [],
            free_trial: nil,
            is_quantity_enabled: false,
            is_multiseat_license: false,
            is_licensed: false,
            hide_sold_out_variants: false,
            native_type: "digital",
            is_stream_only: false,
            streamable: false,
            options: [],
            rental: nil,
            recurrences: nil,
            rental_price_cents: nil,
            sales_count: nil,
            summary: nil,
            thumbnail_url: nil,
            analytics: product.analytics_data,
            has_third_party_analytics: false,
            ppp_details: nil,
            can_edit: false,
            viewer_is_seller: false,
            waitlist: nil,
            refund_policy: {
              title: "30-day money back guarantee",
              fine_print: nil,
              updated_at: buyer.refund_policy.updated_at.to_date,
            },
            bundle_products: [],
            public_files: [],
            file_summaries: { product: nil, options: {} },
          },
          discount_code: nil,
          sale_label: nil,
          selection_discounts: { url_code: nil, quantity: 1, recurrence: nil, option_id: nil, price_cents: nil, options: {}, rent_options: nil },
          purchase: {
            content_url: nil,
            id: purchase.external_id,
            email_digest: purchase.email_digest,
            created_at: purchase.created_at,
            membership: nil,
            review: nil,
            review_account_name: purchase.rater_account_name,
            should_show_receipt: true,
            was_paid: true,
            is_gift_receiver_purchase: false,
            show_view_content_button_on_product_page: false,
            subscription_has_lapsed: false,
            total_price_including_tax_and_shipping: "$1",
            license_key: nil
          },
          wishlists: [],
        }
      )
    end
  end

  describe "#product_page_props" do
    let(:request) { ActionDispatch::TestRequest.create }
    let(:pundit_user) { SellerContext.new(user: @user, seller: @user) }
    let(:seller) { create(:user) }
    let(:product) { create(:product, user: seller, main_section_index: 1) }
    let(:sections) { create_list(:seller_profile_products_section, 2, seller: seller, product:) }

    it "returns the properties for the product page" do
      product.update!(sections: sections.map(&:id).reverse)
      presenter = described_class.new(product:, request:, pundit_user:)
      sections_props = ProfileSectionsPresenter.new(seller:, query: product.seller_profile_sections).props(request:, pundit_user:, seller_custom_domain_url: nil)
      expect(ProfileSectionsPresenter).to receive(:new).with(seller:, query: product.seller_profile_sections).and_call_original

      expect(presenter.product_page_props(seller_custom_domain_url: nil)).to eq({
                                                                                  **presenter.product_props(seller_custom_domain_url: nil),
                                                                                  **sections_props,
                                                                                  sections: sections_props[:sections].reverse,
                                                                                  main_section_index: 1,
                                                                                })
    end

    it "embeds the featured product in the seller's own view, without edit controls" do
      featured_product = create(:product, user: seller, name: "My featured product")
      section = create(:seller_profile_featured_product_section, seller:, product:, featured_product_id: featured_product.id)
      product.update!(sections: [section.id])
      presenter = described_class.new(product:, request:, pundit_user: SellerContext.new(user: seller, seller:))

      section_props = presenter.product_page_props(seller_custom_domain_url: nil)[:sections].sole

      expect(section_props[:featured_product_id]).to eq(featured_product.external_id)
      expect(section_props[:props][:product]).to include(id: featured_product.external_id, name: "My featured product", can_edit: false)
    end

    it "embeds no featured product in the seller's own view when that product was deleted" do
      featured_product = create(:product, user: seller)
      section = create(:seller_profile_featured_product_section, seller:, product:, featured_product_id: featured_product.id)
      product.update!(sections: [section.id])
      featured_product.update_column(:deleted_at, 1.day.ago)
      presenter = described_class.new(product:, request:, pundit_user: SellerContext.new(user: seller, seller:))

      section_props = presenter.product_page_props(seller_custom_domain_url: nil)[:sections].sole

      expect(section_props).to have_key(:props)
      expect(section_props[:props]).to be_nil
    end
  end

  describe "product page cost with many profile sections (gp#4844)" do
    let(:request) { ActionDispatch::TestRequest.create }
    let(:visitor_pundit_user) { SellerContext.logged_out }

    def build_page_props(section_count:)
      # A fresh seller per call, so each measurement starts from exactly `section_count` sections.
      seller = create(:user, product_page_storefront_enabled: true)
      shown_products = create_list(:product, 4, user: seller)
      page_product = create(:product, user: seller)
      product_ids = shown_products.map(&:id)
      allow_any_instance_of(ProfileSectionsPresenter).to receive(:section_search_results)
        .and_wrap_original { |_original, *| { total: product_ids.size, filetypes_data: [], tags_data: [], products: product_ids.dup } }
      create_list(:seller_profile_products_section, section_count, seller:, shown_products: shown_products.map(&:id))
      Rails.cache.clear
      props = nil
      card_builds = 0
      allow(ProductPresenter).to receive(:card_for_web).and_wrap_original { |original, **kwargs| card_builds += 1; original.call(**kwargs) }
      queries = 0
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
        queries += 1 unless payload[:name] == "SCHEMA" || payload[:cached]
      end
      allocations_before = GC.stat(:total_allocated_objects)
      begin
        props = described_class.new(product: page_product.reload, request:, pundit_user: visitor_pundit_user).product_page_props(seller_custom_domain_url: nil)
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end
      { props:, shown_products:, card_builds:, queries:, allocations: GC.stat(:total_allocated_objects) - allocations_before }
    end

    it "builds each product card once however many sections list it, and keeps the rendered sections unchanged" do
      few = build_page_props(section_count: 3)
      many = build_page_props(section_count: 30)

      expect(few[:props][:sections].size).to eq(3)
      expect(many[:props][:sections].size).to eq(30)
      expect(many[:card_builds]).to eq(many[:shown_products].size)
      expect(many[:card_builds]).to eq(few[:card_builds])

      cards = many[:props][:sections].map { |section| section[:search_results][:products] }
      expect(cards.uniq.size).to eq(1)
      expect(cards.first.map { _1[:id] }).to match_array(many[:shown_products].map(&:external_id))
      # Sections must not share card objects, so one section's props can't be changed through another's.
      expect(cards.first.first).not_to equal(cards.second.first)
    end

    it "does not grow queries or allocations in proportion to the section count" do
      build_page_props(section_count: 3) # warm class-level caches
      few = build_page_props(section_count: 3)
      many = build_page_props(section_count: 30)

      # 10x the sections. The per-section part is the section row's own props, never a card build.
      expect(many[:queries]).to be <= few[:queries] + 30
      expect(many[:allocations]).to be < few[:allocations] * 4
    end
  end

  describe "product page storefront catalog" do
    let(:request) { ActionDispatch::TestRequest.create }
    let(:seller) { create(:user, product_page_storefront_enabled: true) }
    let(:visitor_pundit_user) { SellerContext.logged_out }
    let(:membership) { create(:membership_product, user: seller) }

    before do
      # A second published product so the catalog has something beyond the membership itself.
      create(:product, user: seller)
      allow_any_instance_of(ProfileSectionsPresenter).to receive(:section_search_results).and_return({ total: 2, filetypes_data: [], tags_data: [], products: [] })
    end

    it "shows the seller's catalog on a product page with no curated sections" do
      props = described_class.new(product: membership, request:, pundit_user: visitor_pundit_user).product_page_props(seller_custom_domain_url: nil)

      expect(props[:sections].size).to eq(1)
      expect(props[:sections].first[:id]).to eq(ProfileSectionsPresenter::DEFAULT_PRODUCTS_SECTION_ID)
      expect(props[:main_section_index]).to eq(0)
    end

    it "still shows the product when search is too slow to list the catalog" do
      allow_any_instance_of(ProfileSectionsPresenter).to receive(:section_search_results).and_raise(WebSearchLimits::BudgetExceeded)

      props = described_class.new(product: membership, request:, pundit_user: visitor_pundit_user).product_page_props(seller_custom_domain_url: nil)

      expect(props[:product][:name]).to eq(membership.name)
      expect(props[:sections]).to eq([])
    end

    it "shows the catalog for non-membership products too" do
      product = create(:product, user: seller)

      props = described_class.new(product:, request:, pundit_user: visitor_pundit_user).product_page_props(seller_custom_domain_url: nil)

      expect(props[:sections].size).to eq(1)
      expect(props[:sections].first[:id]).to eq(ProfileSectionsPresenter::DEFAULT_PRODUCTS_SECTION_ID)
    end

    it "shows the virtual catalog when the seller has only non-product profile sections" do
      create(:seller_profile_posts_section, seller:)

      props = described_class.new(product: membership, request:, pundit_user: visitor_pundit_user).product_page_props(seller_custom_domain_url: nil)

      expect(props[:sections].size).to eq(1)
      expect(props[:sections].first[:id]).to eq(ProfileSectionsPresenter::DEFAULT_PRODUCTS_SECTION_ID)
    end

    it "shows the seller's saved profile products sections when they have customized their profile" do
      section = create(:seller_profile_products_section, seller:)
      create(:seller_profile_posts_section, seller:)

      props = described_class.new(product: membership, request:, pundit_user: visitor_pundit_user).product_page_props(seller_custom_domain_url: nil)

      expect(props[:sections].map { _1[:id] }).to eq([section.external_id])
    end

    it "keeps curated per-page sections when the seller configured them" do
      section = create(:seller_profile_products_section, seller:, product: membership)
      membership.update!(sections: [section.id])

      props = described_class.new(product: membership, request:, pundit_user: visitor_pundit_user).product_page_props(seller_custom_domain_url: nil)

      expect(props[:sections].map { _1[:id] }).to eq([section.external_id])
    end

    it "does not inject the catalog when the seller turned the storefront rendering off" do
      seller.update!(product_page_storefront_enabled: false)

      props = described_class.new(product: membership, request:, pundit_user: visitor_pundit_user).product_page_props(seller_custom_domain_url: nil)

      expect(props[:sections]).to eq([])
    end

    it "does not inject the catalog on discover-layout product pages" do
      props = described_class.new(product: membership, request:, pundit_user: visitor_pundit_user).product_page_props(seller_custom_domain_url: nil, layout: Product::Layout::DISCOVER)

      expect(props[:sections]).to eq([])
    end

    it "does not inject the catalog for the seller's own view" do
      props = described_class.new(product: membership, request:, pundit_user: SellerContext.new(user: seller, seller:)).product_page_props(seller_custom_domain_url: nil)

      expect(props[:sections]).to eq([])
    end

    it "omits the product the buyer is already viewing" do
      other = create(:product, user: seller, name: "Beautiful widget")
      allow_any_instance_of(ProfileSectionsPresenter).to receive(:section_search_results).and_return(
        { total: 2, filetypes_data: [], tags_data: [], products: [membership.id, other.id] }
      )

      props = described_class.new(product: membership, request:, pundit_user: visitor_pundit_user).product_page_props(seller_custom_domain_url: nil)

      cards = props[:sections].first[:search_results][:products]
      expect(cards.map { _1[:name] }).to eq(["Beautiful widget"])
      expect(cards.map { _1[:id] }).not_to include(membership.external_id)
      expect(props[:sections].first[:search_results][:total]).to eq(1)
      expect(props[:sections].first[:exclude_ids]).to eq([membership.external_id])
    end

    it "shrinks the total when the current product falls beyond the fetched page" do
      other = create(:product, user: seller, name: "Beautiful widget")
      allow_any_instance_of(ProfileSectionsPresenter).to receive(:section_search_results).and_return(
        { total: 3, filetypes_data: [], tags_data: [], products: [other.id] }
      )

      props = described_class.new(product: membership, request:, pundit_user: visitor_pundit_user).product_page_props(seller_custom_domain_url: nil)

      expect(props[:sections].first[:search_results][:total]).to eq(2)
      expect(props[:sections].first[:exclude_ids]).to eq([membership.external_id])
    end

    it "shrinks the total when the sold-out current product falls beyond the fetched page" do
      other = create(:product, user: seller, name: "Beautiful widget")
      allow(membership).to receive(:hide_sold_out_variants?).and_return(true)
      allow(membership).to receive(:remaining_for_sale_count).and_return(0)
      allow_any_instance_of(ProfileSectionsPresenter).to receive(:section_search_results).and_return(
        { total: 3, filetypes_data: [], tags_data: [], products: [other.id] }
      )

      props = described_class.new(product: membership, request:, pundit_user: visitor_pundit_user).product_page_props(seller_custom_domain_url: nil)

      # ES counted the sold-out product (sold-out filtering happens in Ruby on the fetched
      # page only), so the total must still shrink for it.
      expect(props[:sections].first[:search_results][:total]).to eq(2)
    end

    it "labels the virtual catalog section" do
      props = described_class.new(product: membership, request:, pundit_user: visitor_pundit_user).product_page_props(seller_custom_domain_url: nil)

      expect(props[:sections].first[:header]).to eq("More from #{seller.name_or_username}")
    end

    it "keeps the total when a saved section's search never counted the current product" do
      other = create(:product, user: seller, name: "Beautiful widget")
      # add_new_products: false so the lazily-created membership is not auto-appended to
      # shown_products — the section's search genuinely never counts it.
      create(:seller_profile_products_section, seller:, shown_products: [other.id], add_new_products: false)
      allow_any_instance_of(ProfileSectionsPresenter).to receive(:section_search_results).and_return(
        { total: 5, filetypes_data: [], tags_data: [], products: [other.id] }
      )

      props = described_class.new(product: membership, request:, pundit_user: visitor_pundit_user).product_page_props(seller_custom_domain_url: nil)

      expect(props[:sections].first[:search_results][:total]).to eq(5)
    end
  end

  describe "layout-specific props methods" do
    let(:request) { ActionDispatch::TestRequest.create }
    let(:pundit_user) { SellerContext.new(user: @user, seller: @user) }
    let(:seller) { create(:user) }
    let(:product) { create(:product, user: seller) }
    let(:presenter) { described_class.new(product:, request:, pundit_user:) }
    let(:base_kwargs) { { seller_custom_domain_url: nil } }

    it "returns product_page_props with sections for default layout" do
      props = presenter.product_page_props(**base_kwargs)
      expect(props[:product]).to be_present
      expect(props[:product][:name]).to eq(product.name)
      expect(props).to have_key(:sections)
    end

    it "returns product_props without sections for iframe layout" do
      props = presenter.iframe_product_props(**base_kwargs)
      expect(props[:product]).to be_present
      expect(props).not_to have_key(:sections)
    end

    it "merges creator_profile for profile layout" do
      props = presenter.profile_product_props(**base_kwargs)
      expect(props[:creator_profile]).to be_present
      expect(props[:creator_profile][:name]).to eq(seller.name || seller.username)
      expect(props[:product]).to be_present
    end

    it "merges discover_props for discover layout" do
      discover_props = { taxonomy_path: "art/illustration", taxonomies_for_nav: [{ name: "Art" }] }
      props = presenter.discover_product_props(discover_props:, **base_kwargs)
      expect(props[:taxonomy_path]).to eq("art/illustration")
      expect(props[:taxonomies_for_nav]).to eq([{ name: "Art" }])
      expect(props[:product]).to be_present
    end
  end

  describe "#edit_props waitlist" do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product, user: seller) }

    before { create(:waitlist_entry, product:, follower: create(:active_follower, user: seller)) }

    it "shows the waitlist to the product's seller only" do
      collaborator = create(:user)

      expect(described_class.new(product:, pundit_user: SellerContext.new(user: seller, seller:)).edit_props[:waitlist]).to include(count: 1)
      expect(described_class.new(product:, pundit_user: SellerContext.new(user: collaborator, seller: collaborator)).edit_props[:waitlist]).to be_nil
    end
  end

  describe "#edit_props discover_reasons" do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product, user: seller) }

    it "names the Discover gates the product fails, so the Share tab can list them" do
      reasons = described_class.new(product:, pundit_user: SellerContext.new(user: seller, seller:)).edit_props[:discover_reasons]

      expect(reasons).to eq(product.recommendable_reasons)
      expect(reasons[:taxonomy_filled]).to be(false)
      expect(reasons[:sale_made]).to be(false)
    end
  end

  describe "#edit_props user_under_review and risk_review_reason" do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product, user: seller) }
    let(:props) { described_class.new(product:, pundit_user: SellerContext.new(user: seller, seller:)).edit_props }

    it "says no review is open on an account nobody has reviewed" do
      expect(seller).to be_not_reviewed

      expect(props[:discover_reasons][:user_compliant]).to be(false)
      expect(props[:user_under_review]).to be(false)
      expect(props[:risk_review_reason]).to be_nil
    end

    it "says a review is open, with its category, on an account on probation" do
      seller.put_on_probation!(author_name: "reviewer")

      props = described_class.new(product:, pundit_user: SellerContext.new(user: seller, seller:)).edit_props

      expect(props[:discover_reasons][:user_compliant]).to be(false)
      expect(props[:user_under_review]).to be(true)
      expect(props[:risk_review_reason]).to be_present
    end

    it "says a review is open on a flagged account" do
      seller.flag_for_fraud!(author_name: "reviewer")

      props = described_class.new(product:, pundit_user: SellerContext.new(user: seller, seller:)).edit_props

      expect(props[:user_under_review]).to be(true)
      expect(props[:risk_review_reason]).to be_present
    end

    it "says no review is open once the account is compliant" do
      seller.mark_compliant!(author_name: "test")

      props = described_class.new(product:, pundit_user: SellerContext.new(user: seller, seller:)).edit_props

      expect(props[:discover_reasons][:user_compliant]).to be(true)
      expect(props[:user_under_review]).to be(false)
      expect(props[:risk_review_reason]).to be_nil
    end
  end

  describe "#edit_props inventory caps on a SKU-backed product" do
    let(:request) { instance_double(ActionDispatch::Request, host: "test.gumroad.com", host_with_port: "test.gumroad.com:1234", protocol: "http", remote_ip: "0.0.0.0", params: {}, cookie_jar: {}) }
    let(:seller) { create(:named_seller) }
    let(:product) { create(:physical_product, user: seller, skus_enabled: true, price_cents: 100) }
    let(:category) { create(:variant_category, title: "Colour", link: product) }
    let!(:blue) { create(:variant, variant_category: category, name: "Blue") }
    let!(:red) { create(:variant, variant_category: category, name: "Red") }
    let!(:blue_sku) { create(:sku, link: product, name: "Blue", max_purchase_count: 7, sales_count_for_inventory_cache: 3, variants: [blue]) }
    let!(:red_sku) { create(:sku, link: product, name: "Red", max_purchase_count: 4, sales_count_for_inventory_cache: 1, variants: [red]) }

    def variant_props(props, variant)
      props[:product][:variants].find { _1[:id] == variant.external_id }
    end

    before { product.update!(skus_enabled: true) }

    it "shows each colour's real cap from its SKU row instead of ∞" do
      props = described_class.new(product:, request:, pundit_user: SellerContext.new(user: seller, seller:)).edit_props

      expect(variant_props(props, blue)[:max_purchase_count]).to eq(7)
      expect(variant_props(props, blue)[:sales_count_for_inventory]).to eq(3)
      expect(variant_props(props, red)[:max_purchase_count]).to eq(4)
      expect(variant_props(props, red)[:sales_count_for_inventory]).to eq(1)
    end

    it "serves the SKU row's cap while the product is still on the SKU path, and the Variant's own once it is off" do
      blue.update!(max_purchase_count: 9, sales_count_for_inventory_cache: 2)

      on_sku_path = described_class.new(product:, request:, pundit_user: SellerContext.new(user: seller, seller:)).edit_props
      # The SKU row is what the storefront and the purchase validators read, so that is the
      # number the drawer must show while the flag is on.
      expect(variant_props(on_sku_path, blue)[:max_purchase_count]).to eq(7)

      product.update!(skus_enabled: false)
      off_sku_path = described_class.new(product:, request:, pundit_user: SellerContext.new(user: seller, seller:)).edit_props
      expect(variant_props(off_sku_path, blue)[:max_purchase_count]).to eq(9)
      expect(variant_props(off_sku_path, blue)[:sales_count_for_inventory]).to eq(2)
    end

    it "shows no per-colour cap for a combination SKU, whose cap limits the combination" do
      size = create(:variant_category, title: "Size", link: product)
      small = create(:variant, variant_category: size, name: "Small")
      blue_sku.variants = [blue, small]

      props = described_class.new(product:, request:, pundit_user: SellerContext.new(user: seller, seller:)).edit_props

      expect(variant_props(props, blue)[:max_purchase_count]).to be_nil
      expect(variant_props(props, small)[:max_purchase_count]).to be_nil
      expect(variant_props(props, red)[:max_purchase_count]).to eq(4)
    end
  end

  describe "#edit_props" do
    let(:request) { instance_double(ActionDispatch::Request, host: "test.gumroad.com", host_with_port: "test.gumroad.com:1234", protocol: "http", remote_ip: "0.0.0.0", params: {}, cookie_jar: {}) }
    let(:circle_integration) { create(:circle_integration) }
    let(:discord_integration) { create(:discord_integration) }
    let(:product) do
      create(
        :product_with_pdf_file,
        name: "Product",
        description: "I am a product!",
        custom_permalink: "custom",
        customizable_price: true,
        suggested_price_cents: 200,
        max_purchase_count: 50,
        quantity_enabled: true,
        should_show_sales_count: true,
        active_integrations: [
          circle_integration,
          discord_integration
        ],
        tag: "hi",
        taxonomy_id: 1,
        discover_fee_per_thousand: 300,
        is_adult: true,
        native_type: "ebook",
      )
    end
    let(:presenter) { described_class.new(product:, request:) }
    let!(:asset_previews) { create_list(:asset_preview, 2, link: product) }
    let!(:thumbnail) { create(:thumbnail, product:) }
    let!(:refund_policy) { create(:product_refund_policy, product:, seller: product.user) }
    let!(:other_product) { create(:product, user: product.user, name: "Other product") }
    let!(:other_refund_policy) { create(:product_refund_policy, product: other_product, max_refund_period_in_days: 0, fine_print: "This is another refund policy") }
    let!(:variant_category) { create(:variant_category, link: product, title: "Version") }
    let!(:version1) { create(:variant, variant_category:, name: "Version 1", description: "I am version 1") }
    let!(:version2) { create(:variant, variant_category:, name: "Version 2", price_difference_cents: 100, max_purchase_count: 100) }
    let!(:profile_section) { create(:seller_profile_products_section, seller: product.user, shown_products: [product.id]) }
    let!(:custom_domain) { create(:custom_domain, :with_product, product:) }
    let(:product_files) do
      product_file = product.product_files.first
      [{ attached_product_name: "Product",  extension: "PDF", display_name: "Display Name", description: "Description", file_size: 50, id: product_file.external_id, is_pdf: true, pdf_stamp_enabled: false, hide_kindle_and_read_buttons: false, is_streamable: false, can_disable_downloads: true, web_build: nil, stream_only: false, width: nil, height: nil, is_transcoding_in_progress: false, isbn: nil, pagelength: 3, duration: nil, subtitle_files: [], url: product_file.url, thumbnail: nil, status: { type: "saved" } }]
    end
    let(:available_countries) { ShippingDestination::Destinations.shipping_countries.map { { code: _1[0], name: _1[1] } } }

    before do
      product.save_custom_button_text_option("pay_prompt")
      product.save_custom_summary("To summarize, I am a product.")
      product.save_custom_attributes({ "Detail 1" => "Value 1" })
      product.custom_view_content_button_text = "Download Files"
      product.custom_receipt_text = "Thank you for purchasing! Feel free to contact us any time for support."
      product.save
      product.user.reload
    end

    it "returns the properties for the product edit page", :freeze_time do
      expect(presenter.edit_props.except(:discover_reasons, :user_under_review, :risk_review_reason)).to eq(
        {
          product: {
            name: "Product",
            description: "I am a product!",
            # The editor snapshot props (gumroad-private#1379). `editor_revision`
            # identifies the state this session loaded; `loaded_integrations` is the
            # baseline that lets the client tell "the seller just disconnected this"
            # from "it was never connected", which decides whether an irreversible
            # disconnect is requested on save.
            editor_revision: Product::EditorRevision.current(product),
            loaded_integrations: Integration::ALL_NAMES.index_with { product.find_integration_by_name(_1).present? },
            custom_permalink: "custom",
            price_cents: 100,
            **ProductPresenter::InstallmentPlanProps.new(product: presenter.product).props,
            customizable_price: true,
            suggested_price_cents: 200,
            default_offer_code_id: nil,
            default_offer_code: nil,
            custom_button_text_option: "pay_prompt",
            custom_summary: "To summarize, I am a product.",
            custom_html: nil,
            custom_view_content_button_text: "Download Files",
            custom_view_content_button_text_max_length: 26,
            custom_receipt_text: "Thank you for purchasing! Feel free to contact us any time for support.",
            custom_receipt_text_max_length: 500,
            receipt_upsell: {
              enabled: false,
              product_id: nil,
              text: nil,
              text_max_length: 200,
              options: [{ id: other_product.external_id, name: "Other product" }],
            },
            custom_failed_payment_text: nil,
            custom_failed_payment_text_max_length: 500,
            custom_attributes: { "Detail 1" => "Value 1" },
            file_attributes: [
              {
                name: "Size",
                value: "50 Bytes"
              },
              {
                name: "Length",
                value: "3 pages"
              }
            ],
            max_purchase_count: 50,
            quantity_enabled: true,
            can_enable_quantity: true,
            should_show_sales_count: true,
            hide_sold_out_variants: false,
            waitlist_enabled: false,
            exclude_from_search: false,
            is_epublication: false,
            product_refund_policy_enabled: false,
            section_ids: [profile_section.external_id],
            taxonomy_id: "1",
            taxonomy_attribute_values: {},
            inferred_taxonomy_attribute_values: {},
            tags: ["hi"],
            display_product_reviews: true,
            is_adult: true,
            discover_fee_per_thousand: 300,
            refund_policy: {
              allowed_refund_periods_in_days: [
                {
                  key: 0,
                  value: "No refunds allowed"
                },
                {
                  key: 7,
                  value: "7-day money back guarantee"
                },
                {
                  key: 14,
                  value: "14-day money back guarantee"
                },
                {
                  key: 30,
                  value: "30-day money back guarantee"
                },
                {
                  key: 183,
                  value: "6-month money back guarantee"
                }
              ],
              max_refund_period_in_days: 30,
              title: "30-day money back guarantee",
              fine_print: "This is a product-level refund policy",
              fine_print_enabled: true,
              refund_approval_required: false
            },
            is_published: true,
            first_published_at: nil,
            can_create_publish_schedule: false,
            publish_schedule: nil,
            covers: asset_previews.map(&:as_json),
            integrations: {
              "circle" => circle_integration.as_json,
              "discord" => discord_integration.as_json,
              "zoom" => nil,
              "google_calendar" => nil,
            },
            variants: [
              {
                id: version1.external_id,
                name: "Version 1",
                description: "I am version 1",
                updated_at: version1.updated_at,
                price_difference_cents: 0,
                max_purchase_count: nil,
                integrations: {
                  "circle" => false,
                  "discord" => false,
                  "zoom" => false,
                  "google_calendar" => false,
                },
                loaded_integrations: {
                  "circle" => false,
                  "discord" => false,
                  "zoom" => false,
                  "google_calendar" => false,
                },
                rich_content: [],
                has_files: false,
                sales_count_for_inventory: 0,
                active_subscribers_count: 0,
              },
              {
                id: version2.external_id,
                name: "Version 2",
                description: "",
                updated_at: version2.updated_at,
                price_difference_cents: 100,
                max_purchase_count: 100,
                integrations: {
                  "circle" => false,
                  "discord" => false,
                  "zoom" => false,
                  "google_calendar" => false,
                },
                loaded_integrations: {
                  "circle" => false,
                  "discord" => false,
                  "zoom" => false,
                  "google_calendar" => false,
                },
                rich_content: [],
                has_files: false,
                sales_count_for_inventory: 0,
                active_subscribers_count: 0,
              }
            ],
            availabilities: [],
            shipping_destinations: [],
            shipping_excluded_country_codes: [],
            custom_domain: custom_domain.domain,
            free_trial_enabled: false,
            free_trial_duration_amount: nil,
            free_trial_duration_unit: nil,
            should_include_last_post: false,
            should_show_all_posts: false,
            block_access_after_membership_cancellation: false,
            duration_in_months: nil,
            subscription_duration: nil,
            collaborating_user: nil,
            rich_content: [],
            files: product_files,
            has_same_rich_content_for_all_variants: false,
            is_multiseat_license: false,
            call_limitation_info: nil,
            native_type: "ebook",
            require_shipping: false,
            cancellation_discount: nil,
            default_offer_code_id: nil,
            default_offer_code: nil,
            public_files: [],
            community_chat_enabled: false,
          },
          id: product.external_id,
          unique_permalink: product.unique_permalink,
          currency_type: "usd",
          thumbnail: thumbnail.as_json,
          refund_policies: [
            {
              id: other_refund_policy.external_id,
              title: "No refunds allowed",
              fine_print: "This is another refund policy",
              product_name: "Other product",
              max_refund_period_in_days: 0,
            }
          ],
          is_tiered_membership: false,
          can_close_membership_tiers: false,
          can_set_printed_editions: false,
          can_print_with_lulu: false,
          is_listed_on_discover: false,
          is_physical: false,
          earliest_membership_price_change_date: BaseVariant::MINIMUM_DAYS_TIL_EXISTING_MEMBERSHIP_PRICE_CHANGE.days.from_now.in_time_zone(product.user.timezone).iso8601,
          profile_sections: [
            {
              id: profile_section.external_id,
              header: "",
              product_names: ["Product"],
              default: true,
            }
          ],
          taxonomies: Discover::TaxonomyPresenter.new.taxonomies_for_category_picker,
          taxonomy_attributes: TaxonomyAttribute.active_ordered.map do |attribute|
            {
              taxonomy_id: attribute.taxonomy_id.to_s,
              name: attribute.name,
              label: attribute.label,
              value_type: attribute.value_type,
              values: attribute.normalized_options,
            }
          end,
          custom_domain_verification_status: {
            success: false,
            message: "Domain verification failed. Please make sure you have correctly configured the DNS record for #{custom_domain.domain}."
          },
          sales_count_for_inventory: 0,
          successful_sales_count: 0,
          ratings: {
            count: 0,
            average: 0.0,
            percentages: [0, 0, 0, 0, 0],
          },
          seller: UserPresenter.new(user: product.user).author_byline_props,
          current_seller_external_id: product.user.external_id,
          existing_files: product_files,
          s3_url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}",
          aws_key: AWS_ACCESS_KEY,
          available_countries:,
          google_client_id: "524830719781-6h0t2d14kpj9j76utctvs3udl0embkpi.apps.googleusercontent.com",
          seller_refund_policy_enabled: true,
          seller_refund_policy: {
            title: "30-day money back guarantee",
            fine_print: nil,
          },
          cancellation_discounts_enabled: false,
          receipt_email_from: "#{product.user.name.presence || "Gumroad"} <noreply@#{CUSTOMERS_MAIL_DOMAIN}>",
          price_checker_enabled: false,
          web_build_player_enabled: false,
          has_web_builds: false,
          custom_html_pages_enabled: false,
          auto_marketing_enabled: false,
          waitlist: nil,
          custom_html_store_hostnames: product.user.custom_html_store_hostnames,
          custom_html_global_nav_hosts: VALID_REQUEST_HOSTS,
          custom_html_global_nav_paths: RendersCustomHtmlPages::GLOBAL_NAV_PATHS,
          ai_generated: false,
          custom_attribute_name_suggestions: [],
          dropbox_api_key: DROPBOX_PICKER_API_KEY,
        }
      )
    end

    it "shows weekly call hours and closed dates in the call editor" do
      seller = create(:user, :eligible_for_service_products)
      call_product = create(:call_product, user: seller)
      create(:call_availability_rule, call: call_product, day_of_week: 0, start_time: "09:00", end_time: "17:00")
      create(:call_availability_exception, call: call_product, date: Date.new(2026, 12, 27))

      props = described_class.new(product: call_product, request:).edit_props[:product]

      expect(props[:weekly_availability_rules]).to eq([{ day_of_week: 0, start_time: "09:00", end_time: "17:00" }])
      expect(props[:closed_weekly_dates]).to eq(["2026-12-27"])
    end

    describe "custom_attribute_name_suggestions" do
      it "offers the detail names the seller uses on their other products" do
        create(:product, user: product.user).save_custom_attributes([{ "name" => "Format", "value" => "PDF" }, { "name" => "Pages", "value" => "12" }])

        expect(presenter.edit_props[:custom_attribute_name_suggestions]).to eq(["Format", "Pages"])
      end

      it "suggests a name used on several products once" do
        create(:product, user: product.user).save_custom_attributes([{ "name" => "Format", "value" => "PDF" }])
        create(:product, user: product.user).save_custom_attributes([{ "name" => "Format", "value" => "Hardcover" }])

        expect(presenter.edit_props[:custom_attribute_name_suggestions]).to eq(["Format"])
      end

      it "leaves out the product being edited, other sellers, and blank names" do
        create(:product).save_custom_attributes([{ "name" => "Format", "value" => "PDF" }])
        create(:product, user: product.user).save_custom_attributes([{ "name" => "", "value" => "PDF" }])

        expect(presenter.edit_props[:custom_attribute_name_suggestions]).to eq([])
      end

      it "returns the suggestions in name order, not the order the products were updated" do
        create(:product, user: product.user).save_custom_attributes([{ "name" => "Pages", "value" => "12" }, { "name" => "Format", "value" => "PDF" }])

        expect(presenter.edit_props[:custom_attribute_name_suggestions]).to eq(["Format", "Pages"])
      end

      it "caps the list at the first 20 names in order, not an arbitrary 20" do
        # Inserted in reverse so "insertion order" and "name order" cannot agree by accident.
        names = (1..25).map { format("Detail %02d", _1) }
        create(:product, user: product.user).save_custom_attributes(names.reverse.map { { "name" => _1, "value" => "Value" } })

        expect(presenter.edit_props[:custom_attribute_name_suggestions]).to eq(names.first(20))
      end

      it "suggests a detail name too long for a VARCHAR(255) column to hold" do
        # JSON_TABLE returns NULL (it does not truncate) for a name wider than the column, and
        # nothing caps the length of a name the editor stores.
        long_name = "S" * 300
        create(:product, user: product.user).save_custom_attributes([{ "name" => long_name, "value" => "PDF" }])

        expect(presenter.edit_props[:custom_attribute_name_suggestions]).to eq([long_name])
      end
    end

    context "when the shared-content flag hides recoverable variant content" do
      # The July 21, 2026 state (gumroad-private#1230): support restored the
      # per-version pages while has_same_rich_content_for_all_variants stayed
      # on and the product level held only a blank placeholder. A faithful
      # rendering of the flag gave the editor EMPTY content — the state that
      # produced the wipe. The presenter must instead expose the real
      # per-version pages so the seller recovers by simply reloading.
      let!(:version1_page) { create(:rich_content, entity: version1, description: [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Restored content" }] }]) }

      before do
        create(:product_rich_content, entity: product, description: [{ "type" => "paragraph" }])
        product.update!(has_same_rich_content_for_all_variants: true)
      end

      it "serves the editor a per-version view with the hidden pages" do
        product_data = presenter.edit_props[:product]
        expect(product_data[:has_same_rich_content_for_all_variants]).to eq(false)
        version1_data = product_data[:variants].find { _1[:id] == version1.external_id }
        expect(version1_data[:rich_content].sole[:id]).to eq(version1_page.external_id)
      end

      it "keeps the flag's faithful value when the product level has real content too" do
        # Both sides carry content — the editor cannot pick a winner, so it
        # keeps showing the shared view; the save-time guard fails closed and
        # asks for an explicit choice instead (Product::RichContentDeletionGuard).
        product_page = create(:product_rich_content, entity: product, description: [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Product-level content" }] }])

        product_data = presenter.edit_props[:product]
        expect(product_data[:has_same_rich_content_for_all_variants]).to eq(true)
        expect(product_data[:variants].map { _1[:rich_content] }).to all(eq([]))
        expect(product_data[:rich_content].map { _1[:id] }).to include(product_page.external_id)
      end
    end

    it "enables the description image gallery only when the seller has the flag" do
      expect(presenter.edit_props).not_to have_key(:description_image_gallery_enabled)

      Feature.activate_user(:description_image_gallery, product.user)
      expect(presenter.edit_props[:description_image_gallery_enabled]).to eq(true)
    end

    it "enables the media embed display settings only when the seller has the flag" do
      expect(presenter.edit_props).not_to have_key(:media_embed_display_settings_enabled)

      Feature.activate_user(:media_embed_display_settings, product.user)
      expect(presenter.edit_props[:media_embed_display_settings_enabled]).to eq(true)
    end

    context "when the price_checker feature flag is enabled for the seller" do
      before { Flipper.enable(:price_checker, product.user) }

      it "exposes price_checker_enabled: true in edit_props" do
        expect(presenter.edit_props[:price_checker_enabled]).to eq(true)
      end
    end

    context "when the product has web builds" do
      before { create(:product_build, product:) }

      it "exposes has_web_builds only while the player is on for the seller" do
        expect(presenter.edit_props[:has_web_builds]).to eq(false)

        Feature.activate_user(:product_build_player, product.user)

        expect(presenter.edit_props[:has_web_builds]).to eq(true)
      end
    end

    it "does not offer closing tiers on a product that is not a membership" do
      Feature.activate_user(:close_membership_tier_to_new_buyers, product.user)

      expect(presenter.edit_props[:can_close_membership_tiers]).to be(false)
    end

    context "when the auto_marketing feature flag is enabled for the seller" do
      let(:holdout) { false }

      before do
        create(:marketing_holdout_assignment, user: product.user, marketing_holdout: holdout)
        Feature.activate_user(:auto_marketing, product.user)
      end

      it "exposes auto_marketing_enabled: true in edit_props" do
        expect(presenter.edit_props[:auto_marketing_enabled]).to eq(true)
      end

      context "when the seller is in the holdout" do
        let(:holdout) { true }

        it "never exposes the launch card even at 100 percent with an actor override" do
          Feature.activate_percentage(:auto_marketing, 100)
          expect(presenter.edit_props[:auto_marketing_enabled]).to eq(false)
        end
      end
    end

    context "when the custom_html_pages feature flag is enabled for the seller" do
      before { Feature.activate_user(:custom_html_pages, product.user) }

      it "exposes custom_html_pages_enabled: true in edit_props" do
        expect(presenter.edit_props[:custom_html_pages_enabled]).to eq(true)
      end
    end

    describe "custom_html_store_hostnames" do
      it "lists the seller's own hosts so the landing-page preview can check where a link goes" do
        create(:custom_domain, :verified_with_certificate, user: product.user, domain: "store.example.com")
        product.user.reload

        expect(presenter.edit_props[:custom_html_store_hostnames]).to match_array(
          [URI("#{PROTOCOL}://#{product.user.subdomain}").host, "store.example.com"]
        )
      end

      it "never includes a shared Gumroad host" do
        expect(presenter.edit_props[:custom_html_store_hostnames]).not_to include(*VALID_REQUEST_HOSTS)
      end
    end

    describe "custom_html_global_nav_hosts / _paths" do
      # Without this positive twin, deleting the global-nav keys outright would
      # leave the "never includes a shared Gumroad host" negative above passing.
      # Literals, not the constants the presenter returns — that would be X-vs-X
      # and pin nothing. `include` rather than an exact match because
      # config/domain.rb appends CUSTOM_DOMAIN to the host list on branch deploys.
      it "passes the shared Gumroad hosts and the exact blessed paths separately" do
        expect(presenter.edit_props[:custom_html_global_nav_hosts])
          .to include("test.gumroad.com", "app.test.gumroad.com")
        expect(presenter.edit_props[:custom_html_global_nav_paths]).to eq(["/library", "/checkout"])
      end

      # Pins the presenter to the constant the bridge JS is emitted from, so the
      # two cannot drift apart silently.
      it "matches the values the sandbox bridge is served" do
        expect(presenter.edit_props[:custom_html_global_nav_paths])
          .to eq(RendersCustomHtmlPages::GLOBAL_NAV_PATHS)
      end
    end

    context "with default offer code" do
      let(:offer_code) { create(:offer_code, user: product.user, products: [product], code: "DEFAULT10", amount_percentage: 10) }

      before do
        product.update!(default_offer_code: offer_code)
      end

      it "includes default offer code data in edit_props" do
        product_data = presenter.edit_props[:product]
        expect(product_data[:default_offer_code_id]).to eq(offer_code.external_id)
        expect(product_data[:default_offer_code]).to eq(
          id: offer_code.external_id,
          code: offer_code.code,
          name: "",
          discount: offer_code.discount,
        )
      end

      it "includes existing-customer-only default offer code data in edit_props" do
        offer_code.update!(existing_customers_only: true, ownership_products: [product])

        product_data = presenter.edit_props[:product]

        expect(product_data[:default_offer_code]).to include(discount: a_hash_including(type: "fixed", cents: 100))
      end
    end

    context "when a collaborator opens the editor" do
      let(:collaborator) { create(:collaborator, seller: product.user, products: [product]) }
      let(:presenter) do
        described_class.new(
          product:,
          request:,
          pundit_user: SellerContext.new(user: collaborator.affiliate_user, seller: collaborator.affiliate_user),
        )
      end

      it "keys uploads with the collaborator's own external id, while the byline stays the owner's" do
        props = presenter.edit_props

        expect(props[:current_seller_external_id]).to eq(collaborator.affiliate_user.external_id)
        expect(props[:seller][:id]).to eq(product.user.external_id)
      end
    end

    context "membership" do
      let(:membership) do
        create(
          :membership_product,
          name: "Membership",
          native_type: "membership",
          description: "Join now",
          active_integrations: [discord_integration],
          free_trial_enabled: true,
          free_trial_duration_amount: 1,
          free_trial_duration_unit: "month",
          duration_in_months: 6,
          should_include_last_post: true,
          should_show_all_posts: true,
        )
      end
      let(:presenter) { described_class.new(product: membership, request:) }
      let(:tier) { membership.alive_variants.first }
      let!(:collaborator) { create(:collaborator, seller: membership.user, products: [membership]) }
      let!(:cancellation_discount_offer_code) { create(:cancellation_discount_offer_code, user: membership.user, amount_cents: 0, products: [membership]) }

      before do
        tier.update!(
          description: "I am a tier!",
          max_purchase_count: 10,
          customizable_price: true,
          apply_price_changes_to_existing_memberships: true,
          subscription_price_change_effective_date: 10.days.from_now,
          subscription_price_change_message: "Price change!",
        )
        tier.prices.first.update!(suggested_price_cents: 200)
        tier.active_integrations << discord_integration
        create(:purchase, :with_review, link: membership, variant_attributes: [tier])
        membership.save_custom_button_text_option("")
        Feature.activate_user(:cancellation_discounts, membership.user)
      end

      it "returns the properties for the product edit page", :freeze_time do
        expect(presenter.edit_props.except(:discover_reasons, :user_under_review, :risk_review_reason)).to eq(
          {
            product: {
              name: "Membership",
              description: "Join now",
              editor_revision: Product::EditorRevision.current(membership),
              loaded_integrations: Integration::ALL_NAMES.index_with { membership.find_integration_by_name(_1).present? },
              custom_permalink: nil,
              price_cents: 0,
              **ProductPresenter::InstallmentPlanProps.new(product: presenter.product).props,
              customizable_price: false,
              suggested_price_cents: nil,
              default_offer_code_id: nil,
              default_offer_code: nil,
              custom_button_text_option: nil,
              custom_summary: nil,
              custom_html: nil,
              custom_view_content_button_text: nil,
              custom_view_content_button_text_max_length: 26,
              custom_receipt_text: nil,
              custom_receipt_text_max_length: 500,
              receipt_upsell: {
                enabled: false,
                product_id: nil,
                text: nil,
                text_max_length: 200,
                options: [],
              },
              custom_failed_payment_text: nil,
              custom_failed_payment_text_max_length: 500,
              custom_attributes: [],
              file_attributes: [],
              max_purchase_count: nil,
              quantity_enabled: false,
              can_enable_quantity: false,
              should_show_sales_count: false,
              hide_sold_out_variants: false,
              waitlist_enabled: false,
              exclude_from_search: false,
              is_epublication: false,
              product_refund_policy_enabled: false,
              refund_policy: {
                allowed_refund_periods_in_days: [
                  {
                    key: 0,
                    value: "No refunds allowed"
                  },
                  {
                    key: 7,
                    value: "7-day money back guarantee"
                  },
                  {
                    key: 14,
                    value: "14-day money back guarantee"
                  },
                  {
                    key: 30,
                    value: "30-day money back guarantee"
                  },
                  {
                    key: 183,
                    value: "6-month money back guarantee"
                  }
                ],
                max_refund_period_in_days: 30,
                title: "30-day money back guarantee",
                fine_print: nil,
                fine_print_enabled: false,
                refund_approval_required: false,
              },
              is_published: true,
              first_published_at: nil,
              can_create_publish_schedule: false,
              publish_schedule: nil,
              covers: [],
              integrations: {
                "circle" => nil,
                "discord" => discord_integration.as_json,
                "zoom" => nil,
                "google_calendar" => nil,
              },
              variants: [
                {
                  id: tier.external_id,
                  name: "Untitled",
                  description: "I am a tier!",
                  updated_at: Product::StaleContentWriteGuard.snapshot_at(tier),
                  max_purchase_count: 10,
                  customizable_price: true,
                  recurrence_price_values: {
                    "monthly" => {
                      enabled: true,
                      price_cents: 100,
                      price: "1",
                      suggested_price_cents: 200,
                      suggested_price: "2",
                    },
                    "quarterly" => { enabled: false },
                    "biannually" => { enabled: false },
                    "yearly" => { enabled: false },
                    "every_two_years" => { enabled: false },
                  },
                  integrations: {
                    "circle" => false,
                    "discord" => true,
                    "zoom" => false,
                    "google_calendar" => false,
                  },
                  loaded_integrations: {
                    "circle" => false,
                    "discord" => true,
                    "zoom" => false,
                    "google_calendar" => false,
                  },
                  apply_price_changes_to_existing_memberships: true,
                  subscription_price_change_effective_date: tier.subscription_price_change_effective_date,
                  subscription_price_change_message: "Price change!",
                  rich_content: [],
                  has_files: false,
                  sales_count_for_inventory: 1,
                  active_subscribers_count: 0,
                },
              ],
              availabilities: [],
              shipping_destinations: [],
              shipping_excluded_country_codes: [],
              section_ids: [],
              taxonomy_id: nil,
              taxonomy_attribute_values: {},
              inferred_taxonomy_attribute_values: {},
              tags: [],
              display_product_reviews: true,
              is_adult: false,
              discover_fee_per_thousand: 100,
              custom_domain: "",
              free_trial_enabled: true,
              free_trial_duration_amount: 1,
              free_trial_duration_unit: "month",
              should_include_last_post: true,
              should_show_all_posts: true,
              block_access_after_membership_cancellation: false,
              duration_in_months: 6,
              subscription_duration: "monthly",
              collaborating_user: {
                id: collaborator.affiliate_user.external_id,
                name: collaborator.affiliate_user.username,
                profile_url: collaborator.affiliate_user.subdomain_with_protocol,
                avatar_url: collaborator.affiliate_user.avatar_url,
                is_verified: false,
              },
              rich_content: [],
              files: [],
              has_same_rich_content_for_all_variants: false,
              is_multiseat_license: false,
              call_limitation_info: nil,
              native_type: "membership",
              require_shipping: false,
              cancellation_discount: {
                discount: {
                  type: "fixed",
                  cents: 0
                },
                duration_in_billing_cycles: 3
              },
              default_offer_code_id: nil,
              default_offer_code: nil,
              public_files: [],
              community_chat_enabled: false,
            },
            id: membership.external_id,
            unique_permalink: membership.unique_permalink,
            currency_type: "usd",
            thumbnail: nil,
            refund_policies: [],
            is_tiered_membership: true,
            can_close_membership_tiers: false,
            can_set_printed_editions: false,
            can_print_with_lulu: false,
            is_listed_on_discover: false,
            is_physical: false,
            earliest_membership_price_change_date: BaseVariant::MINIMUM_DAYS_TIL_EXISTING_MEMBERSHIP_PRICE_CHANGE.days.from_now.in_time_zone(membership.user.timezone).iso8601,
            profile_sections: [],
            taxonomies: Discover::TaxonomyPresenter.new.taxonomies_for_category_picker,
            taxonomy_attributes: TaxonomyAttribute.active_ordered.map do |attribute|
              {
                taxonomy_id: attribute.taxonomy_id.to_s,
                name: attribute.name,
                label: attribute.label,
                value_type: attribute.value_type,
                values: attribute.normalized_options,
              }
            end,
            custom_domain_verification_status: nil,
            sales_count_for_inventory: 0,
            successful_sales_count: 0,
            ratings: {
              count: 1,
              average: 5.0,
              percentages: [0, 0, 0, 0, 100],
            },
            seller: UserPresenter.new(user: membership.user).author_byline_props,
            current_seller_external_id: membership.user.external_id,
            existing_files: [],
            s3_url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}",
            aws_key: AWS_ACCESS_KEY,
            available_countries:,
            google_client_id: "524830719781-6h0t2d14kpj9j76utctvs3udl0embkpi.apps.googleusercontent.com",
            seller_refund_policy_enabled: true,
            seller_refund_policy: {
              title: "30-day money back guarantee",
              fine_print: nil,
            },
            cancellation_discounts_enabled: true,
            receipt_email_from: "#{membership.user.name.presence || "Gumroad"} <noreply@#{CUSTOMERS_MAIL_DOMAIN}>",
            price_checker_enabled: false,
            web_build_player_enabled: false,
            has_web_builds: false,
            custom_html_pages_enabled: false,
            auto_marketing_enabled: false,
            waitlist: nil,
            custom_html_store_hostnames: membership.user.custom_html_store_hostnames,
            custom_html_global_nav_hosts: VALID_REQUEST_HOSTS,
            custom_html_global_nav_paths: RendersCustomHtmlPages::GLOBAL_NAV_PATHS,
            ai_generated: false,
            custom_attribute_name_suggestions: [],
            dropbox_api_key: DROPBOX_PICKER_API_KEY,
          }
        )
      end

      it "serves a tier's close setting only when the seller may change it" do
        tier.update!(closed_to_new_purchases: true)
        expect(presenter.edit_props[:product][:variants].sole).not_to have_key(:closed_to_new_purchases)

        Feature.activate_user(:close_membership_tier_to_new_buyers, membership.user)
        expect(presenter.edit_props[:can_close_membership_tiers]).to be(true)
        expect(presenter.edit_props[:product][:variants].sole[:closed_to_new_purchases]).to be(true)
      end
    end

    context "call product" do
      let(:call) { create(:call_product, durations: []) }
      let(:presenter) { described_class.new(product: call, request:) }
      let(:durations) { call.variant_categories.first }
      let!(:thirty_minutes) { create(:variant, variant_category: durations, name: "30 minutes", duration_in_minutes: 30, description: "Shorter call") }
      let!(:sixty_minutes) { create(:variant, variant_category: durations, name: "60 minutes", duration_in_minutes: 60, description: "Longer call") }
      let!(:availability) { create(:call_availability, call:) }

      before do
        call.call_limitation_info.update!(minimum_notice_in_minutes: 30, maximum_calls_per_day: 5)
      end

      it "returns properties for the product edit page" do
        product_props = presenter.edit_props[:product]
        expect(product_props[:can_enable_quantity]).to eq(false)
        expect(product_props[:variants]).to eq(
          [
            {
              id: thirty_minutes.external_id,
              name: "30 minutes",
              description: "Shorter call",
              updated_at: thirty_minutes.updated_at,
              price_difference_cents: 0,
              duration_in_minutes: 30,
              max_purchase_count: nil,
              integrations: {
                "circle" => false,
                "discord" => false,
                "zoom" => false,
                "google_calendar" => false,
              },
              loaded_integrations: {
                "circle" => false,
                "discord" => false,
                "zoom" => false,
                "google_calendar" => false,
              },
              rich_content: [],
              has_files: false,
              sales_count_for_inventory: 0,
              active_subscribers_count: 0,
            },
            {
              id: sixty_minutes.external_id,
              name: "60 minutes",
              description: "Longer call",
              updated_at: sixty_minutes.updated_at,
              price_difference_cents: 0,
              duration_in_minutes: 60,
              max_purchase_count: nil,
              integrations: {
                "circle" => false,
                "discord" => false,
                "zoom" => false,
                "google_calendar" => false,
              },
              loaded_integrations: {
                "circle" => false,
                "discord" => false,
                "zoom" => false,
                "google_calendar" => false,
              },
              rich_content: [],
              has_files: false,
              sales_count_for_inventory: 0,
              active_subscribers_count: 0,
            },
          ]
        )
        expect(product_props[:call_limitation_info]).to eq(
          {
            minimum_notice_in_minutes: 30,
            maximum_calls_per_day: 5,
          }
        )
      end

      it "returns availabilities" do
        expect(presenter.edit_props[:product][:availabilities]).to eq(
          [
            {
              id: availability.external_id,
              start_time: availability.start_time.iso8601,
              end_time: availability.end_time.iso8601,
            }
          ]
        )
      end
    end

    context "new product" do
      let(:new_product) { create(:product, name: "Product", description: "Boring") }
      let(:presenter) { described_class.new(product: new_product, request:) }

      it "returns the properties for the product edit page", :freeze_time do
        expect(presenter.edit_props.except(:discover_reasons, :user_under_review, :risk_review_reason)).to eq(
          {
            product: {
              name: "Product",
              description: "Boring",
              editor_revision: Product::EditorRevision.current(new_product),
              loaded_integrations: Integration::ALL_NAMES.index_with { new_product.find_integration_by_name(_1).present? },
              custom_permalink: nil,
              price_cents: 100,
              **ProductPresenter::InstallmentPlanProps.new(product: presenter.product).props,
              customizable_price: false,
              suggested_price_cents: nil,
              default_offer_code_id: nil,
              default_offer_code: nil,
              custom_button_text_option: nil,
              custom_summary: nil,
              custom_html: nil,
              custom_view_content_button_text: nil,
              custom_view_content_button_text_max_length: 26,
              custom_receipt_text: nil,
              custom_receipt_text_max_length: 500,
              receipt_upsell: {
                enabled: false,
                product_id: nil,
                text: nil,
                text_max_length: 200,
                options: [],
              },
              custom_failed_payment_text: nil,
              custom_failed_payment_text_max_length: 500,
              custom_attributes: [],
              file_attributes: [],
              max_purchase_count: nil,
              quantity_enabled: false,
              can_enable_quantity: true,
              should_show_sales_count: false,
              hide_sold_out_variants: false,
              waitlist_enabled: false,
              exclude_from_search: false,
              is_epublication: false,
              product_refund_policy_enabled: false,
              section_ids: [],
              taxonomy_id: nil,
              taxonomy_attribute_values: {},
              inferred_taxonomy_attribute_values: {},
              tags: [],
              display_product_reviews: true,
              is_adult: false,
              discover_fee_per_thousand: 100,
              refund_policy: {
                allowed_refund_periods_in_days: [
                  {
                    key: 0,
                    value: "No refunds allowed"
                  },
                  {
                    key: 7,
                    value: "7-day money back guarantee"
                  },
                  {
                    key: 14,
                    value: "14-day money back guarantee"
                  },
                  {
                    key: 30,
                    value: "30-day money back guarantee"
                  },
                  {
                    key: 183,
                    value: "6-month money back guarantee"
                  }
                ],
                max_refund_period_in_days: 30,
                title: "30-day money back guarantee",
                fine_print: nil,
                fine_print_enabled: false,
                refund_approval_required: false,
              },
              is_published: true,
              first_published_at: nil,
              can_create_publish_schedule: false,
              publish_schedule: nil,
              covers: [],
              integrations: {
                "circle" => nil,
                "discord" => nil,
                "zoom" => nil,
                "google_calendar" => nil,
              },
              variants: [],
              availabilities: [],
              shipping_destinations: [],
              shipping_excluded_country_codes: [],
              custom_domain: "",
              free_trial_enabled: false,
              free_trial_duration_amount: nil,
              free_trial_duration_unit: nil,
              should_include_last_post: false,
              should_show_all_posts: false,
              block_access_after_membership_cancellation: false,
              duration_in_months: nil,
              subscription_duration: nil,
              collaborating_user: nil,
              rich_content: [],
              files: [],
              has_same_rich_content_for_all_variants: false,
              is_multiseat_license: false,
              call_limitation_info: nil,
              native_type: "digital",
              require_shipping: false,
              cancellation_discount: nil,
              default_offer_code_id: nil,
              default_offer_code: nil,
              public_files: [],
              community_chat_enabled: false,
            },
            id: new_product.external_id,
            unique_permalink: new_product.unique_permalink,
            currency_type: "usd",
            thumbnail: nil,
            refund_policies: [],
            is_tiered_membership: false,
            can_close_membership_tiers: false,
            can_set_printed_editions: false,
            can_print_with_lulu: false,
            is_listed_on_discover: false,
            is_physical: false,
            earliest_membership_price_change_date: BaseVariant::MINIMUM_DAYS_TIL_EXISTING_MEMBERSHIP_PRICE_CHANGE.days.from_now.in_time_zone(new_product.user.timezone).iso8601,
            profile_sections: [],
            taxonomies: Discover::TaxonomyPresenter.new.taxonomies_for_category_picker,
            taxonomy_attributes: TaxonomyAttribute.active_ordered.map do |attribute|
              {
                taxonomy_id: attribute.taxonomy_id.to_s,
                name: attribute.name,
                label: attribute.label,
                value_type: attribute.value_type,
                values: attribute.normalized_options,
              }
            end,
            custom_domain_verification_status: nil,
            sales_count_for_inventory: 0,
            successful_sales_count: 0,
            ratings: {
              count: 0,
              average: 0.0,
              percentages: [0, 0, 0, 0, 0],
            },
            seller: UserPresenter.new(user: new_product.user).author_byline_props,
            current_seller_external_id: new_product.user.external_id,
            existing_files: [],
            s3_url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}",
            aws_key: AWS_ACCESS_KEY,
            available_countries:,
            google_client_id: "524830719781-6h0t2d14kpj9j76utctvs3udl0embkpi.apps.googleusercontent.com",
            seller_refund_policy_enabled: true,
            seller_refund_policy: {
              title: "30-day money back guarantee",
              fine_print: nil,
            },
            cancellation_discounts_enabled: false,
            receipt_email_from: "#{new_product.user.name.presence || "Gumroad"} <noreply@#{CUSTOMERS_MAIL_DOMAIN}>",
            price_checker_enabled: false,
            web_build_player_enabled: false,
            has_web_builds: false,
            custom_html_pages_enabled: false,
            auto_marketing_enabled: false,
            waitlist: nil,
            custom_html_store_hostnames: new_product.user.custom_html_store_hostnames,
            custom_html_global_nav_hosts: VALID_REQUEST_HOSTS,
            custom_html_global_nav_paths: RendersCustomHtmlPages::GLOBAL_NAV_PATHS,
            ai_generated: false,
            custom_attribute_name_suggestions: [],
            dropbox_api_key: DROPBOX_PICKER_API_KEY,
          }
        )
      end
    end

    context "with public files" do
      let!(:public_file1) { create(:public_file, :with_audio, resource: product) }
      let!(:public_file2) { create(:public_file, resource: product) }
      let!(:public_file3) { create(:public_file, :with_audio, deleted_at: 1.day.ago) }

      before do
        public_file1.file.analyze
      end

      it "includes public files" do
        props = described_class.new(product:).edit_props[:product]

        expect(props[:public_files].sole).to eq(PublicFilePresenter.new(public_file: public_file1).props)
      end
    end

    context "with community chat enabled" do
      before do
        create(:community, seller: product.user, resource: product)
        product.update!(community_chat_enabled: true)
      end

      it "includes community chat enabled" do
        expect(described_class.new(product:).edit_props[:product][:community_chat_enabled]).to be(true)
      end

      context "when the community is disabled" do
        before do
          product.update!(community_chat_enabled: false)
        end

        it "includes community chat disabled" do
          expect(described_class.new(product:).edit_props[:product][:community_chat_enabled]).to be(false)
        end
      end
    end
  end

  describe ".card_for_web" do
    let(:request) { instance_double(ActionDispatch::Request, host: "test.gumroad.com", host_with_port: "test.gumroad.com:1234", protocol: "http", remote_ip: "0.0.0.0", params: {}, cookie_jar: {}) }
    let(:product) { create(:product) }

    it "returns properties from the card presenter" do
      expect(described_class.card_for_web(product:, request:, recommended_by: "discover", query: "offer_code=BLACKFRIDAY2025"))
        .to eq(ProductPresenter::Card.new(product:).for_web(request:, recommended_by: "discover", query: "offer_code=BLACKFRIDAY2025"))
    end

    it "passes compute_description parameter to the card presenter" do
      expect(ProductPresenter::Card).to receive(:new).with(product:).and_call_original
      expect_any_instance_of(ProductPresenter::Card).to receive(:for_web).with(request:, recommended_by: "discover", recommender_model_name: nil, target: nil, show_seller: true, affiliate_id: nil, query: nil, offer_code: nil, compute_description: false, compute_inventory: true, description_max_length: 100)

      described_class.card_for_web(product:, request:, recommended_by: "discover", compute_description: false)
    end

    it "defaults compute_description to true when not provided" do
      expect(ProductPresenter::Card).to receive(:new).with(product:).and_call_original
      expect_any_instance_of(ProductPresenter::Card).to receive(:for_web).with(request:, recommended_by: "discover", recommender_model_name: nil, target: nil, show_seller: true, affiliate_id: nil, query: nil, offer_code: nil, compute_description: true, compute_inventory: true, description_max_length: 100)

      described_class.card_for_web(product:, request:, recommended_by: "discover")
    end
  end

  describe ".card_for_email" do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product, user: seller) }

    it "returns properties from the card presenter" do
      expect(ProductPresenter::Card).to receive(:new).with(product:).and_call_original

      expect(described_class.card_for_email(product:)).to eq(
        {
          name: product.name,
          thumbnail_url: ActionController::Base.helpers.image_url("native_types/thumbnails/digital.png"),
          url: short_link_url(product.general_permalink, host: "http://#{seller.username}.test.gumroad.com:31337"),
          seller: {
            name: seller.name,
            profile_url: seller.profile_url,
            avatar_url: ActionController::Base.helpers.image_url("gumroad-default-avatar-5.png"),
          },
        }
      )
    end
  end

  describe "#admin_info" do
    before do
      @product = create(:product_with_pdf_file, name: "Sample Product", description: "Simple description", user: create(:named_user))
      @instance = described_class.new(product: @product)
    end

    it "returns product data object for the admin page" do
      expect(@instance.admin_info).to eq(
        preorder: nil,
        has_stream_only_files: false,
        is_recurring_billing: false,
        should_show_sales_count: false,
        price_cents: 100,
        sales_count: 0,
        custom_summary: nil,
        file_info_attributes: [
          { name: "Size", value: "50 Bytes" },
          { name: "Length", value: "3 pages" }
        ],
        custom_attributes: [],
                                               )
    end

    context "empty custom attributes" do
      before do
        @product.save_custom_attributes([
                                          { "name": "name", "value": "value" },
                                          { "name": "empty-value", "value": "" },
                                          { "name": "", "value": "empty-name" },
                                          { "name": " ", "value": " " }
                                        ])
      end

      it "excludes fully empty custom attributes" do
        expect(@instance.admin_info[:custom_attributes]).to eq([
                                                                 { name: "name", value: "value" },
                                                                 { name: "empty-value", value: "" },
                                                                 { name: "", value: "empty-name" }
                                                               ])
      end
    end

    context "a membership product" do
      before do
        @product = create(:membership_product_with_preset_tiered_pricing, :with_free_trial_enabled, name: "Sample Product", description: "https://gumroad.com", user: create(:named_user))
        @instance = described_class.new(product: @product)
      end

      it "sets is_recurring_billing correctly" do
        expect(@instance.admin_info[:is_recurring_billing]).to eq true
      end
    end

    it "hides sales count" do
      @product.update(should_show_sales_count: false)
      allow(@instance.product).to receive(:successful_sales_count).and_return(3)
      expect(@instance.admin_info[:sales_count]).to eq(0)
    end
  end

  describe "#existing_files" do
    let(:seller) { create(:user) }
    let(:product) { create(:product_with_pdf_file, user: seller) }
    let(:presenter) { described_class.new(product: product) }
    let(:product_files) do
      product_file = product.product_files.first
      [{ attached_product_name: product.name,  extension: "PDF", display_name: "Display Name", description: "Description", file_size: 50, id: product_file.external_id, is_pdf: true, pdf_stamp_enabled: false, hide_kindle_and_read_buttons: false, is_streamable: false, can_disable_downloads: true, web_build: nil, stream_only: false, width: nil, height: nil, is_transcoding_in_progress: false, isbn: nil, pagelength: 3, duration: nil, subtitle_files: [], url: product_file.url, thumbnail: nil, status: { type: "saved" } }]
    end

    it "returns existing files" do
      expect(presenter.existing_files).to eq(product_files)
    end

    it "caps the picker at the default limit when the Redis read stalls, and leaves an unset key unlimited" do
      create(:product_file, link: product, position: 1, url: "#{S3_BASE_URL}attachments/two/one.pdf")
      stub_const("ProductPresenter::DEFAULT_EXISTING_PRODUCT_FILES_LIMIT", 1)

      expect(presenter.existing_files.size).to eq(2)

      allow($redis).to receive(:get).and_call_original
      allow($redis).to receive(:get).with(RedisKey.product_presenter_existing_product_files_limit)
        .and_raise(Redis::TimeoutError.new("Waited 1.0 seconds"))

      expect(presenter.existing_files.size).to eq(1)
    end

    context "when the seller has files on another product" do
      let(:other_product) { create(:product, user: seller) }
      let!(:other_file) { create(:product_file, link: other_product, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/other.pdf") }

      it "offers the seller their whole library" do
        seller_presenter = described_class.new(product:, pundit_user: SellerContext.new(user: seller, seller:))

        expect(seller_presenter.existing_files.map { _1[:id] }).to match_array([product.product_files.first.external_id, other_file.external_id])
      end

      it "offers a collaborator only this product's files" do
        collaborator = create(:collaborator, seller:, products: [product])
        collaborator_presenter = described_class.new(product:, pundit_user: SellerContext.new(user: collaborator.affiliate_user, seller: collaborator.affiliate_user))

        expect(collaborator_presenter.existing_files.map { _1[:id] }).to eq([product.product_files.first.external_id])
      end

      it "does not offer a collaborator the seller's other files from edit_props" do
        collaborator = create(:collaborator, seller:, products: [product])
        collaborator_presenter = described_class.new(product:, request: ActionDispatch::TestRequest.create, pundit_user: SellerContext.new(user: collaborator.affiliate_user, seller: collaborator.affiliate_user))

        expect(collaborator_presenter.edit_props[:existing_files].map { _1[:id] }).to eq([product.product_files.first.external_id])
      end
    end

    it "eager-loads variant_category and alive_rich_contents in edit_props variants (no N+1)" do
      variant_product = create(:product, user: seller)
      category = create(:variant_category, link: variant_product)
      3.times { |i| create(:variant, variant_category: category, name: "v#{i}") }

      edit_presenter = described_class.new(product: variant_product)
      edit_presenter.edit_props

      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
        next if payload[:name] == "SCHEMA"
        next if payload[:cached]
        sql = payload[:sql]
        next unless sql.start_with?("SELECT")
        queries << sql
      end

      begin
        described_class.new(product: variant_product.reload).edit_props
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      per_row_patterns = [
        [/FROM `variant_categories`.*WHERE `variant_categories`\.`id` = \d+/, "variant_category (per row)"],
        [/FROM `rich_contents`.*WHERE.*`entity_id` = \d+ AND.*`entity_type` = 'Variant'/, "alive_rich_contents per Variant"],
      ]
      per_row_patterns.each do |pattern, label|
        hits = queries.grep(pattern)
        expect(hits.size).to be <= 1,
                             "Expected at most 1 query matching #{label} (the batched IN preload), got #{hits.size}:\n#{hits.join("\n")}"
      end
    end

    it "eager-loads thumbnail attachments and subtitle files (no N+1)" do
      create(:product_file, link: product, position: 1, url: "#{S3_BASE_URL}attachments/two/one.pdf")
      create(:product_file, link: product, position: 2, url: "#{S3_BASE_URL}attachments/two/two.pdf")

      presenter.existing_files

      queries = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
        next if payload[:name] == "SCHEMA"
        next if payload[:cached]
        sql = payload[:sql]
        next unless sql.start_with?("SELECT")
        queries << sql
      end

      begin
        described_class.new(product: product.reload).existing_files
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      per_row_patterns = [
        [/FROM `subtitle_files`.*WHERE.*`product_file_id` = \d+/, "subtitle_files (per row)"],
        [/FROM `active_storage_attachments`.*WHERE.*`record_id` = \d+ AND.*`record_type` = 'ProductFile' AND.*`name` = 'thumbnail'/, "thumbnail attachment (per row)"],
      ]
      per_row_patterns.each do |pattern, label|
        hits = queries.grep(pattern)
        expect(hits).to be_empty,
                        "Expected no per-row queries matching #{label}, got #{hits.size}:\n#{hits.join("\n")}"
      end
    end
  end
end
