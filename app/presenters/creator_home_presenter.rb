# frozen_string_literal: true

class CreatorHomePresenter
  include CurrencyHelper

  ACTIVITY_ITEMS_LIMIT = 10
  BALANCE_ITEMS_LIMIT = 3
  # The best-seller card covers today and this many days before it; its "Last 7 days" column sums
  # the last LAST_WEEK_DAYS of that window.
  SALES_LOOKBACK_DAYS = 30
  LAST_WEEK_DAYS = 7

  attr_reader :pundit_user, :seller

  def initialize(pundit_user)
    @seller = pundit_user.seller
    @pundit_user = pundit_user
  end

  def creator_home_props
    has_sale = seller.sales.not_is_bundle_product_purchase.successful_or_preorder_authorization_successful.exists?

    dashboard_trial = Feature.active?(:dashboard_omnibar, pundit_user.user)
    # The trial offers product creation once, even if the seller deletes their first product.
    first_product = if dashboard_trial
      seller.links.exists?
    else
      seller.links.visible.exists?
    end
    getting_started_dismissed = seller.has_dismissed_getting_started_checklist?

    getting_started_stats = if getting_started_dismissed
      { "first_product" => first_product }
    else
      {
        "customized_profile" => seller.name.present?,
        "first_follower" => seller.followers.exists?,
        "first_product" => first_product,
        "first_sale" => has_sale,
        "first_payout" => seller.has_payout_information?,
        "first_email" => seller.installments.not_workflow_installment.send_emails.exists?,
        "used_cli" => seller.has_used_cli?,
        "connected_ai" => Doorkeeper::AccessToken.where(resource_owner_id: seller.id, revoked_at: nil, resource: Mcp::DynamicClientOauth.resource_identifiers).exists?,
      }
    end

    today = Time.now.in_time_zone(seller.timezone).to_date
    sales = best_selling_products(today)
    balances = UserBalanceStatsService.new(user: seller).fetch_overview

    stripe_verification_message = nil
    if seller.stripe_account.present?
      seller.user_compliance_info_requests.requested.each do |request|
        if request.verification_error_message.present?
          stripe_verification_message = request.verification_error_message
        end
      end
    end

    # Unconfirmed sellers can't publish, take payouts, or use the API. Surface
    # the resend path on the dashboard. Only the account owner gets the CTA
    # (same policy as Settings); team members see the notice without it.
    email_confirmation = nil
    if seller.has_unconfirmed_email?
      email_confirmation = {
        email: seller.unconfirmed_email.presence || seller.email,
        can_resend: Pundit.policy!(pundit_user, [:settings, :main, seller]).resend_confirmation_email?,
      }
    end

    tax_center_enabled = seller.tax_center_enabled?
    if tax_center_enabled
      tax_forms = []
      show_1099_download_notice = seller.user_tax_forms.for_year(Time.current.prev_year.year).exists?
    else
      # Limit to the last 4 tax years to avoid expensive per-year eligibility
      # queries that can cause request timeouts for long-lived accounts.
      max_tax_form_years = 4
      oldest_year = [seller.created_at.year, Time.current.year - max_tax_form_years + 1].max
      tax_forms = (Time.current.year.downto(oldest_year)).each_with_object({}) do |year, hash|
        url = seller.eligible_for_1099?(year) ? seller.tax_form_1099_download_url(year: year) : nil
        hash[year] = url if url.present?
      end
      show_1099_download_notice = tax_forms[Time.current.prev_year.year].present?
    end


    social_connections = social_connection_props

    {
      name: seller.alive_user_compliance_info&.first_name || "",
      has_sale:,
      new_seller_path: new_seller_path(has_sale:),
      getting_started_stats:,
      getting_started_dismissed:,
      balances: {
        balance: formatted_dollar_amount(balances.fetch(:balance), with_currency: seller.should_be_shown_currencies_always?),
        last_seven_days_sales_total: formatted_dollar_amount(balances.fetch(:last_seven_days_sales_total), with_currency: seller.should_be_shown_currencies_always?),
        last_28_days_sales_total: formatted_dollar_amount(balances.fetch(:last_28_days_sales_total), with_currency: seller.should_be_shown_currencies_always?),
        total: formatted_dollar_amount(balances.fetch(:sales_cents_total), with_currency: seller.should_be_shown_currencies_always?),
      },
      sales:,
      activity_items:,
      stripe_verification_message:,
      email_confirmation:,
      tax_forms:,
      show_1099_download_notice:,
      tax_center_enabled:,
      relaunch_card:,
      **social_connections,
      **(dashboard_trial ? { setup_guide: setup_guide(stats: getting_started_stats, has_sale:, social_connections: social_connections[:social_connections]) } : {}),
    }
  end

  private
    # The dashboard card the monthly dormant email points at (gp#5666): the same seller the nightly
    # lifecycle row calls dormant or lapsed, with an audience we can still reach, and the Relaunch
    # flag reaching them — which for this flag also means they are not the frozen 20% holdout.
    # nil for everyone else, so no card is rendered and no extra query runs on their page.
    def relaunch_card
      return nil unless Feature.active?(RelaunchDormantUpdateService::FEATURE, seller)

      row = RelaunchDormantUpdateService.reachable_row_for(seller)
      return nil if row.nil?

      {
        audience_count: row.reachable_audience_count.to_i,
        last_sale_at: row.last_sale_at&.iso8601,
        composer_path: Rails.application.routes.url_helpers.new_email_path,
      }
    end

    # First sale -> thank-you email -> follow form -> "new purchase" workflow -> first broadcast.
    # The broadcast step opens when the seller can actually send at all — the same predicate the
    # send path uses (`User#eligible_to_send_emails?`: $100 in sales plus a payout, or verified), so
    # the card never promises a send that the emails page will refuse. Returns nil before the first
    # sale and once every step is done.
    def new_seller_path(has_sale:)
      return nil unless has_sale

      steps = steps_after_first_sale
      return nil if steps.all? { |step| step["done"] }

      { steps: }
    end

    def steps_after_first_sale
      @steps_after_first_sale ||= build_steps_after_first_sale
    end

    def build_steps_after_first_sale
      sent = seller.installments.not_workflow_installment.send_emails.where.not(published_at: nil).limit(2).count
      unlocked = seller.eligible_to_send_emails?
      broadcast_description = if unlocked
        "Email your whole list about your next product. Sending goes to everyone who bought or follows you, so write it once and check the preview."
      else
        # A blocked step that names a threshold also says where this seller stands against it,
        # and names only the condition still missing.
        total_cents = seller.sales_cents_total
        if total_cents < Installment::MINIMUM_SALES_CENTS_VALUE
          "Unlocks once you have $100 in sales and your first payout has cleared. You're at #{formatted_dollar_amount(total_cents)} in sales so far."
        else
          "Your $100 in sales is done — this unlocks once your first payout clears."
        end
      end
      [
        { "key" => "thank_buyers", "title" => "Thank your first buyers", "description" => "Send a short thank-you email to the people who bought.", "link" => Rails.application.routes.url_helpers.new_email_path, "done" => sent >= 1, "locked" => false },
        { "key" => "follow_form", "title" => "Add a follow form", "description" => "Put the follow form on your site so visitors can join your list.", "link" => Rails.application.routes.url_helpers.widgets_path, "done" => seller.followers.exists?, "locked" => false },
        { "key" => "new_purchase_workflow", "title" => "Set up a new-purchase workflow", "description" => "Email every new buyer automatically after they purchase.", "link" => Rails.application.routes.url_helpers.new_workflow_path, "done" => seller.workflows.alive.exists?, "locked" => false },
        { "key" => "first_broadcast", "title" => "Send your first broadcast", "description" => broadcast_description, "link" => Rails.application.routes.url_helpers.new_email_path, "done" => sent >= 2, "locked" => !unlocked },
      ]
    end

    SETUP_GUIDE_ACTIONS = {
      "thank_buyers" => "Write the email",
      "new_purchase_workflow" => "Create workflow",
      "first_broadcast" => "Write the broadcast",
    }.freeze

    # The trial's Home asks for each thing once, in one list: the four steps to a first sale, the
    # steps that sale opens, then the optional connections, which never hold the guide open.
    # nil once it is hidden or nothing required is left.
    def setup_guide(stats:, has_sale:, social_connections:)
      return nil if seller.has_dismissed_getting_started_checklist?
      return nil unless Pundit.policy!(pundit_user, [:settings, :payments, seller]).show?

      routes = Rails.application.routes.url_helpers
      steps = [
        setup_guide_step("first_product", "Create your first product", "Start with a draft. You can publish it when it's ready.", routes.new_product_path, "New product", done: stats["first_product"]),
        setup_guide_step("profile", "Customize your profile", "Add your name and a bio so buyers know who they're buying from.", routes.profile_path, "Edit profile", done: stats["customized_profile"]),
        setup_guide_step("payouts", "Set up payouts", "Tell us where to send your earnings.", routes.settings_payments_path, "Set up payouts", done: stats["first_payout"]),
        setup_guide_step("first_sale", "Make your first sale", "Share your product's link with your audience. The steps for emailing your buyers come after it.", routes.products_path, "Go to products", done: has_sale),
      ]
      if has_sale
        # The guide keeps the steps that lead somewhere they can act on: the follow form stays in
        # `new_seller_path`'s payload (that block is unchanged), but it is not one of the guide's.
        steps.concat(steps_after_first_sale.filter_map do |step|
          next if step["key"] == "follow_form"

          step.merge("cta" => SETUP_GUIDE_ACTIONS.fetch(step["key"]), "optional" => false)
        end)
      end
      return nil if steps.all? { |step| step["done"] }

      if social_connections.present? && social_connections.none? { |connection| connection[:connected] }
        steps << setup_guide_step("social", "Connect a social account", "If we ever review your account, a connected social account gives us more to go on. It is not identity verification, and it does not guarantee approval or a payout date. We only read your public profile and never post for you.", routes.settings_social_connections_path(social_connect_origin: "onboarding"), "Connect an account", done: false, optional: true)
      end
      unless stats["connected_ai"] || stats["used_cli"]
        steps << setup_guide_step("ai", "Connect Claude or ChatGPT", "Check sales, draft products and track payouts from the AI assistant you already use.", routes.mcp_path, "Connect an assistant", done: false, optional: true)
      end

      { steps: }
    end

    def setup_guide_step(key, title, description, link, cta, done:, optional: false)
      { "key" => key, "title" => title, "description" => description, "link" => link, "cta" => cta, "done" => done, "locked" => false, "optional" => optional }
    end

    THUMBNAIL_INCLUDES = { thumbnail_alive: { file_attachment: { blob: { variant_records: { image_attachment: :blob } } } } }.freeze

    # The card ranks products by units sold in the last 31 days and shows each one's revenue for
    # today, 7 and 31 days. One seller-wide aggregation over purchases answers that: no page views
    # (the card never shows them) and no catalogue query to build a product filter.
    def best_selling_products(today)
      dates = (today - SALES_LOOKBACK_DAYS..today).to_a
      days_by_product = Hash.new { |hash, product_id| hash[product_id] = {} }
      CreatorAnalytics::Sales.new(user: seller, dates:).by_product_and_date.each do |(product_id, date), day|
        days_by_product[product_id][date] = day
      end

      # Ties go to the newest product.
      ranked_ids = days_by_product.sort_by { |product_id, days| [-days.values.sum { _1[:count] }, -product_id] }
        .first(BALANCE_ITEMS_LIMIT).map(&:first)
      # Spare slots go to the newest products analytics lists: anything that ever sold (archived
      # included) or is live and not archived.
      if ranked_ids.size < BALANCE_ITEMS_LIMIT
        ranked_ids += seller.products_for_creator_analytics.alive.where.not(id: ranked_ids)
          .limit(BALANCE_ITEMS_LIMIT - ranked_ids.size).ids
      end

      products_by_id = seller.products.where(id: ranked_ids).includes(THUMBNAIL_INCLUDES).index_by(&:id)
      ranked_ids.filter_map do |product_id|
        product = products_by_id[product_id]
        next unless product&.alive?

        product_card(product, dates.map { days_by_product[product_id].dig(_1.to_s, :total) || 0 })
      end
    end

    # daily_totals: revenue per day across the SALES_LOOKBACK_DAYS window, ending today.
    def product_card(product, daily_totals)
      {
        "id" => product.unique_permalink,
        "name" => product.name,
        "thumbnail" => product.thumbnail_alive&.url,
        "sales" => product.successful_sales_count,
        "revenue" => product.total_usd_cents,
        "visits" => product.number_of_views,
        "today" => daily_totals.last,
        "last_7" => daily_totals.last(LAST_WEEK_DAYS).sum,
        "last_30" => daily_totals.sum,
      }
    end

    def social_connection_props
      return {} if seller.has_dismissed_getting_started_checklist?
      return {} unless Pundit.policy!(pundit_user, [:settings, :profile]).manage_social_connections?

      connections = [{ name: "X", connected: seller.twitter_user_id.present? }]
      if seller.youtube_identity.present? || Feature.active?(:youtube_connect, seller)
        connections << { name: "YouTube", connected: seller.youtube_identity.present? }
      end
      if seller.instagram_identity.present? || Feature.active?(:instagram_connect, seller)
        connections << { name: "Instagram", connected: seller.instagram_identity.present? }
      end
      if seller.tiktok_identity.present? || Feature.active?(:tiktok_connect, seller)
        connections << { name: "TikTok", connected: seller.tiktok_identity.present? }
      end
      { social_connections: connections }
    end

    def activity_items
      items = followers_activity_items + sales_activity_items
      items.sort_by { |item| item["timestamp"] }.last(ACTIVITY_ITEMS_LIMIT).reverse
    end

    def sales_activity_items
      sales = seller.sales.successful.not_is_bundle_product_purchase.includes(:link).order(created_at: :desc).limit(ACTIVITY_ITEMS_LIMIT).load
      sales.map do |sale|
        {
          "type" => "new_sale",
          "timestamp" => sale.created_at.iso8601,
          "details" => {
            "price_cents" => sale.price_cents,
            "email" => sale.email,
            "full_name" => sale.full_name,
            "product_name" => sale.link.name,
            "product_unique_permalink" => sale.link.unique_permalink,
          }
        }
      end
    end

    def followers_activity_items
      results = ConfirmedFollowerEvent.search(
        query: { bool: { filter: [{ term: { followed_user_id: seller.id } }] } },
        sort: [{ timestamp: { order: :desc } }],
        size: ACTIVITY_ITEMS_LIMIT,
        _source: [:name, :email, :timestamp, :follower_user_id],
      ).map { |result| result["_source"] }

      followers_user_ids = results.map { |result| result["follower_user_id"] }.compact.uniq
      followers_users_by_id = User.where(id: followers_user_ids).select(:id, :name, :timezone).index_by(&:id)

      results.map do |result|
        follower_user = followers_users_by_id[result["follower_user_id"]]
        {
          "type" => "follower_#{result["name"]}",
          "timestamp" => result["timestamp"],
          "details" => {
            "email" => result["email"],
            "name" => follower_user&.name,
          }
        }
      end
    end
end
