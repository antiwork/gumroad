# frozen_string_literal: true

# Runs server-side at render time so crawlers and link previewers see real
# product values, not placeholders. Unknown markers pass through unchanged
# so the agent's fallback text renders instead of breaking the page.
class Pages::Interpolator
  # Values under these keys are already-sanitized HTML fragments, not plain text — the
  # interpolate loop below must write them raw instead of through ERB::Util.h, or the
  # allowlisted tags would render as literal text instead of markup.
  RAW_HTML_FIELDS = %w[description refund-policy-fine-print].freeze

  # HTML5 forbids block content (p/h1-h3/ul) inside these phrasing-content elements — a browser
  # auto-closes the marker on the first nested block tag, so a seller's <p data-gumroad-field=
  # "description"> would silently lose its own wrapper (and any CSS scoped to it) the moment the
  # description has more than one paragraph. Unwrap the marker instead of nesting into it when
  # both conditions hold; see the block-tag check below.
  PHRASING_ONLY_MARKER_TAGS = %w[p span a em strong b i small label].freeze

  # Kept narrow: enough to preserve a description's paragraph/heading/list structure and
  # inline emphasis without turning this marker into a second copy of Ai::PageSanitizer's
  # much larger custom-HTML allowlist.
  DESCRIPTION_SANITIZE_OPTIONS = { tags: %w[p br h1 h2 h3 strong em ul li a], attributes: %w[href] }.freeze

  # The block-level subset of DESCRIPTION_SANITIZE_OPTIONS' tags — what triggers the
  # PHRASING_ONLY_MARKER_TAGS unwrap above. br/strong/em/li/a are inline or only ever nested,
  # so they can't invalidate a phrasing-only marker on their own.
  DESCRIPTION_BLOCK_TAGS = /<(?:p|h1|h2|h3|ul)[\s>]/

  FIELDS = {
    "name" => ->(product) { product.name.to_s },
    # full_sanitizer strips every tag with no inserted breaks, collapsing a multi-paragraph
    # description into one run-on sentence — sanitize with an allowlist instead so paragraph/
    # heading/list structure survives.
    "description" => ->(product) { ActionController::Base.helpers.sanitize(product.description.to_s, **DESCRIPTION_SANITIZE_OPTIONS) },
  }.freeze

  # The price a first-time buyer is charged. Both are answered from one Pages::ProductPriceQuote, so
  # the amount carries the discount the visitor's URL code earns and the native /l/ page auto-applies
  # (BestOfferCodeService, ProductPresenter::Card); the plain set price here would disagree with the
  # page this markup replaces. "original-price" is the pre-discount amount, present only while
  # something comes off — write nothing inside that element and it stays empty at full price.
  PRICE_FIELDS = %w[price original-price].freeze

  # Both fields read the summary that interpolate computes at most once per render.
  REVIEW_FIELDS = {
    # Trailing ".0" is stripped because the native page renders the rating as a JSON number,
    # where 4.0 prints as "4".
    "rating" => ->(summary) { summary.fetch(:average).to_s.delete_suffix(".0") },
    "review-count" => ->(summary) { summary.fetch(:count).to_s },
  }.freeze

  # The refund policy the native page shows (ProductPresenter::RefundPolicyProps), read at most
  # once per render. With no policy both fields are nil, so the element keeps whatever the seller
  # wrote inside it as a fallback, the same way the review fields do.
  REFUND_POLICY_FIELDS = {
    "refund-policy" => ->(policy) { policy[:title].presence },
    # simple_format output, narrowed to the description allowlist so the fine print keeps its
    # paragraphs and line breaks and nothing else.
    "refund-policy-fine-print" => ->(policy) do
      ActionController::Base.helpers.sanitize(policy[:fine_print].to_s, **DESCRIPTION_SANITIZE_OPTIONS).presence
    end,
  }.freeze

  def self.review_summary(product)
    return unless product.display_product_reviews?

    stats = product.rating_stats
    return if stats[:count].zero?

    stats
  end

  PROFILE_FIELDS = {
    "name" => ->(user) { user.name_or_username.to_s },
    "bio" => ->(user) { user.bio.to_s }
  }.freeze

  # Fields a profile page can ask for about ONE product, via data-gumroad-product="<permalink>"
  # alongside data-gumroad-field. Values come from the per-request Pages::ProductPrices payload,
  # so "price" is visitor-localized where checkout can settle in that currency and "currency"
  # names the currency that price is in. "original-price" is the pre-discount amount, present
  # only while a default offer code discounts the product — write nothing inside that element
  # and it stays empty when there is no sale.
  PRODUCT_PRICE_FIELDS = {
    "price" => ->(entry) { entry[:price] },
    "original-price" => ->(entry) { entry[:original_price] },
    # Uppercased for markup: this surface is display text, where ISO codes read as "EUR". The
    # JSON blob keeps the lowercase code for scripts, matching gumroad-data conventions.
    "currency" => ->(entry) { entry[:currency_code].to_s.upcase.presence },
  }.freeze

  # data-gumroad-option scopes a price to one option by the same name the buy button takes
  # (Pages::BuyButtonParams#variant), so blank means "no option" there and here alike.
  def self.option_name(node)
    node["data-gumroad-option"].presence
  end

  # The price quote one marker reads. nil means "leave the author's own text alone": the marker
  # names an option this product does not have, and quoting the plain product price there would
  # misquote a price the page's own buy button cannot reach.
  def self.quote_for(node, product:, offer_code:, option_prices:, ppp_details: nil)
    entry = nil
    if (option = option_name(node))
      entry = option_prices.call.find { |candidate| candidate[:name] == option }
      return if entry.nil?
    end
    Pages::ProductPriceQuote.for(product, offer_code:, option: entry, ppp_details:)
  end

  # Profiles have no buy affordance, so profile interpolation only fills in
  # display fields — no buy-button validation or ?wanted=true href rewriting.
  #
  # `prices` is a Pages::ProductPrices payload keyed by product permalink. It arrives per request
  # (never from the per-seller profile cache), which is what lets a profile page show a price that
  # is both visitor-localized and current: an element carrying data-gumroad-product plus
  # data-gumroad-field="price" gets that product's price written into it on every render.
  def self.interpolate_profile(html, profile:, prices: {})
    return html if html.blank?

    fragment = Loofah.fragment(html)
    fragment.css("[data-gumroad-field]").each do |node|
      field = node["data-gumroad-field"]
      permalink = node["data-gumroad-product"]
      # A data-gumroad-product attribute means the element is asking about one product, so the
      # user-level fields must not answer it — otherwise <span data-gumroad-product="x"
      # data-gumroad-field="name"> would render the seller's name inside a product card.
      # Presence of the attribute is what scopes, even valueless: the preview listener excludes
      # any node carrying it, so an empty marker answered by a profile field would make the
      # published page and the live preview disagree.
      unless permalink.nil?
        entry = prices[permalink]
        if entry && (option = option_name(node))
          entry = entry[:options]&.find { |candidate| candidate[:name] == option }
        end
        handler = PRODUCT_PRICE_FIELDS[field]
        value = entry && handler ? handler.call(entry) : nil
        # An unknown permalink or field leaves the element untouched, so whatever the page wrote
        # inside it still shows. Blanking it would turn a typo into a card with no price at all.
        node.inner_html = ERB::Util.h(value.to_s) if value.present?
      else
        handler = PROFILE_FIELDS[field]
        node.inner_html = ERB::Util.h(handler.call(profile)) if handler
      end
    end
    fragment.to_html
  end

  def self.interpolate(html, product:, offer_code: nil, visitor_ip: nil)
    return html if html.blank?

    fragment = Loofah.fragment(html)

    # :unloaded, not nil, because nil is the meaningful "reviews hidden or none yet" result and
    # must be memoized too.
    summary = :unloaded
    refund_policy = :unloaded
    option_prices = nil
    # Price markers are answered from one quote per option, so a page repeating the price, or
    # asking for both the price and the pre-discount original, prices each product once.
    quotes = {}
    ppp_details = visitor_ip ? :unloaded : nil

    fragment.css("[data-gumroad-field]").each do |node|
      field = node["data-gumroad-field"]
      if PRICE_FIELDS.include?(field)
        ppp_details = product.ppp_details(visitor_ip) if ppp_details == :unloaded
        option = option_name(node)
        quote = quotes.fetch(option.to_s) do
          quotes[option.to_s] = quote_for(node, product:, offer_code:, ppp_details:, option_prices: -> { option_prices ||= product.option_prices })
        end
        # An option the product lacks (a typo, a deleted version) keeps the element's own text
        # rather than falling back to the product price, which would misquote that option.
        value = quote && quote[field == "price" ? :price : :original_price]
      elsif (handler = FIELDS[field])
        value = handler.call(product)
      elsif (handler = REVIEW_FIELDS[field])
        summary = review_summary(product) if summary == :unloaded
        value = summary && handler.call(summary)
      elsif (handler = REFUND_POLICY_FIELDS[field])
        next if product.accepts_waitlist_signups?

        refund_policy = ProductPresenter::RefundPolicyProps.for(product) if refund_policy == :unloaded
        value = refund_policy && handler.call(refund_policy)
      else
        next
      end

      # nil means "leave the author's own copy in place" (reviews hidden, or none yet), matching
      # interpolate_profile. An empty STRING still writes, so a blank description keeps clearing
      # its placeholder as before. RAW_HTML_FIELDS values are pre-sanitized fragments (see
      # DESCRIPTION_SANITIZE_OPTIONS) and must not go through ERB::Util.h, which would escape
      # their tags into literal text.
      next if value.nil?

      if RAW_HTML_FIELDS.include?(field) && PHRASING_ONLY_MARKER_TAGS.include?(node.name) && value.match?(DESCRIPTION_BLOCK_TAGS)
        # Replacing the marker node itself, rather than writing into it, means the seller's own
        # id/class/data attributes on the marker are lost for this element — acceptable here since
        # nothing in the allowlisted output is meant to inherit marker-specific styling, and the
        # alternative (nesting block content into a phrasing element) is the bug being fixed.
        node.replace(Loofah.fragment(value).children)
      else
        node.inner_html = RAW_HTML_FIELDS.include?(field) ? value : ERB::Util.h(value)
      end
    end

    # The selection params (variant/quantity/PWYW price/recurrence) are
    # validated server-side and serialized into a JSON data attribute the
    # iframe's delegated checkout handler reads at click time, so a typo in the
    # agent's HTML falls back to the product's default checkout instead of
    # breaking the buyer's view.
    # Build the validator once so the product-derived lookups (variant names,
    # allowed recurrences) are memoized across every buy button on the page,
    # not re-queried per element.
    buy_button_validator = Pages::BuyButtonParams.new(product)
    fragment.css('[data-gumroad-action="buy"]').each do |node|
      selection = buy_button_validator.validate(node)
      node["data-gumroad-checkout-params"] = selection.to_json
      if node.name == "a"
        query = Rack::Utils.build_query({ wanted: true }.merge(selection))
        node["href"] = "/l/#{product.unique_permalink}?#{query}"
      end
    end

    fragment.to_html
  end
end
