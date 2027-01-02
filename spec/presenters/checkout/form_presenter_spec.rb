# frozen_string_literal: true

describe Checkout::FormPresenter do
  describe "#form_props" do
    let(:seller) { create(:named_seller) }
    let(:user) { create(:user) }
    let(:presenter) { described_class.new(pundit_user: SellerContext.new(user:, seller:)) }

    before do
      create(:team_membership, user:, seller:, role: TeamMembership::ROLE_ADMIN)
    end

    it "returns the correct props" do
      expect(presenter.form_props)
        .to eq(
          {
            pages: ["discounts", "form", "upsells"],
            user: {
              display_offer_code_field: false,
              recommendation_type: User::RecommendationType::OWN_PRODUCTS,
              recommend_free_products: nil,
              tipping_enabled: false,
              tax_inclusive_pricing_enabled: nil,
              ach_payments_enabled: false,
              gifting_disabled: false,
              link_disabled: false,
              paypal_card_funding_disabled: false,
              checkout_design: nil,
            },
            checkout_design_options: nil,
            cart_item: nil,
            card_product: nil,
            custom_fields: [],
            products: [],
            paypal_connect: {
              show_paypal_connect: false,
              allow_paypal_connect: true,
              unsupported_countries: PaypalMerchantAccountManager::COUNTRY_CODES_NOT_SUPPORTED_BY_PCP.map { |code| ISO3166::Country[code].common_name },
              email: nil,
              charge_processor_merchant_id: nil,
              charge_processor_verified: false,
              needs_email_confirmation: false,
              paypal_disconnect_allowed: true,
              paypal_disconnect_removes_payout_rail: false,
              paypal_disconnect_blocks_publishing: false,
              payout_setup_method: "paypal_email",
              adult_content_paypal_block: nil,
              needs_dispute_permission: false,
            },
            connect_account_fee_info: {
              summary: "Your fees depend on how buyers find your product:",
              items: [
                { label: "Direct sales", value: "10% + 50¢ Gumroad fee" },
                { label: "Discover sales", value: "30% Gumroad fee" },
              ],
            },
          }
        )
    end

    context "when the seller is from Brazil" do
      before do
        create(:user_compliance_info, user: seller, country: "Brazil")
      end

      it "returns a 0% Gumroad fee with no fee items" do
        expect(presenter.form_props[:connect_account_fee_info]).to eq(summary: "You pay a 0% Gumroad fee on all sales.", items: [])
      end
    end

    context "when the seller can rank free products at checkout" do
      before { Feature.activate_user(:checkout_free_product_ranking, seller) }

      it "returns the saved choice, off by default" do
        expect(presenter.form_props[:user][:recommend_free_products]).to eq(false)

        seller.update!(recommend_free_products: true)
        expect(presenter.form_props[:user][:recommend_free_products]).to eq(true)
      end
    end

    context "when the seller can include tax in the listed prices" do
      before { Feature.activate_user(TaxInclusivePricing::FEATURE, seller) }

      it "returns the saved choice" do
        expect(presenter.form_props[:user][:tax_inclusive_pricing_enabled]).to eq(true)

        seller.update!(tax_inclusive_pricing_enabled: false)
        expect(presenter.form_props[:user][:tax_inclusive_pricing_enabled]).to eq(false)
      end
    end

    context "when the seller can design the checkout page" do
      before { Feature.activate_user(CheckoutDesign::FEATURE, seller) }

      it "follows the store theme at first and then returns the saved design" do
        seller.seller_profile.update!(font: "Domine", highlight_color: "#009a49")
        store_theme = { font: "Domine", background_color: "#ffffff", highlight_color: "#009a49", border_radius: "small" }

        props = presenter.form_props
        expect(props[:user][:checkout_design]).to eq(
          enabled: false, font: nil, background_color: nil, highlight_color: nil, border_radius: nil, spacing: "standard"
        )
        expect(props[:checkout_design_options]).to eq(
          fonts: SellerProfile::FONT_CHOICES,
          fonts_css_source: SellerProfile.seller_fonts_css_source,
          border_radii: SellerProfile::BORDER_RADIUS_CHOICES,
          spacings: CheckoutDesign::SPACING_CHOICES,
          store_theme:,
        )

        design = { enabled: true, font: "Inter", background_color: "#000000", highlight_color: "#ffffff", border_radius: "none", spacing: "compact" }
        seller.update!(checkout_design: design)
        expect(presenter.form_props[:user][:checkout_design]).to eq(design)
      end
    end

    context "when tipping is enabled for the user" do
      before do
        seller.update!(tipping_enabled: true)
      end

      it "returns true for tipping_enabled" do
        expect(presenter.form_props[:user][:tipping_enabled]).to eq(true)
      end
    end

    context "when the seller has opted into ACH payments" do
      before do
        seller.update!(ach_payments_enabled: true)
      end

      it "returns true for ach_payments_enabled" do
        expect(presenter.form_props[:user][:ach_payments_enabled]).to eq(true)
      end
    end

    context "when the seller has switched Link off" do
      before do
        seller.update!(link_disabled: true)
      end

      it "returns true for link_disabled" do
        expect(presenter.form_props[:user][:link_disabled]).to eq(true)
      end
    end

    context "when the seller has hidden PayPal's card funding button" do
      before do
        seller.update!(paypal_card_funding_disabled: true)
      end

      it "returns true for paypal_card_funding_disabled" do
        expect(presenter.form_props[:user][:paypal_card_funding_disabled]).to eq(true)
      end
    end

    context "when the seller has disabled gifting" do
      before do
        seller.update!(gifting_disabled: true)
      end

      it "returns true for gifting_disabled" do
        expect(presenter.form_props[:user][:gifting_disabled]).to eq(true)
      end
    end

    context "when the seller has the offer code field enabled" do
      before do
        seller.update!(display_offer_code_field: true)
      end

      it "returns the correct props" do
        expect(presenter.form_props[:user][:display_offer_code_field]).to eq(true)
      end
    end

    context "when the seller has an alive product" do
      let!(:product) { create(:product, user: seller) }

      it "includes it as a cart item, card product, and in the list of products" do
        props = presenter.form_props
        expect(props[:cart_item]).to eq(CheckoutPresenter.new(logged_in_user: nil, ip: nil).checkout_product(product, product.cart_item({}), {}).merge({ quantity: 1, url_parameters: {}, referrer: "" }))
        expect(props[:card_product]).to eq(ProductPresenter.card_for_web(product:))
        expect(props[:products]).to eq [{ id: product.external_id, name: product.name, archived: false }]
      end
    end

    context "when the seller has custom fields" do
      it "returns the correct props" do
        product = create(:product)
        field = create(:custom_field, seller:, products: [product])
        other_product = create(:product, user: seller, json_data: { custom_fields: [{ type: "text", name: "Field", required: true }] })
        other_field = create(:custom_field, seller:, products: [other_product])
        create(:custom_field, seller:, is_post_purchase: true)
        expect(presenter.form_props[:custom_fields]).to eq [
          { id: field.external_id, name: field.name, global: false, required: false, collect_per_product: false, type: field.type, products: [product.external_id] },
          { id: other_field.external_id, name: other_field.name, global: false, required: false, collect_per_product: false, type: other_field.type, products: [other_product.external_id] }
        ]
      end
    end

    describe "paypal_connect props" do
      let(:owner_presenter) { described_class.new(pundit_user: SellerContext.new(user: seller, seller:)) }

      context "when the seller is in a supported country and the user is the owner" do
        before do
          create(:user_compliance_info, user: seller)
        end

        it "shows the PayPal Connect section" do
          expect(owner_presenter.form_props[:paypal_connect][:show_paypal_connect]).to eq(true)
        end

        it "shows the PayPal Connect section to team members with the admin role" do
          # Team admins can manage payout settings (see #6067), which includes
          # connecting PayPal on the seller's behalf.
          expect(presenter.form_props[:paypal_connect][:show_paypal_connect]).to eq(true)
        end

        it "does not show the PayPal Connect section to team members without the admin role" do
          marketing_user = create(:user)
          create(:team_membership, user: marketing_user, seller:, role: TeamMembership::ROLE_MARKETING)
          marketing_presenter = described_class.new(pundit_user: SellerContext.new(user: marketing_user, seller:))

          expect(marketing_presenter.form_props[:paypal_connect][:show_paypal_connect]).to eq(false)
        end

        it "allows connecting only when the seller has payout information set up" do
          seller.update!(payment_address: "")
          expect(owner_presenter.form_props[:paypal_connect][:allow_paypal_connect]).to eq(false)

          seller.update!(payment_address: "seller-payouts@example.com")

          expect(described_class.new(pundit_user: SellerContext.new(user: seller, seller: seller.reload)).form_props[:paypal_connect][:allow_paypal_connect]).to eq(true)
        end
      end

      context "when the seller is in an unsupported country" do
        before do
          create(:user_compliance_info, user: seller, country: "India")
        end

        it "does not show the PayPal Connect section" do
          expect(owner_presenter.form_props[:paypal_connect][:show_paypal_connect]).to eq(false)
        end
      end

      context "when the seller is in China" do
        before do
          create(:user_compliance_info, user: seller, country: "China")
        end

        it "does not show the PayPal Connect section to a seller with no PayPal connection" do
          expect(owner_presenter.form_props[:paypal_connect][:show_paypal_connect]).to eq(false)
        end

        it "keeps the section for a seller who already connected PayPal" do
          create(:merchant_account_paypal, user: seller, charge_processor_merchant_id: "B66YJBBNCRW6L", charge_processor_verified_at: Time.current)
          allow_any_instance_of(PaypalIntegrationRestApi).to receive(:get_merchant_account_by_merchant_id).and_return(double(parsed_response: {}))
          allow(PaypalPartnerRestCredentials).to receive(:new).and_return(double(auth_token: "token"))

          expect(owner_presenter.form_props[:paypal_connect][:show_paypal_connect]).to eq(true)
        end
      end

      context "when the seller has a connected PayPal merchant account" do
        before do
          create(:user_compliance_info, user: seller)
          seller.mark_compliant!(author_name: "ContentModeration")
          @paypal_connect_account = create(:merchant_account_paypal, user: seller, charge_processor_merchant_id: "B66YJBBNCRW6L", charge_processor_verified_at: Time.current)
          allow_any_instance_of(PaypalIntegrationRestApi).to receive(:get_merchant_account_by_merchant_id).and_return(double(parsed_response: { "primary_email" => "seller-paypal@example.com" }))
          allow(PaypalPartnerRestCredentials).to receive(:new).and_return(double(auth_token: "token"))
        end

        it "returns the merchant account details" do
          props = owner_presenter.form_props[:paypal_connect]
          expect(props[:charge_processor_merchant_id]).to eq(@paypal_connect_account.charge_processor_merchant_id)
          expect(props[:charge_processor_verified]).to eq(true)
          expect(props[:email]).to eq("seller-paypal@example.com")
        end

        it "does not call the PayPal API when the section is not shown" do
          expect(PaypalIntegrationRestApi).not_to receive(:new)

          marketing_user = create(:user)
          create(:team_membership, user: marketing_user, seller:, role: TeamMembership::ROLE_MARKETING)
          marketing_presenter = described_class.new(pundit_user: SellerContext.new(user: marketing_user, seller:))

          props = marketing_presenter.form_props[:paypal_connect]
          expect(props[:show_paypal_connect]).to eq(false)
          expect(props[:email]).to be_nil
        end

        context "when the PayPal API raises" do
          before do
            allow_any_instance_of(PaypalIntegrationRestApi).to receive(:get_merchant_account_by_merchant_id).and_raise(StandardError, "PayPal is down")
          end

          it "omits the email and still renders the rest of the props" do
            expect(ErrorNotifier).to receive(:notify).with(instance_of(StandardError))

            props = owner_presenter.form_props[:paypal_connect]
            expect(props[:email]).to be_nil
            expect(props[:show_paypal_connect]).to eq(true)
            expect(props[:charge_processor_merchant_id]).to eq(@paypal_connect_account.charge_processor_merchant_id)
          end
        end

        context "when the PayPal API returns an unusable response" do
          before do
            allow_any_instance_of(PaypalIntegrationRestApi).to receive(:get_merchant_account_by_merchant_id).and_return(double(parsed_response: nil))
          end

          it "omits the email without raising" do
            props = owner_presenter.form_props[:paypal_connect]
            expect(props[:email]).to be_nil
            expect(props[:show_paypal_connect]).to eq(true)
          end
        end

        context "when the PayPal account is the seller's only payout method" do
          before do
            seller.update!(payment_address: nil)
          end

          it "flags that disconnecting would remove the payout rail and block publishing" do
            props = owner_presenter.form_props[:paypal_connect]
            expect(props[:paypal_disconnect_removes_payout_rail]).to eq(true)
            expect(props[:paypal_disconnect_blocks_publishing]).to eq(true)
          end

          it "does not claim publishing breaks when the seller also has a Gumroad Stripe account" do
            create(:merchant_account, user: seller)

            props = described_class.new(pundit_user: SellerContext.new(user: seller, seller: seller.reload)).form_props[:paypal_connect]
            expect(props[:paypal_disconnect_removes_payout_rail]).to eq(true)
            expect(props[:paypal_disconnect_blocks_publishing]).to eq(false)
          end

          it "points sellers in a native bank payout country at their bank account" do
            expect(seller.can_setup_bank_payouts?).to eq(true)
            # The connected account opens the PayPal form only while it stays connected, and this
            # copy is about what is left after the disconnect.
            expect(seller.can_setup_paypal_payouts?).to eq(true)
            expect(seller.can_setup_paypal_payouts_without_paypal_connect?).to eq(false)

            expect(owner_presenter.form_props[:paypal_connect][:payout_setup_method]).to eq("bank_account")
          end

          it "points sellers in a country without native bank payouts at their PayPal payout email" do
            seller.alive_user_compliance_info.mark_deleted!
            create(:user_compliance_info, user: seller, country: Compliance::Countries::BRA.common_name)

            presenter = described_class.new(pundit_user: SellerContext.new(user: seller, seller: seller.reload))
            expect(seller.reload.native_payouts_supported?).to eq(false)
            expect(seller.can_setup_paypal_payouts_without_paypal_connect?).to eq(true)
            expect(presenter.form_props[:paypal_connect][:payout_setup_method]).to eq("paypal_email")
          end

          it "does not flag the disconnect once a payout email is saved" do
            seller.update!(payment_address: "payouts@example.com")

            expect(owner_presenter.form_props[:paypal_connect][:paypal_disconnect_removes_payout_rail]).to eq(false)
          end
        end
      end

      describe "needs_dispute_permission" do
        let(:read_scope) { "https://uri.paypal.com/services/disputes/read-seller" }
        let(:scopes) { [read_scope] }
        let(:partner_client_id) { PAYPAL_PARTNER_CLIENT_ID }
        let(:paypal_details) { { "oauth_integrations" => [{ "oauth_third_party" => [{ "partner_client_id" => partner_client_id, "scopes" => scopes }] }] } }
        let(:needs_dispute_permission) { owner_presenter.form_props[:paypal_connect][:needs_dispute_permission] }

        before do
          create(:user_compliance_info, user: seller)
          create(:merchant_account_paypal, user: seller, charge_processor_merchant_id: "B66YJBBNCRW6L", charge_processor_verified_at: Time.current)
          allow_any_instance_of(PaypalPartnerRestCredentials).to receive(:auth_token).and_return("Bearer token")
          allow_any_instance_of(PaypalIntegrationRestApi).to receive(:get_merchant_account_by_merchant_id).and_return(double(parsed_response: paypal_details))
          Feature.activate(:submit_paypal_dispute_evidence)
        end

        it "is true when the grant only reads disputes" do
          expect(needs_dispute_permission).to eq(true)
        end

        it "is false while dispute evidence is off" do
          Feature.deactivate(:submit_paypal_dispute_evidence)
          expect(needs_dispute_permission).to eq(false)
        end

        context "when the grant can update disputes" do
          let(:scopes) { [read_scope, "https://uri.paypal.com/services/disputes/update-seller"] }

          it { expect(needs_dispute_permission).to eq(false) }
        end

        context "when the only grant belongs to another partner" do
          let(:partner_client_id) { "another-partner" }

          it { expect(needs_dispute_permission).to eq(false) }
        end

        context "when PayPal returns an error body" do
          let(:paypal_details) { { "name" => "INTERNAL_SERVER_ERROR" } }

          it { expect(needs_dispute_permission).to eq(false) }
        end
      end

      describe "adult_content_paypal_block" do
        let(:block) { owner_presenter.form_props[:paypal_connect][:adult_content_paypal_block] }

        context "when PayPal is hidden on adult products" do
          before { Feature.activate(:disable_nsfw_paypal_connect_sales) }

          it "names the profile field and keyword that hide PayPal on every product" do
            seller.update!(name: "Boudoir Studio")
            product = create(:product, user: seller, name: "Logo pack", description: "Vector logos")

            expect(product.hides_paypal_as_adult?).to eq(true)
            expect(block).to eq(field: :name, keyword: "boudoir")
          end

          it "is nil when only the bio holds an adult keyword, since the bio does not hide PayPal" do
            seller.update!(bio: "Graphic design, Lingerie Manufacturer/sales, printing")
            product = create(:product, user: seller, name: "Logo pack", description: "Vector logos")

            expect(product.hides_paypal_as_adult?).to eq(false)
            expect(block).to be_nil
          end

          it "says the whole store is rated adult when every product is marked adult" do
            seller.update!(all_adult_products: true)

            expect(block).to eq(field: :all_adult_products, keyword: nil)
          end

          it "is nil when only a product, not the store, is rated adult" do
            create(:product, user: seller, is_adult: true)

            expect(block).to be_nil
          end

          it "is nil when PayPal sales are off for everyone" do
            Feature.activate(:disable_paypal_sales)
            seller.update!(name: "Boudoir Studio")

            expect(block).to be_nil
          end
        end

        it "is nil when PayPal is not hidden on adult products" do
          seller.update!(name: "Boudoir Studio")

          expect(block).to be_nil
        end
      end
    end
  end
end
