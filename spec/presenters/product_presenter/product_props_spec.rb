# frozen_string_literal: true

require "spec_helper"

describe ProductPresenter::ProductProps do
  include Rails.application.routes.url_helpers
  include Capybara::RSpecMatchers

  let(:presenter) { described_class.new(product:) }

  describe "#props", :vcr do
    let(:seller) { create(:user, name: "Testy", username: "testy", created_at: 60.days.ago) }
    let(:buyer) { create(:user) }
    let(:request) { OpenStruct.new(remote_ip: "12.12.128.128", host: "example.com", host_with_port: "example.com", params: {}, cookie_jar: {}) }

    before do
      create(:payment_completed, user: seller)
      create(:custom_domain, user: seller, domain: "www.example.com")
      allow(request).to receive(:cookie_jar).and_return({})
      allow(request).to receive(:params).and_return({})
    end

    context "membership product" do
      let(:product) { create(:membership_product, unique_permalink: "test", name: "hello", user: seller, price_cents: 200) }
      let(:offer_code) { create(:offer_code, products: [product], valid_at: 1.day.ago, expires_at: 1.day.from_now, minimum_quantity: 1, duration_in_billing_cycles: 1) }
      let(:purchase) { create(:membership_purchase, :with_review, link: product, email: buyer.email) }
      let!(:asset_preview) { create(:asset_preview, link: product) }

      context "when requested from gumroad domain" do
        let(:request) { double("request") }
        before do
          allow(request).to receive(:remote_ip).and_return("12.12.128.128")
          allow(request).to receive(:host).and_return("http://testy.test.gumroad.com")
          allow(request).to receive(:host_with_port).and_return("http://testy.test.gumroad.com:1234")
          allow(request).to receive(:cookie_jar).and_return({ _gumroad_guid: purchase.browser_guid })
          allow(request).to receive(:params).and_return({})
        end
        let(:pundit_user) { SellerContext.new(user: buyer, seller: buyer) }


        it "returns properties for the product page" do
          product.save_custom_attributes(
            [
              { "name" => "Attribute 1", "value" => "Value 1" },
              { "name" => "Attribute 2", "value" => "Value 2" }
            ]
          )

          expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user:, recommended_by: "discover", discount_code: offer_code.code)).to eq(
            product: {
              id: product.external_id,
              price_cents: 0,
              **ProductPresenter::InstallmentPlanProps.new(product:).props,
              covers: [product.asset_previews.first.as_json],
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
              is_tiered_membership: true,
              is_recurring_billing: true,
              is_legacy_subscription: false,
              long_url: short_link_url(product.unique_permalink, host: seller.subdomain_with_protocol),
              main_cover_id: asset_preview.guid,
              name: "hello",
              permalink: "test",
              preorder: nil,
              duration_in_months: nil,
              quantity_remaining: nil,
              ratings: {
                count: 1,
                average: 5,
                percentages: [0, 0, 0, 0, 100],
              },
              seller: {
                avatar_url: ActionController::Base.helpers.image_url("gumroad-default-avatar-5.png"),
                id: seller.external_id,
                name: "Testy",
                profile_url: seller.profile_url(recommended_by: "discover"),
                is_verified: false,
              },
              collaborating_user: nil,
              is_compliance_blocked: false,
              is_published: true,
              is_physical: false,
              attributes: [
                { name: "Attribute 1", value: "Value 1" },
                { name: "Attribute 2", value: "Value 2" }
              ],
              free_trial: nil,
              is_quantity_enabled: false,
              is_multiseat_license: false,
              is_licensed: false,
              hide_sold_out_variants: false,
              native_type: "membership",
              is_stream_only: false,
              streamable: false,
              options: [{
                id: product.variant_categories[0].variants[0].external_id,
                description: "",
                name: "hello",
                is_pwyw: false,
                price_difference_cents: nil,
                quantity_left: nil,
                recurrence_price_values: {
                  "monthly" => {
                    price_cents: 200,
                    suggested_price_cents: nil
                  }
                },
                duration_in_minutes: nil,
              }],
              rental: nil,
              recurrences: {
                default: "monthly",
                enabled: [{ id: product.prices.alive.first.external_id, recurrence: "monthly", price_cents: 0, renewal_reminder_days: [] }],
                free_trial_reminder_days: nil
              },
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
                updated_at: product.user.refund_policy.updated_at.to_date
              },
              bundle_products: [],
              public_files: [],
              file_summaries: { product: nil, options: { product.variant_categories[0].variants[0].external_id => nil } },
            },
            discount_code: {
              valid: true,
              code: "sxsw",
              discount: {
                type: "fixed",
                cents: 100,
                product_ids: [product.external_id],
                expires_at: offer_code.expires_at,
                minimum_quantity: 1,
                duration_in_billing_cycles: 1,
                minimum_amount_cents: nil,
              },
            },
            sale_label: nil,
            selection_discounts: {
              url_code: "sxsw", quantity: 1, recurrence: "monthly", option_id: nil, price_cents: nil, rent_options: nil,
              options: {
                product.alive_variants.first.external_id => {
                  discount_code: {
                    valid: true,
                    code: "sxsw",
                    discount: {
                      type: "fixed",
                      cents: 100,
                      product_ids: [product.external_id],
                      expires_at: offer_code.expires_at,
                      minimum_quantity: 1,
                      duration_in_billing_cycles: 1,
                      minimum_amount_cents: nil,
                    },
                  },
                  sale_label: nil,
                },
              },
            },
            purchase: {
              content_url: nil,
              created_at: purchase.created_at,
              id: purchase.external_id,
              email_digest: purchase.email_digest,
              membership: {
                manage_url: manage_subscription_url(purchase.subscription.external_id, host: DOMAIN),
                tier_name: "hello",
                tier_description: nil
              },
              review: ProductReviewPresenter.new(purchase.product_review).review_form_props,
              review_account_name: purchase.rater_account_name,
              should_show_receipt: true,
              was_paid: false,
              is_gift_receiver_purchase: false,
              show_view_content_button_on_product_page: false,
              subscription_has_lapsed: false,
              total_price_including_tax_and_shipping: "$0 a month",
              license_key: nil
            },
            wishlists: [],
          )
        end

        context "when the product shows the waitlist" do
          before do
            product.update!(waitlist_enabled: true, purchase_disabled_at: Time.current)
            create(:waitlist_entry, product:, follower: create(:active_follower, user: seller))
            create(:waitlist_entry, product:, follower: create(:follower, user: seller))
          end

          it "sends the confirmed waitlist count to the seller only" do
            seller_props = presenter.props(seller_custom_domain_url: nil, request:, pundit_user: SellerContext.new(user: seller, seller:))
            visitor_props = presenter.props(seller_custom_domain_url: nil, request:, pundit_user: nil)

            expect(seller_props[:product][:waitlist][:count]).to eq(1)
            expect(visitor_props[:product][:waitlist]).to be_present
            expect(visitor_props[:product][:waitlist][:count]).to be_nil
          end

          it "sends no waitlist once the product is published" do
            product.update!(purchase_disabled_at: nil)

            expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product][:waitlist]).to be_nil
          end
        end

        context "when the user has read-only access" do
          let(:support_for_seller) { create(:user, username: "supportforseller") }
          let(:pundit_user) { SellerContext.new(user: support_for_seller, seller:) }

          before do
            create(:team_membership, user: support_for_seller, seller:, role: TeamMembership::ROLE_SUPPORT)
          end

          it "sets can_edit to false" do
            expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user:)[:product][:can_edit]).to eq(false)
          end

          it "sets viewer_is_seller to false" do
            expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user:)[:product][:viewer_is_seller]).to eq(false)
          end
        end

        context "when the seller views the product" do
          let(:pundit_user) { SellerContext.new(user: seller, seller:) }

          it "sets viewer_is_seller to true" do
            expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user:)[:product][:viewer_is_seller]).to eq(true)
          end
        end

        context "when a team member who can edit views the product" do
          let(:admin_for_seller) { create(:user) }
          let(:pundit_user) { SellerContext.new(user: admin_for_seller, seller:) }

          before do
            create(:team_membership, user: admin_for_seller, seller:, role: TeamMembership::ROLE_ADMIN)
          end

          it "sets can_edit to true and viewer_is_seller to false, because the checkout takes only the seller's own purchase as a test purchase" do
            product_props = presenter.props(seller_custom_domain_url: nil, request:, pundit_user:)[:product]
            expect(product_props[:can_edit]).to eq(true)
            expect(product_props[:viewer_is_seller]).to eq(false)
          end
        end

        context "when product refund policy setting is enabled" do
          let!(:product_refund_policy) do
            create(:product_refund_policy, title: "Refund policy", fine_print: "This is a product-level refund policy", product:, seller:)
          end

          before do
            product.user.update!(refund_policy_enabled: false)
            product.update!(product_refund_policy_enabled: true)
          end

          it "returns the product-level refund policy" do
            expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user:)[:product][:refund_policy]).to eq(
              {
                title: product_refund_policy.title,
                fine_print: "<p>This is a product-level refund policy</p>",
                updated_at: product_refund_policy.updated_at.to_date
              }
            )
          end

          context "when the fine_print is empty" do
            before do
              product_refund_policy.update!(fine_print: "")
            end

            it "returns the refund policy" do
              expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user:)[:product][:refund_policy]).to eq(
                {
                  title: product_refund_policy.title,
                  fine_print: nil,
                  updated_at: product_refund_policy.updated_at.to_date
                }
              )
            end
          end

          context "when the refund policy record is missing despite the flag being enabled" do
            before do
              product_refund_policy.destroy!
              product.reload
            end

            it "returns nil instead of raising" do
              expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user:)[:product][:refund_policy]).to be_nil
            end
          end

          context "when account-level refund policy setting is enabled" do
            before do
              seller.update!(refund_policy_enabled: true)
              seller.refund_policy.update!(fine_print: "This is a seller-level refund policy")
            end

            it "returns the seller-level refund policy" do
              expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user:)[:product][:refund_policy]).to eq(
                {
                  title: seller.refund_policy.title,
                  fine_print: "<p>This is a seller-level refund policy</p>",
                  updated_at: seller.refund_policy.updated_at.to_date
                }
              )
            end

            context "when seller_refund_policy_disabled_for_all feature flag is set to true" do
              before do
                Feature.activate(:seller_refund_policy_disabled_for_all)
              end

              it "returns the product-level refund policy" do
                expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user:)[:product][:refund_policy]).to eq(
                  {
                    title: product_refund_policy.title,
                    fine_print: "<p>This is a product-level refund policy</p>",
                    updated_at: product_refund_policy.updated_at.to_date
                  }
                )
              end
            end
          end
        end

        context "with invalid offer code" do
          it "returns an error if the offer code is sold out" do
            offer_code.update!(max_purchase_count: 0)

            expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user:, discount_code: offer_code.code)[:discount_code]).to eq({ valid: false, error_code: :sold_out })
          end

          it "returns an error if the offer code doesn't exist" do
            expect(described_class.new(product:).props(seller_custom_domain_url: nil, request:, pundit_user: nil, discount_code: "notreal")[:discount_code]).to eq({ valid: false, error_code: :invalid_offer })
          end
        end
      end
    end

    context "digital versioned product" do
      let(:product) { create(:product_with_digital_versions, native_type: Link::NATIVE_TYPE_COMMISSION, unique_permalink: "test", name: "hello", user: seller, price_cents: 200) }
      let(:purchase) { create(:membership_purchase, link: product, email: buyer.email) }
      let!(:review) { create(:product_review, purchase:, rating: 5, message: "This is my review!") }

      context "when requested from gumroad domain" do
        let(:request) { double("request") }
        before do
          allow(request).to receive(:remote_ip).and_return("12.12.128.128")
          allow(request).to receive(:host).and_return("http://testy.test.gumroad.com")
          allow(request).to receive(:host_with_port).and_return("http://testy.test.gumroad.com:1234")
          allow(request).to receive(:cookie_jar).and_return({ _gumroad_guid: purchase.browser_guid })
          allow(request).to receive(:params).and_return({})
        end
        let(:pundit_user) { SellerContext.new(user: buyer, seller: buyer) }

        it "returns properties for the product page" do
          expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user:, recommended_by: "profile")).to eq(
            product: {
              id: product.external_id,
              price_cents: 200,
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
              is_tiered_membership: false,
              is_recurring_billing: false,
              is_legacy_subscription: false,
              long_url: short_link_url(product.unique_permalink, host: seller.subdomain_with_protocol),
              main_cover_id: nil,
              name: "hello",
              permalink: "test",
              preorder: nil,
              duration_in_months: nil,
              quantity_remaining: nil,
              ratings: {
                count: 1,
                average: 5,
                percentages: [0, 0, 0, 0, 100],
              },
              seller: {
                avatar_url: ActionController::Base.helpers.image_url("gumroad-default-avatar-5.png"),
                id: seller.external_id,
                name: "Testy",
                profile_url: seller.profile_url(recommended_by: "profile"),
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
              native_type: "commission",
              is_stream_only: false,
              streamable: false,
              options: [
                {
                  id: product.variant_categories[0].variants[0].external_id,
                  description: "",
                  name: "Untitled 1",
                  is_pwyw: false,
                  price_difference_cents: 0,
                  quantity_left: nil,
                  recurrence_price_values: nil,
                  duration_in_minutes: nil,
                },
                {
                  id: product.variant_categories[0].variants[1].external_id,
                  description: "",
                  name: "Untitled 2",
                  is_pwyw: false,
                  price_difference_cents: 0,
                  quantity_left: nil,
                  recurrence_price_values: nil,
                  duration_in_minutes: nil,
                }
              ],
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
                title: product.user.refund_policy.title,
                fine_print: product.user.refund_policy.fine_print,
                updated_at: product.user.refund_policy.updated_at.to_date
              },
              bundle_products: [],
              public_files: [],
              file_summaries: { product: nil, options: product.variant_categories[0].variants.to_h { [_1.external_id, nil] } },
            },
            sale_label: nil,
            discount_code: nil,
            selection_discounts: { url_code: nil, quantity: 1, recurrence: nil, option_id: nil, price_cents: nil, options: {}, rent_options: nil },
            purchase: {
              content_url: nil,
              id: purchase.external_id,
              email_digest: purchase.email_digest,
              created_at: purchase.created_at,
              membership: nil,
              review: ProductReviewPresenter.new(purchase.product_review).review_form_props,
              review_account_name: purchase.rater_account_name,
              should_show_receipt: true,
              was_paid: true,
              is_gift_receiver_purchase: false,
              show_view_content_button_on_product_page: false,
              subscription_has_lapsed: false,
              total_price_including_tax_and_shipping: "$2",
              license_key: nil
            },
            wishlists: [],
          )
        end

        it "handles users without a username set" do
          seller.update!(username: nil)

          expect(described_class.new(product:).props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:seller]).to be_nil
        end
      end
    end

    context "with a product that is only sold with another product" do
      let(:product) { create(:product, user: seller, add_on_only: true) }
      let(:main_product) { create(:product, user: seller, name: "Photo course") }

      it "lets a past buyer open checkout from the product page" do
        Feature.activate_user(:add_on_only_products, seller)
        create(:upsell, seller:, product:, cross_sell: true, selected_products: [main_product])
        create(:free_purchase, link: main_product, purchaser: nil, browser_guid: "previous-guest")
        allow(request).to receive(:cookie_jar).and_return({ _gumroad_guid: "previous-guest" })

        props = presenter.props(seller_custom_domain_url: nil, request:, pundit_user: nil)
        expect(props[:product]).not_to have_key(:sold_with)
      end

      it "names the products that sell it only while the feature is on for the seller" do
        create(:upsell, seller:, product:, cross_sell: true, selected_products: [main_product])
        product_props = -> { described_class.new(product:).props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product] }

        expect(product_props.call).not_to have_key(:sold_with)

        Feature.activate_user(:add_on_only_products, seller)
        expect(product_props.call[:sold_with]).to eq(any: false, products: [{ name: "Photo course", url: main_product.long_url }])
      end
    end

    context "with a shop-wide auto-applied code and sale label" do
      let(:product) { create(:product, user: seller, price_cents: 1000) }
      let!(:sale) { seller.offer_codes.create!(code: "BF30", amount_percentage: 30, universal: true, products: [], auto_apply: true, sale_label: "Black Friday") }

      before { Current.reset }

      def props(**opts)
        presenter.props(seller_custom_domain_url: nil, request:, pundit_user: nil, **opts)
      end

      it "returns the label when the auto-applied code produced the discount" do
        result = props

        expect(result[:discount_code]).to include(valid: true, code: "BF30")
        expect(result[:sale_label]).to eq("Black Friday")
      end

      it "prices with the sale that is open now when a scheduled one is also set" do
        sale.update!(valid_at: 1.week.from_now, expires_at: 2.weeks.from_now)
        seller.offer_codes.create!(code: "LIVE30", amount_percentage: 30, universal: true, products: [], auto_apply: true,
                                   sale_label: "Live now", valid_at: Time.current, expires_at: 3.days.from_now)
        Current.reset

        result = props

        expect(result[:discount_code]).to include(valid: true, code: "LIVE30")
        expect(result[:sale_label]).to eq("Live now")
      end

      it "returns no label when a different, better url code won" do
        better = create(:percentage_offer_code, products: [product], code: "BIG50", amount_percentage: 50)
        result = props(discount_code: better.code)

        expect(result[:discount_code][:code]).to eq("BIG50")
        expect(result[:sale_label]).to be_nil
      end

      it "returns the label when the buyer arrives with the sale code itself" do
        expect(props(discount_code: "bf30")[:sale_label]).to eq("Black Friday")
      end

      it "returns no label when a per-product default wins" do
        own = create(:percentage_offer_code, products: [product], code: "OWN10", amount_percentage: 10)
        product.update!(default_offer_code: own)

        expect(props[:discount_code][:code]).to eq("OWN10")
        expect(props[:sale_label]).to be_nil
      end

      it "returns the label when the buyer's sale code beats the per-product default" do
        own = create(:percentage_offer_code, products: [product], code: "OWN10", amount_percentage: 10)
        product.update!(default_offer_code: own)
        result = props(discount_code: "bf30")

        expect(result[:discount_code]).to include(valid: true, code: "bf30")
        expect(result[:sale_label]).to eq("Black Friday")
      end

      it "falls back to the sale for a visitor an existing-customers-only default rejects" do
        renewal = seller.offer_codes.create!(code: "RENEW10", amount_percentage: 10, products: [product],
                                             existing_customers_only: true, ownership_products: [product])
        product.update!(default_offer_code: renewal)
        result = props

        expect(result[:discount_code]).to include(valid: true, code: "BF30")
        expect(result[:sale_label]).to eq("Black Friday")
      end

      it "returns no label for a per-product default given a label without auto apply" do
        own = seller.offer_codes.create!(code: "OWN10", amount_percentage: 10, products: [product], sale_label: "Flash sale")
        product.update!(default_offer_code: own)

        expect(props[:discount_code][:code]).to eq("OWN10")
        expect(props[:sale_label]).to be_nil
      end

      it "returns the default label when the code has none, and no label once the sale is over" do
        sale.update!(sale_label: nil)
        expect(props[:sale_label]).to eq("Sale")

        sale.update!(sale_label: "Black Friday", valid_at: 3.days.ago, expires_at: 1.day.ago)
        Current.reset
        expect(props[:sale_label]).to be_nil
      end
    end

    context "with default discount code" do
      let(:product) { create(:product, user: seller, price_cents: 1000) }
      let(:default_offer_code) { create(:offer_code, products: [product], code: "DEFAULT10", amount_cents: 200) }

      before do
        product.update!(default_offer_code: default_offer_code)
      end

      it "uses the default offer code when no discount code is provided" do
        discount_code_props = presenter.props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:discount_code]

        expect(discount_code_props[:valid]).to be(true)
        expect(discount_code_props[:code]).to eq(default_offer_code.code)
        expect(discount_code_props[:discount][:cents]).to eq(200)
      end

      it "uses a better offer code when provided and overrides the default" do
        better_offer_code = create(:offer_code, products: [product], code: "BETTER20", amount_cents: 300)

        discount_code_props = presenter.props(seller_custom_domain_url: nil, request:, pundit_user: nil, discount_code: better_offer_code.code)[:discount_code]

        expect(discount_code_props[:valid]).to be(true)
        expect(discount_code_props[:code]).to eq(better_offer_code.code)
        expect(discount_code_props[:discount][:cents]).to eq(300)
      end

      it "uses the default offer code when an inferior offer code is provided" do
        inferior_offer_code = create(:offer_code, products: [product], code: "INFERIOR5", amount_cents: 100)

        discount_code_props = presenter.props(seller_custom_domain_url: nil, request:, pundit_user: nil, discount_code: inferior_offer_code.code)[:discount_code]

        expect(discount_code_props[:valid]).to be(true)
        expect(discount_code_props[:code]).to eq(default_offer_code.code)
        expect(discount_code_props[:discount][:cents]).to eq(200)
      end

      context "with percentage-based offer codes" do
        let(:default_offer_code) { create(:offer_code, products: [product], code: "DEFAULT10", amount_percentage: 20, amount_cents: nil) }

        it "uses a better percentage offer code when provided" do
          better_offer_code = create(:offer_code, products: [product], code: "BETTER30", amount_percentage: 30, amount_cents: nil)

          discount_code_props = presenter.props(seller_custom_domain_url: nil, request:, pundit_user: nil, discount_code: better_offer_code.code)[:discount_code]

          expect(discount_code_props[:valid]).to be(true)
          expect(discount_code_props[:code]).to eq(better_offer_code.code)
          expect(discount_code_props[:discount][:percents]).to eq(30)
        end

        it "uses the default when an inferior percentage offer code is provided" do
          inferior_offer_code = create(:offer_code, products: [product], code: "INFERIOR10", amount_percentage: 10, amount_cents: nil)

          discount_code_props = presenter.props(seller_custom_domain_url: nil, request:, pundit_user: nil, discount_code: inferior_offer_code.code)[:discount_code]

          expect(discount_code_props[:valid]).to be(true)
          expect(discount_code_props[:code]).to eq(default_offer_code.code)
          expect(discount_code_props[:discount][:percents]).to eq(20)
        end
      end
    end

    context "seller reputation" do
      let(:product) { create(:product, user: seller) }

      it "omits the key when the seller_reputation_summary flag is off" do
        expect(described_class.new(product:).props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product]).not_to have_key(:seller_reputation)
      end

      it "includes the summary excluding the viewed product when the flag is on" do
        Feature.activate_user(:seller_reputation_summary, seller)
        summary = { average: 4.8, count: 12, products_count: 2 }
        expect_any_instance_of(User).to receive(:seller_reputation_summary).with(exclude_product: product, snapshot_only: true).and_return(summary)

        expect(described_class.new(product:).props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product][:seller_reputation]).to eq(summary)
      end
    end

    context "bundle product" do
      let(:bundle) { create(:product, user: seller, is_bundle: true) }

      before do
        create(:bundle_product, bundle:, product: create(:product, user: seller), quantity: 2, position: 1)
        versioned_product = create(:product_with_digital_versions, user: seller)
        versioned_product.alive_variants.second.update(price_difference_cents: 200)
        create(:bundle_product, bundle:, product: versioned_product, variant: versioned_product.alive_variants.second, position: 0)
        bundle.reload
      end

      it "sets bundle_products correctly" do
        expect(described_class.new(product: bundle).props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product][:bundle_products]).to eq(
          [
            {
              currency_code: Currency::USD,
              id: bundle.bundle_products.second.product.external_id,
              name: "The Works of Edgar Gumstein",
              native_type: "digital",
              price: 300,
              quantity: 1,
              ratings: { average: 0, count: 0 },
              thumbnail_url: nil,
              url: short_link_url(bundle.bundle_products.second.product.unique_permalink, host: request[:host]),
              variant: "Untitled 2",
            },
            {
              currency_code: Currency::USD,
              id: bundle.bundle_products.first.product.external_id,
              name: "The Works of Edgar Gumstein",
              native_type: "digital",
              price: 200,
              quantity: 2,
              ratings: { average: 0, count: 0 },
              thumbnail_url: nil,
              url: short_link_url(bundle.bundle_products.first.product.unique_permalink, host: request[:host]),
              variant: nil,
            },
          ]
        )
      end

      it "hides the strikethrough on included items only when the seller has the flag" do
        props = -> { described_class.new(product: bundle).props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product] }
        expect(props.call).not_to have_key(:hide_bundle_item_strikethrough)

        Feature.activate_user(:hide_bundle_item_strikethrough, seller)
        expect(props.call[:hide_bundle_item_strikethrough]).to eq(true)
      end

      it "shows only the bundle's own reviews in its ratings prop" do
        first_bundled_product = bundle.bundle_products.in_order.first.product
        second_bundled_product = bundle.bundle_products.in_order.second.product
        create(:product_review, purchase: create(:purchase, link: first_bundled_product), rating: 5)
        create(:product_review, purchase: create(:purchase, link: second_bundled_product), rating: 3)
        create(:product_review, purchase: create(:purchase, link: bundle, is_bundle_purchase: true), rating: 4)
        bundle.reload

        props = described_class.new(product: bundle).props(seller_custom_domain_url: nil, request:, pundit_user: nil)
        expect(props[:product][:ratings]).to eq(
          count: 1,
          average: 4.0,
          percentages: [0, 0, 0, 100, 0],
        )
      end

      it "keeps per-product ratings on the bundle contents cards" do
        first_bundled_product = bundle.bundle_products.in_order.first.product
        create(:product_review, purchase: create(:purchase, link: first_bundled_product), rating: 5)
        bundle.reload

        props = described_class.new(product: bundle).props(seller_custom_domain_url: nil, request:, pundit_user: nil)
        card = props[:product][:bundle_products].find { _1[:id] == first_bundled_product.external_id }
        expect(card[:ratings]).to eq(count: 1, average: 5.0)
      end

      it "hides per-product ratings on the bundle page without changing the child's own page" do
        first_bundled_product = bundle.bundle_products.in_order.first.product
        create(:product_review, purchase: create(:purchase, link: first_bundled_product), rating: 5)
        bundle.update!(hide_bundle_product_reviews: true)
        bundle.reload
        first_bundled_product.reload

        bundle_card = described_class.new(product: bundle).props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product][:bundle_products].find { _1[:id] == first_bundled_product.external_id }
        expect(bundle_card[:ratings]).to be_nil

        child_ratings = described_class.new(product: first_bundled_product).props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product][:ratings]
        expect(child_ratings[:count]).to eq(1)
        expect(child_ratings[:average]).to eq(5.0)
      end

      it "does not issue per-row queries for bundle product card associations" do
        3.times do |i|
          extra = create(:product, user: seller)
          create(:bundle_product, bundle:, product: extra, position: i + 2)
        end
        bundle.reload
        bundle_product_link_ids = bundle.bundle_products.alive.map { _1.product.id }

        described_class.new(product: bundle).props(seller_custom_domain_url: nil, request:, pundit_user: nil)

        queries = []
        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
          next if payload[:name] == "SCHEMA"
          next if payload[:cached]
          sql = payload[:sql]
          next unless sql&.start_with?("SELECT")
          queries << sql
        end

        begin
          described_class.new(product: bundle).props(seller_custom_domain_url: nil, request:, pundit_user: nil)
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        bundle_product_link_ids.each do |link_id|
          [
            [/FROM `prices`.*WHERE `prices`\.`link_id` = #{link_id}\b/, "prices"],
            [/FROM `product_review_stats`.*WHERE `product_review_stats`\.`product_id` = #{link_id}\b/, "product_review_stats"],
          ].each do |pattern, label|
            hits = queries.grep(pattern)
            expect(hits).to be_empty, "Expected no per-row #{label} queries for bundle product link_id=#{link_id}, got #{hits.size}:\n#{hits.join("\n")}"
          end
        end
      end
    end

    describe "collaborators" do
      let(:product) { create(:product, user: seller, is_collab: true) }
      let(:pundit_user) { SellerContext.new(user: product.user, seller: product.user) }
      let!(:collaborator) { create(:collaborator, seller:) }
      let!(:product_affiliate) { create(:product_affiliate, affiliate: collaborator, product:, dont_show_as_co_creator: false) }

      context "apply_to_all_products is true" do
        context "collaborator dont_show_as_co_creator is false" do
          it "includes the collaborating user" do
            expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user:)[:product][:collaborating_user]).to eq(
              {
                avatar_url: ActionController::Base.helpers.image_url("gumroad-default-avatar-5.png"),
                id: collaborator.affiliate_user.external_id,
                name: collaborator.affiliate_user.username,
                profile_url: collaborator.affiliate_user.profile_url,
                is_verified: false,
              }
            )
          end
        end

        context "collaborator dont_show_as_co_creator is true" do
          before { collaborator.update!(dont_show_as_co_creator: true) }

          it "does not include the collaborating user" do
            expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user:)[:product][:collaborating_user]).to be_nil
          end
        end
      end

      context "apply_to_all_products is false" do
        before { collaborator.update!(apply_to_all_products: false) }

        context "product affiliate dont_show_as_co_creator is false" do
          it "includes the collaborating user" do
            expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user:)[:product][:collaborating_user]).to eq(
              {
                avatar_url: ActionController::Base.helpers.image_url("gumroad-default-avatar-5.png"),
                id: collaborator.affiliate_user.external_id,
                name: collaborator.affiliate_user.username,
                profile_url: collaborator.affiliate_user.profile_url,
                is_verified: false,
              }
            )
          end
        end

        context "product affiliate dont_show_as_co_creator is true" do
          before { product_affiliate.update!(dont_show_as_co_creator: true) }

          it "does not include the collaborating user" do
            expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user:)[:product][:collaborating_user]).to be_nil
          end
        end
      end
    end

    it "caches sales_count and tracks cache hits/misses", :sidekiq_inline, :elasticsearch_wait_for_refresh do
      product = create(:product, user: seller)
      presenter = described_class.new(product:)

      metrics_key = described_class::SALES_COUNT_CACHE_METRICS_KEY
      $redis.del(metrics_key)

      expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product][:sales_count]).to eq(nil)
      expect($redis.hgetall(metrics_key)).to eq({})

      product.update!(should_show_sales_count: true)

      expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product][:sales_count]).to eq(0)
      expect($redis.hgetall(metrics_key)).to eq("misses" => "1")

      expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product][:sales_count]).to eq(0)
      expect($redis.hgetall(metrics_key)).to eq("misses" => "1", "hits" => "1")

      create(:purchase, link: product)

      expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product][:sales_count]).to eq(1)
      expect($redis.hgetall(metrics_key)).to eq("misses" => "2", "hits" => "1")

      expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product][:sales_count]).to eq(1)
      expect($redis.hgetall(metrics_key)).to eq("misses" => "2", "hits" => "2")
    end

    it "includes free downloads in the sales_count for products with paid variants", :sidekiq_inline, :elasticsearch_wait_for_refresh do
      product = create(:product, user: seller, should_show_sales_count: true, price_cents: 0)
      presenter = described_class.new(product:)

      category = create(:variant_category, link: product)
      create(:variant, variant_category: category, price_difference_cents: 200)

      create(:free_purchase, link: product)
      create_list(:purchase, 2, link: product, price_cents: 200)

      expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product][:sales_count]).to eq(3)
    end

    context "with current seller" do
      let(:product) { create(:product) }
      let(:pundit_user) { SellerContext.new(user: buyer, seller: buyer) }

      it "includes wishlists" do
        wishlist = create(:wishlist, user: buyer)
        presenter = described_class.new(product:)

        expect(presenter.props(seller_custom_domain_url: nil, request:, pundit_user:)[:wishlists]).to eq([{ id: wishlist.external_id, name: wishlist.name, selections_in_wishlist: [] }])
      end
    end

    context "when custom domain is specified" do
      let(:product) { create(:product) }

      it "uses the custom domain for the seller profile url" do
        expect(
          presenter.props(seller_custom_domain_url: "https://example.com", request:, pundit_user: nil, recommended_by: "discover")[:product][:seller][:profile_url]
        ).to eq "https://example.com?recommended_by=discover"
      end
    end

    context "with public files" do
      let(:product) { create(:product) }
      let!(:public_file1) { create(:public_file, :with_audio, resource: product) }
      let!(:public_file2) { create(:public_file, resource: product) }
      let!(:public_file3) { create(:public_file, :with_audio, deleted_at: 1.day.ago) }

      before do
        public_file1.file.analyze
      end

      it "includes public files" do
        props = described_class.new(product:).props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product]

        expect(props[:public_files].sole).to eq(PublicFilePresenter.new(public_file: public_file1).props)
      end
    end

    describe "pwyw default_price_cents" do
      let(:product) { create(:product, user: seller, price_cents: 0, customizable_price: true) }

      def pwyw_props(product)
        described_class.new(product:).props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product][:pwyw]
      end

      it "is nil when the product is not pay what you want" do
        product.update!(price_cents: 500, customizable_price: false)

        expect(pwyw_props(product)).to be_nil
      end

      it "is 0 for a free product with no suggested price" do
        expect(pwyw_props(product)).to eq(suggested_price_cents: nil, default_price_cents: 0)
      end

      it "is 0 when every option is also free" do
        category = create(:variant_category, link: product)
        create(:variant, variant_category: category, price_difference_cents: 0)
        create(:variant, variant_category: category, price_difference_cents: nil)

        expect(pwyw_props(product)[:default_price_cents]).to eq(0)
      end

      it "is nil when the product has a price" do
        product.update!(price_cents: 500)

        expect(pwyw_props(product)[:default_price_cents]).to be_nil
      end

      it "is nil when the seller suggests a price, so it shows as the placeholder" do
        product.update!(suggested_price_cents: 500)

        expect(pwyw_props(product)[:default_price_cents]).to be_nil
      end

      it "is nil when an option costs money" do
        category = create(:variant_category, link: product)
        create(:variant, variant_category: category, price_difference_cents: 0)
        create(:variant, variant_category: category, price_difference_cents: 300)

        expect(pwyw_props(product)[:default_price_cents]).to be_nil
      end

      it "is nil when renting costs money" do
        product.update!(purchase_type: :buy_and_rent, rental_price_cents: 100)

        expect(pwyw_props(product)[:default_price_cents]).to be_nil
      end

      it "is nil for a tiered membership" do
        membership = create(:membership_product, user: seller, customizable_price: true)

        expect(pwyw_props(membership)[:default_price_cents]).to be_nil
      end
    end

    context "multi-seat license on a non-membership product" do
      let(:product) { create(:product, native_type: Link::NATIVE_TYPE_COURSE, is_licensed: true, is_multiseat_license: true) }

      it "exposes is_multiseat_license" do
        props = described_class.new(product:).props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product]

        expect(props[:is_multiseat_license]).to be(true)
      end
    end

    context "multi-seat license flag set on a call product" do
      let(:product) { create(:call_product, is_licensed: true) }

      it "does not expose is_multiseat_license even when the flag is set" do
        # The editor hides the toggle for calls, but the flag can still be set via
        # the API or predate the editor gating. The buyer UI must never render the
        # Seats picker for a call.
        product.update_attribute(:is_multiseat_license, true)

        props = described_class.new(product:).props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product]

        expect(props[:is_multiseat_license]).to be(false)
      end
    end

    context "licensed product" do
      let(:product) { create(:product, user: seller, is_licensed: true) }

      it "exposes is_licensed so the page can offer the license key lookup" do
        props = described_class.new(product:).props(seller_custom_domain_url: nil, request:, pundit_user: nil)[:product]

        expect(props[:is_licensed]).to be(true)
      end

      it "includes the license key for a signed-in buyer" do
        purchase = create(:free_purchase, link: product, purchaser: buyer, seller:)
        license = create(:license, link: product, purchase:)

        props = described_class.new(product:).props(seller_custom_domain_url: nil, request:, pundit_user: SellerContext.new(user: buyer, seller: buyer))

        expect(props[:purchase][:license_key]).to eq(license.serial)
      end

      it "omits the license key when the purchase was only matched by the browser cookie" do
        # A guest checkout leaves a _gumroad_guid cookie behind. That identifies the
        # browser, not the person, so the key must not be rendered on a public page.
        purchase = create(:free_purchase, link: product, seller:, browser_guid: "some-guid")
        create(:license, link: product, purchase:)
        allow(request).to receive(:cookie_jar).and_return({ _gumroad_guid: "some-guid" })

        props = described_class.new(product:).props(seller_custom_domain_url: nil, request:, pundit_user: nil)

        expect(props[:purchase][:id]).to eq(purchase.external_id)
        expect(props[:purchase][:license_key]).to be_nil
      end

      it "does not serialize a license_key key at all on the cookie-only path" do
        # The frontend renders the key row on truthiness rather than an explicit null
        # check, because the strip removes the entry entirely and it arrives as
        # undefined after JSON serialization rather than null.
        purchase = create(:free_purchase, link: product, seller:, browser_guid: "some-guid")
        create(:license, link: product, purchase:)
        allow(request).to receive(:cookie_jar).and_return({ _gumroad_guid: "some-guid" })

        props = described_class.new(product:).props(seller_custom_domain_url: nil, request:, pundit_user: nil)

        expect(props[:purchase].to_json).not_to include(purchase.license_key)
      end
    end
  end

  describe "purchase props" do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product, user: seller) }
    let(:buyer) { create(:user, name: nil, username: "yacobyte") }
    let(:request) do
      OpenStruct.new(remote_ip: "12.12.128.128", host: "example.com", host_with_port: "example.com", params: {}, cookie_jar: {})
    end

    # The review form needs this name before a first review exists, so it rides on the purchase
    # rather than on review props. `purchase_props` copies an explicit list of keys, which is easy
    # to miss when adding one.
    it "carries the name the review form offers as the public identity" do
      purchase = create(:purchase, link: product, purchaser: buyer, email: buyer.email, full_name: "Checkout Name")

      props = presenter.props(
        seller_custom_domain_url: nil,
        request:,
        pundit_user: SellerContext.new(user: buyer, seller: buyer),
        purchase_id: purchase.external_id,
        purchase_email_digest: purchase.email_digest
      )

      expect(props[:purchase][:id]).to eq(purchase.external_id)
      expect(props[:purchase][:review_account_name]).to eq("yacobyte")
    end
  end

  describe "#selection_discounts" do
    let(:seller) { create(:compliant_user) }
    let(:buyer) { create(:user) }
    let(:owned_product) { create(:product, user: seller, price_cents: 2000) }

    before { create(:purchase, purchaser: buyer, link: owned_product, seller:, price_cents: 0) }

    def loyalty_default(product, **attributes)
      renewal = seller.offer_codes.create!(code: "RENEW20", amount_percentage: 20, products: [product],
                                           existing_customers_only: true, ownership_products: [owned_product], **attributes)
      product.update!(default_offer_code: renewal)
    end

    def codes(result) = result[:options].transform_values { _1[:discount_code]&.dig(:code) }

    it "weighs each tier on its own price, so the higher tier gets the larger loyalty discount" do
      membership = create(:membership_product_with_preset_tiered_pricing, user: seller,
                                                                          recurrence_price_values: [
                                                                            { "monthly" => { enabled: true, price: 10 } },
                                                                            { "monthly" => { enabled: true, price: 100 } },
                                                                          ])
      loyalty_default(membership)
      seller.offer_codes.create!(code: "SHOP5", amount_cents: 500, currency_type: "usd", universal: true, products: [], auto_apply: true, sale_label: "Spring sale")
      first_tier, second_tier = membership.alive_variants.in_order.map(&:external_id)

      result = described_class.new(product: membership).selection_discounts(url_code: nil, quantity: 1, recurrence: "monthly", buyer:)

      expect(codes(result)).to eq(first_tier => "SHOP5", second_tier => "RENEW20")
      expect(result[:options][first_tier][:sale_label]).to eq("Spring sale")
      expect(result[:options][second_tier][:sale_label]).to be_nil
      expect(result).to include(url_code: nil, quantity: 1, recurrence: "monthly", option_id: nil, price_cents: nil, rent_options: nil)

      guest = described_class.new(product: membership).selection_discounts(url_code: nil, quantity: 1, recurrence: "monthly", buyer: nil)
      expect(codes(guest)).to eq(first_tier => "SHOP5", second_tier => "SHOP5")
    end

    it "weighs a once-per-cart sale against a per-unit loyalty discount at the chosen quantity" do
      product = create(:product, user: seller, price_cents: 1000, quantity_enabled: true)
      loyalty_default(product)
      seller.offer_codes.create!(code: "ONCE5", amount_cents: 500, currency_type: "usd", universal: true, products: [], auto_apply: true, once_per_cart: true)

      expect(codes(described_class.new(product:).selection_discounts(url_code: nil, quantity: 1, recurrence: nil, buyer:))).to eq("" => "ONCE5")
      expect(codes(described_class.new(product:).selection_discounts(url_code: nil, quantity: 3, recurrence: nil, buyer:))).to eq("" => "RENEW20")
    end

    it "weighs the defaults on the pay-what-you-want amount the buyer entered" do
      product = create(:product, user: seller, price_cents: 500, customizable_price: true)
      loyalty_default(product)
      seller.offer_codes.create!(code: "SHOP3", amount_cents: 300, currency_type: "usd", universal: true, products: [], auto_apply: true)

      expect(codes(described_class.new(product:).selection_discounts(url_code: nil, quantity: 1, recurrence: nil, buyer:, price_cents: 1000))).to eq("" => "SHOP3")
      expect(codes(described_class.new(product:).selection_discounts(url_code: nil, quantity: 1, recurrence: nil, buyer:, price_cents: 3000))).to eq("" => "RENEW20")
    end

    it "weighs the defaults on the rental price for renting, beside the purchase price for buying" do
      product = create(:product, user: seller, price_cents: 10_000, purchase_type: :buy_and_rent, rental_price_cents: 1000)
      loyalty_default(product)
      seller.offer_codes.create!(code: "SHOP5", amount_cents: 500, currency_type: "usd", universal: true, products: [], auto_apply: true)

      result = described_class.new(product:).selection_discounts(url_code: nil, quantity: 1, recurrence: nil, buyer:)

      expect(codes(result)).to eq("" => "RENEW20")
      expect(result[:rent_options].transform_values { _1[:discount_code][:code] }).to eq("" => "SHOP5")
    end

    it "weighs a rent-only product on its rental price" do
      product = create(:product, user: seller, price_cents: 10_000, purchase_type: :rent_only, rental_price_cents: 1000)
      loyalty_default(product)
      seller.offer_codes.create!(code: "SHOP5", amount_cents: 500, currency_type: "usd", universal: true, products: [], auto_apply: true)

      result = described_class.new(product:).selection_discounts(url_code: nil, quantity: 1, recurrence: nil, buyer:)

      expect(codes(result)).to eq("" => "SHOP5")
      expect(result[:rent_options]).to be_nil
    end

    it "keeps the sale over a larger URL code until the selection meets the URL code's minimum quantity" do
      product = create(:product, user: seller, price_cents: 1000, quantity_enabled: true)
      seller.offer_codes.create!(code: "AUTO20", amount_percentage: 20, universal: true, products: [], auto_apply: true)
      seller.offer_codes.create!(code: "URL50", amount_percentage: 50, products: [product], minimum_quantity: 2)
      quote = ->(quantity) { codes(described_class.new(product:).selection_discounts(url_code: "URL50", quantity:, recurrence: nil, buyer: nil)) }

      expect(quote.(1)).to eq("" => "AUTO20")
      expect(quote.(2)).to eq("" => "URL50")
    end

    it "computes each code once per scope across options, and keeps a code scoped to one tier off the others" do
      membership = create(:membership_product_with_preset_tiered_pricing, user: seller,
                                                                          recurrence_price_values: Array.new(10) { |i| { "monthly" => { enabled: true, price: 10 * (i + 1) } } })
      tiers = membership.alive_variants.in_order.to_a
      seller.offer_codes.create!(code: "SHOP5", amount_cents: 500, currency_type: "usd", universal: true, products: [], auto_apply: true)
      seller.offer_codes.create!(code: "TOP50", amount_percentage: 50, products: [membership], variants: [tiers.last])
      allow(OfferCodeDiscountComputingService).to receive(:new).and_call_original

      result = described_class.new(product: membership).selection_discounts(url_code: "TOP50", quantity: 1, recurrence: "monthly", buyer:)

      expect(codes(result)).to eq(tiers[0..-2].to_h { [_1.external_id, "SHOP5"] }.merge(tiers.last.external_id => "TOP50"))
      # SHOP5 once, TOP50 once for the tier it covers and once for the rest.
      expect(OfferCodeDiscountComputingService).to have_received(:new).exactly(3).times
    end

    it "quotes nothing when the product has no default and no code was given" do
      product = create(:product, user: seller)

      expect(described_class.new(product:).selection_discounts(url_code: nil, quantity: 1, recurrence: nil, buyer:)[:options]).to eq({})
    end
  end
end
