# frozen_string_literal: true

require "custom_rouge_theme"

class Installment < ApplicationRecord
  has_paper_trail

  include Rails.application.routes.url_helpers
  include ExternalId, ActionView::Helpers::SanitizeHelper, ActionView::Helpers::TextHelper, CurrencyHelper, S3Retrievable, WithProductFiles, Deletable, JsonData,
          WithFiltering, Post::Caching, Installment::Searchable, FlagShihTzu
  extend FriendlyId

  PRODUCT_LIST_PLACEHOLDER_TAG_NAME = "product-list-placeholder"
  MAX_ABANDONED_CART_PRODUCTS_TO_SHOW_IN_EMAIL = 3

  PUBLISHED = "published"
  SCHEDULED = "scheduled"
  DRAFT = "draft"

  LANGUAGE_LEXERS = {
    "arduino" => Rouge::Lexers::Cpp,
    "bash" => Rouge::Lexers::Shell,
    "c" => Rouge::Lexers::C,
    "cpp" => Rouge::Lexers::Cpp,
    "csharp" => Rouge::Lexers::CSharp,
    "css" => Rouge::Lexers::CSS,
    "diff" => Rouge::Lexers::Diff,
    "go" => Rouge::Lexers::Go,
    "graphql" => Rouge::Lexers::GraphQL,
    "ini" => Rouge::Lexers::INI,
    "java" => Rouge::Lexers::Java,
    "javascript" => Rouge::Lexers::Javascript,
    "json" => Rouge::Lexers::JSON,
    "kotlin" => Rouge::Lexers::Kotlin,
    "less" => Rouge::Lexers::CSS,
    "lua" => Rouge::Lexers::Lua,
    "makefile" => Rouge::Lexers::Make,
    "markdown" => Rouge::Lexers::Markdown,
    "objectivec" => Rouge::Lexers::ObjectiveC,
    "perl" => Rouge::Lexers::Perl,
    "php" => Rouge::Lexers::PHP,
    "php-template" => Rouge::Lexers::PHP,
    "plaintext" => Rouge::Lexers::PlainText,
    "python" => Rouge::Lexers::Python,
    "python-repl" => Rouge::Lexers::Python,
    "r" => Rouge::Lexers::R,
    "ruby" => Rouge::Lexers::Ruby,
    "rust" => Rouge::Lexers::Rust,
    "scss" => Rouge::Lexers::Scss,
    "shell" => Rouge::Lexers::Shell,
    "sql" => Rouge::Lexers::SQL,
    "swift" => Rouge::Lexers::Swift,
    "typescript" => Rouge::Lexers::Typescript,
    "vbnet" => Rouge::Lexers::VisualBasic,
    "wasm" => Rouge::Lexers::ArmAsm,
    "xml" => Rouge::Lexers::XML,
    "yaml" => Rouge::Lexers::YAML
  }.freeze

  attr_json_data_accessor :workflow_trigger
  attr_json_data_accessor :workflow_trigger_post_id
  attr_json_data_accessor :single_recipient_purchase_id
  # Read through `delivery_counts_withheld?`: the json_data reader would turn a stored false into nil.
  attr_json_data_writer :delivery_counts_withheld

  belongs_to :link, optional: true
  belongs_to :base_variant, optional: true
  belongs_to :seller, class_name: "User", optional: true
  belongs_to :workflow, optional: true
  has_many :url_redirects
  has_one :installment_rule
  has_many :installment_events
  has_many :email_infos
  has_many :purchases, through: :email_infos
  has_many :comments, as: :commentable
  has_many :sent_post_emails, foreign_key: "post_id"
  has_many :blasts, class_name: "PostEmailBlast", foreign_key: "post_id"
  has_many :sent_abandoned_cart_emails

  friendly_id :slug_candidates, use: :slugged

  attr_accessor :publishing
  # Skips validate_sending_limit_for_sellers for this record only: the always-on workflow templates
  # the platform creates at a seller's payout are new-customers-only (they never mail the seller's
  # existing audience), so their size must not stop the drafts from being created or published.
  attr_accessor :skip_sending_limit
  attr_writer :dynamo_engagement_summary

  validates :name, length: { maximum: 255 }
  validate :message_must_be_provided, :validate_call_to_action_url_and_text, :validate_channel,
           :published_at_cannot_be_in_the_future, :validate_sending_limit_for_sellers
  validate :shown_on_profile_only_for_confirmed_users, if: :shown_on_profile_changed?
  validate :content_moderation_check, if: -> { publishing? || (persisted? && published? && (name_changed? || message_changed?)) }

  has_flags 1 => :is_unpublished_by_admin,
            2 => :DEPRECATED_is_automated_installment,
            3 => :DEPRECATED_stream_only,
            4 => :DEPRECATED_is_open_rate_tracking_enabled,
            5 => :DEPRECATED_is_click_rate_tracking_enabled,
            6 => :is_for_new_customers_of_workflow,
            7 => :workflow_installment_published_once_already,
            8 => :shown_on_profile,
            9 => :send_emails,
            10 => :ready_to_publish,
            11 => :allow_comments,
            12 => :single_recipient_email,
            :column => "flags",
            :flag_query_mode => :bit_operator,
            check_for_column: false

  scope :published,                       -> { where.not(published_at: nil) }
  # The seller's posts whose opens and clicks can be read back per buyer: only a post emailed through
  # the purchase mailer keys its clicks to a buyer, since a follower or affiliate send keys them to
  # that follower or affiliate. Feeds the composer's behavior filters and a workflow's opened-no-click
  # trigger; a saved choice that has fallen out of the recent window stays in the list.
  scope :emailed_posts,                   -> { alive.not_workflow_installment.published.send_emails.not_single_recipient_email.seller_or_product_or_variant_type }

  scope :not_published,                   -> { where(published_at: nil) }
  scope :scheduled,                       -> { not_published.ready_to_publish }
  scope :draft,                           -> { not_published.not_ready_to_publish }
  scope :not_workflow_installment,        -> { where(workflow_id: nil) }
  scope :send_emails,                     -> { where("installments.flags & ? > 0", Installment.flag_mapping["flags"][:send_emails]) }
  scope :profile_only,                    -> { not_send_emails.shown_on_profile }
  scope :visible_on_profile,              -> { alive.published.audience_type.shown_on_profile.not_workflow_installment }

  # Older posts identify the seller only through their product.
  scope :legacy_posts_for, ->(seller) { not_workflow_installment.where(seller_id: nil, link_id: seller.links.visible.select(:id)) }
  scope :owned_by_seller, ->(seller) { where(seller:).or(legacy_posts_for(seller)) }

  scope :ordered_updates, -> (user, type) {
    order_clause = if type == DRAFT
      { updated_at: :desc }
    else
      Arel.sql("published_at IS NULL, COALESCE(published_at, installments.created_at) DESC")
    end
    # The custom `ORDER BY` clause does the following:
    #   - Keep all unpublished updates at the top
    #   - Sort unpublished updates by `created_at DESC` and sort published updates by `published_at DESC`
    by_seller_sql = where(seller: user).to_sql
    by_product_sql = legacy_posts_for(user).to_sql
    from("((#{by_seller_sql}) UNION (#{by_product_sql})) installments")
      .alive
      .not_workflow_installment
      .order(order_clause)
  }

  scope :filter_by_product_id_if_present,    -> (product_id) {
    if product_id.present?
      where(link_id: product_id)
    end
  }

  scope :missed_for_purchase, -> (purchase) {
    product_installment_ids = purchase.link.installments.where(seller_id: purchase.seller_id).alive.published.not_single_recipient_email.filter_map do |post|
      post.id if post.purchase_passes_filters(purchase)
    end
    seller_installment_ids = purchase.seller.installments.alive.published.not_single_recipient_email.filter_map do |post|
      post.id if post.purchase_passes_filters(purchase)
    end

    purchase_ids_with_same_email = Purchase.where(email: purchase.email, seller_id: purchase.seller_id)
                                           .all_success_states
                                           .not_fully_refunded
                                           .not_chargedback_or_chargedback_reversed
                                           .pluck(:id)

    where_sent_sql = <<-SQL.squish
      NOT EXISTS (
        SELECT 1
        FROM email_infos
        WHERE installments.id = email_infos.installment_id
        AND email_infos.purchase_id IN (#{purchase_ids_with_same_email.append(purchase.id).join(", ")})
        AND email_infos.installment_id IS NOT NULL
      )
    SQL

    send_emails.
      where(id: product_installment_ids + seller_installment_ids).
      where(where_sent_sql)
  }

  scope :product_or_variant_with_sent_emails_for_purchases, -> (purchase_ids) {
    send_emails.
      joins(:purchases).
      where("purchases.id IN (?)", purchase_ids).
      product_or_variant_type.
      alive.
      published.
      order("email_infos.sent_at DESC, email_infos.delivered_at DESC, email_infos.id DESC").
      select("installments.*, email_infos.sent_at, email_infos.delivered_at, email_infos.opened_at")
  }

  # The seller posts that can be emailed, without the purchases join. Callers
  # that already hold the candidate post ids (or their own (purchase, post)
  # pairs) use this so the fan-out of `email_infos` never becomes the driving
  # table — see the reload in `Purchase.preload_product_updates_data!`.
  scope :seller_posts_with_sent_emails, -> {
    alive.
      published.
      send_emails.
      seller_type
  }

  scope :seller_with_sent_emails_for_purchases, -> (purchase_ids) {
    seller_posts_with_sent_emails.
      joins(:purchases).
      where("purchases.id IN (?)", purchase_ids)
  }

  scope :profile_only_for_products, -> (product_ids) {
    profile_only.
      alive.
      published.
      product_type.
      where(link_id: product_ids, base_variant_id: nil)
  }

  scope :profile_only_for_variants, -> (variant_ids) {
    profile_only.
      alive.
      published.
      variant_type.
      where(base_variant_id: variant_ids)
  }

  scope :profile_only_for_sellers, -> (seller_ids) {
    alive.
      published.
      profile_only.
      seller_type.
      where(seller_id: seller_ids)
  }

  scope :for_products, ->(product_ids:) {
    alive.
      published.
      not_workflow_installment.
      product_type.
      where(link_id: product_ids)
  }

  scope :for_variants, ->(variant_ids:) {
    alive.
      published.
      not_workflow_installment.
      variant_type.
      where(base_variant_id: variant_ids)
  }

  scope :for_sellers, ->(seller_ids:) {
    alive.
      published.
      not_workflow_installment.
      seller_type.
      where(seller_id: seller_ids)
  }

  scope :past_posts_to_show_for_products, -> (product_ids:, excluded_post_ids: []) {
    exclude_posts_sql = excluded_post_ids.empty? ? "" : sanitize_sql_array(["installments.id NOT IN (?) AND ", excluded_post_ids])
    joins(:link).
      for_products(product_ids:).
      where("#{exclude_posts_sql}links.flags & ?", Link.flag_mapping["flags"][:should_show_all_posts])
  }

  scope :past_posts_to_show_for_variants, -> (variant_ids:, excluded_post_ids: []) {
    exclude_posts_sql = excluded_post_ids.empty? ? "" : sanitize_sql_array(["installments.id NOT IN (?) AND ", excluded_post_ids])
    joins(:link).
      for_variants(variant_ids:).
      where("#{exclude_posts_sql}links.flags & ?", Link.flag_mapping["flags"][:should_show_all_posts])
  }

  scope :seller_posts_for_sellers, -> (seller_ids:, excluded_post_ids: []) {
    exclude_posts_sql = excluded_post_ids.empty? ? "" : sanitize_sql_array(["installments.id NOT IN (?)", excluded_post_ids])
    for_sellers(seller_ids:).where(exclude_posts_sql)
  }

  scope :emailable_posts_for_purchase, ->(purchase:) do
    subqueries = [
      for_products(product_ids: [purchase.link_id]).send_emails.not_single_recipient_email,
      for_variants(variant_ids: purchase.variant_attributes.pluck(:id)).send_emails.not_single_recipient_email,
      seller_posts_for_sellers(seller_ids: [purchase.seller_id]).send_emails.not_single_recipient_email,
    ]
    subqueries_sqls = subqueries.map { "(" + _1.to_sql + ")" }
    from("(" + subqueries_sqls.join(" UNION ") + ") AS #{table_name}")
  end

  scope :group_by_installment_rule, -> (timezone) {
    includes(:installment_rule)
      .sort_by { |post| post.installment_rule.to_be_published_at }
      .group_by { |post| post.installment_rule.to_be_published_at.in_time_zone(timezone).strftime("%B %-d, %Y") }
  }

  SENDING_LIMIT = 100
  MINIMUM_BEHAVIOR_SEGMENT_SIZE = 5
  BEHAVIOR_SEGMENT_TOO_SMALL_MESSAGE = "Fewer than #{MINIMUM_BEHAVIOR_SEGMENT_SIZE} customers match these filters. Remove a filter to send this email."
  MINIMUM_SALES_CENTS_VALUE = 100_00 # $100

  MEMBER_CANCELLATION_WORKFLOW_TRIGGER = "member_cancellation"
  OPENED_NO_CLICK_WORKFLOW_TRIGGER = "opened_no_click"

  # Options for the pickers that name one of the seller's emails (the composer's behavior filters and
  # a workflow's opened-no-click trigger). A saved choice that has fallen out of the recent window
  # stays in the list.
  def self.emailed_post_options(seller:, limit:, saved_ids: [])
    posts = seller.installments.emailed_posts.order(published_at: :desc).limit(limit)
              .map { { external_id: _1.external_id, name: _1.displayed_name } }
    missing = Array.wrap(saved_ids).compact_blank.uniq - posts.map { _1[:external_id] }
    saved = missing.filter_map { seller.installments.alive.find_by_external_id(_1) }
    saved.map { { external_id: _1.external_id, name: _1.displayed_name } } + posts
  end

  def user
    seller.presence || link.user
  end

  def installment_mobile_json_data(purchase: nil, subscription: nil, imported_customer: nil,
                                   preloaded_purchase_url_redirect: :not_preloaded,
                                   preloaded_purchase_email_info: :not_preloaded)
    installment_url_redirect = if subscription.present?
      url_redirect(subscription) || generate_url_redirect_for_subscription(subscription)
    elsif purchase.present?
      if preloaded_purchase_url_redirect != :not_preloaded
        preloaded_purchase_url_redirect || generate_url_redirect_for_purchase(purchase)
      else
        purchase_url_redirect(purchase) || generate_url_redirect_for_purchase(purchase)
      end
    elsif imported_customer.present?
      imported_customer_url_redirect(imported_customer) || generate_url_redirect_for_imported_customer(imported_customer)
    else
      follower_or_audience_url_redirect || generate_url_redirect_for_follower
    end

    files_data = alive_product_files.map do |product_file|
      installment_url_redirect.mobile_product_file_json_data(product_file)
    end
    released_at = if purchase.present?
      if preloaded_purchase_email_info != :not_preloaded
        action_at_from_email_info(preloaded_purchase_email_info)
      else
        mobile_delivery_time(purchase)
      end
    elsif subscription.present?
      mobile_delivery_time(subscription.mobile_purchase)
    end
    {
      files_data:,
      message:,
      name:,
      call_to_action_text:,
      call_to_action_url:,
      installment_type:,
      published_at: released_at || published_at,
      external_id:,
      url_redirect_external_id: installment_url_redirect.external_id,
      creator_name: seller.name_or_username,
      creator_profile_picture_url: seller.avatar_url,
      creator_profile_url: seller.profile_url
    }
  end

  def member_cancellation_trigger?
    return true if workflow_trigger == MEMBER_CANCELLATION_WORKFLOW_TRIGGER
    # `workflow_trigger` is copied down at save time, so it goes stale when the workflow's own
    # trigger changes afterwards. The workflow is the source of truth.
    workflow.present? && workflow.member_cancellation_trigger?
  end

  def opened_no_click_trigger?
    return true if workflow_trigger == OPENED_NO_CLICK_WORKFLOW_TRIGGER

    workflow.present? && workflow.opened_no_click_trigger?
  end

  def displayed_name
    return name if name.present?

    truncate(TextScrubber.plain_text(message), separator: " ", length: 48)
  end

  def truncated_description
    TextScrubber.format(message).squish.truncate(255)
  end

  # button_surface is the colour the message is printed on, when that is not the seller's own
  # background: a button's border has to show against it.
  def message_with_inline_syntax_highlighting_and_upsells(button_surface: nil)
    return message if message.blank?

    doc = Nokogiri::HTML.fragment(message)

    doc.search("pre > code").each do |node|
      language = node.attr("class")&.sub("language-", "")
      content = node.content
      lexer = (language.present? ? LANGUAGE_LEXERS[language] : Rouge::Lexer.guesses(source: content).first) || Rouge::Lexers::PlainText
      tokens = lexer.lex(content)
      formatter = Rouge::Formatters::HTMLInline.new(CustomRougeTheme.mode(:light))
      node.parent.replace(%(<pre><code>#{formatter.format(tokens)}</code></pre>))
    end

    doc.search("upsell-card").each do |card|
      upsell_id = card["id"]

      upsell = seller.upsells.find_by_external_id!(upsell_id)
      product = upsell.product

      card.replace(
        ApplicationController.renderer.render(
          template: "posts/upsell",
          layout: false,
          assigns: {
            product: product,
            variant: upsell.variant,
            offer_code: upsell.offer_code,
            upsell_url: checkout_url(accepted_offer_id: upsell.external_id, product: product.unique_permalink, option: upsell.variant&.external_id, host: DOMAIN)
          }
        )
      )
    end

    doc.search(".tiptap__raw[data-url]").each do |node|
      thumbnail_url = node["data-thumbnail"]
      target_url = node["data-url"]
      alt_title = node["data-title"]
      return if target_url.blank?

      # The thumbnail is the link's only content, so its alt is what names the link.
      thumbnail_alt = ERB::Util.html_escape(alt_title.presence || "Open embedded media")
      content = thumbnail_url.present? ? "<img src='#{ERB::Util.html_escape(thumbnail_url)}' alt='#{thumbnail_alt}' />" : alt_title.presence || target_url
      node.replace(%(<p><a href="#{target_url}" target="_blank" rel="noopener noreferrer">#{content}</a></p>))
    end

    # The editor saves images without an alt. A caption can stand in for one and a linked image
    # needs some name; an image with neither is not decorative, so it is left without.
    doc.search("img:not([alt])").each do |image|
      alt = image.ancestors("figure").first&.at_css(".figcaption")&.text.to_s.strip.presence
      alt ||= "Image" if image.ancestors("a").any?
      image["alt"] = alt if alt
    end

    # The editor saves buttons with Gumroad pink inline, so the seller's accent replaces it here.
    if seller.present?
      seller_profile = seller.seller_profile
      button_style = seller_profile.email_primary_button_style(surface: button_surface || seller_profile.background_color)
      doc.search("a.tiptap__button").each { _1["style"] = button_style }
    end

    doc.to_html
  end

  def message_with_inline_abandoned_cart_products(products:, checkout_url: nil)
    return message if message.blank? || products.blank?

    default_checkout_url = Rails.application.routes.url_helpers.checkout_url(host: UrlService.domain_with_protocol)
    checkout_url ||= default_checkout_url

    # An abandoned-cart email prints the message on the email's white card.
    doc = Nokogiri::HTML.fragment(message_with_inline_syntax_highlighting_and_upsells(button_surface: ReceiptPresenter::EMAIL_CARD_COLOR))
    doc.search("#{PRODUCT_LIST_PLACEHOLDER_TAG_NAME}").each do |node|
      node.replace(
        ApplicationController.renderer.render(
          template: "posts/abandoned_cart_products_list",
          layout: false,
          assigns: { products: },
        )
      )
    end
    doc.search("a[href='#{default_checkout_url}']").each { _1["href"] = checkout_url } if default_checkout_url != checkout_url
    doc.to_html
  end

  def send_preview_email(recipient_user)
    if recipient_user.has_unconfirmed_email?
      raise PreviewEmailError, "You have to confirm your email address before you can do that."
    elsif abandoned_cart_type?
      CustomerMailer.abandoned_cart_preview(recipient_user.id, id).deliver_later
    else
      recipient = { email: recipient_user.email }
      recipient[:url_redirect] = UrlRedirect.find_or_create_by!(installment: self, purchase: nil) if has_files?
      begin
        PostEmailApi.process(post: self, recipients: [recipient], preview: true)
      rescue ResendApiResponseError, SendGridApiResponseError
        # Either provider can be the one that actually sends this preview: the
        # recipient's domain decides (see
        # MailerInfo::UNITED_INTERNET_RECIPIENT_DOMAINS), as does the random
        # split, so a failure from either has to become the same friendly error
        # rather than an unhandled 500 on the preview request.
        raise PreviewEmailError, "Failed to send preview email. Please try again later."
      end
    end
  end

  def send_installment_from_workflow_for_purchase(purchase_id, reschedule_reference_time: nil)
    sale = Purchase.find(purchase_id)
    return if sale.is_recurring_subscription_charge
    # Cancellation posts are delivered on the subscription path, which rechecks the membership
    # is still ended, and opened-no-click posts on their own path, which rechecks the click. This
    # path can't, so purchase-keyed jobs for either (a resubscription reschedule, say) bail out here.
    return if member_cancellation_trigger? || opened_no_click_trigger?

    sale = sale.original_purchase
    return unless sale.can_contact?
    return if sale.chargedback_not_reversed_or_refunded?
    return if sale.subscription.present? && !sale.subscription.alive?

    return if already_emailed_workflow_purchase?(sale)

    return if workflow.present? && !workflow.applies_to_purchase?(sale)
    expected_delivery_time_for_sale = expected_delivery_time(sale)
    if Time.current < expected_delivery_time_for_sale
      # reschedule for later if it's too soon to send (only applicable for subscriptions
      # that have been terminated and later restarted)
      args = [id, installment_rule.version, sale.id, nil]
      args.push(nil, nil, reschedule_reference_time) if reschedule_reference_time.present?
      worker = reschedule_reference_time.present? ? SendWorkflowInstallmentRescheduleJob : SendWorkflowInstallmentWorker
      worker.perform_at(expected_delivery_time_for_sale + 1.minute, *args)
    else
      SentPostEmail.ensure_uniqueness(post: self, email: sale.email, source: sale) do
        recipient = { email: sale.email, purchase: sale }
        recipient[:url_redirect] = generate_url_redirect_for_purchase(sale) if has_files?
        send_email(recipient)
      end
    end
  end

  def send_installment_from_workflow_for_member_cancellation(subscription_id)
    return unless member_cancellation_trigger?

    subscription = Subscription.find(subscription_id)
    return if subscription.alive?

    sale = subscription.original_purchase
    return unless sale.present?
    return unless sale.can_contact?
    return if sale.chargedback_not_reversed_or_refunded?

    return if already_emailed_workflow_purchase?(sale, subscription_scope: :inactive_subscription)

    return if workflow.present? && !workflow.applies_to_purchase?(sale)

    SentPostEmail.ensure_uniqueness(post: self, email: sale.email, source: sale) do
      recipient = { email: sale.email, purchase: sale, subscription: }
      recipient[:url_redirect] = generate_url_redirect_for_subscription(sale) if has_files?
      send_email(recipient)
    end
  end

  # A recipient's own open of the email this workflow watches starts their clock, so the scan that
  # found them owns the timing and this only re-reads what can have changed since: a click, an
  # unsubscribed or bounced address, or a refund.
  def send_installment_from_workflow_for_opened_no_click(purchase_id, recipient_digest: nil)
    return unless opened_no_click_trigger?
    # Without the digest there is no click to rule out.
    return if recipient_digest.blank?
    # The scan stops when the watched email is gone; a send it queued before that has to stop there
    # too, or a watched email deleted or unpublished in between still mails the recipients it found.
    watched_post = workflow&.workflow_trigger_post
    return if watched_post.nil?
    # An open that turns into a click between the scan and this send is still a click, and the digest
    # the scan walked is the same key the click was written under.
    return if EmailEngagementDynamoStore.clicked?(installment_id: watched_post.id, recipient_digest:)

    sale = Purchase.find_by(id: purchase_id)
    return if sale.nil?

    sale = sale.original_purchase
    return if sale.subscription.present? && !sale.subscription.alive?
    return unless sale.can_contact?
    return if sale.chargedback_not_reversed_or_refunded?

    return if already_emailed_workflow_purchase?(sale)

    return if workflow.present? && !workflow.applies_to_purchase?(sale)

    SentPostEmail.ensure_uniqueness(post: self, email: sale.email, source: sale) do
      recipient = { email: sale.email, purchase: sale }
      recipient[:url_redirect] = generate_url_redirect_for_purchase(sale) if has_files?
      send_email(recipient)
    end
  end

  def send_installment_from_workflow_for_follower(follower_id)
    follower = Follower.find_by(id: follower_id)
    return if follower.nil? || follower.deleted? || follower.unconfirmed? # check for nil followers because we removed duplicates that may have been queued

    SentPostEmail.ensure_uniqueness(post: self, email: follower.email, source: follower) do
      recipient = { email: follower.email, follower: }
      recipient[:url_redirect] = generate_url_redirect_for_follower if has_files?
      send_email(recipient)
    end
  end

  def send_installment_from_workflow_for_affiliate_user(affiliate_user_id)
    affiliate_user = User.find_by(id: affiliate_user_id)
    return if affiliate_user.nil?

    SentPostEmail.ensure_uniqueness(post: self, email: affiliate_user.email, source: affiliate_user) do
      recipient = { email: affiliate_user.email, affiliate: affiliate_user }
      recipient[:url_redirect] = generate_url_redirect_for_affiliate if has_files?
      send_email(recipient)
    end
  end

  def subject
    return name if name.present?

    (link.try(:name) || seller.name || "Creator").to_s + " - " + "Update"
  end

  # Product-scoped posts reply to the product's support email (same as receipts).
  # Read the column, not Link#support_email_or_default — that falls back to the
  # product owner, who may not be this post's seller. Audience-wide posts use
  # the seller's account support address.
  def reply_to_email
    link&.support_email.presence || seller.support_or_form_email
  end

  def post_views_count
    installment_events_count.nil? ? 0 : installment_events_count
  end

  def full_url(purchase_id: nil, host: nil)
    return unless slug.present?
    host ||= user.subdomain_with_protocol
    if host.present?
      custom_domain_view_post_url(
        host:,
        slug:,
        purchase_id: purchase_id.presence
      )
    else
      view_post_path(
        username: user.username.presence || user.external_id,
        slug:,
        purchase_id: purchase_id.presence
      )
    end
  end

  def public_page_location(purchase_id: nil)
    return unless slug.present?
    if user.subdomain_with_protocol.present?
      custom_domain_view_post_url(
        host: user.subdomain_with_protocol,
        slug:,
        purchase_id: purchase_id.presence
      )
    else
      view_post_url(
        host: UrlService.domain_with_protocol,
        username: user.username.presence || user.external_id,
        slug:,
        purchase_id: purchase_id.presence
      )
    end
  end

  def generate_url_redirect_for_imported_customer(imported_customer, product: nil)
    return unless imported_customer
    product ||= imported_customer.link
    UrlRedirect.create(installment: self, imported_customer:, link: product)
  end

  def generate_url_redirect_for_subscription(subscription)
    UrlRedirect.create(installment: self, subscription:)
  end

  def generate_url_redirect_for_purchase(purchase)
    UrlRedirect.create(installment: self, purchase:)
  end

  def generate_url_redirect_for_follower
    UrlRedirect.create(installment: self)
  end

  def generate_url_redirect_for_affiliate
    UrlRedirect.create(installment: self)
  end

  def url_redirect(subscription)
    UrlRedirect.where(subscription_id: subscription.id, installment_id: id).first
  end

  def purchase_url_redirect(purchase)
    UrlRedirect.where(purchase_id: purchase.id, installment_id: id).first if purchase
  end

  # The content link to deliver this post to a purchase: an (installment, purchase)
  # redirect when the post carries its own files, otherwise the purchase's existing
  # product download.
  def delivery_url_redirect_for(purchase)
    return purchase.url_redirect unless has_files?

    purchase_url_redirect(purchase) || generate_url_redirect_for_purchase(purchase)
  end

  def imported_customer_url_redirect(imported_customer)
    UrlRedirect.where(imported_customer_id: imported_customer.id, installment_id: id).last
  end

  # Public: Returns the url redirect to be used for follower or audience installments.
  # These two types of installments have one single url redirect that is not tied to any individual follower/purchase.
  def follower_or_audience_url_redirect
    url_redirects.where(purchase_id: nil, subscription_id: nil, imported_customer_id: nil).last
  end

  # NOTE: This method is now only used in one place (PostPresenter), and shouldn't be expected to create any new records:
  # it can be heavily simplified / removed altogether.
  def download_url(subscription, purchase, imported_customer = nil)
    url_redirect = nil
    # workflow installments belonging to a subscription product will include subscription in the parameters and not check
    # purchase_url_redirect which is where the url is. This results in missing 'view attachment' button for some installments
    url_redirect = self.url_redirect(subscription) if subscription.present?

    if url_redirect.nil? && (follower_type? || audience_type? || affiliate_type?) && has_files?
      url_redirect = follower_or_audience_url_redirect
    elsif url_redirect.nil? && purchase.present?
      url_redirect = purchase_url_redirect(purchase)
    elsif imported_customer.present?
      url_redirect = imported_customer_url_redirect(imported_customer)
      return nil if !has_files?

      product_files = link.try(:alive_product_files)
      return nil if !has_files? && (product_files.nil? || product_files.empty?)
    end

    return nil if url_redirect.nil? && !has_files?
    return nil if url_redirect.nil? &&
      subscription.nil? &&
      purchase.nil? &&
      needs_purchase_to_access_content?

    # We turned off the feature where new subscribers get the last update, resulting in some url_redirects not being created.
    # We need to create the url_redirect and return the download_page_url for installments with files. This also protects us from
    # customers getting/seeing an installment without a 'View Attachments' button when it has files.
    if url_redirect.nil?
      url_redirect = if subscription.present?
        generate_url_redirect_for_subscription(subscription)
      else
        generate_url_redirect_for_purchase(purchase)
      end
      url_redirect.download_page_url
    else
      has_files? ? url_redirect.download_page_url : url_redirect.url
    end
  end

  def published?
    published_at.present?
  end

  def display_type
    return "published" if published?

    ready_to_publish? ? "scheduled" : "draft"
  end

  def as_json(options = {})
    return as_json_for_api if options[:api_scopes].present?

    super
  end

  def as_json_for_api(include_audience_count: false)
    state = display_type
    {
      id: external_id,
      subject: name,
      message:,
      audience_type: installment_type,
      product_id: link&.external_id,
      state:,
      published_at:,
      scheduled_at: state == SCHEDULED && installment_rule&.alive? ? installment_rule.to_be_published_at : nil,
      send_emails: send_emails?,
      shown_on_profile: shown_on_profile?,
      filters: api_filters,
      audience_count: include_audience_count ? api_audience_members_count : nil,
      recipients_count: published? ? api_recipients_count : nil,
      url: published? ? public_page_location : nil,
      created_at:,
      updated_at:,
    }
  end

  # The active audience filters, in the names and formats `POST /v2/emails` accepts.
  private def api_filters
    products = {
      bought_products: product_type? && bought_products == [link&.unique_permalink] ? nil : bought_products,
      not_bought_products:,
      waitlisted_products:,
      affiliate_products:,
    }.compact_blank
    permalinks = products.values.flatten.uniq
    ids_by_permalink = permalinks.any? ? Link.where(unique_permalink: permalinks).index_by(&:unique_permalink).transform_values(&:external_id) : {}

    {
      **products.transform_values { |values| values.map { ids_by_permalink[_1] || _1 } },
      bought_variants:,
      not_bought_variants:,
      paid_more_than_cents:,
      paid_less_than_cents:,
      created_after: safe_parse_filter_date(created_after)&.iso8601,
      created_before: safe_parse_filter_date(created_before)&.iso8601,
      not_purchased_since: safe_parse_filter_date(not_purchased_since)&.iso8601,
      bought_from:,
      active_customers_only: ActiveModel::Type::Boolean.new.cast(active_customers_only),
      minimum_license_uses:,
      opened_post_id:,
      not_clicked_post_id:,
    }.compact_blank
  end

  # `skip_content_moderation` is for copy the platform wrote itself (the always-on workflow
  # templates), where the seller is not the author: the check reads the seller's display name
  # and storefront URL inside our own sentence, so a brand that reads as adult got Gumroad's
  # text blocked, the publish rolled back, and the seller never got the workflow (GUMROAD-2E1).
  # It lasts for this save only, so a later edit by the seller is checked as usual.
  #
  # `moderation_precheck` is a result from #precheck_content_moderation, taken before the caller
  # locked anything. It is used only while the name and message still match what was checked;
  # any other content is checked again here.
  def publish!(published_at: nil, skip_content_moderation: false, moderation_precheck: nil, skip_sending_limit: false)
    enforce_user_email_confirmation!
    transcode_videos!
    self.published_at = published_at.presence || Time.current
    self.workflow_installment_published_once_already = true if workflow.present?
    self.publishing = true
    @skip_content_moderation = skip_content_moderation
    @moderation_precheck = moderation_precheck
    previous_skip_sending_limit = self.skip_sending_limit
    self.skip_sending_limit = skip_sending_limit if skip_sending_limit
    begin
      save!
    ensure
      self.publishing = false
      @skip_content_moderation = false
      @moderation_precheck = nil
      self.skip_sending_limit = previous_skip_sending_limit if skip_sending_limit
    end
  end

  ModerationPrecheck = Data.define(:fingerprint, :result)

  # Runs the publish-time content moderation now, so a caller that publishes under a row lock
  # (Workflow#publish!) can do the slow AI calls before it takes the lock, not while holding it.
  def precheck_content_moderation
    return if user&.vip_creator?

    ModerationPrecheck.new(fingerprint: content_moderation_fingerprint, result: ContentModeration::ModerateRecordService.check(self, :post))
  end

  def publishing?
    !!publishing
  end

  def unpublish!(is_unpublished_by_admin: false)
    self.published_at = nil
    self.is_unpublished_by_admin = is_unpublished_by_admin
    save!
  end

  def is_affiliate_product_post?
    !!(affiliate_type? && affiliate_products&.one?)
  end

  def streamable?
    alive_product_files.map(&:filegroup).include?("video")
  end

  def stream_only?
    alive_product_files.all?(&:stream_only?)
  end

  # Posts have no stamped PDFs, so a file that can be zipped also makes the post downloadable.
  def post_archive_buildable?
    files = alive_product_files.select(&:archivable?)
    files.any? && files.sum { _1.size.to_i } <= UpdateProductFilesArchiveWorker::PRODUCT_FILES_ARCHIVE_FILE_SIZE_LIMIT
  end

  # Any alive row (queued, building, ready, too large) means there is nothing to build, except a
  # failed one whose cooldown has passed.
  def post_archive_build_blocked?
    product_files_archives.entity_archives.alive.any? { !_1.failed_rebuild_due? }
  end

  def generate_post_archive!
    return if post_archive_build_blocked? || !post_archive_buildable?

    generate_entity_archive!
  end

  def targeted_at_purchased_item?(purchase)
    return true if product_type? && link_id == purchase.link_id
    return true if variant_type? && purchase.variant_attributes.pluck(:id).include?(base_variant_id)
    return true if bought_products.present? && bought_products.include?(purchase.link.unique_permalink)
    return true if bought_variants.present? && (bought_variants & purchase.variant_attributes.map(&:external_id)).present?

    false
  end

  # Seller-wide posts with no product/variant targeting go to every customer, so
  # they are not "targeted at a purchased item". Memberships (`should_show_all_posts?`)
  # still include them in the buyer's library. Audience filters stay in
  # `purchase_passes_filters`. Exclude `single_recipient_email?` — seller-type
  # with no targeting but private to one purchase; same flag in
  # eligible_purchase? / the emailable-posts scopes.
  def targeted_at_all_seller_customers?
    seller_type? && bought_products.blank? && bought_variants.blank? && !single_recipient_email?
  end

  def passes_member_cancellation_checks?(purchase)
    return true unless member_cancellation_trigger?
    return false if purchase.nil?

    sent_email_info = CreatorContactingCustomersEmailInfo.where(installment_id: id, purchase_id: purchase.id).last

    sent_email_info.present?
  end

  def unique_open_count
    # DDB GetItem is cheap; caching it pins a first-read zero while opens still stream in.
    dynamo_engagement_summary[:open_count]
  end

  # One BatchGetItem for a list of posts, instead of a GetItem round trip per row.
  def self.preload_engagement_summaries!(installments)
    summaries = EmailEngagementDynamoStore.summaries(installments.map(&:id))
    installments.each { _1.dynamo_engagement_summary = summaries[_1.id] }
  end

  # One SUMMARY read serves both counters when a render misses both caches.
  private def dynamo_engagement_summary
    @dynamo_engagement_summary ||= EmailEngagementDynamoStore.summary(id)
  end

  # How many email_infos rows to read at a time when working out who a post was emailed
  # to. A post sent to a six-figure audience has just as many rows, and asking for all of
  # them in one statement is what used to blow past the statement execution cap and kill
  # the resend job. This walk is bounded by the email_infos primary key and only touches
  # that table, so it stays fast at a large chunk size: measured at 11-20ms per chunk
  # against a 350k-recipient post in production.
  EMAIL_INFO_BATCH_SIZE = 10_000

  # Purchase `WHERE id IN (...)` size. Must stay well below EMAIL_INFO_BATCH_SIZE:
  # MySQL's range optimizer (`range_optimizer_max_mem_size`, 8MB here) silently
  # drops the PRIMARY range plan past budget and full-scans `purchases` (~327M
  # rows) until the 120s statement cap. Measured on a 350k post: 2,000 ids still
  # `range`; 2,500 flips to `ALL`. Throughput is flat while the plan holds, so
  # 1,000 leaves ~2x headroom — sparse ids need more ranges and tip sooner.
  PURCHASE_LOOKUP_BATCH_SIZE = 1_000

  # Purchase ids of recipients this post was emailed to, backed by the open-tracking
  # CreatorContactingCustomersEmailInfo rows that are created when a post email is sent.
  def emailed_recipient_purchase_ids
    batched_distinct_purchase_ids(email_infos.where.not(purchase_id: nil))
  end

  # Purchase ids of recipients who have opened this post's email at least once.
  def opened_recipient_purchase_ids
    batched_distinct_purchase_ids(email_infos.where(state: "opened").where.not(purchase_id: nil))
  end

  # Purchase ids of original recipients who have not opened this post's email yet.
  # Only purchase-backed posts (customer/seller/product/variant) have per-recipient open
  # linkage, so this returns an empty array for follower/affiliate posts.
  def unopened_recipient_purchase_ids
    return [] unless seller_or_product_or_variant_type?
    emailed_recipient_purchase_ids - opened_recipient_purchase_ids
  end

  # Emails of original recipients who haven't opened. Matching on email (rather than
  # purchase_id) is the right key because AudienceMember collapses a buyer's multiple
  # purchases into one row keyed by (seller_id, email), so the email_info purchase
  # may not match the audience row's max(purchase_id).
  #
  # An Everyone post is the exception: it addresses followers and affiliates as well as buyers, and
  # only its buyer recipients get purchase-keyed email_infos rows, so it is computed from the post's
  # own sent_post_emails minus Dynamo's per-recipient opens (recorded for every post type).
  def unopened_recipient_emails(deadline: nil)
    return emailed_recipient_emails - dynamo_opened_recipient_emails(deadline:) if audience_type?
    return [] unless seller_or_product_or_variant_type?

    emailed_ids = emailed_recipient_purchase_ids
    return [] if emailed_ids.empty?

    emailed_emails = purchase_emails_for(emailed_ids)
    opened_emails = purchase_emails_for(opened_recipient_purchase_ids)
    (emailed_emails - opened_emails).to_a
  end

  # Emails this post has been sent to, written at the original send's handoff. A non-opener resend
  # only targets a subset of them, so this stays the original recipient set however often it is resent.
  def emailed_recipient_emails
    sent_post_emails.distinct.pluck(:email).compact.map(&:downcase).to_set
  end

  # Emails of the people who have opened this post's email. The Dynamo item names the purchase,
  # follower or affiliate the send addressed, so all three have to be resolved to reach the
  # follower and affiliate recipients an Everyone post has. Named apart from the memoized
  # `opened_recipient_emails(post_external_id)` above, which serves the purchase-keyed filters.
  def dynamo_opened_recipient_emails(deadline: nil)
    ids = EmailEngagementDynamoStore.opened_recipient_ids(id, deadline:)
    emails_for(Purchase, ids[:purchase_ids])
      .merge(emails_for(Follower, ids[:follower_ids]))
      .merge(affiliate_emails_for(ids[:affiliate_ids]))
  end

  # Emails of the people who opened this post's email and never clicked it. A last-day note goes to
  # them: they read the message, so it reached them and interested them, and they did not act on it.
  # Read from the same Dynamo digests as the opens, so buyers, followers and affiliates all count.
  def opened_non_clicker_emails(deadline: nil)
    ids = EmailEngagementDynamoStore.opened_recipient_ids_without_click(id, deadline:)
    emails_for(Purchase, ids[:purchase_ids])
      .merge(emails_for(Follower, ids[:follower_ids]))
      .merge(affiliate_emails_for(ids[:affiliate_ids]))
  end

  # Accepts a precomputed `candidates` list so callers that already have the unopened
  # recipient emails (e.g. the resend preview endpoint) don't pay for the expensive
  # email-diffing pipeline a second time.
  def resendable_to_non_openers_emails(candidates: unopened_recipient_emails)
    candidates = candidates.to_set
    return [] if candidates.empty?

    AudienceMember
      .filter(seller_id:, params: audience_members_filter_params)
      .pluck(:email)
      .map(&:downcase)
      .uniq
      .select { candidates.include?(_1) }
  end

  def unopened_recipients_count(candidates: unopened_recipient_emails)
    resendable_to_non_openers_emails(candidates:).size
  end

  # Whether a "resend to non-openers" blast is applicable to this post. A post whose send
  # expired and never reached anyone has no non-openers.
  def resendable_to_non_openers?
    published? && send_emails? && (seller_or_product_or_variant_type? || audience_type?) && !never_reached_anyone?
  end

  def unique_click_count
    dynamo_engagement_summary[:click_pair_count]
  end

  def clicked_urls
    counts = EmailEngagementDynamoStore.url_click_counts(id)
    return {} if counts.blank?
    counts.sort_by { |_, v| -v }.to_h
  end

  # Public: Returns the percentage of email opens for this installment, or nil if one cannot be calculated.
  def open_rate_percent
    unique_open_count = self.unique_open_count
    total_delivered = customer_count
    return nil if total_delivered.nil?
    return 100 if total_delivered == 0

    unique_open_count / total_delivered.to_f * 100
  end

  # Public: Returns the percentage of email clicks for this installment, or nil if one cannot be calculated.
  def click_rate_percent
    unique_click_count = self.unique_click_count
    total_delivered = customer_count
    return nil if total_delivered.nil?
    return 100 if total_delivered == 0

    unique_click_count / total_delivered.to_f * 100
  end

  private def mobile_delivery_time(purchase)
    emails = CreatorContactingCustomersEmailInfo.with_delivery_time.where(installment_id: id)
    deliveries = emails.where(purchase_id: purchase.id)
    if purchase.subscription_id && !purchase.is_recurring_subscription_charge
      deliveries = deliveries.or(emails.sent_to_customer.where(purchase_id: purchase.paid_renewals_for_mobile_posts.select(:id)))
    end
    action_at_from_email_info(deliveries.last)
  end

  def action_at_for_purchase(purchase)
    action_at_for_purchases([purchase.id])
  end

  def action_at_for_purchases(purchase_ids)
    email_info = CreatorContactingCustomersEmailInfo.where(installment_id: id, purchase_id: purchase_ids).last
    action_at_from_email_info(email_info)
  end

  def action_at_from_email_info(email_info)
    action_at = email_info.present? ? email_info.sent_at || email_info.delivered_at || email_info.opened_at : published_at
    action_at || Time.current
  end

  def increment_total_delivered(by: 1)
    self.class.buffer_delivered_delta(id, by)
  end

  def self.buffer_delivered_delta(installment_id, by)
    by = by.to_i
    return if by == 0

    key = RedisKey.installment_delivered_delta(installment_id)
    begin
      $redis.multi do |redis|
        redis.incrby(key, by)
        redis.expire(key, 2.days.to_i)
        redis.sadd(RedisKey.installment_delivered_delta_ids, installment_id)
      end
    rescue Redis::BaseError, RedisClient::Error
      update_counters installment_id, customer_count: by
      return
    end

    FlushInstallmentDeliveredDeltasJob.perform_async
  rescue Redis::BaseError, RedisClient::Error
    # Buffer already committed; the minute cron will flush. Do not also
    # write through — that double-counts when the cron runs.
    nil
  end

  # Drops pending-set membership only while the delta is drained. An eager
  # SREM would strand an increment that lands mid-flush: the producer's SADD
  # is a no-op while the id is still in the set.
  REMOVE_DELIVERED_DELTA_IF_DRAINED = <<~LUA
    local delta = redis.call('GET', KEYS[1])
    if delta == false or delta == '0' then
      redis.call('DEL', KEYS[1])
      redis.call('SREM', KEYS[2], ARGV[1])
      return 1
    end
    return 0
  LUA

  def self.flush_delivered_deltas!
    ids = $redis.smembers(RedisKey.installment_delivered_delta_ids)
    return if ids.blank?

    ids.each do |installment_id|
      key = RedisKey.installment_delivered_delta(installment_id)
      # Claim before MySQL: GETSET 0 so a crash after UPDATE cannot re-apply
      # the same delta. INCRBY during the UPDATE lands on the zeroed key and
      # the Lua SREM-if-drained leaves that remainder discoverable.
      delta = $redis.getset(key, 0).to_i
      if delta != 0
        begin
          update_counters installment_id, customer_count: delta
        rescue StandardError
          $redis.incrby(key, delta)
          $redis.expire(key, 2.days.to_i)
          raise
        end
      end
      $redis.eval(REMOVE_DELIVERED_DELTA_IF_DRAINED,
                  keys: [key, RedisKey.installment_delivered_delta_ids],
                  argv: [installment_id])
    end
  rescue Redis::BaseError, RedisClient::Error
    nil
  end

  def eligible_purchase_for_user(user)
    # No purchase needed to view content for post sent to followers or audience, so return nil.
    return nil if user.blank? || !needs_purchase_to_access_content?

    purchases = user.purchases.successful_or_preorder_authorization_successful_and_not_refunded_or_chargedback
    return purchases.find_by(id: single_recipient_purchase_id) if single_recipient_email?

    purchases = if installment_type == PRODUCT_TYPE
      purchases.where(link_id:)
    elsif installment_type == VARIANT_TYPE
      user.purchases.where(link_id:).select { |purchase| purchase.variant_attributes.pluck(:id).include?(base_variant_id) }
    elsif installment_type == SELLER_TYPE
      purchases.where(seller_id:)
    end

    purchases && purchases.select { |purchase| purchase_passes_filters(purchase) }.first
  end

  def eligible_purchase?(purchase)
    return true unless needs_purchase_to_access_content?
    return false if purchase.nil?
    # A one-off email is a seller-type post with no audience filters, which would
    # otherwise be viewable by any of the seller's customers. Restrict it to the
    # single purchase it was created for (a durable marker, not delivery telemetry).
    return false if single_recipient_email? && single_recipient_purchase_id.to_i != purchase.id

    is_purchase_relevant = if product_type?
      purchase.link_id == link_id
    elsif variant_type?
      purchase.variant_attributes.pluck(:id).include?(base_variant_id)
    elsif seller_type?
      purchase.seller_id == seller_id
    else
      false
    end

    is_purchase_relevant && purchase_passes_filters(purchase)
  end

  def available_to_mobile_purchase?(purchase)
    return false if purchase.nil? || purchase.seller_id != user.id
    library = Purchase.for_library.not_rental_expired
    deliveries = CreatorContactingCustomersEmailInfo.sent_to_customer.where(installment_id: id)

    # A recurring charge can receive a post, but the signup still controls library access.
    if purchase.is_recurring_subscription_charge
      signup = purchase.subscription.mobile_purchase
      return false unless signup && seller_or_product_or_variant_type?
      return false unless library.can_access_content.exists?(id: signup.id)
      return false unless signup.paid_renewals_for_mobile_posts.exists?(id: purchase.id)

      return deliveries.exists?(purchase_id: purchase.id)
    end

    # The cancellation workflow sends its post after the membership stops granting access.
    if member_cancellation_trigger?
      return false unless purchase.subscription_id && library.exists?(id: purchase.id)
      return false if purchase.stripe_refunded? && !purchase.paid_renewals_for_mobile_posts.exists?

      return deliveries.exists?(purchase_id: purchase.id) || purchase.lists_mobile_post?(self)
    end

    return false unless library.can_access_content.exists?(id: purchase.id)
    return false if purchase.stripe_refunded? && !(purchase.subscription&.alive? && purchase.paid_renewals_for_mobile_posts.exists?)
    return available_to_mobile_audience?(purchase.email) if audience_type?
    return false unless seller_or_product_or_variant_type?

    # A matching product alone cannot prove a workflow ran or a buyer opened an earlier email.
    return true if workflow_id.nil? && !behavior_filtered? && eligible_purchase?(purchase)

    # A buyer can still open an email after the seller changes the audience.
    return true if deliveries.exists?(purchase_id: purchase.id)
    return true if purchase.subscription_id && deliveries.exists?(purchase_id: purchase.paid_renewals_for_mobile_posts.select(:id))

    # The library groups seller posts across purchases at the same address.
    if seller_type? && workflow_id.nil? && !single_recipient_email? && purchase.email.present?
      purchases = Purchase.where(seller_id: purchase.seller_id, email: purchase.email)
                          .all_success_states.not_fully_refunded.not_chargedback_or_chargedback_reversed.not_is_gift_sender_purchase
      return true if deliveries.where(purchase_id: purchases.select(:id)).exists?
    end

    # The library already returns the whole post with the purchase, so the buyer can open it too.
    purchase.lists_mobile_post?(self)
  end

  def available_to_mobile_audience?(email)
    return false if email.blank? || needs_purchase_to_access_content?
    return true if audience_type? && shown_on_profile?
    return true if sent_post_emails.exists?(email:)
    return false if workflow_id.present? || behavior_filtered?

    # Use the same audience as the sender, but only evaluate this reader.
    member_id = AudienceMember.where(seller_id: user.id, email:).pick(:id)
    return false unless member_id

    AudienceMember.filter(seller_id: user.id, ids: [member_id], params: audience_members_filter_params).exists?
  end

  def eligible_imported_customer?(customer)
    return false if customer.importing_user_id != user.id || single_recipient_email?
    return false unless seller_type? || audience_type? || (product_type? && link_id.present? && link_id == customer.link_id)
    return true if sent_post_emails.exists?(email: customer.email)
    return false if workflow_id.present? || behavior_filtered?

    if not_purchased_since.present?
      return false if customer.purchase_date.nil? || customer.purchase_date >= not_purchased_since
      return false if AudienceMember.exists?(seller_id: user.id, email: customer.email, max_purchase_created_at: not_purchased_since..)
    end

    product = customer.link
    return false if product && Array(not_bought_products).include?(product.unique_permalink)

    seller_post_passes_filters(email: customer.email, min_created_at: customer.purchase_date, max_created_at: customer.purchase_date,
                               product_permalinks: [product&.unique_permalink].compact, license_uses: customer.license&.uses)
  end

  def affiliate_product_name
    return unless is_affiliate_product_post?
    Link.find_by(unique_permalink: affiliate_products.first)&.name
  end

  def audience_members_filter_params
    params = {}

    if seller_or_product_or_variant_type?
      params[:type] = "customer"
    elsif follower_type?
      params[:type] = "follower"
    elsif affiliate_type?
      params[:type] = "affiliate"
    end

    params[:bought_product_ids] = seller.products.where(unique_permalink: bought_products).ids if bought_products.present?
    params[:not_bought_product_ids] = seller.products.where(unique_permalink: not_bought_products).ids if not_bought_products.present?
    params[:bought_variant_ids] = bought_variants&.map { ObfuscateIds.decrypt(_1) }
    params[:not_bought_variant_ids] = not_bought_variants&.map { ObfuscateIds.decrypt(_1) }
    params[:paid_more_than_cents] = paid_more_than_cents.presence
    params[:paid_less_than_cents] = paid_less_than_cents.presence
    if seller_or_product_or_variant_type? && ActiveModel::Type::Boolean.new.cast(active_customers_only)
      params[:active_customers_only] = true
    end
    if seller_or_product_or_variant_type? && minimum_license_uses.present?
      license_uses = minimum_license_uses.to_i
      params[:minimum_license_uses] = license_uses if license_uses.positive?
    end
    if (date = safe_parse_filter_date(created_after))
      params[:created_after] = date.in_time_zone(seller.timezone).iso8601
    end
    if (date = safe_parse_filter_date(created_before))
      params[:created_before] = date.in_time_zone(seller.timezone).end_of_day.iso8601
    end
    if (date = safe_parse_filter_date(not_purchased_since))
      params[:not_purchased_since] = date.in_time_zone(seller.timezone).iso8601
    end
    params[:bought_from] = bought_from if bought_from.present?
    params[:affiliate_product_ids] = seller.products.where(unique_permalink: affiliate_products).ids if affiliate_products.present?
    if waitlisted_products.present?
      # An unresolved selection must match nobody: compact_blank! below would drop an empty list and send to every follower.
      params[:waitlisted_product_ids] = seller.products.where(unique_permalink: waitlisted_products).ids.presence || [nil]
    end

    # A post that does not resolve, or an empty opener list, must match nobody: compact_blank!
    # below would drop an empty list and send to everyone, while "" matches nobody.
    params[:include_emails] = opened_recipient_emails(opened_post_id).presence || [""] if opened_post_id.present?

    if not_clicked_post_id.present?
      clicked_emails = clicked_recipient_emails(not_clicked_post_id)
      if clicked_emails.nil?
        params[:include_emails] = [""]
      elsif clicked_emails.any?
        params[:exclude_emails] = clicked_emails
      end
    end

    params.compact_blank!
  end

  # Emails of the buyers who clicked the referenced post's email, or nil when it is not one of
  # the seller's posts. Resolved here, where a saved filter turns into query params, so the
  # count the seller sees and the recipients a blast picks up go through one path.
  def clicked_recipient_emails(post_external_id)
    (@clicked_recipient_emails ||= {})[post_external_id] ||= begin
      post = seller.installments.find_by_external_id(post_external_id)
      post && purchase_emails_for(EmailEngagementDynamoStore.clicked_recipient_purchase_ids(post.id)).to_a
    end
  end

  # Both lists are memoized per instance: each read scans a whole Dynamo partition, and one
  # request, blast or launch card resolves the filters several times.
  def opened_recipient_emails(post_external_id)
    (@opened_recipient_emails ||= {})[post_external_id] ||= begin
      post = seller.installments.find_by_external_id(post_external_id)
      post ? purchase_emails_for(EmailEngagementDynamoStore.opened_recipient_purchase_ids(post.id)).to_a : []
    end
  end

  def audience_members_count(limit = nil)
    AudienceMember.filter_count(seller_id:, params: audience_members_filter_params, limit:)
  end

  def behavior_filtered? = opened_post_id.present? || not_clicked_post_id.present?

  # The count a seller may see, for the saved filters or a per-type split of them; nil when withheld.
  def displayed_audience_members_count(params = audience_members_filter_params)
    count = AudienceMember.filter_count(seller_id:, params:)
    behavior_filtered? && behavior_count_withheld?(count, params) ? nil : count
  end

  # Stored by SendPostBlastEmailsJob against the audience the send went to. A post sent before
  # that was stored is held against today's audience.
  def delivery_counts_withheld?(sent_count = customer_count.to_i)
    return false unless send_emails? && behavior_filtered?
    return json_data["delivery_counts_withheld"] if json_data.key?("delivery_counts_withheld")

    behavior_count_withheld?(sent_count, audience_members_filter_params)
  end

  # A behavior segment is withheld when it, or the part of a wider audience it leaves out, is
  # below the floor: the seller reads the wider count by turning a behavior filter off, so
  # either side can single out a buyer. The block, when given, counts a wider audience's params.
  def behavior_count_withheld?(count, params, &wider_count)
    return true if count < MINIMUM_BEHAVIOR_SEGMENT_SIZE

    wider_count ||= ->(wider_params) { AudienceMember.filter_count(seller_id:, params: wider_params) }
    wider = [params.except(:include_emails, :exclude_emails)]
    wider += [params.except(:include_emails), params.except(:exclude_emails)] if params.key?(:include_emails) && params.key?(:exclude_emails)
    wider.any? { (wider_count.call(_1) - count).in?(1...MINIMUM_BEHAVIOR_SEGMENT_SIZE) }
  end

  # Sending to fewer would single those buyers out, and the sent count would give away the size
  # the composer withholds.
  def behavior_segment_below_floor?
    send_emails? && behavior_filtered? &&
      audience_members_count(MINIMUM_BEHAVIOR_SEGMENT_SIZE) < MINIMUM_BEHAVIOR_SEGMENT_SIZE
  end

  def api_audience_members_count
    displayed_audience_members_count
  rescue StandardError
    nil
  end

  def api_recipients_count
    delivery_counts_withheld? ? nil : customer_count
  rescue StandardError
    nil
  end

  def self.receivable_by_customers_of_product(product:, variant_external_id:)
    product_permalink = product.unique_permalink
    product_variant_external_ids = product.alive_variants.map(&:external_id)

    posts = self.includes(:installment_rule, :seller).alive.published.not_single_recipient_email.where(seller_id: product.user_id).filter do |post|
      post.seller_or_product_or_variant_type? && (
        (post.bought_products.present? && post.bought_products.include?(product_permalink)) ||
        (post.bought_variants.present? && post.bought_variants.any? { product_variant_external_ids.include?(_1) }) ||
        (post.bought_products.blank? && post.bought_variants.blank?)
      )
    end

    if variant_external_id.present?
      posts = posts.filter do |post|
        (post.bought_products.blank? && post.bought_variants.blank?) ||
        (post.bought_products.presence || []).include?(product_permalink) ||
        (post.bought_variants.presence || []).include?(variant_external_id)
      end
    end

    posts.sort_by do |post|
      post.workflow_id.present? && post.installment_rule.present? ? DateTime.current + post.installment_rule.delayed_delivery_time : post.published_at
    end.reverse
  end

  def never_reached_anyone?
    regular = blasts.reject(&:resend?)
    regular.any? { _1.expired_at.present? } && regular.none? { _1.completed_at.present? || _1.first_email_delivered_at.present? }
  end

  def has_been_blasted? = blasts.loaded? ? blasts.any? : blasts.exists?

  # The send whose state the seller sees; resends to non-openers have their own rows.
  def latest_regular_blast = blasts.reject(&:resend?).max_by(&:requested_at)

  # "draft", "scheduled", "published" (live without an email), or the latest blast's delivery status.
  def delivery_state
    if published_at.present?
      blast = latest_regular_blast
      return blast.delivery_status if blast&.requested_at.present?

      return "published"
    end
    return "scheduled" if ready_to_publish?

    "draft"
  end

  def can_be_blasted? = send_emails? && !has_been_blasted?

  def featured_image_url
    # Most posts open with text, and a profile grid asks this of up to 999 posts per render: skip the parse when no figure exists.
    return nil if message.blank? || !message.include?("<figure")

    fragment = Nokogiri::HTML.fragment(message)
    first_element = fragment.element_children.first
    return nil unless first_element&.name == "figure"

    first_element.at_css("img")&.attr("src")
  end

  def message_snippet
    return "" if message.blank?

    # Add spaces between paragraphs and line breaks, so that `Hello<br/>World`
    # becomes `Hello World`.
    spaced_message = message.split(%r{</p>|<br\s*/?>}i).join(" ")

    TextScrubber.plain_text(spaced_message)
      .squish
      .truncate(200, separator: " ", omission: "...")
  end

  def tags
    return [] if message.blank?

    fragment = Nokogiri::HTML.fragment(message)
    last_element = fragment.element_children.last
    return [] unless last_element&.name == "p"

    tags = last_element.content.split
    return [] unless tags.all? { |tag| tag.start_with?("#") }

    tags.map { normalize_tag(it) }.uniq
  end

  def delivery_due?(purchase)
    return true if installment_rule.blank?
    return true if workflow.blank?
    return true unless purchase.subscription&.resubscribed?

    Time.current >= expected_delivery_time(purchase)
  end

  def workflow_delivery_reference_time(purchase)
    subscription = purchase.subscription
    return purchase.created_at unless workflow.present? && subscription.present? && subscription.resubscribed?

    purchase.created_at + (subscription.last_resubscribed_at - subscription.last_deactivated_at)
  end

  class InstallmentInvalid < StandardError
  end

  class PreviewEmailError < StandardError
  end

  def needs_purchase_to_access_content?
    ![AUDIENCE_TYPE, FOLLOWER_TYPE, AFFILIATE_TYPE].include?(installment_type)
  end

  private
    # message, no name or file is ok
    # if name or file, then need the other
    def message_must_be_provided
      errors.add(:base, "Please include a message as part of the update.") if scrubbed_message.blank?
    end

    def scrubbed_message
      # Default empty message from TipTap editor is "<p><br></p>", so we need check the scrubbed version of the message for validation
      scrubber = Rails::HTML::TargetScrubber.new
      scrubber.tags = %w[br p]
      sanitize(message, scrubber:)
    end

    def validate_call_to_action_url_and_text
      return unless call_to_action_url.present? || call_to_action_text.present?

      errors.add(:base, "Please enter text for your call to action.") if call_to_action_text.blank?
      errors.add(:base, "Please provide a valid URL for your call to action.") unless call_to_action_url.present? && call_to_action_url =~ /\A#{URI.regexp([%w[http https]])}\z/
    end

    def expected_delivery_time(sale)
      return sale.created_at unless installment_rule.present?

      workflow_delivery_reference_time(sale) + installment_rule.delayed_delivery_time
    end

    def validate_sending_limit_for_sellers
      return unless send_emails
      return if deleted_at.present?
      return if abandoned_cart_type?
      return if single_recipient_email?
      return if user.email_sending_override_active?
      return if skip_sending_limit

      if audience_members_count(SENDING_LIMIT + 1) > SENDING_LIMIT && user.sales_cents_total < MINIMUM_SALES_CENTS_VALUE
        # Plain text only: this message is shown in surfaces that render it as text (the Inertia
        # flash toast, the emails JSON APIs), where an anchor tag arrived as visible raw markup.
        errors.add(:base, "Sorry, you cannot send out more than #{SENDING_LIMIT} emails until you have $#{MINIMUM_SALES_CENTS_VALUE / 100} in total earnings.")
      end
    end

    def validate_channel
      return if shown_on_profile.present? || send_emails.present?
      errors.add(:base, "Please set at least one channel for your update.")
    end

    def published_at_cannot_be_in_the_future
      return if published_at.blank?
      return if published_at <= Time.current

      errors.add(:base, "Please enter a publish date in the past.")
    end

    # This gives the FriendlyId gem a candidate of slugs in
    # increasing order of specificity if there is duplication
    def slug_candidates
      [
        :name,
        [:name, :id]
      ]
    end

    def shown_on_profile_only_for_confirmed_users
      return if !shown_on_profile? || seller.confirmed?

      errors.add(:base, "Please confirm your email before creating a public post.")
    end

    def enforce_user_email_confirmation!
      return if user.confirmed?

      errors.add(:base, "You have to confirm your email address before you can do that.")
      raise InstallmentInvalid, "You have to confirm your email address before you can do that."
    end

    # Start from this installment's email_infos. The old email+seller pluck scanned
    # every purchase for the buyer on each of ~100k workers.
    def already_emailed_workflow_purchase?(sale, subscription_scope: :no_or_active_subscription)
      purchase_scope = Purchase.where(email: sale.email, seller_id: sale.seller_id)
                               .all_success_states
                               .public_send(subscription_scope)
                               .not_fully_refunded
                               .not_chargedback_or_chargedback_reversed
      CreatorContactingCustomersEmailInfo.where(installment_id: id).joins(:purchase).merge(purchase_scope).exists?
    end

    def send_email(recipient)
      cache_key = "post_sendgrid_api:post:#{id}-#{updated_at}-#{REVISION}"
      cache = Rails.cache.read(cache_key) || {}
      args = { post: self, recipients: [recipient], cache: }
      admission = FeatureAnnouncementNewsletterCutover.handoff_admission_for(self)
      args[:handoff_admission] = admission if admission
      # A follow that ended after the worker checked it is withheld at the handoff, which isn't a send either.
      args[:on_withheld] = ->(_) { SentPostEmail.where(post_id: id, email: recipient[:email]).delete_all } if recipient[:follower]
      PostEmailApi.process(**args)
      Rails.cache.write(cache_key, cache)
    rescue FeatureAnnouncementNewsletterCutover::Retired, FeatureAnnouncementNewsletterCutover::AdmissionTimeout, PostFollowerHandoff::LockUnavailable
      # Refused or timed out before the provider saw it, so the claim SentPostEmail.ensure_uniqueness committed
      # isn't a send.
      SentPostEmail.where(post_id: id, email: recipient[:email]).delete_all
      raise
    end

    # What the moderation of a post reads: its name, its message, and the seller (whose own URLs are
    # left out of the text). A precheck is reused only while all three are unchanged.
    def content_moderation_fingerprint
      Digest::SHA256.hexdigest([user&.id, name, message].to_json)
    end

    def content_moderation_check
      return if @skip_content_moderation
      return if user&.vip_creator?

      result = if @moderation_precheck&.fingerprint == content_moderation_fingerprint
        @moderation_precheck.result
      else
        ContentModeration::ModerateRecordService.check(self, :post)
      end
      return if result.passed

      # Workflows publish all their emails in one action, so the error must
      # name the flagged one — otherwise the seller has no way to tell which
      # of their emails to fix.
      noun = workflow_id.present? ? "email" : "post"
      errors.add(:base, ContentModeration::ModerateRecordService.seller_message(result.reasons, noun, title: name, empty_storefront: result.empty_storefront))
    end

    def normalize_tag(raw)
      raw.delete_prefix("#")
        .gsub(/([^[:alnum:]\s])/, ' \1 ')
        .squish
        .titleize
    end

    # Collects the distinct purchase ids of an email_infos scope without asking the
    # database for every row in one statement. `in_batches` walks the table by primary
    # key, so each statement touches at most EMAIL_INFO_BATCH_SIZE rows and finishes
    # quickly even when the post was emailed to hundreds of thousands of people.
    # De-duplication happens in Ruby because DISTINCT across the whole table is exactly
    # the expensive part we're avoiding.
    def batched_distinct_purchase_ids(scope)
      ids = Set.new
      scope.in_batches(of: EMAIL_INFO_BATCH_SIZE) do |batch|
        ids.merge(batch.pluck(:purchase_id))
      end
      ids.to_a
    end

    # Downcased emails for the given purchase ids, looked up in chunks so a six-figure
    # id list becomes many small `WHERE id IN (...)` statements instead of one enormous
    # one. The chunk size is deliberately much smaller than the one above — see the
    # comment on PURCHASE_LOOKUP_BATCH_SIZE for why an oversized `IN` list makes MySQL
    # quietly abandon the primary key and scan the entire purchases table. Returns a Set
    # because every caller only needs membership/difference.
    def purchase_emails_for(purchase_ids)
      emails_for(Purchase, purchase_ids)
    end

    # Same chunked lookup for any record whose email a Dynamo engagement item can name
    # (a purchase, a follower, or the user behind an affiliate).
    # An affiliate recipient is addressed by its Affiliate row id (post_blast_sending builds
    # `Affiliate.new(id: member.affiliate_id)`), and that row's address is its affiliate user's.
    def affiliate_emails_for(ids)
      emails = Set.new
      ids.each_slice(PURCHASE_LOOKUP_BATCH_SIZE) do |ids_slice|
        Affiliate.where(id: ids_slice).includes(:affiliate_user).each do |affiliate|
          email = affiliate.affiliate_user&.email
          emails << email.downcase if email.present?
        end
      end
      emails
    end

    def emails_for(relation, ids)
      emails = Set.new
      ids.each_slice(PURCHASE_LOOKUP_BATCH_SIZE) do |ids_slice|
        emails.merge(relation.where(id: ids_slice).pluck(:email).compact.map(&:downcase))
      end
      emails
    end
end
