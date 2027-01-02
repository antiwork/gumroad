# frozen_string_literal: true

require "api_domain_constraint"
require "product_custom_domain_constraint"
require "user_custom_domain_constraint"
require "gumroad_domain_constraint"
require "discover_domain_constraint"
require "discover_taxonomy_constraint"
require "sidekiq/cron/web"
require "sidekiq_unique_jobs/web"

if defined?(Sidekiq::Pro)
  require "sidekiq/pro/web"
else
  require "sidekiq/web"
end

Rails.application.routes.draw do
  get "/healthcheck" => "healthcheck#index"
  get "/healthcheck/sidekiq" => "healthcheck#sidekiq"
  get "/healthcheck/payouts" => "healthcheck#payouts"
  get "/healthcheck/long_running_jobs" => "healthcheck#long_running_jobs"
  get "/healthcheck/paypal_balance" => "healthcheck#paypal_balance"
  get "/healthcheck/stripe_balance" => "healthcheck#stripe_balance"
  get "/healthcheck/purchases" => "healthcheck#purchases"
  get "/healthcheck/apple_pay_domain" => "healthcheck#apple_pay_domain"
  get "/healthcheck/abandoned_cart_emails" => "healthcheck#abandoned_cart_emails"

  # IndexNow key verification file (https://www.indexnow.org/documentation).
  # Deliberately unconstrained by host: the spec requires the key file to be
  # served on every host we submit URLs for, including seller subdomains.
  # Charset matches the IndexNow key spec (a-z, A-Z, 0-9, hyphens, 8-128 chars) —
  # not just hex — so a differently-formatted configured key still routes.
  get "/:key.txt" => "indexnow_keys#show", constraints: { key: /[a-zA-Z0-9-]{8,128}/ }, as: :indexnow_key

  # Unconstrained by host so every seller subdomain/custom domain resolves its
  # own favicon. The nginx location for /favicon.ico (docker/nginx/nginx.conf)
  # forwards here instead of serving the static file directly.
  get "/favicon.ico" => "favicons#show", as: :favicon

  get "/robots.:format" => "robots#index"

  use_doorkeeper do
    controllers applications: "oauth/applications"
    controllers authorized_applications: "oauth/authorized_applications"
    controllers authorizations: "oauth/authorizations"
    controllers tokens: "oauth/tokens"
  end

  post "/oauth/device/code" => "oauth/device_codes#create", as: :oauth_device_code
  get "/oauth/device" => "oauth/device_authorizations#new", as: :oauth_device_authorization
  post "/oauth/device" => "oauth/device_authorizations#create"

  namespace :oauth do
    resource :mobile_pre_authorization, only: [:new] do
      get :switch_account, on: :member
    end
  end

  # third party analytics (near the top to matches constraint first)
  constraints(host: /#{THIRD_PARTY_ANALYTICS_DOMAIN}/o) do
    # Two segments, so it can't shadow the single-segment permalink route below.
    get "/profile/:username", to: "third_party_analytics#profile", as: :profile_third_party_analytics
    get "/:link_id", to: "third_party_analytics#index", as: :third_party_analytics
    get "/(*path)", to: "application#e404_page"
  end

  # API routes used in both api.gumroad.com and gumroad.com/api
  def api_routes
    scope "v2", module: "v2", as: "v2" do
      post "files/presign", to: "files#presign"
      post "files/complete", to: "files#complete"
      post "files/abort", to: "files#abort"
      post "direct_uploads", to: "direct_uploads#create"
      resources :licenses, only: [] do
        collection do
          post :verify
          put :enable
          put :disable
          put :decrement_uses_count
          put :rotate
        end
      end

      get "/user", to: "users#show"
      # The seller's store theme (background colour, highlight colour, font). Read-only: these have
      # no self-serve editor, but a caller — an AI agent especially — needs to be able to SEE
      # the theme that is already rendering on the seller's storefront and product pages.
      get "/user/theme", to: "users#theme"
      # The seller's default (non-custom-HTML) profile layout: their tabs and the sections inside
      # them, with each section's heading. Read-only — the seller edits these in the dashboard, and
      # an AI agent needs to be able to SEE them so it stops telling sellers that headings on
      # their own storefront do not exist (gumroad-private#1466).
      get "/user/profile_layout", to: "users#profile_layout"
      put "/user/profile_sections/:id/product_order", to: "users#update_profile_product_order"
      match "/user", to: "users#update", via: [:put, :patch]
      get "/user/custom_html", to: "users#custom_html"
      match "/user/custom_html", to: "users#update_custom_html", via: [:put, :patch]
      post "/user/custom_html/edit", to: "users#edit_custom_html"
      post "/user/preview_custom_html", to: "users#preview_custom_html"
      # First-class Pages: slugged storefront pages, addressed by slug. The
      # profile root page stays on the /user/custom_html endpoints above.
      resources :pages, only: [:index, :show, :create, :update, :destroy]
      # Creator public media library (images hosted on public storage so they render on
      # custom pages under their CSP). `create` accepts a remote url (downloaded server-side with
      # SSRF protection) or a signed_blob_id; also an AI agent's media ingestion path.
      resources :media, only: [:index, :create, :destroy]
      resources :categories, only: [:index]
      # Gumroad's own help center articles, as plain text. Read-only and public (these are the
      # same pages served at gumroad.com/help), so an AI agent can check how a feature really
      # works instead of guessing. Addressed by the article's slug, same as the web route.
      resources :help_articles, only: [:index, :show], param: :slug, path: "help/articles"
      resource :refund_policy, only: [:show, :update], controller: :refund_policies
      resources :offer_codes, only: [:index, :show, :update]
      resources :links, path: "products", only: [:index, :show, :update, :create, :destroy] do
        collection do
          get :comps
        end
        resources :custom_fields, only: [:index, :create, :update, :destroy]
        resources :offer_codes, only: [:index, :create, :show, :update, :destroy]
        resources :variant_categories, only: [:index, :create, :show, :update, :destroy] do
          resources :variants, only: [:index, :create, :show, :update, :destroy]
        end
        resources :skus, only: [:index]
        resources :subscribers, only: [:index]
        resources :product_builds, path: "builds", only: [:index, :show] do
          collection { post :deploy }
          member do
            post :promote
            post :demo, action: :select_demo
            delete :demo, action: :unselect_demo
          end
        end
        # Documented read access to the reviews shown on the product's public page, including the
        # submission date the public page-data endpoint never returned.
        resources :product_reviews, path: "reviews", only: [:index]
        put "bundle_contents", to: "bundle_contents#update"
        resource :thumbnail, only: [:create, :destroy]
        resources :covers, only: [:create, :destroy]
        member do
          put "disable"
          put "enable"
          post "preview_custom_html"
          get "custom_html"
          # No :as — api_routes is drawn twice (api subdomain + /api path), and an explicitly
          # named route raises "already in use" on the second draw. Implicit names dedupe silently.
          post "custom_html/edit", action: :edit_custom_html
        end
      end
      # A product's per-product profile sections: which sections render on the product page and in what
      # order. Unnamed on purpose — api_routes is drawn twice, and an explicitly named route raises
      # "already in use" on the second draw (see the member block above).
      put "products/:id/sections", to: "links#update_sections"
      get "products/:product_id/marketing/recommendations", to: "marketing_actions#recommendations"
      post "products/:product_id/marketing_actions", to: "marketing_actions#create"
      resources :marketing_actions, only: [:show] do
        member do
          post :approve
          post :execute
          post :cancel
        end
      end
      resources :upsells, only: [:index, :show, :create, :update, :destroy]
      resources :checkout_links, only: [:create]
      resources :utm_links, only: [:index, :show, :create, :update, :destroy] do
        member do
          put "disable"
          put "enable"
        end
      end
      resources :emails, only: [:index, :show, :create, :destroy] do
        member do
          post :preview
          post :send, action: :send_email
          post :schedule
          post :unschedule
        end
      end
      resources :workflows, only: [:index, :show] do
        scope module: :workflows do
          resources :emails, only: [:create], param: :email_id do
            put :update, on: :member
          end
        end
      end
      post "sales/exports", to: "sales#export"
      get "sales/summary", to: "sales#summary"
      resources :sales, only: [:index, :show] do
        member do
          put :mark_as_shipped
          put :refund
          post :resend_receipt
          put :revoke_access
          put :undo_revoke_access
        end
      end
      resources :payouts, only: [:index, :show] do
        collection do
          get :upcoming
        end
      end
      resources :subscribers, only: [:show] do
        post :manage_session, on: :member
      end

      put "/resource_subscriptions", to: "resource_subscriptions#create"
      delete "/resource_subscriptions/:id", to: "resource_subscriptions#destroy"
      get "/resource_subscriptions", to: "resource_subscriptions#index"
      post "/resource_subscriptions/:id/test_event", to: "resource_subscriptions#test_event"

      get "/tax_forms", to: "tax_forms#index"
      get "/tax_forms/:year/:tax_form_type/download", to: "tax_forms#download"
      get "/earnings", to: "earnings#show"

      # Partner applications (client credentials, partner_api scope).
      get "/partner/products", to: "partner/products#index"
      get "/partner/creators/top", to: "partner/creators#top"
      get "/partner/categories", to: "partner/categories#index"
      post "/partner/migrations", to: "partner/migrations#create"
      post "/partner/sellers", to: "partner/sellers#create"
      get "/partner/migrations/:id", to: "partner/migrations#show"
    end
  end

  def purchases_invoice_routes
    scope module: :purchases do
      resources :purchases, only: [] do
        resource :invoice, only: [:create, :new] do
          get :confirm
          post :confirm, action: :confirm_email
        end
      end
    end

    get "/purchases/:purchase_id/generate_invoice", to: redirect { |path_params, request| "/purchases/#{path_params[:purchase_id]}/invoice/new#{request.query_string.present? ? "?#{request.query_string}" : ""}" }
  end

  def product_tracking_routes(named_routes: true)
    resources :links, only: :create do
      member do
        # Conditionally defining named routed since we can define it only once.
        # Defining it again leads to an error.
        if named_routes
          post :track_user_action, as: :track_user_action
          post :increment_views, as: :increment_views
          get :increment_views
        else
          post :track_user_action
          post :increment_views
          get :increment_views
        end
      end
    end
  end

  def product_info_and_purchase_routes(named_routes: true)
    product_tracking_routes(named_routes:)
    purchases_invoice_routes

    get "/offer_codes/compute_discount", to: "offer_codes#compute_discount"
    get "/offer_codes/selection_discounts", to: "offer_codes#selection_discounts"
    get "/products/search", to: "links#search"

    if named_routes
      get "/braintree/client_token", to: "braintree#client_token", as: :braintree_client_token
    else
      get "/braintree/client_token", to: "braintree#client_token"
    end

    post "/braintree/generate_transient_customer_token", to: "braintree#generate_transient_customer_token"

    resource :paypal, controller: :paypal, only: [] do
      collection do
        post :billing_agreement_token
        post :billing_agreement
        post :one_time_order
      end
    end

    post "/events/track_user_action", to: "events#create"

    resources :purchases, only: [] do
      member do
        post :confirm
      end
    end

    resources :orders, only: [:create] do
      member do
        post :confirm
        post :finalize
        post :confirm_error
      end
      collection do
        post :prepare
      end
    end

    namespace :stripe do
      resources :setup_intents, only: :create
    end

    # discover/autocomplete_search
    delete "/discover_search_autocomplete", to: "discover/search_autocomplete#delete_search_suggestion"

    put "/links/:id/sections", to: "links#update_sections"
  end

  constraints DiscoverDomainConstraint do
    get "/", to: "home#about"

    get "/discover", to: "discover#index"

    product_info_and_purchase_routes

    constraints DiscoverTaxonomyConstraint do
      get "/*taxonomy", to: "discover#index", as: :discover_taxonomy
    end

    get "/animation(*path)", to: redirect { |_, req| req.fullpath.sub("animation", "3d") }
  end

  # embeddable js
  scope "js" do
    get "/gumroad", to: "embedded_javascripts#overlay"
    get "/gumroad-overlay", to: "embedded_javascripts#overlay"
    get "/gumroad-embed", to: "embedded_javascripts#embed"
    get "/gumroad-analytics", to: "embedded_javascripts#analytics"
    get "/gumroad-multioverlay", to: "embedded_javascripts#overlay"
  end

  # UTM link tracking
  get "/u/:permalink", to: "utm_link_tracking#show"

  # Configure redirections in development environment
  if Rails.env.development? || Rails.env.test?
    # redirect SHORT_DOMAIN to DOMAIN
    constraints(host_with_port: SHORT_DOMAIN) do
      match "/(*path)" => redirect { |_params, request| "#{UrlService.domain_with_protocol}/l#{request.fullpath}" }, via: [:get, :post]
    end
  end

  constraints ApiDomainConstraint do
    scope module: "api", as: "api" do
      api_routes
      scope "mobile", module: "mobile", as: "mobile" do
        devise_scope :user do
          post "forgot_password", to: "/user/passwords#create"
        end
        get "/purchases/index", to: "purchases#index"
        get "/purchases/search", to: "purchases#search"
        get "/purchases/purchase_attributes/:id", to: "purchases#purchase_attributes"
        post "/purchases/:id/archive", to: "purchases#archive"
        post "/purchases/:id/unarchive", to: "purchases#unarchive"
        delete "/purchases/:id", to: "purchases#destroy"
        get "/url_redirects/get_url_redirect_attributes/:id", to: "url_redirects#url_redirect_attributes"
        get "/url_redirects/fetch_placeholder_products", to: "url_redirects#fetch_placeholder_products"
        get "/url_redirects/stream/:token/:product_file_id", to: "url_redirects#stream", as: :stream_video
        get "/url_redirects/hls_playlist/:token/:product_file_id/index.m3u8", to: "url_redirects#hls_playlist", as: :hls_playlist
        get "/url_redirects/download/:token/:product_file_id", to: "url_redirects#download", as: :download_product_file
        get "/subscriptions/subscription_attributes/:id", to: "subscriptions#subscription_attributes", as: :subscription_attributes
        get "/preorders/preorder_attributes/:id", to: "preorders#preorder_attributes", as: :preorder_attributes
        resources :sales, only: [:index, :show, :update] do
          collection do
            get :blob_url
          end
          member do
            patch :refund
            post :resend_receipt
            post :change_can_contact
            put :revoke_access
            put :undo_revoke_access
            post :mark_as_shipped
            post :resend_ping
            get :missed_posts
            get :product_purchases
            get :options
            put :variant
            post :send_post
            put :review_response, to: "sales#update_review_response"
            delete :review_response, to: "sales#destroy_review_response"
          end
        end
        resources :licenses, only: [:update]
        resources :calls, only: [:update]
        resources :accounts, only: [:index, :create]
        resources :commissions, only: [] do
          member do
            post :complete
          end
        end
        resources :review_videos, only: [] do
          member do
            post :approve
            post :reject
          end
        end
        post "/subscriptions/:id/cancel", to: "subscriptions#cancel"
        resources :analytics, only: [] do
          collection do
            get :data_by_date
            get :revenue_totals
            get :by_date
            get :by_state
            get :by_referral
            get :products
          end
        end
        resources :products, only: [:index, :destroy]
        # Tombstone for the removed mobile Agent chat: shipped builds call this on mount.
        get "/agent/meta", to: "agent#meta"
        resources :devices, only: :create
        resources :installments, only: :show
        resources :consumption_analytics, only: [:create], format: :json
        resources :media_locations, only: [:create], format: :json
        resources :sessions, only: [:create], format: :json do
          post :resend_confirmation_email, on: :collection
        end
        resources :feature_flags, only: [:show], format: :json
      end

      namespace :internal do
        resource :mobile_minimum_version, only: :show
        resources :home_page_numbers, only: :index
        namespace :admin do
          namespace :auth do
            post :exchange
            post :revoke
            post :rotate
          end
          get :whoami, to: "whoami#show"

          resources :purchases, only: [:show] do
            collection do
              get :search
              get :lookup
              post :resend_all_receipts
              post :reassign
            end
            member do
              post :refund
              post :resend_receipt
              post :refund_taxes
              post :cancel_subscription
              post :block_buyer
              post :unblock_buyer
              post :refund_for_fraud
            end
          end

          resources :licenses, only: [] do
            collection do
              get :lookup
            end
          end

          resources :sendgrid_emails, only: [] do
            collection do
              get :check_status
              post :remove_suppression
            end
          end

          resources :piracy_reports, only: [:index, :show, :create] do
            member do
              post :start_screening
              post :screen
              post :counter_notice
              post :resolve
            end
          end

          resources :stranded_buyers, only: [] do
            collection do
              get :scan
              post :recover
            end
          end

          # Stripe court-order notices: the mail-side automation notifies the seller by acct_ id
          # (gumroad-private#3598).
          resources :stripe_restraint_notices, only: [:create]

          resources :feature_announcement_campaigns, only: [:index, :show, :create, :update] do
            member do
              get :preview
              post :approve
              post :deliver
              post :cancel
            end
          end

          resources :users, only: [] do
            collection do
              get :info
              get :affiliates
              get :comments
              get :compliance_info
              get :purchases
              get :radar_stats
              get :related
              get :social_connections
              get :suspension
              get :unpaid_balance
              get :credits
              post :reset_password
              post :update_email
              post :two_factor_authentication
              post :create_comment
              post :mark_compliant
              post :suspend_for_fraud
              post :suspend_for_tos_violation
              post :flag_for_tos_violation
              post :refund_all_for_fraud
              post :refund_balance
              post :add_credit
              post :watch
              post :update_watch
              post :unwatch
              post :restore_bank_payout_rail
            end
          end

          # Explicit account lists only: preview signs a snapshot, execute re-checks each account.
          resources :low_balance_probation_recoveries, only: [] do
            collection do
              post :preview
              post :execute
            end
          end

          # A blast the daily large-email limit deferred to the next night, sent now by staff.
          resources :post_email_blasts, only: [] do
            member do
              post :send_now
            end
          end

          resources :payouts, only: [:index] do
            collection do
              post :pause
              post :resume
              post :issue
            end
          end

          resources :scheduled_payouts, only: [:index, :create] do
            member do
              post :execute
              post :cancel
            end
          end

          resources :products, only: [:index, :show] do
            member do
              get "files/:file_id/download_url", action: :file_download, as: :file_download
              post :hold_sales
              post :release_sales_hold
            end
          end

          # Per-buyer download grants for a file whose seller-facing download flag is off.
          resources :url_redirects, only: [:show] do
            member do
              post :grant_download
              delete :revoke_download
            end
          end
        end

        namespace :grmc do
          post :webhook, to: "webhook#handle"
        end
      end
    end
  end

  get "/s3_utility/cdn_url_for_blob", to: "s3_utility#cdn_url_for_blob"
  get "/s3_utility/current_utc_time_string", to: "s3_utility#current_utc_time_string"
  get "/s3_utility/generate_multipart_signature", to: "s3_utility#generate_multipart_signature"

  constraints GumroadDomainConstraint do
    get "/media_embeds/frame", to: "media_embeds#frame", as: :media_embeds_frame
    get "/about", to: "home#about"
    get "/gumclaw", to: redirect("/about")
    %w[muse claude chatgpt cursor antigravity].each do |client|
      get "/#{client}", to: "mcp_connectors#show", defaults: { client: }, as: client
    end
    get "/mcp", to: "mcp_connectors#index", as: :mcp
    %w[muse claude chatgpt cursor antigravity].each do |client|
      get "/#{client}/v1/status" => "api/v2/mcp#status"
      get "/#{client}/v1/oauth2/authorize/:code(.:format)" => "oauth/authorizations#show"
      get "/#{client}/v1/oauth2/authorize(.:format)" => "oauth/authorizations#new"
      post "/#{client}/v1/oauth2/token(.:format)" => "oauth/tokens#create"
      post "/#{client}/v1/oauth2/register" => "api/v2/mcp#register"
      match "/#{client}/v1/mcp" => "api/v2/mcp#mcp", via: [:get, :post], defaults: { client: }
    end
    get "/.well-known/mcp.json" => "api/v2/mcp#mcp_discovery"
    get "/.well-known/openai-apps-challenge" => "api/v2/mcp#openai_apps_challenge"
    get "/.well-known/oauth-authorization-server" => "api/v2/mcp#oauth_metadata"
    get "/.well-known/oauth-protected-resource" => "api/v2/mcp#protected_resource_metadata"
    get "/.well-known/oauth-protected-resource/*resource_path" => "api/v2/mcp#protected_resource_metadata"
    get "/careers", to: redirect("/about")
    get "/careers/:slug", to: redirect("/about")
    get "/jobs", to: redirect("/about")
    get "/features.md", to: "home#features_md", format: false
    get "/features", to: "home#features"
    get "/pricing", to: "home#pricing"
    get "/terms", to: "home#terms"
    get "/prohibited", to: "home#prohibited"
    get "/privacy", to: "home#privacy"
    get "/dpa", to: "home#dpa"
    get "/taxes", to: redirect("/pricing", status: 301)
    get "/hackathon", to: "home#hackathon"
    get "/small-bets", to: "home#small_bets"
    get "/saas", to: "home#saas"
    get "/sell/3d", to: "home#sell_3d", as: :sell_3d
    get "/sell/ebooks", to: "home#sell_ebooks", as: :sell_ebooks
    get "/:competitor-alternative", to: "home#alternative", as: :alternative, constraints: { competitor: /lemon-squeezy|patreon/ }

    namespace :gumroad_blog, path: "blog" do
      root to: "posts#index"
      resources :posts, only: [:index, :show], param: :slug, path: "p"
    end

    namespace :help_center, path: "help" do
      root to: "articles#index"

      # Custom singular `path` name for backwards compatibility with old routes
      # for SEO.
      resources :articles, only: [:index, :show], param: :slug, path: "article"
      resources :categories, only: [:show], param: :slug, path: "category"
      resource :contact, only: [:create], controller: "contacts"
    end
    get "/help.md", to: "help_center/articles#index", as: :help_center_markdown, format: false, defaults: { format: "md" }

    get "/ifttt/v1/status" => "api/v2/users#ifttt_status"
    get "/ifttt/v1/oauth2/authorize/:code(.:format)" => "oauth/authorizations#show"
    get "/ifttt/v1/oauth2/authorize(.:format)" => "oauth/authorizations#new"
    post "/ifttt/v1/oauth2/token(.:format)" => "oauth/tokens#create"
    get "/ifttt/v1/user/info" => "api/v2/users#show", is_ifttt: true
    post "/ifttt/v1/triggers/sale" => "api/v2/users#ifttt_sale_trigger"

    get "/notion/oauth2/authorize(.:format)" => "oauth/notion/authorizations#new"
    post "/notion/oauth2/token(.:format)" => "oauth/tokens#create"
    post "/notion/unfurl" => "api/v2/notion_unfurl_urls#create"
    delete "/notion/unfurl" => "api/v2/notion_unfurl_urls#destroy"

    # /llms.txt — AI-assistant discoverability (https://llmstxt.org)
    get "/llms.:format" => "llms#index"

    # Redirect Devise's default auth paths to our custom routes.
    # Must be defined before devise_for so they match first, preventing Devise's
    # require_no_authentication filter from showing "You are already signed in." flash.
    get "/users/sign_in", to: redirect { |_p, req| "/login#{req.query_string.present? ? "?#{req.query_string}" : ""}" }
    get "/users/sign_up", to: redirect { |_p, req| "/signup#{req.query_string.present? ? "?#{req.query_string}" : ""}" }

    # users (logins/signups and other goodies)
    devise_for(:users,
               controllers: {
                 sessions: "logins",
                 registrations: "signup",
                 confirmations: "confirmations",
                 omniauth_callbacks: "user/omniauth_callbacks",
                 passwords: "user/passwords",
               },
               path_names: { password: "forgot_password" })

    devise_scope :user do
      # OmniAuth otherwise only invokes #failure via middleware. A real route
      # lets the YouTube deny-path (and its controller spec) hit the action.
      match "/users/auth/failure",
            to: "user/omniauth_callbacks#failure",
            via: [:get, :post]

      get "signup", to: "signup#new", as: :signup
      post "signup", to: "signup#create"
      post "save_to_library", to: "signup#save_to_library", as: :save_to_library
      post "add_purchase_to_library", to: "users#add_purchase_to_library", as: :add_purchase_to_library

      get "login", to: "logins#new"
      get "/oauth/login" => "logins#new"

      post "login", to: "logins#create"
      post "login/passkey/options", to: "logins/passkeys#options", as: :login_passkey_options
      post "login/passkey", to: "logins/passkeys#create", as: :login_passkey
      delete "logout", to: "logins#destroy"
      scope "/users" do
        get "/check_twitter_link", to: "users/oauth#check_twitter_link"
        get "/unsubscribe/:id", to: "users#email_unsubscribe", as: :user_unsubscribe
        post "/unsubscribe/:id", to: "users#email_unsubscribe"
        scope module: :users do
          get "subscribe_review_reminders", to: "review_reminders#subscribe", as: :user_subscribe_review_reminders
          get "unsubscribe_review_reminders", to: "review_reminders#unsubscribe", as: :user_unsubscribe_review_reminders
          # Token-carrying variants for links in review reminder emails; these work without a session.
          get "subscribe_review_reminders/:id", to: "review_reminders#subscribe_by_token", as: :user_subscribe_review_reminders_by_token
          get "unsubscribe_review_reminders/:id", to: "review_reminders#unsubscribe_by_token", as: :user_unsubscribe_review_reminders_by_token
          get "unsubscribe_feature_announcements/:token", to: "feature_announcements#confirm_unsubscribe", as: :user_unsubscribe_feature_announcements
          post "unsubscribe_feature_announcements/:token", to: "feature_announcements#unsubscribe"
        end
      end
    end

    post "/instagram/deauthorize", to: "instagram_callbacks#deauthorize", as: :instagram_deauthorize
    post "/tiktok/deauthorize", to: "tiktok_callbacks#deauthorize", as: :tiktok_deauthorize
    post "/instagram/data_deletion", to: "instagram_callbacks#data_deletion", as: :instagram_data_deletion
    get "/instagram/data_deletion/:confirmation_code", to: "instagram_callbacks#data_deletion_status", as: :instagram_data_deletion_status

    namespace :sellers do
      resource "switch", only: :create, controller: "switch"
      resources :brand_accounts, only: :create
    end

    resources :test_pings, only: [:create]

    # followers
    resources :followers, only: [:index, :destroy]

    # format: false — the Rack::Attack throttles for this endpoint match the
    # literal path, so a routable "/follow_from_embed_form.json" would slip
    # past every rate limit. Clients negotiate JSON via the Accept header.
    post "/follow_from_embed_form", to: "followers#from_embed_form", as: :follow_user_from_embed_form, format: false
    post "/follow", to: "followers#create", as: :follow_user
    get "/follow/:id/cancel", to: "followers#cancel", as: :cancel_follow
    get "/follow/:id/confirm", to: "followers#confirm", as: :confirm_follow

    namespace :affiliate_requests do
      resource :onboarding_form, only: [:update], controller: :onboarding_form do
        get :show, to: redirect("/affiliates/onboarding")
      end
    end
    resources :affiliate_requests, only: [:update] do
      member do
        get :approve
        get :ignore
      end
      collection do
        post :approve_all
      end
    end
    resources :affiliates, only: [:index, :new, :edit, :create, :update, :destroy] do
      member do
        get :subscribe_posts
        get :unsubscribe_posts
        get :statistics
      end
      collection do
        get :onboarding
        get :export
      end
    end

    resources :collaborators, only: [:index, :new, :create, :edit, :update, :destroy], path: "collaborators", controller: "collaborators/main"
    scope path: "collaborators", module: :collaborators, as: "collaborators" do
      resources :incomings, only: [:index, :destroy], controller: "incomings" do
        member do
          post :accept
          post :decline
        end
      end
    end


    get "/a/:affiliate_id", to: "affiliate_redirect#set_cookie_and_redirect", as: :affiliate_redirect
    get "/a/:affiliate_id/:unique_permalink", to: "affiliate_redirect#set_cookie_and_redirect", as: :affiliate_product
    post "/links/:id/send_sample_price_change_email", to: "links#send_sample_price_change_email", as: :sample_membership_price_change_email

    namespace :global_affiliates do
      resources :product_eligibility, only: [:show], param: :url, constraints: { url: /.*/ }
    end

    resources :tags, only: [:index]

    draw(:admin)

    # user account settings stuff
    resource :settings, only: [] do
      resources :applications, only: [] do
        resources :access_tokens, only: :create, controller: "oauth/access_tokens"
      end
      get :profiles, to: redirect("/settings")
      resource :connections, only: [] do
        member do
          post :unlink_twitter
          post :unlink_youtube
          post :unlink_instagram
          post :unlink_tiktok
        end
      end
    end
    namespace :settings do
      resource :main, only: %i[show update], path: "", controller: "main" do
        post :resend_confirmation_email
      end
      resource :password, only: %i[show update], controller: "password"
      resource :social_connections, only: :show, controller: "social_connections"
      resource :totp, only: %i[create destroy], controller: "totp" do
        post :confirm
        post :regenerate_recovery_codes
      end
      resources :passkeys, only: %i[create update destroy], controller: "passkeys" do
        collection do
          post :registration_options
        end
      end
      get "profile", as: :profile, to: redirect { |_params, request| "/profile?#{request.query_string}".chomp("?") }
      resource :third_party_analytics, only: %i[show update], controller: "third_party_analytics"
      resource :advanced, only: %i[show update], controller: "advanced"
      # Nested in the resource they belong to, but named at the namespace level so the helper reads
      # settings_rotate_ping_signing_secret_path rather than the resource's reversed member name.
      post "advanced/rotate_ping_signing_secret", to: "advanced#rotate_ping_signing_secret", as: :rotate_ping_signing_secret
      delete "advanced/disable_ping_signing", to: "advanced#disable_ping_signing", as: :disable_ping_signing

      resource :billing, only: %i[show update], controller: "billing"
      resources :authorized_applications, only: :index
      resource :payments, only: %i[show update] do
        get :remediation
        get :verify_stripe_remediation
        post :set_country
        post :opt_in_to_au_backtax_collection
        get :paypal_connect
        post :remove_credit_card
      end
      resources :beneficial_owners, only: %i[index create update destroy], defaults: { format: :json }
      # No destroy: removing the guardian while the requirement stands would only put the seller back
      # to unpayable with no way forward, and the guardian's own withdrawal is an erasure request
      # (GdprDataErasureService), not a settings action.
      resources :guardians, only: %i[create update], defaults: { format: :json }
      resource :stripe, controller: :stripe, only: [] do
        collection do
          post :disconnect
        end
      end
      resource :team, only: %i[show], controller: "team"
      namespace :team do
        # HTML accept URL. Nested format: nil under format: true requires :format on Rails 8.1.
        resources :invitations, only: [] do
          get :accept, on: :member
        end
        scope format: true, constraints: { format: :json } do
          resources :invitations, only: %i[create update destroy] do
            put :resend_invitation, on: :member
            put :restore, on: :member
          end
          resources :members, only: %i[index update destroy] do
            put :restore, on: :member
          end
        end
      end
      resource :dismiss_ai_product_generation_promo, only: [:create]
    end
    resource :profile, only: %i[show update], controller: "settings/profile" do
      resources :products, only: :show, controller: "settings/profile/products"
    end
    resources :profile_sections, only: [:create, :update, :destroy]

    namespace :checkout do
      resource :flash_sale, only: %i[new create] do
        post :preview
      end
      resources :discounts, only: %i[index create update destroy] do
        get :paged, on: :collection
        get :statistics, on: :member
      end
      resources :upsells, only: %i[index create update destroy] do
        get :paged, on: :collection
        get :cart_item, on: :collection
        get :affiliate_product, on: :collection
        get :statistics, on: :member

        collection do
          resource :order, only: %i[show update], module: :upsells, as: :upsells_order
        end

        scope module: :upsells do
          resource :pause, only: [:create, :destroy]
        end
      end
      namespace :upsells do
        resources :products, only: [:index, :show]
      end
      resource :form, only: %i[show update], controller: :form
    end

    resources :recommended_products, only: :index

    # purchases
    resources :purchases, only: [:update] do
      member do
        get :receipt
        get :confirm_receipt_email
        get :subscribe
        post :subscribe
        get :unsubscribe
        post :confirm
        post :change_can_contact
        post :resend_receipt
        put :refund
        put :revoke_access
        put :undo_revoke_access
      end

      get :export, on: :collection
      resources :pings, controller: "purchases/pings", only: [:create]
      resource :product, controller: "purchases/product", only: [:show]
      resources :variants, controller: "purchases/variants", param: :variant_id, only: [:update]
      resource :dispute_evidence, controller: "purchases/dispute_evidence", only: %i[show update] do
        get :success
      end
      resource :refund_request, controller: "purchases/refund_requests", only: %i[show create]
    end

    resources :orders, only: [:create] do
      member do
        post :confirm
        post :finalize
        post :confirm_error
      end
      collection do
        post :prepare
      end
    end

    # Two-Factor Authentication
    resource :two_factor_authentication, path: "two-factor", controller: "two_factor_authentication", only: [:show, :create] do
      get :verify
    end
    post "/two-factor/resend_authentication_token", to: "two_factor_authentication#resend_authentication_token", as: :resend_authentication_token
    post "/two-factor/switch_to_email", to: "two_factor_authentication#switch_to_email", as: :switch_to_email_two_factor
    post "/two-factor/switch_to_recovery", to: "two_factor_authentication#switch_to_recovery", as: :switch_to_recovery_two_factor
    post "/two-factor/switch_to_authenticator", to: "two_factor_authentication#switch_to_authenticator", as: :switch_to_authenticator_two_factor

    # library
    get "/library", to: "library#index", as: :library
    get "/library/purchase/:id", to: "library#index", as: :library_purchase
    get "/library/download_files", to: "library#download_files", as: :library_download_files
    get "/library/purchase/:purchase_id/update/:id", to: "posts#redirect_from_purchase_id", as: :redirect_from_purchase_id
    patch "/library/purchase/:id/archive", to: "library#archive", as: :library_archive
    patch "/library/purchase/:id/unarchive", to: "library#unarchive", as: :library_unarchive
    patch "/library/purchase/:id/delete", to: "library#delete", as: :library_delete
    post "/library/transfers", to: "library/transfers#create", as: :library_transfers
    delete "/library/transfers", to: "library/transfers#destroy"
    get "/library/transfers/:token", to: "library/transfers#show", as: :library_transfer
    post "/library/transfers/:token/accept", to: "library/transfers#accept", as: :accept_library_transfer
    get "/library/welcome", to: "library/welcomes#show", as: :library_welcome

    # customers
    get "/customers/sales", controller: "customers", action: "customers_paged", format: "json", as: :sales_paged
    get "/customers", controller: "customers", action: "index", format: "html", as: :customers
    get "/customers/paged", controller: "customers", action: "paged", format: "json"
    get "/customers/sale/:purchase_id", controller: "customers", action: "show", format: "html", as: :customer_sale
    get "/customers/:link_id", controller: "customers", action: "index", format: "html", as: :customers_link_id
    post "/customers/import", to: "customers#customers_import", as: :customers_import
    post "/customers/import_manually_entered_emails", to: "customers#customers_import_manually_entered_emails", as: :customers_import_manually_entered_emails
    get "/customers/charges/:purchase_id", to: "customers#customer_charges", as: :customer_charges
    get "/customers/customer_emails/:purchase_id", to: "customers#customer_emails", as: :customer_emails
    get "/customers/missed_posts/:purchase_id", to: "customers#missed_posts", as: :missed_posts
    get "/customers/product_purchases/:purchase_id", to: "customers#product_purchases", as: :product_purchases
    # imported customers
    get "/imported_customers", to: "imported_customers#index", as: :imported_customers
    delete "/imported_customers/:id", to: "imported_customers#destroy", as: :destroy_imported_customer
    get "/imported_customers/unsubscribe/:id", to: "imported_customers#unsubscribe", as: :unsubscribe_imported_customer

    # dropbox files
    get "/dropbox_files", to: "dropbox_files#index", as: "dropbox_files"
    post "/dropbox_files/create", to: "dropbox_files#create", as: "create_dropbox_file"
    post "/dropbox_files/cancel_upload/:id", to: "dropbox_files#cancel_upload", as: "cancel_dropbox_file_upload"

    get "/purchases" => redirect("/library")
    get "/purchases/search", to: "purchases#search"

    resource :checkout, only: [:show, :update], controller: :checkout

    namespace :checkout do
      resources :returns, only: [:show] do
        post :cancel, on: :member
        get :voucher, on: :member
      end
    end

    resources :licenses, only: [:update]

    post "/preorders/:id/charge_preorder", to: "purchases#charge_preorder", as: "charge_preorder"

    # users
    get "/users/current_user_data", to: "users#current_user_data", as: :current_user_data

    post "/users/deactivate", to: "users#deactivate", as: :deactivate_account

    # Used in Webflow site to change Login button to Dashboard button for signed in users
    get "/users/session_info", to: "users#session_info", as: :user_session_info

    post "/customer_surcharge/", to: "customer_surcharge#calculate_all", as: :customer_surcharges

    # links
    get "/l/product-name/offer-code" => redirect("/guide/basics/reach-your-audience#offers")

    get "/oauth_completions/stripe", to: "oauth_completions#stripe"

    resource :offer_codes, only: [] do
      get :compute_discount
      get :selection_discounts
    end

    resources :bundles, only: [:show] do
      collection do
        get :create_from_email
      end
    end

    resources :bundles, only: [] do
      scope module: :bundles do
        resource :product, only: [:edit, :update], controller: "product" do
          # Their own requests: the product form is the bundle save, and the bundle's own files are
          # not part of it. See Bundles::ProductController#add_file and #remove_file.
          post :add_file
          post :remove_file
        end
        resource :content, only: [:edit, :update], controller: "content" do
          post :update_purchases_content
          post :remove_text
        end
        resource :receipt, only: [:edit, :update], controller: "receipt"
        resource :share, only: [:edit, :update], controller: "share"
      end

      # Backward compatibility redirects for old bundle edit URLs
      member do
        get :edit, to: redirect("/bundles/%{id}/product/edit")
        get "edit/content", to: redirect("/bundles/%{id}/content/edit")
        get "edit/share", to: redirect("/bundles/%{id}/share/edit")
      end
    end

    resources :links, except: [:edit, :show, :update, :new] do
      resources :asset_previews, only: [:create, :destroy]
      resource :publish_schedule, only: [:create, :destroy], controller: "products/publish_schedules"

      resources :thumbnails, only: [:create, :destroy]
      resources :variants, only: [:index], controller: "products/variants" do
        resource :lulu_edition, only: [:show, :update, :destroy], controller: "products/lulu_editions"
      end
      resource :mobile_tracking, only: [:show], path: "in_app", controller: "products/mobile_tracking"
      member do
        post :update
        post :publish
        post :unpublish
        post :increment_views
        get :increment_views
        post :track_user_action
        put :sections, action: :update_sections
        # One explicit action for the whole file set; the editor's save cannot do it,
        # because it submits only the files embedded in the version being edited.
        post :disable_downloads_for_all_files
        post :stamp_all_pdfs
      end
    end

    resources :product_duplicates, only: [:create, :show], format: :json
    put "/product_reviews/set", to: "product_reviews#set", format: :json
    resources :product_reviews, only: [:index, :show]
    resources :product_review_responses, only: [:update, :destroy], format: :json
    resources :product_review_videos, only: [] do
      scope module: :product_review_videos do
        resource :stream, only: [:show]
        resources :streaming_urls, only: [:index]
      end
    end
    namespace :product_review_videos do
      resource :upload_context, only: [:show]
    end

    resources :calls, only: [:update]

    resources :purchase_custom_fields, only: [:create]
    resources :commissions, only: [:update] do
      member do
        post :complete
      end
    end

    namespace :user do
      resource :invalidate_active_sessions, only: :update
    end

    namespace :products do
      resources :affiliated, only: %i[index destroy]
      resources :collabs, only: [:index]
      resources :archived, only: %i[index create destroy]
      resource :pdf_stamping, only: :create, controller: :pdf_stamping
    end

    resources :products, only: [:new], controller: "links" do
      scope module: :products, format: true, constraints: { format: :json } do
        resources :other_refund_policies, only: :index
        resources :remaining_call_availabilities, only: :index
        resources :available_offer_codes, only: :index
        resources :marketing_actions, only: %i[index show create] do
          member do
            post :approve
            post :execute
            post :cancel
          end
        end
        resource :marketing_abandoned_cart, only: %i[show update], controller: "marketing_abandoned_carts"
        resource :waitlist_email, only: :create
        resources :builds, only: [:index, :create] do
          member { post :promote }
        end
      end
    end

    get "/products/:id/edit", to: "links#edit", as: :edit_link
    get "/products/:id/edit/*other", to: "links#edit"
    get "/products/:id/card", to: "links#card", as: :product_card
    post "/products/:id/price_check", to: "links#price_check", as: :price_check_product, defaults: { format: :json }
    get "/products/search", to: "links#search"

    namespace :integrations do
      resources :circle, only: [], format: :json do
        collection do
          get :communities, as: :communities
          get :space_groups, as: :space_groups
          get :communities_and_space_groups, as: :communities_and_space_groups
        end
      end

      resources :discord, only: [], format: :json do
        collection do
          get :oauth_redirect
          get :server_info
          post :join_server
          post :leave_server
        end
      end

      resources :zoom, only: [] do
        collection do
          get :account_info
          get :oauth_redirect
        end
      end

      resources :google_calendar, only: [] do
        collection do
          get :account_info
          get :calendar_list
          get :oauth_redirect
        end
      end
    end

    get "/links/:id/edit" => redirect("/products/%{id}/edit")

    post "/products/:id/release_preorder", to: "links#release_preorder", as: :release_preorder


    # One-time links from a partner application to import a creator's products.
    get "/partner_migration" => "partner_migrations#show", as: :partner_migration
    post "/partner_migration" => "partner_migrations#create"
    post "/partner_migration/switch_account" => "partner_migrations#switch_account", as: :switch_partner_migration_account
    post "/partner_migration/create_account" => "partner_migrations#create_account", as: :create_partner_migration_account
    post "/partner_migration/resend_setup" => "partner_migrations#resend_setup", as: :resend_partner_migration_account_setup
    get "/partner_migration/setup" => "partner_migrations#setup", as: :partner_migration_account_setup
    post "/partner_migration/setup" => "partner_migrations#complete_setup"

    # A seller's own import from Lemon Squeezy. It ends on the partner migration confirmation page.
    get "/imports/lemon-squeezy" => "lemon_squeezy_imports#new", as: :lemon_squeezy_import
    post "/imports/lemon-squeezy" => "lemon_squeezy_imports#create"
    get "/imports/itch-io" => "itch_io_imports#new", as: :itch_io_import
    post "/imports/itch-io" => "itch_io_imports#create"
    get "/imports/itch-io/projects" => "itch_io_imports#projects", as: :itch_io_import_projects
    post "/imports/itch-io/projects" => "itch_io_imports#update_projects"

    get "/dashboard" => "dashboard#index", as: :dashboard
    get "/dashboard/customers_count" => "dashboard#customers_count", as: :dashboard_customers_count
    get "/dashboard/total_revenue" => "dashboard#total_revenue", as: :dashboard_total_revenue
    get "/dashboard/active_members_count" => "dashboard#active_members_count", as: :dashboard_active_members_count
    get "/dashboard/monthly_recurring_revenue" => "dashboard#monthly_recurring_revenue", as: :dashboard_monthly_recurring_revenue
    get "/dashboard/download_tax_form" => "dashboard#download_tax_form", as: :dashboard_download_tax_form
    post "/dashboard/dismiss_getting_started_checklist" => "dashboard#dismiss_getting_started_checklist", as: :dashboard_dismiss_getting_started_checklist

    get "/products", to: "links#index", as: :products

    get "/l/:id", to: "links#show", defaults: { format: "html" }, as: :short_link
    # Iframe content endpoint for products with custom_html. The two-segment
    # path can't collide with the single-segment offer-code route below, so a
    # seller's "landing" offer code keeps working.
    get "/l/:id/landing/embed", to: "links#landing_iframe_content", as: :short_link_landing
    get "/l/:id/landing/version", to: "links#landing_version", as: :short_link_landing_version
    get "/l/:id/:code", to: "links#show", defaults: { format: "html" }, as: :short_link_offer_code
    get "/cart_items_count", to: "links#cart_items_count"

    get "/products/:id" => redirect("/l/%{id}")
    get "/product/:id" => redirect("/l/%{id}")
    get "/products/:id/:code" => redirect("/l/%{id}/%{code}")
    get "/product/:id/:code" => redirect("/l/%{id}/%{code}")

    # events
    post "/events/track_user_action", to: "events#create"

    # product files utility
    get "/product_files_utility/external_link_title", to: "product_files_utility#external_link_title", as: :external_link_title
    get "/product_files_utility/product_files/:product_id", to: "product_files_utility#download_product_files", as: :download_product_files
    get "/product_files_utility/product_files/:product_id/read/:product_file_id", to: "product_files_utility#read_product_file", as: :read_product_file
    get "/product_files_utility/folder_archive/:folder_id", to: "product_files_utility#download_folder_archive", as: :download_folder_archive

    # The Agent tab is gone; kept for bookmarks and the mobile app's tombstone notice.
    get "/agent", to: redirect("/mcp", status: 301)

    # analytics
    get "/analytics" => redirect("/dashboard/sales")
    get "/dashboard/sales", to: "analytics#index", as: :sales_dashboard
    get "/dashboard/churn", to: "churn#show", as: :churn_dashboard
    get "/analytics/data/by_date", to: "analytics#data_by_date", as: "analytics_data_by_date"
    get "/analytics/data/by_state", to: "analytics#data_by_state", as: "analytics_data_by_state"
    get "/analytics/data/by_referral", to: "analytics#data_by_referral", as: "analytics_data_by_referral"
    get "/analytics/data/by_file", to: "analytics#data_by_file", as: "analytics_data_by_file"
    get "/analytics/data/by_checkout", to: "analytics#data_by_checkout", as: "analytics_data_by_checkout"
    get "/analytics/data/by_customer", to: "analytics#data_by_customer", as: "analytics_data_by_customer"
    post "/analytics/data/by_checkout", to: "analytics#data_by_checkout", constraints: { format: "csv" }, as: nil

    # audience
    get "/audience" => redirect("/dashboard/audience")
    get "/dashboard/audience", to: "audience#index", as: :audience_dashboard
    post "/audience/export", to: "audience#export", as: :audience_export
    get "/dashboard/consumption" => redirect("/dashboard/audience")

    # invoices
    purchases_invoice_routes

    # preorder
    post "/purchases/:id/cancel_preorder_by_seller", to: "purchases#cancel_preorder_by_seller", as: :cancel_preorder_by_seller

    # subscriptions
    get "/subscriptions/cancel_subscription/:id", to: redirect(path: "/subscriptions/%{id}/manage")
    get "/subscriptions/:id/cancel_subscription", to: redirect(path: "/subscriptions/%{id}/manage")
    get "/subscriptions/:id/edit_card", to: redirect(path: "/subscriptions/%{id}/manage")
    resources :subscriptions, only: [] do
      member do
        get :manage
        post :unsubscribe_by_user
        post :accept_cancellation_offer
        post :unsubscribe_by_seller
        put :update, to: "purchases#update_subscription"
      end
      scope module: "subscriptions" do
        resource :magic_link, only: %i[new create]
      end
    end

    # posts
    post "/posts/:id/increment_post_views", to: "posts#increment_post_views", as: :increment_post_views
    post "/posts/:id/send_for_purchase/:purchase_id", to: "posts#send_for_purchase", as: :send_for_purchase

    # communities
    resources :communities, only: %i[index] do
      scope module: "communities" do
        resources :chat_messages, only: [:create, :update, :destroy]
        resource :last_read_chat_message, only: [:create]
        resource :notification_settings, only: [:update]
      end
    end
    get "/communities/:seller_id/:community_id", to: "communities#show", as: :community

    # emails
    resources :emails, only: [:index, :new, :create, :edit, :update, :destroy] do
      collection do
        get :published
        get :scheduled
        get :drafts
      end
    end
    get "/posts", to: redirect("/emails")

    # custom pages (design draft for the first-class Pages feature)
    resources :pages, only: [:index, :new, :create, :edit, :update, :destroy], param: :slug do
      # Same-origin render of a custom HTML page for the editor's preview pane.
      # The public page can't be framed from the dashboard (its embed sends
      # X-Frame-Options: SAMEORIGIN and the dashboard is a different origin).
      get :preview, on: :member
      # Catalogue slices for the preview pane's products bridge — the public
      # /landing/products endpoint isn't routed on the dashboard host.
      get :products, on: :member
    end

    # workflows
    resources :workflows, only: [:index, :new, :create, :edit, :update, :destroy] do
      scope module: "workflows" do
        resources :emails, only: [:index] do
          patch :update, on: :collection
        end
      end
    end

    # utm links
    get "/utm_links" => redirect("/dashboard/utm_links")
    scope as: :dashboard, path: "dashboard" do
      resources :utm_links, only: [:index, :new, :create, :edit, :update, :destroy]
    end

    # piracy reports
    get "/dashboard/piracy_reports", to: "piracy_reports#index"
    get "/dashboard/piracy_reports/new", to: "piracy_reports#new", as: :new_piracy_report
    post "/dashboard/piracy_reports", to: "piracy_reports#create", as: :piracy_reports
    get "/dashboard/piracy_reports/:id", to: "piracy_reports#show", as: :piracy_report
    post "/dashboard/piracy_reports/:id/sign", to: "piracy_reports#sign", as: :sign_piracy_report
    post "/dashboard/piracy_reports/:id/cancel", to: "piracy_reports#cancel", as: :cancel_piracy_report

    # shipments
    post "/shipments/:purchase_id/mark_as_shipped", to: "shipments#mark_as_shipped", as: :mark_as_shipped

    # balances
    get "/payouts", to: "balance#index", as: :balance
    resources :instant_payouts, only: [:create]
    resources :early_payouts, only: [:create]
    namespace :payouts do
      resources :exportables, only: [:index]
      resources :exports, only: [:create]
    end

    # tax center
    get "/payouts/taxes", to: "tax_center#index", as: :tax_center
    get "/payouts/taxes/:year/:form_type/download", to: "tax_center#download", as: :download_tax_form
    post "/payouts/taxes/:year/transaction_report", to: "tax_center#request_transaction_report", as: :tax_form_transaction_report

    # wishlists
    namespace :wishlists do
      resources :following, only: [:index]
    end
    resources :wishlists, only: [:index, :create, :update, :destroy] do
      resources :products, only: [:create], controller: "wishlists/products"
      resource :followers, only: [:create, :destroy], controller: "wishlists/followers" do
        get :unsubscribe
      end
    end

    resources :reviews, only: [:index]


    # url redirects
    get "/r/:id/expired", to: "url_redirects#expired", as: :url_redirect_expired_page
    get "/r/:id/rental_expired", to: "url_redirects#rental_expired_page", as: :url_redirect_rental_expired_page
    get "/r/:id/membership_inactive", to: "url_redirects#membership_inactive_page", as: :url_redirect_membership_inactive_page
    get "/r/:id/check_purchaser", to: "url_redirects#check_purchaser", as: :url_redirect_check_purchaser
    get "/r/:id/:product_file_id/stream.smil", to: "url_redirects#smil", as: :url_redirect_smil_for_product_file
    get "/r/:id/:product_file_id/index.m3u8", to: "url_redirects#hls_playlist", as: :hls_playlist_for_product_file
    get "/r/:id/:product_file_id/cast_source", to: "url_redirects#cast_source", as: :url_redirect_cast_source
    get "/r/:id", to: "url_redirects#show", as: :url_redirect
    get "/r/:id/product_files", to: "url_redirects#download_product_files", as: :url_redirect_download_product_files
    get "/zip/:id", to: "url_redirects#download_archive", as: :url_redirect_download_archive
    get "/r/:id/:product_file_id/:subtitle_file_id", to: "url_redirects#download_subtitle_file", as: :url_redirect_download_subtitle_file
    get "/r/:id/:product_file_id/:subtitle_file_id/captions.vtt", to: "url_redirects#subtitle_file_vtt", as: :url_redirect_subtitle_file_vtt
    get "/s/:id", to: "url_redirects#stream", as: :url_redirect_stream_page
    get "/s/:id/:product_file_id", to: "url_redirects#stream", as: :url_redirect_stream_page_for_product_file
    get "/media_urls/:id", to: "url_redirects#media_urls", as: :url_redirect_media_urls
    get "/cast/:token/:product_file_id/index.m3u8", to: "video_cast_playlists#show", as: :video_cast_playlist

    get "/read", to: "library#index"
    get "/read/:id", to: "url_redirects#read", as: :url_redirect_read
    get "/read/:id/:product_file_id", to: "url_redirects#read", as: :url_redirect_read_for_product_file

    get "/d/:id", to: "url_redirects#download_page", as: :url_redirect_download_page
    get "/confirm", to: "url_redirects#confirm_page", as: :confirm_page
    post "/confirm-redirect", to: "url_redirects#confirm"
    post "/r/:id/send_to_kindle", to: "url_redirects#send_to_kindle", as: :send_to_kindle
    post "/r/:id/change_purchaser", to: "url_redirects#change_purchaser", as: :url_redirect_change_purchaser
    post "/r/:id/save_last_content_page", to: "url_redirects#save_last_content_page", as: :url_redirect_save_last_content_page
    get "/d/:id/play", to: "url_redirects#play", as: :url_redirect_play
    post "/d/:id/play/:grant/save", to: "product_build_player_files#save", as: :product_build_player_save
    post "/d/:id/play/:grant/heartbeat", to: "product_build_player_files#heartbeat", as: :product_build_player_heartbeat
    get "/d/:id/play/:grant(/*path)", to: "product_build_player_files#show", as: :product_build_player_file, format: false
    # A product's demo build, public for X player cards. Only on the app domain: the card must
    # never point at a seller's subdomain or custom domain.
    get "/demo/:id", to: "product_build_demos#show", as: :product_build_demo
    get "/demo/:id/product", to: "product_build_demos#product", as: :product_build_demo_product
    get "/demo/:id/:grant(/*path)", to: "product_build_demo_files#show", as: :product_build_demo_file, format: false

    get "crossdomain", to: "public#crossdomain"

    get "/api", to: "public#api"
    get "/api/:resource.md", to: "public#api_resource", resource: /[a-z-]+/, format: false

    # old API route
    namespace "api" do
      api_routes
    end

    scope "api" do
      get "/", to: "public#api"
    end

    # React Router routes
    scope module: :api, defaults: { format: :json } do
      namespace :internal do
        resource :omnibar_search, only: [:show]
        resource :media_embed, only: [:show]
        post "/customers/:purchase_id/single_customer_email", to: "customers/single_customer_emails#create", as: :single_customer_email

        resources :installments, only: [] do
          member do
            resource :audience_count, only: [:show], controller: "installments/audience_counts", as: :installment_audience_count
            resource :clicked_urls, only: [:show], controller: "installments/clicked_urls", as: :installment_clicked_urls
            resource :preview_email, only: [:create], controller: "installments/preview_emails", as: :installment_preview_email
            resource :non_opener_resend, only: [:show, :create], controller: "installments/non_opener_resends", as: :installment_non_opener_resend
            resource :remaining_send, only: [:create], controller: "installments/remaining_sends", as: :installment_remaining_send
          end
          collection do
            resource :recipient_count, only: [:show], controller: "installments/recipient_counts", as: :installment_recipient_count
          end
        end
        # No product CRUD: this only namespaces the product-scoped endpoints below.
        resources :products, only: [] do
          resources :product_posts, only: [:index]
          resources :existing_product_files, only: [:index]
          resource :receipt_preview, only: [:show]
        end
        resources :product_public_files, only: [:create]

        resources :product_review_videos, only: [] do
          scope module: :product_review_videos do
            resources :approvals, only: [:create]
            resources :rejections, only: [:create]
          end
        end

        resources :ai_product_details_generations, only: [:create]
        resource :relaunch, only: [:create]
      end
    end

    post "/working-webhook", to: "public#working_webhook"

    get "/ping", to: "public#ping", as: "ping"
    get "/webhooks", to: redirect("/ping")
    get "/widgets", to: "public#widgets", as: "widgets"
    get "/overlay" => redirect("/widgets")
    get "/embed" => redirect("/widgets")
    get "/modal" => redirect("/widgets")
    get "/button" => redirect("/widgets")
    get "/charge", to: "public#charge", as: "charge"
    get "/license-key-lookup", to: "public#license_key_lookup"
    get "/charge_data", to: "public#charge_data", as: :charge_data
    get "/license_key_lookup_data", to: "public#license_key_lookup_data", as: :license_key_lookup_data
    get "/paypal_charge_data", to: "public#paypal_charge_data", as: :paypal_charge_data
    get "/CHARGE" => redirect("/charge")

    get "/install-cli.sh", to: redirect("https://raw.githubusercontent.com/antiwork/gumroad-cli/refs/heads/main/script/install.sh")
    get "/docs/cli/pages", to: redirect("/api#custom-html")

    # discover
    get "/blackfriday", to: redirect("/discover?offer_code=BLACKFRIDAY2025"), as: :blackfriday
    get "/discover", to: "discover#index"
    get "/discover/categories",          to: "discover#categories"

    root to: "public#home"

    resources :consumption_analytics, only: [:create], format: :json
    resources :media_locations, only: [:create], format: :json

    # webhook providers
    post "/stripe-webhook", to: "foreign_webhooks#stripe"
    post "/stripe-connect-webhook", to: "foreign_webhooks#stripe_connect"
    post "/paypal-webhook", to: "foreign_webhooks#paypal"
    post "/sendgrid-webhook", to: "foreign_webhooks#sendgrid"
    post "/sns-mediaconvert-webhook", to: "foreign_webhooks#mediaconvert"
    post "/sns-aws-config-webhook", to: "foreign_webhooks#sns_aws_config"
    post "/grmc-webhook", to: "foreign_webhooks#grmc"
    post "/resend-webhook", to: "foreign_webhooks#resend"
    post "/github-secret-scanning-webhook", to: "foreign_webhooks#github_secret_scanning"
    post "/lulu-webhook", to: "foreign_webhooks#lulu"

    # secure redirect
    get "/secure_url_redirect", to: "secure_redirect#new", as: :secure_url_redirect
    post "/secure_url_redirect", to: "secure_redirect#create"

    # Root-domain profile routes. Subdomain and custom-domain equivalents live in UserCustomDomainConstraint below.
    get "/:username/edit", to: "users#edit", as: nil
    # Default the format to html (like /l/:id) so the custom-HTML wrapper renders
    # for Accept: */* crawlers/unfurlers too, not just browsers sending text/html.
    # An explicit .json still serves the public profile API.
    get "/:username", to: "users#show", as: "user", defaults: { format: "html" }
    # Iframe content endpoint for profiles with custom_html. Subdomain and
    # custom-domain equivalents live in UserCustomDomainConstraint below.
    get "/:username/landing/embed", to: "users#landing_iframe_content", as: :user_landing
    get "/:username/landing/version", to: "users#landing_version", as: :user_landing_version
    # Catalogue slices for the gumroad:products bridge. format: false — the
    # Rack::Attack throttle for this endpoint matches the path by regexp, and
    # keeping the path shape fixed keeps that match honest.
    get "/:username/landing/products", to: "users#landing_products", as: :user_landing_products, format: false
    get "/:username/follow", to: "followers#new", as: "follow_user_page"
    get "/:username/p/:slug", to: "posts#show", as: :view_post
    get "/:username/posts", to: redirect("/%{username}")
    get "/:username/subscribe_preview", to: "users#subscribe_preview", as: :user_subscribe_preview
    get "/:username/updates", to: redirect("/%{username}/posts")
    get "/:username/affiliates", to: "affiliate_requests#new", as: :new_affiliate_request

    # braintree
    get "/braintree/client_token", to: "braintree#client_token"
    post "/braintree/generate_transient_customer_token", to: "braintree#generate_transient_customer_token", as: :generate_braintree_transient_customer_token

    resource :paypal, controller: :paypal, only: [] do
      collection do
        get :connect
        post :disconnect
        post :billing_agreement_token
        post :billing_agreement
        post :one_time_order
      end
    end

    namespace :stripe do
      resources :setup_intents, only: :create
    end

    namespace :custom_domain do
      resources :verifications, only: :create, path: "verify"
    end

    # test endpoints used by pingdom and alike
    get "/_/test/outgoing_traffic", to: "test#outgoing_traffic"

    get "/(*path)", to: "application#e404_page" unless Rails.env.development?
  end

  # The following constraints will only catch non-gumroad domains as any domain owned by gumroad will be caught by the GumroadDomainConstraint
  constraints ProductCustomDomainConstraint do
    get "/.well-known/acme-challenge/:token", to: "acme_challenges#show"
    product_tracking_routes(named_routes: false)

    put "/product_reviews/set", to: "product_reviews#set", format: :json
    resources :product_reviews, only: [:index, :show]
    resources :product_review_responses, only: [:update, :destroy], format: :json
    resources :product_review_videos, only: [] do
      scope module: :product_review_videos do
        resource :stream, only: [:show]
        resources :streaming_urls, only: [:index]
      end
    end
    namespace :product_review_videos do
      resource :upload_context, only: [:show]
    end

    # The native "Notify me" form on a waitlist product page posts here. A product-owned domain
    # is not matched by UserCustomDomainConstraint (that block holds the account-level /follow, and
    # these domains carry no user), so without this route the form's POST 404s on the product's own
    # host while the same page works on the gumroad.com one.
    # format: false keeps the path from picking up a suffix that would slip past the Rack::Attack throttles.
    post "/follow", to: "followers#create", format: false

    # The waitlist bridge on a product's custom HTML page posts here on the product's own host.
    # format: false keeps the path from picking up a suffix that would slip past the Rack::Attack throttles.
    post "/follow_from_embed_form", to: "followers#from_embed_form", format: false

    get "/", to: "links#show", defaults: { format: "html" }
    get "/l/:id", to: "links#show", defaults: { format: "html" }
    get "/l/:id/landing/embed", to: "links#landing_iframe_content"
    get "/l/:id/landing/version", to: "links#landing_version"
    get "/l/:id/:code", to: "links#show", defaults: { format: "html" }
    get "/:code", to: "links#show", defaults: { format: "html" }
  end

  constraints UserCustomDomainConstraint do
    get "/.well-known/acme-challenge/:token", to: "acme_challenges#show", as: :acme_challenge
    product_info_and_purchase_routes(named_routes: false)
    devise_scope :user do
      post "save_to_library", to: "signup#save_to_library"
      post "add_purchase_to_library", to: "users#add_purchase_to_library"
    end
    post "/posts/:id/increment_post_views", to: "posts#increment_post_views"
    get "/p/:slug", to: "posts#show", as: :custom_domain_view_post
    get "/posts", to: redirect("/")
    get "/posts/:post_id/comments", to: "comments#index", as: :custom_domain_post_comments
    post "/posts/:post_id/comments", to: "comments#create", as: :custom_domain_create_post_comment
    put "/posts/:post_id/comments/:id", to: "comments#update", as: :custom_domain_update_post_comment
    delete "/posts/:post_id/comments/:id", to: "comments#destroy", as: :custom_domain_delete_post_comment
    get "/affiliates", to: "affiliate_requests#new", as: :custom_domain_new_affiliate_request
    post "/affiliate_requests", to: "affiliate_requests#create", as: :custom_domain_create_affiliate_request
    get "/updates", to: redirect("/posts")
    get "/l/:id", to: "links#show", defaults: { format: "html" }
    get "/l/:id/landing/embed", to: "links#landing_iframe_content"
    get "/l/:id/landing/version", to: "links#landing_version"
    get "/l/:id/:code", to: "links#show", defaults: { format: "html" }
    get "/subscribe", to: "users#subscribe", as: :custom_domain_subscribe
    get "/follow", to: redirect("/subscribe")
    get "/coffee", to: "users#coffee", as: :custom_domain_coffee
    get "/edit", to: "users#edit", as: nil

    # url redirects
    get "/r/:id/expired", to: "url_redirects#expired", as: :custom_domain_url_redirect_expired_page
    get "/r/:id/rental_expired", to: "url_redirects#rental_expired_page", as: :custom_domain_url_redirect_rental_expired_page
    get "/r/:id/membership_inactive", to: "url_redirects#membership_inactive_page", as: :custom_domain_url_redirect_membership_inactive_page
    get "/r/:id/check_purchaser", to: "url_redirects#check_purchaser", as: :custom_domain_url_redirect_check_purchaser
    get "/r/:id/:product_file_id/stream.smil", to: "url_redirects#smil", as: :custom_domain_url_redirect_smil_for_product_file
    get "/r/:id/:product_file_id/index.m3u8", to: "url_redirects#hls_playlist", as: :custom_domain_hls_playlist_for_product_file
    get "/r/:id/:product_file_id/cast_source", to: "url_redirects#cast_source", as: :custom_domain_url_redirect_cast_source
    get "/r/:id", to: "url_redirects#show", as: :custom_domain_url_redirect
    get "/r/:id/product_files", to: "url_redirects#download_product_files", as: :custom_domain_url_redirect_download_product_files
    get "/zip/:id", to: "url_redirects#download_archive", as: :custom_domain_url_redirect_download_archive
    get "/r/:id/:product_file_id/:subtitle_file_id", to: "url_redirects#download_subtitle_file", as: :custom_domain_url_redirect_download_subtitle_file
    get "/r/:id/:product_file_id/:subtitle_file_id/captions.vtt", to: "url_redirects#subtitle_file_vtt", as: :custom_domain_url_redirect_subtitle_file_vtt
    get "/s/:id", to: "url_redirects#stream", as: :custom_domain_url_redirect_stream_page
    get "/s/:id/:product_file_id", to: "url_redirects#stream", as: :custom_domain_url_redirect_stream_page_for_product_file

    get "/read", to: "library#index"
    get "/read/:id", to: "url_redirects#read", as: :custom_domain_url_redirect_read
    get "/read/:id/:product_file_id", to: "url_redirects#read", as: :custom_domain_url_redirect_read_for_product_file

    get "/d/:id", to: "url_redirects#download_page", as: :custom_domain_download_page
    get "/confirm", to: "url_redirects#confirm_page", as: :custom_domain_confirm_page
    post "/confirm-redirect", to: "url_redirects#confirm"
    post "/r/:id/send_to_kindle", to: "url_redirects#send_to_kindle", as: :custom_domain_send_to_kindle
    post "/r/:id/change_purchaser", to: "url_redirects#change_purchaser", as: :custom_domain_url_redirect_change_purchaser
    post "/r/:id/save_last_content_page", to: "url_redirects#save_last_content_page", as: :custom_domain_url_redirect_save_last_content_page
    get "/d/:id/play", to: "url_redirects#play", as: :custom_domain_url_redirect_play
    post "/d/:id/play/:grant/save", to: "product_build_player_files#save", as: :custom_domain_product_build_player_save
    post "/d/:id/play/:grant/heartbeat", to: "product_build_player_files#heartbeat", as: :custom_domain_product_build_player_heartbeat
    get "/d/:id/play/:grant(/*path)", to: "product_build_player_files#show", as: :custom_domain_product_build_player_file, format: false

    get "/library", to: "library#index"
    get "/library/download_files", to: "library#download_files"
    patch "/library/purchase/:id/archive", to: "library#archive"
    patch "/library/purchase/:id/unarchive", to: "library#unarchive"

    resources :products, only: [] do
      scope module: :products, format: true, constraints: { format: :json } do
        resources :remaining_call_availabilities
      end
    end

    namespace :integrations do
      resources :discord, only: [], format: :json do
        collection do
          get :oauth_redirect
          post :join_server
          post :leave_server
        end
      end
    end

    resource :follow, controller: "followers", only: :create do
      member do
        get "/:id/cancel", to: "followers#cancel"
        get "/:id/confirm", to: "followers#confirm"
      end
    end
    # The gumroad:follow bridge on custom HTML pages fetches this relative to
    # the wrapper page, which is served on the seller's subdomain or custom
    # domain — hosts this block routes, not GumroadDomainConstraint (where the
    # canonical route lives). Rack::Attack throttles match on the request path,
    # so the /follow_from_embed_form limits apply here identically. format:
    # false for the same reason as the canonical route: a ".json" suffix would
    # change the path and slip past those throttles.
    post "/follow_from_embed_form", to: "followers#from_embed_form", format: false

    resources :consumption_analytics, only: [:create], format: :json
    resources :media_locations, only: [:create], format: :json

    resources :purchases, only: [:update] do
      member do
        post :resend_receipt
      end
    end

    resources :wishlists, only: [:index, :create, :show, :update] do
      resources :products, only: [:create, :destroy, :index], controller: "wishlists/products"
      resource :followers, only: [:create, :destroy], controller: "wishlists/followers"
    end

    put "/product_reviews/set", to: "product_reviews#set", format: :json
    resources :product_reviews, only: [:index, :show]
    resources :product_review_responses, only: [:update, :destroy], format: :json
    resources :product_review_videos, only: [] do
      scope module: :product_review_videos do
        resource :stream, only: [:show]
        resources :streaming_urls, only: [:index]
      end
    end
    namespace :product_review_videos do
      resource :upload_context, only: [:show]
    end

    get "/landing/embed", to: "users#landing_iframe_content"
    get "/landing/version", to: "users#landing_version"
    # A seller subdomain shares the root domain's cart cookie, so the storefront reads the count with
    # its own request from this route. Custom domains keep using the root-domain route, where the
    # count is unreadable and is simply not shown.
    get "/cart_items_count", to: "links#cart_items_count", as: :storefront_cart_items_count
    # The gumroad:products bridge fetches this relative to the wrapper page,
    # which is served on the seller's subdomain or custom domain — hosts this
    # block routes. The Rack::Attack throttle matches the path by regexp, so
    # the same limits apply here and on the root-domain route above.
    get "/landing/products", to: "users#landing_products", format: false
    # First-class Pages: a seller's slugged pages serve at the root of their
    # subdomain / custom domain. These come last in this block so every real
    # route above wins; Page::RESERVED_SLUGS additionally blocks creating a
    # page whose slug would shadow any of them. The slug constraint mirrors the
    # model's format validation (and keeps dotted paths like favicon.ico out).
    page_slug = /[a-z0-9]+(?:-[a-z0-9]+)*/
    get "/:slug/landing/embed", to: "user_pages#landing_iframe_content", constraints: { slug: page_slug }, as: :user_page_landing
    get "/:slug/landing/version", to: "user_pages#landing_version", constraints: { slug: page_slug }, as: :user_page_landing_version
    get "/:slug", to: "user_pages#show", constraints: { slug: page_slug }, as: :user_page
    get "/", to: "users#show", defaults: { format: "html" }
  end

  put "/product_reviews/set", to: "product_reviews#set", format: :json

  resources :product_reviews, only: [:index, :show]
  resources :product_review_responses, only: [:update, :destroy], format: :json
  resources :product_review_videos, only: [] do
    scope module: :product_review_videos do
      resource :stream, only: [:show]
      resources :streaming_urls, only: [:index]
    end
  end
  namespace :product_review_videos do
    resource :upload_context, only: [:show]
  end

  namespace :checkout do
    namespace :upsells do
      resources :products, only: [:index, :show]
    end
  end

  get "/(*path)", to: "application#e404_page" unless Rails.env.development?
end
