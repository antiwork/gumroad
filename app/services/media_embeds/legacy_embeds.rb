# frozen_string_literal: true

# Embeds saved while Iframely made them: its frames, which only it serves, and its embed.js cards,
# which need a script nothing runs anymore. Each one becomes the provider's player, or Gumroad's
# frame for the page when no provider plays it, in the box it was saved with.
module MediaEmbeds::LegacyEmbeds
  HOSTS = %w[cdn.iframe.ly iframe.ly iframely.net].freeze
  # Every legacy embed names one of these, so other HTML is returned without being parsed.
  MARKERS = %w[iframe.ly iframely].freeze
  # Matched as text: a src URI.parse rejects is still Iframely's.
  LEGACY_SRC = %r{\A\s*(?:https?:)?//(?:#{HOSTS.map { Regexp.escape(_1) }.join("|")})(?=[/?#:]|\z)}i
  FRAME_PATH = "/media_embeds/frame"
  FRAME_SRC = %r{\A#{Regexp.escape("#{PROTOCOL}://#{DOMAIN}#{FRAME_PATH}")}#{MediaEmbeds::Providers::QUERY}\z}
  # An embed.js card stored no size of its own; the page card fits this.
  CARD_SIZE = { height: 120 }.freeze
  # The characters outside ASCII, which an address may hold in a name and which a title pasted onto
  # it starts with.
  NON_ASCII = /[^\x00-\x7F]+/
  # The other-script text pasted onto the end of an address, which a title starts with.
  PASTED_TITLE = /#{NON_ASCII}\z/
  # Characters that were copied along with a page and read as part of its address: a non-breaking
  # space, a zero-width space, the two bidi marks, a word joiner, a BOM.
  STRAY = /[\u00a0\u200b\u200e\u200f\u2060\ufeff]/
  # A host a browser would resolve, so the first word of a sentence is not read as a page: `youtu.be`
  # is one; `v1.2`, `e.g.` and `Launch` are not.
  NAMED_HOST = /\A[\w-]+(?:\.[\w-]+)*\.[a-z]{2,}\z/i

  # The HTML with its legacy embeds rewritten, or the same string when it has none. Each embed is
  # yielded with its page and the provider's embed; an embed that names no page is left as it is.
  # page_for is asked for the page of a frame that names none: the backfill asks Iframely.
  def self.rewrite(html, url: nil, embed_for: MediaEmbeds::Providers.method(:for_page), page_for: nil)
    return html unless html.is_a?(String) && MARKERS.any? { html.include?(_1) }

    fragment = Nokogiri::HTML.fragment(html)
    changed = false

    fragment.css("iframe[src]").each do |iframe|
      next unless legacy?(iframe["src"])

      page = page_uri(url_param(iframe["src"])) || page_uri(raw_url(iframe)) || page_uri(url) || page_for&.call(iframe["src"])
      embed = embed_for.call(page) if page
      yield page, embed if block_given?
      next unless page

      # The box keeps its size: the seller may have picked its height.
      iframe["src"] = embed ? embed.src : frame_url(page)
      changed = true
    end

    fragment.css(".iframely-embed").each do |card|
      next if card.at_css("iframe")

      link = card.at_css("a")
      page = page_uri(url_param(link&.[]("data-iframely-url"))) || page_uri(link&.[]("href")) || page_uri(raw_url(card)) || page_uri(url)
      embed = embed_for.call(page) if page
      yield page, embed if block_given?
      next unless page

      title = card.ancestors(".tiptap__raw").first&.[]("data-title").presence || embed&.provider&.name || page.host
      card.replace(card_html(page, embed, title))
      changed = true
    end

    fragment.css("script[src]").each do |script|
      next unless legacy?(script["src"])

      script.remove
      changed = true
    end

    changed ? fragment.to_html : html
  end

  def self.legacy?(src) = src.is_a?(String) && LEGACY_SRC.match?(src)

  # Gumroad's frame for a page: the provider's player when one plays it, else a card linking to it.
  def self.frame_url(page)
    Rails.application.routes.url_helpers.media_embeds_frame_url(url: page.to_s, host: DOMAIN, protocol: PROTOCOL)
  end

  def self.frame?(src) = src.is_a?(String) && FRAME_SRC.match?(src)

  def self.page_uri(url)
    return unless url.is_a?(String) && url.length <= MediaEmbeds::Resolver::MAX_URL_LENGTH

    # Some were saved with the rest of the pasted tag after the page: `…/embed/ID" frameborder="0"`.
    url = url.partition('"').first.strip

    # A character a copy brought along is not part of the address, and URI.parse takes it anyway:
    # `…/watch?v=ID\u00a0Who this course is for`, `…/dEv1-ca-i2Y Making $100,000`, `…/v/ID\u200f`.
    # Anything holding one goes to the first word, which cuts the text pasted after it off.
    return first_word_page(url) if url.match?(STRAY) || url.include?(" ")

    web_page(url) || title_pasted_page(url) || escaped_page(url) || first_word_page(url)
  end

  # A title pasted onto the end of the page with no space, in another script: `…/dEMh_WcFJfw中文简介：`.
  # Only when a provider plays what is left and none plays the escaped address: a name in another script
  # can end the address itself, `…/products/حقيبة-المغامر`, and escaping reads that one right.
  def self.title_pasted_page(url)
    cut = web_page(url.sub(PASTED_TITLE, ""))
    cut if cut && cut.to_s != url && MediaEmbeds::Providers.for_page(cut)
  end

  # Only the characters outside ASCII are escaped, so an address that already holds a `%20` keeps it,
  # and one with a space in it is still no page.
  def self.escaped_page(url) = web_page(URI::DEFAULT_PARSER.escape(url, NON_ASCII))

  # The page a seller pasted a title onto, or the rest of a sentence after, or named without a scheme:
  # `…/dEv1-ca-i2Y Making $100,000 with bots`, `…/8v9hf5ATndA  URL…`, `www.youtube.com/watch?v=ID`.
  # The page is the first word, with https when the word names no scheme, and it counts only when its
  # host is one a browser would resolve: otherwise the first word starts a sentence and names no page.
  def self.first_word_page(url)
    word = url.gsub(STRAY, " ").split(" ").first.to_s
    return if word.empty?

    word = "https://#{word}" unless word.match?(/\A[a-z][a-z0-9+.-]*:/i)
    page = web_page(word) || escaped_page(word)
    page if page && NAMED_HOST.match?(page.host)
  end

  def self.web_page(url)
    uri = URI.parse(url)
    uri if uri.is_a?(URI::HTTP) && uri.host.present? && uri.userinfo.nil?
  rescue URI::Error
    nil
  end

  def self.url_param(src)
    query = src.to_s.split("#", 2).first.to_s.split("?", 2).second
    URI.decode_www_form(query).to_h["url"] if query
  rescue ArgumentError
    nil
  end

  def self.raw_url(node) = node.ancestors(".tiptap__raw").first&.[]("data-url")

  def self.card_html(page, embed, title)
    if embed
      MediaEmbeds::Resolver.html(src: embed.src, size: embed.size, title:, frame_style: embed.provider.frame_style)
    else
      MediaEmbeds::Resolver.html(src: frame_url(page), size: CARD_SIZE, title:)
    end
  end

  private_class_method :url_param, :raw_url, :card_html
end
