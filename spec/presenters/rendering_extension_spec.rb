# frozen_string_literal: true

require "spec_helper"

describe "RenderingExtension" do
  describe "#custom_context" do
    let(:pundit_user) { SellerContext.new(user:, seller:) }
    let(:stubbed_view_context) { StubbedViewContext.new(pundit_user) }
    let(:custom_context) { RenderingExtension.custom_context(stubbed_view_context) }

    context "when user is not logged in" do
      let(:user) { nil }
      let(:seller) { nil }

      it "generates correct context" do
        expect(custom_context).to eq(
          {
            design_settings: {
              font: {
                name: "ABC Favorit",
                url: stubbed_view_context.font_url("ABCFavorit-Regular.woff2")
              }
            },
            domain_settings: {
              scheme: PROTOCOL,
              app_domain: DOMAIN,
              root_domain: ROOT_DOMAIN,
              short_domain: SHORT_DOMAIN,
              discover_domain: DISCOVER_DOMAIN,
              third_party_analytics_domain: THIRD_PARTY_ANALYTICS_DOMAIN,
              api_domain: API_DOMAIN,
            },
            user_agent_info: { is_mobile: true },
            logged_in_user: nil,
            current_seller: nil,
            csp_nonce: SecureHeaders.content_security_policy_script_nonce(stubbed_view_context.request),
            locale: "en-US",
            feature_flags: {
              disable_stripe_signup: false,
              native_video_player: false,
            }
          }
        )
      end

      it "lists its keys in CUSTOM_CONTEXT_KEYS" do
        expect(custom_context.keys).to eq(RenderingExtension::CUSTOM_CONTEXT_KEYS)
      end
    end

    context "when user is logged in" do
      context "with admin role for seller" do
        let(:seller) { create(:named_seller) }
        let(:admin_for_seller) { create(:user, username: "adminforseller") }
        let(:pundit_user) { SellerContext.new(user: admin_for_seller, seller:) }

        before do
          create(:team_membership, user: admin_for_seller, seller:, role: TeamMembership::ROLE_ADMIN)
        end

        it "generates correct context" do
          expect(custom_context).to eq(
            {
              design_settings: {
                font: {
                  name: "ABC Favorit",
                  url: stubbed_view_context.font_url("ABCFavorit-Regular.woff2")
                }
              },
              domain_settings: {
                scheme: PROTOCOL,
                app_domain: DOMAIN,
                root_domain: ROOT_DOMAIN,
                short_domain: SHORT_DOMAIN,
                discover_domain: DISCOVER_DOMAIN,
                third_party_analytics_domain: THIRD_PARTY_ANALYTICS_DOMAIN,
                api_domain: API_DOMAIN,
              },
              user_agent_info: { is_mobile: true },
              logged_in_user: {
                id: admin_for_seller.external_id,
                email: admin_for_seller.email,
                name: admin_for_seller.name,
                avatar_url: admin_for_seller.avatar_url,
                confirmed: true,
                team_memberships: UserMembershipsPresenter.new(pundit_user:).props,
                can_create_brand_account: false,
                # The user factory sets a payment address, so this user has a
                # payout setup that could be carried over to a new brand account.
                has_payout_setup_to_port: true,
                can_port_bank_payout_setup: true,
                will_copy_bank_payout: false,
                policies: {
                  affiliate_requests_onboarding_form: {
                    update: true,
                  },
                  direct_affiliate: {
                    create: true,
                    update: true,
                  },
                  collaborator: {
                    create: true,
                    update: true,
                  },
                  product: {
                    create: true,
                  },
                  product_review_response: {
                    update: true,
                  },
                  balance: {
                    index: true,
                    export: true,
                  },
                  checkout_offer_code: {
                    create: true,
                  },
                  checkout_form: {
                    update: true,
                  },
                  upsell: {
                    create: true,
                  },
                  settings_payments_user: {
                    show: true,
                  },
                  settings_main_user: {
                    update_username: false,
                  },
                  settings_profile: {
                    manage_social_connections: false,
                    update: true,
                  },
                  settings_third_party_analytics_user: {
                    update: true
                  },
                  installment: {
                    create: true,
                  },
                  workflow: {
                    create: true,
                  },
                  utm_link: {
                    index: true,
                  },
                  community: {
                    index: false,
                  },
                  churn: {
                    show: true,
                  },
                  page: {
                    index: true,
                    create: true,
                  },
                },
                promoted_nav_items: [],
                lazy_load_offscreen_discover_images: false,
                dashboard_omnibar: false,
                ask_agents: [],
              },
              current_seller: UserPresenter.new(user: seller).as_current_seller,
              csp_nonce: SecureHeaders.content_security_policy_script_nonce(stubbed_view_context.request),
              locale: "en-US",
              feature_flags: {
                disable_stripe_signup: false,
                native_video_player: false,
              }
            }
          )
        end
      end

      describe "dashboard_omnibar" do
        let(:seller) { create(:named_seller) }
        let(:user) { create(:user) }
        let(:pundit_user) { SellerContext.new(user:, seller:) }

        before { create(:team_membership, user:, seller:, role: TeamMembership::ROLE_ADMIN) }

        it "follows the flag for the logged-in user, not the seller being managed" do
          Feature.activate_user(:dashboard_omnibar, seller)
          expect(RenderingExtension.custom_context(stubbed_view_context)[:logged_in_user][:dashboard_omnibar]).to eq(false)

          Feature.activate_user(:dashboard_omnibar, user)
          expect(RenderingExtension.custom_context(stubbed_view_context)[:logged_in_user][:dashboard_omnibar]).to eq(true)
        end
      end

      describe "ask_agents" do
        let(:seller) { create(:named_seller) }
        let(:user) { seller }
        let(:pundit_user) { SellerContext.new(user:, seller:) }
        let(:ask_agents) { RenderingExtension.custom_context(stubbed_view_context)[:logged_in_user][:ask_agents] }

        def connect(name, mcp_dynamic_client: true, revoked_at: nil)
          application = create(:oauth_application, name:, mcp_dynamic_client:)
          create("doorkeeper/access_token", application:, resource_owner_id: user.id, scopes: "view_sales", revoked_at:)
        end

        before { Feature.activate_user(:dashboard_omnibar, user) }

        it "lists the assistants the user has connected through MCP" do
          connect("Claude")
          connect("ChatGPT")
          connect("Cursor")

          expect(ask_agents).to eq(%w[claude chatgpt])
        end

        it "leaves out revoked connections, ordinary OAuth applications and other users' connections" do
          connect("Claude", revoked_at: 1.day.ago)
          connect("ChatGPT", mcp_dynamic_client: false)
          create("doorkeeper/access_token", application: create(:oauth_application, name: "Claude", mcp_dynamic_client: true),
                                            resource_owner_id: create(:user).id, scopes: "view_sales")

          expect(ask_agents).to eq([])
        end

        it "is empty without the omnibar flag" do
          connect("Claude")
          Feature.deactivate_user(:dashboard_omnibar, user)

          expect(ask_agents).to eq([])
        end
      end

      describe "has_payout_setup_to_port" do
        let(:seller) { create(:named_seller) }
        let(:user) { seller }
        let(:pundit_user) { SellerContext.new(user:, seller:) }

        before do
          # The user factory sets a payment address; clear it so each example
          # controls exactly which payout pieces exist.
          user.update!(payment_address: "")
        end

        it "is false when the user's only payout method is a debit card", :vcr do
          # The create-brand-account service cannot copy debit-card payout
          # accounts, so the modal should not offer to carry the setup over.
          create(:card_bank_account, user:)

          expect(custom_context[:logged_in_user][:has_payout_setup_to_port]).to eq(false)
        end

        it "is true when the user has compliance info and a regular bank account" do
          create(:user_compliance_info, user:)
          create(:ach_account, user:)

          expect(custom_context[:logged_in_user][:has_payout_setup_to_port]).to eq(true)
          expect(custom_context[:logged_in_user][:will_copy_bank_payout]).to eq(true)
        end

        it "is false when a regular bank account has no compliance info" do
          create(:ach_account, user:)

          expect(custom_context[:logged_in_user][:has_payout_setup_to_port]).to eq(false)
          expect(custom_context[:logged_in_user][:will_copy_bank_payout]).to eq(false)
        end

        it "is false when the user has compliance info but no payout destination" do
          create(:user_compliance_info, user:)

          expect(custom_context[:logged_in_user][:has_payout_setup_to_port]).to eq(false)
          expect(custom_context[:logged_in_user][:will_copy_bank_payout]).to eq(false)
        end

        it "is false when the only payout method is a bank in a country that blocks new Connect accounts" do
          create(:user_compliance_info, user:, country: "India")
          create(:indian_bank_account, user:)

          expect(custom_context[:logged_in_user][:has_payout_setup_to_port]).to eq(false)
        end

        it "is false when an Indian bank exists without compliance info" do
          create(:indian_bank_account, user:)

          expect(custom_context[:logged_in_user][:has_payout_setup_to_port]).to eq(false)
        end

        it "is true when a blocked-country creator has a PayPal address" do
          create(:user_compliance_info, user:, country: "India")
          user.update!(payment_address: "paypal@example.com")

          expect(custom_context[:logged_in_user][:has_payout_setup_to_port]).to eq(true)
          expect(custom_context[:logged_in_user][:will_copy_bank_payout]).to eq(false)
        end

        it "does not promise to copy a blocked-country bank when the legal country allows Connect accounts" do
          create(:user_compliance_info, user:)
          create(:indian_bank_account, user:)
          user.update!(payment_address: "paypal@example.com")

          expect(custom_context[:logged_in_user][:has_payout_setup_to_port]).to eq(true)
          expect(custom_context[:logged_in_user][:can_port_bank_payout_setup]).to eq(true)
          expect(custom_context[:logged_in_user][:will_copy_bank_payout]).to eq(false)
        end
      end

      describe "can_port_bank_payout_setup" do
        let(:seller) { create(:named_seller) }
        let(:user) { seller }
        let(:pundit_user) { SellerContext.new(user:, seller:) }

        it "is true when the user's country allows new Connect accounts" do
          create(:user_compliance_info, user:)

          expect(custom_context[:logged_in_user][:can_port_bank_payout_setup]).to eq(true)
        end

        it "is false when the user's country blocks new Connect accounts" do
          create(:user_compliance_info, user:, country: "India")

          expect(custom_context[:logged_in_user][:can_port_bank_payout_setup]).to eq(false)
        end
      end
    end

    describe "native_video_player" do
      def native_video_player
        RenderingExtension.custom_context(stubbed_view_context)[:feature_flags][:native_video_player]
      end

      context "when a user is logged in" do
        let(:seller) { create(:named_seller) }
        let(:user) { create(:user) }
        let(:pundit_user) { SellerContext.new(user:, seller:) }

        before { create(:team_membership, user:, seller:, role: TeamMembership::ROLE_ADMIN) }

        it "follows the flag for the logged-in user, not the seller being managed" do
          Feature.activate_user(:native_video_player, seller)
          expect(native_video_player).to eq(false)

          Feature.activate_user(:native_video_player, user)
          expect(native_video_player).to eq(true)
        end
      end

      context "when no one is logged in" do
        let(:user) { nil }
        let(:seller) { nil }

        it "is on once the flag is on for everyone" do
          Feature.activate_user(:native_video_player, create(:user))
          expect(native_video_player).to eq(false)

          Feature.activate(:native_video_player)
          expect(native_video_player).to eq(true)
        end
      end
    end
  end

  private
    class StubbedViewContext
      attr_reader :pundit_user, :request

      def initialize(pundit_user)
        @pundit_user = pundit_user
        @request = ActionDispatch::TestRequest.create
      end

      def controller
        OpenStruct.new(is_mobile?: true, http_accept_language: HttpAcceptLanguage::Parser.new(""))
      end

      def font_url(font_name)
        ActionController::Base.helpers.font_url(font_name)
      end
    end
end
