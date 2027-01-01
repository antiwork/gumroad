# frozen_string_literal: true

module RenderingExtension
  extend self

  # InertiaRendering shares each of these as its own lazy prop, so keep it in sync with the hash below.
  CUSTOM_CONTEXT_KEYS = %i[
    design_settings domain_settings user_agent_info logged_in_user current_seller csp_nonce locale feature_flags
  ].freeze

  def custom_context(view_context)
    pundit_user = view_context.pundit_user
    {
      design_settings: design_settings(view_context),
      domain_settings: {
        scheme: PROTOCOL,
        app_domain: DOMAIN,
        root_domain: ROOT_DOMAIN,
        short_domain: SHORT_DOMAIN,
        discover_domain: DISCOVER_DOMAIN,
        third_party_analytics_domain: THIRD_PARTY_ANALYTICS_DOMAIN,
        api_domain: API_DOMAIN,
      },
      user_agent_info: user_agent_info(view_context),
      logged_in_user: logged_in_user_props(pundit_user),
      current_seller: current_seller_props(pundit_user),
      csp_nonce: SecureHeaders.content_security_policy_script_nonce(view_context.request),
      locale: view_context.controller.http_accept_language.user_preferred_languages[0] || "en-US",
      feature_flags: {
        disable_stripe_signup: Feature.active?(:disable_stripe_signup),
      }
    }
  end

  # The layouts read these two on every HTML page, so they must not build the rest of the context.
  def design_settings(view_context)
    { font: { name: "ABC Favorit", url: view_context.font_url("ABCFavorit-Regular.woff2") } }
  end

  def user_agent_info(view_context)
    { is_mobile: view_context.controller.is_mobile? }
  end

  private
    def logged_in_user_props(pundit_user)
      user = pundit_user.user
      return nil unless user

      {
        id: user.external_id,
        email: user.email,
        name: user.name,
        avatar_url: user.avatar_url,
        confirmed: user.confirmed?,
        team_memberships: UserMembershipsPresenter.new(pundit_user:).props,
        # Creating a new Gumroad requires a confirmed email (the server enforces
        # this too) — checking it here hides the menu item instead of letting an
        # unconfirmed creator fill in the form and get rejected on submit.
        can_create_brand_account: user.confirmed? && Feature.active?(:brand_accounts, user),
        # The create-brand-account modal only offers "use my existing payout
        # setup" when payout_setup_portable? is true. will_copy_bank_payout is
        # separate so the description does not promise a bank that will not be copied.
        has_payout_setup_to_port: User::CreateBrandAccountService.payout_setup_portable?(user),
        can_port_bank_payout_setup: User::CreateBrandAccountService.bank_account_portable?(user),
        will_copy_bank_payout: User::CreateBrandAccountService.bank_details_will_be_copied?(user),
        policies: policies_props(pundit_user),
        promoted_nav_items: user.promoted_nav_item_keys,
        lazy_load_offscreen_discover_images: Feature.active?(:lazy_load_offscreen_discover_images, user),
        # The dashboard's horizontal header, on trial beside the sidebar.
        header_nav: Feature.active?(:dashboard_header_nav, user),
        ask_agents: Feature.active?(:dashboard_header_nav, user) ? ask_agents(user) : [],
        # What is kept of the top bar trial, for its sellers: the phone bar (the wordmark, search, a
        # create menu and the menu button) and the one-step "Getting started" guide on Home.
        dashboard_trial: Feature.active?(:dashboard_omnibar, user),
        # Library and Discover first, for an account that has bought but has no product of its own.
        buyer_nav: Feature.active?(:buyer_nav, user),
      }
    end

    # AI assistants whose chat can be opened with a question already typed, matched on the name
    # the assistant registered its Gumroad connector under.
    ASK_AGENT_NAMES = { "claude" => /claude|anthropic/i, "chatgpt" => /chatgpt|openai/i }.freeze
    private_constant :ASK_AGENT_NAMES

    # The ones this user has connected to Gumroad, for the search bar's "Ask" rows.
    def ask_agents(user)
      names = OauthApplication.where(mcp_dynamic_client: true)
                              .joins(:access_tokens)
                              .where(oauth_access_tokens: { resource_owner_id: user.id, revoked_at: nil })
                              .distinct.pluck(:name)
      ASK_AGENT_NAMES.filter_map { |agent, pattern| agent if names.any? { |name| pattern.match?(name) } }
    end

    # Policies accessible via loggedInUser
    # Only used for policies that don't need record-specific logic, like LinkPolicy::edit? where a product record is required
    # Policies should be grouped by Policy class name
    # Naming convention:
    # - policy class key: Settings::Payments::UserPolicy.name.underscore.tr("/", "_").gsub(/(_policy)$/, "")
    # - policy method key: Settings::Payments::UserPolicy.instance_methods(false).first.to_s.chop
    #
    def policies_props(pundit_user)
      {
        affiliate_requests_onboarding_form: {
          update: Pundit.policy!(pundit_user, [:affiliate_requests, :onboarding_form]).update?,
        },
        direct_affiliate: {
          create: Pundit.policy!(pundit_user, DirectAffiliate).create?,
          update: Pundit.policy!(pundit_user, DirectAffiliate).update?,
        },
        collaborator: {
          create: Pundit.policy!(pundit_user, Collaborator).create?,
          update: Pundit.policy!(pundit_user, Collaborator).update?,
        },
        product: {
          create: Pundit.policy!(pundit_user, Link).create?,
        },
        product_review_response: {
          update: Pundit.policy!(pundit_user, ProductReviewResponse).update?,
        },
        balance: {
          index: Pundit.policy!(pundit_user, :balance).index?,
          export: Pundit.policy!(pundit_user, :balance).export?,
        },
        checkout_offer_code: {
          create: Pundit.policy!(pundit_user, [:checkout, OfferCode]).create?,
        },
        checkout_form: {
          update: Pundit.policy!(pundit_user, [:checkout, :form]).update?,
        },
        upsell: {
          create: Pundit.policy!(pundit_user, [:checkout, Upsell]).create?,
        },
        settings_payments_user: {
          show: Pundit.policy!(pundit_user, [:settings, :payments, pundit_user.seller]).show?,
        },
        settings_main_user: {
          update_username: Pundit.policy!(pundit_user, [:settings, :main, pundit_user.seller]).update_username?,
        },
        settings_profile: {
          manage_social_connections: Pundit.policy!(pundit_user, [:settings, :profile]).manage_social_connections?,
          update: Pundit.policy!(pundit_user, [:settings, :profile]).update?,
        },
        settings_third_party_analytics_user: {
          update: Pundit.policy!(pundit_user, [:settings, :third_party_analytics, pundit_user.seller]).update?
        },
        installment: {
          create: Pundit.policy!(pundit_user, Installment).create?,
        },
        workflow: {
          create: Pundit.policy!(pundit_user, Workflow).create?,
        },
        utm_link: {
          index: Pundit.policy!(pundit_user, :utm_link).index?,
        },
        community: {
          index: Pundit.policy!(pundit_user, Community).index?,
        },
        churn: {
          show: Pundit.policy!(pundit_user, :churn).show?,
        },
        page: {
          index: Pundit.policy!(pundit_user, :page).index?,
          create: Pundit.policy!(pundit_user, :page).create?,
        },
      }
    end

    def current_seller_props(pundit_user)
      seller = pundit_user.seller
      return nil unless seller

      UserPresenter.new(user: pundit_user.seller).as_current_seller
    end
end
