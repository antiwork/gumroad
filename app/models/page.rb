# frozen_string_literal: true

# A custom page on a seller's storefront (or, for products, the product page
# takeover — the original use of this table).
#
# Two kinds of rows:
#
# - The ROOT page (slug is NULL): the original one-per-owner custom HTML
#   takeover. For a user it replaces the whole profile; for a product it
#   replaces the product page. There is at most one per owner.
# - SLUGGED pages (first-class Pages, gumroad-private#1047): additional pages a
#   seller publishes under their storefront at /<slug>. Each has a title and
#   either rich text `content` (written in the in-app editor) or `custom_html`
#   (a full-HTML takeover pushed by an agent or the CLI). Only users have
#   slugged pages.
class Page < ApplicationRecord
  # Set on the candidate the dry-run preview endpoints validate (never saved),
  # so moderation reports the verdict to the caller without recording an admin
  # note about a page that was never published.
  attr_accessor :moderation_preview

  MAX_CUSTOM_HTML_LENGTH = 500_000
  MAX_CUSTOM_HTML_FIELDS = 5_000
  MAX_CARD_DESCRIPTION_BYTES = 1_000_000
  FORM_FIELD_TAGS = %w[input textarea select].freeze
  FORM_FIELD_TOKEN_PATTERN = /<\s*(?:input|textarea|select)\b|\bcontenteditable\b|\brole\s*=\s*["']?textbox\b/i
  MAX_CONTENT_LENGTH = 500_000
  MAX_TITLE_LENGTH = 255
  MAX_SLUG_LENGTH = 100
  MAX_SLUG_RETRIES = 3
  # Roughly what a search result shows before it cuts the text off.
  MAX_SEO_TITLE_LENGTH = 70
  MAX_SEO_DESCRIPTION_LENGTH = 320
  NONPAYMENT_CARD_PATTERN = %r{
    \A(?:[[:word:]]+\[)?[[:space:]]*(?:please[[:space:]]+)?(?:enter[[:space:]]+)?(?:your[[:space:]]+)?
    (?:gift|library|membership)[[:space:]_./-]*card[[:space:]_./\[\]-]*(?:number|num|no)
    (?:[[:space:]]*\(optional\))?[[:space:]:*\]]*\z
  }ix
  CARD_FIELD_PATTERN = %r{
    card[[:space:]\p{Z}\p{Cf}_\[\].:/-]*number |
    card[[:space:]\p{Z}\p{Cf}_\[\].:/-]*(?:no|num)(?:(?![[:alpha:]])|(?-i:[A-Z])|input|field|value) |
    (?:credit|debit)[[:space:]\p{Z}\p{Cf}_\[\].:/-]*card |
    cvv | cvc |
    cc[[:space:]\p{Z}\p{Cf}_\[\].:/-]*(?:number|num(?:(?![[:alpha:]])|(?-i:[A-Z])|input|field|value)|csc)
  }ix
  CARD_CAPTION_PATTERN = /\A(?:please)?(?:enter|provide|type)?(?:your|the)?(?:card(?:number|no|num)|(?:credit|debit)card(?:number)?|cvv2?|cvc2?|cc(?:number|num|csc))\z/i
  # Also the text of a payment choice or a heading, so it is a caption only right beside a field.
  CARD_KIND_PATTERN = /(?:credit|debit)card\z/i
  # Longer than any text CARD_CAPTION_PATTERN matches.
  MAX_CAPTION_TEXT_LENGTH = 50

  # Slugs serve at the root of the username subdomain and custom domains, so
  # they must never shadow a path those domains already route. Keep this list
  # aligned with the storefront routes in config/routes.rb (root-domain
  # `/:username/...` routes and the UserCustomDomainConstraint block).
  #
  # "profile" is reserved for a different reason: the pages management UI uses
  # /pages/profile as the special entry for the seller's pinned profile page
  # (see PagesController#set_page), so a real page with that slug would be
  # unreachable from the UI.
  RESERVED_SLUGS = %w[
    affiliate_requests affiliates braintree checkout coffee confirm confirm-redirect
    consumption_analytics d edit follow integrations l landing library media_locations
    p pages posts posts_paginated product_reviews products profile purchases r read s
    save_to_library signup subscribe subscribe_preview updates wishlists zip
  ].freeze

  belongs_to :pageable, polymorphic: true, touch: true

  validates :custom_html, length: { maximum: MAX_CUSTOM_HTML_LENGTH }
  validates :content, length: { maximum: MAX_CONTENT_LENGTH }

  normalizes :seo_title, :seo_description, with: -> { _1.squish.presence }
  validates :seo_title, length: { maximum: MAX_SEO_TITLE_LENGTH }
  validates :seo_description, length: { maximum: MAX_SEO_DESCRIPTION_LENGTH }

  with_options if: :slugged? do
    validates :title, presence: true, length: { maximum: MAX_TITLE_LENGTH }
    validates :slug, length: { maximum: MAX_SLUG_LENGTH },
                     format: { with: /\A[a-z0-9]+(-[a-z0-9]+)*\z/, message: "can only contain lowercase letters, numbers, and hyphens" },
                     exclusion: { in: RESERVED_SLUGS, message: "is reserved" },
                     uniqueness: { scope: [:pageable_type, :pageable_id] }
    validates :pageable_type, inclusion: { in: %w[User], message: "can't have slugged pages" }
  end

  # The database enforces one root page per owner through
  # index_pages_on_pageable_and_root_marker; this check only turns the common
  # case into a validation error instead of ActiveRecord::RecordNotUnique.
  validate :only_one_root_page, unless: :slugged?

  # Safety net so every save path (internal dashboard, API v2, model writes)
  # ends up sanitized. The API v2 controller still calls sanitize_with_report
  # ahead of time so it can return the report; that's idempotent with this.
  before_save :sanitize_html
  validate :reject_card_collection_fields, if: -> { custom_html_changed? && custom_html.present? && custom_html.length <= MAX_CUSTOM_HTML_LENGTH }

  # Only on a content change: a page is touched by unrelated saves (a slug
  # rename, a `touch` from its owner) and re-moderating those would spend a
  # model call to re-read text that already passed.
  validate :content_moderation_check, if: -> { custom_html_changed? || content_changed? || title_changed? || seo_title_changed? || seo_description_changed? }

  scope :roots, -> { where(slug: nil) }
  scope :slugged, -> { where.not(slug: nil) }

  # The root page is the whole-surface custom HTML takeover; slugged pages are
  # the first-class Pages entries that hang off the storefront at /<slug>.
  def slugged?
    slug.present?
  end

  # Builds a URL slug from a page title, shared by the management UI and the
  # API so both create paths follow the same rules: parameterize the title,
  # fall back to "page" when the title has no URL-safe characters, and append
  # a number when the slug is already taken (or reserved) for this owner.
  #
  # Titles can be up to MAX_TITLE_LENGTH (255) characters while slugs max out
  # at MAX_SLUG_LENGTH (100), so the base is truncated before any collision
  # checks — otherwise a long-but-valid title would generate a slug the length
  # validation rejects and the create would fail instead of succeeding.
  def self.generate_slug_for(owner, title)
    base = title.to_s.parameterize
    base = "page" if base.blank?
    base = truncate_slug(base, MAX_SLUG_LENGTH)
    return base unless slug_taken_for?(owner, base)

    (2..).each do |n|
      suffix = "-#{n}"
      # Re-truncate so the numbered candidate also fits within the limit even
      # when the base already uses the full length.
      candidate = truncate_slug(base, MAX_SLUG_LENGTH - suffix.length) + suffix
      return candidate unless slug_taken_for?(owner, candidate)
    end
  end

  def self.slug_taken_for?(owner, slug)
    RESERVED_SLUGS.include?(slug) || owner.pages.exists?(slug:)
  end

  # Saves a new slugged page, recovering when the INSERT loses a slug race.
  #
  # The uniqueness validation is a SELECT, so two creates for the same slug
  # (the same explicit slug posted twice, or two tabs) can both pass it and
  # then collide on index_pages_on_pageable_and_slug; the validation read can
  # also be served by a replica that has not caught up yet. A slug derived
  # from the title is re-derived against the primary and tried again; an
  # explicit slug the caller asked for is reported as the ordinary "has
  # already been taken" validation error so the caller answers the way it does
  # for any other invalid page. Any other unique index re-raises.
  def save_with_unique_slug(explicit_slug: false)
    retries = 0
    begin
      save
    rescue ActiveRecord::RecordNotUnique => e
      raise unless e.message.include?("index_pages_on_pageable_and_slug")

      if explicit_slug || (retries += 1) > MAX_SLUG_RETRIES
        errors.add(:slug, :taken)
        false
      else
        self.slug = ApplicationRecord.connected_to(role: :writing) { self.class.generate_slug_for(pageable, title) }
        retry
      end
    end
  end

  # Cuts a slug down to `max` characters without leaving a trailing hyphen
  # (the slug format validation rejects trailing hyphens, and a cut can land
  # in the middle of a word boundary like "my-long-...-").
  def self.truncate_slug(slug, max)
    slug[0, max].sub(/-+\z/, "")
  end
  private_class_method :truncate_slug

  def to_param
    slug
  end

  # The owning seller. A page hangs off a user (their storefront) or a product
  # (its landing page takeover). Public because the moderation extractor and
  # service both need it, and three copies of the expression would mean a future
  # pageable type has to be remembered in three places.
  def seller
    pageable.is_a?(User) ? pageable : pageable.try(:user)
  end

  private
    # A seller page can run scripts, but it must not ask buyers for card details.
    # Inspect parsed fields as well as their labels so API, editor and preview
    # saves all reject the same form before it can be published.
    def reject_card_collection_fields
      # Bound a form-field flood before any DOM parsing or sanitizer traversal.
      field_tokens = 0
      custom_html.scan(FORM_FIELD_TOKEN_PATTERN) do
        field_tokens += 1
        break if field_tokens > MAX_CUSTOM_HTML_FIELDS
      end
      if field_tokens > MAX_CUSTOM_HTML_FIELDS
        errors.add(:custom_html, "cannot contain more than 5,000 editable fields")
        return
      end

      # The stored HTML is sanitized after validation; inspect that same form
      # so a tag removed on save cannot hide an adjacent card caption.
      fragment = Nokogiri::HTML5.fragment(Ai::PageSanitizer.sanitize(custom_html))
      fragment.xpath(".//comment()").remove
      fragment.css("script, style, link").remove
      # Template fields can be rendered by JavaScript. Check them with their
      # original labels, then remove templates so their hidden contents cannot
      # mask a visible caption beside an ordinary field.
      templates = fragment.css("template")
      result = card_collection_result(fragment, template_fields_only: true) if templates.any?
      unless result
        templates.remove
        result = card_collection_result(fragment)
      end
      if result == :limit
        errors.add(:custom_html, "contains too much form label text")
      elsif result == :card
        errors.add(:custom_html, "cannot collect card numbers or security codes")
      end
    end

    def card_collection_result(fragment, template_fields_only: false)
      labels = Hash.new { |hash, id| hash[id] = [] }
      nodes_by_id = Hash.new { |hash, id| hash[id] = [] }
      fields = []
      fragment.xpath(".//*").each do |node|
        labels[node["for"]] << node if node.name == "label" && node.attribute("for")
        nodes_by_id[node["id"]] << node if node.attribute("id")
        fields << node if FORM_FIELD_TAGS.include?(node.name) || node.attribute("contenteditable") || node["role"] == "textbox"
      end
      fields.select! { _1.ancestors.any? { |ancestor| ancestor.name == "template" } } if template_fields_only
      description_bytes_left = MAX_CARD_DESCRIPTION_BYTES
      description_limit_exceeded = false
      match_cache = {}.compare_by_identity
      card_description = lambda do |source|
        next false if source.nil?
        next match_cache[source] if match_cache.key?(source)

        text = source.is_a?(Nokogiri::XML::Node) ? source.text : source.to_s
        description_bytes_left -= text.bytesize
        if description_bytes_left.negative?
          description_limit_exceeded = true
          true
        else
          # Only plain text can identify a nonpayment card. A nested element can hide part of a label.
          plain = !source.is_a?(Nokogiri::XML::Node) || source.element_children.all? { FORM_FIELD_TAGS.include?(_1.name) && _1.children.empty? }
          match_cache[source] = text.match?(CARD_FIELD_PATTERN) && !(plain && text.match?(NONPAYMENT_CARD_PATTERN))
        end
      end
      label_match_by_id = {}
      aria_match_by_id = {}
      caption_cache = {}.compare_by_identity
      caption_text_cache = {}.compare_by_identity
      has_card_field = fields.any? do |field|
        next false if !FORM_FIELD_TAGS.include?(field.name) && field["contenteditable"].to_s.casecmp("false").zero? && field["role"] != "textbox"

        next true if %w[name id label aria-label placeholder autocomplete title].any? { card_description.call(field[_1]) }

        id = field["id"]
        if id.present?
          label_match_by_id[id] = labels.fetch(id, []).any? { card_description.call(_1) } unless label_match_by_id.key?(id)
          next true if label_match_by_id[id]
        end

        next true if %w[aria-labelledby aria-describedby].any? do |attribute|
          field[attribute].to_s.split.uniq.any? do |reference|
            aria_match_by_id[reference] = nodes_by_id.fetch(reference, []).any? { card_description.call(_1) } unless aria_match_by_id.key?(reference)
            aria_match_by_id[reference]
          end
        end

        ancestor_label = field.parent
        ancestor_label = ancestor_label.parent until ancestor_label.nil? || ancestor_label.name == "label"
        next true if ancestor_label && card_description.call(ancestor_label)
        next true if (field.attribute("contenteditable") || field["role"] == "textbox") && card_description.call(field)

        card_field_caption?(field, caption_cache, caption_text_cache)
      end
      return :limit if description_limit_exceeded

      :card if has_card_field
    end

    # The caption is the nearest text before the field, looking past blank siblings
    # (`<br>`, a required marker) and out of the elements that wrap it. Every node
    # on the way shares the answer, so it is cached to visit each node once.
    def card_field_caption?(field, cache, text_cache)
      beside = field.previous_sibling
      beside = beside.previous_sibling while beside&.text? && beside.text.match?(/\A[[:space:]\p{Z}\p{Cf}]*\z/)
      return true if beside && caption_text(beside, text_cache).match?(CARD_CAPTION_PATTERN)

      visited = []
      node = field
      answer = nil
      while answer.nil?
        break answer = cache[node] if cache.key?(node)

        visited << node
        if (sibling = node.previous_sibling)
          text = caption_text(sibling, text_cache)
          text.empty? ? node = sibling : answer = text.match?(CARD_CAPTION_PATTERN) && !text.match?(CARD_KIND_PATTERN)
        elsif node.parent&.element?
          node = node.parent
        else
          answer = false
        end
      end
      visited.each { cache[_1] = answer }
      answer
    end

    # Text without spacing and punctuation, cut where it is already too long to match.
    # Cached per node, so nested wrappers do not read the same text again.
    def caption_text(node, cache)
      cache[node] ||= if node.children.empty?
        node.text.gsub(%r{[[:space:]\p{Z}\p{Cf}_\[\]:*./-]}, "").first(MAX_CAPTION_TEXT_LENGTH)
      else
        node.children.each_with_object(+"") do |child, text|
          text << caption_text(child, cache) if text.length < MAX_CAPTION_TEXT_LENGTH
        end
      end
    end

    def sanitize_html
      self.custom_html = custom_html.nil? ? nil : Ai::PageSanitizer.sanitize(custom_html).presence
      self.content = content.nil? ? nil : Pages::RichContentSanitizer.sanitize(content)
    end

    # Runs on the HTML as submitted, before `sanitize_html` rewrites it: what a
    # page SAYS is unchanged by sanitization. This reads the submitted document
    # on the slugged-pages API and the dashboard (which assign raw input), so
    # text hidden in a tag the sanitizer would have dropped is still seen; the
    # root-page writers (Pages::CustomHtmlWriter, the products API) assign
    # already-sanitized HTML, so there moderation and the previews agree.
    def content_moderation_check
      return if seller&.vip_creator?
      # Taking a page DOWN is never a publish, so it must not depend on the
      # moderation service being reachable — otherwise an OpenAI outage stops a
      # seller removing the very copy that got them flagged. The extractor's
      # "Title: " prefix means a blanked page is not blank text, so the service's
      # own blank short-circuit can't cover this. A slugged page left with only a
      # title is still published (the title renders in the page list), so it is
      # still moderated.
      return if custom_html.blank? && content.blank? && title.blank?

      # A title-only save cannot introduce or remove an image, so it moderates the
      # text and leaves the images alone. Without this a rename re-runs the whole
      # image phase, and on a page that predates the image budget it is rejected
      # for a size it is not changing — trapping the rename on a page that is
      # already live.
      images_unchanged = persisted? && !custom_html_changed? && !content_changed?
      result = ContentModeration::ModerateRecordService.check(self, :page, skip_images: images_unchanged)
      return if result.passed

      # On :base, like products and posts: the message is a whole sentence naming
      # the page, so an attribute prefix from `full_message` would read wrong.
      # The dry-run preview endpoints therefore have to read :base too, or a page
      # the real write rejects would preview as publishable.
      errors.add(:base, ContentModeration::ModerateRecordService.seller_message(result.reasons, "page", title: title, empty_storefront: result.empty_storefront))
    end

    def only_one_root_page
      scope = Page.roots.where(pageable_type:, pageable_id:)
      scope = scope.where.not(id:) if persisted?
      # A plain read, never `.lock`: a locking read of a missing row takes a gap
      # lock on the index range the new row would land in, and that range is
      # shared by owners with neighbouring ids, so two unrelated saves each
      # blocked the other's INSERT and deadlocked. Two saves that race for the
      # same owner can both pass this read; the unique index then rejects the
      # second INSERT.
      errors.add(:slug, "can't be blank — this account already has a root page") if scope.exists?
    end
end
