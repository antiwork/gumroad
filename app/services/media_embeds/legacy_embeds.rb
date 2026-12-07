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
  # Spaces of every kind, and the marks that show nothing, which text pasted with a page can hold.
  BLANK = /[[:space:]\u061C\u200B\u200E\u200F\u202A-\u202E\u2060\u2066-\u2069\uFEFF]/
  SENTENCE_END = /[.,:;!?]+\z/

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
    url = url.partition('"').first
    web_page(url.strip) || page_in_text(url)
  end

  def self.web_page(url)
    uri = URI.parse(url)
    uri if uri.is_a?(URI::HTTP) && uri.host.present? && uri.userinfo.nil?
  rescue URI::Error
    nil
  end

  # Some were saved with the text pasted after the page, or with a space no URL can hold. That text is
  # read as the description's links are: the page ends at the first space, the punctuation ending a
  # sentence isn't part of it, and its host has a dot. As in the editor, a page with no scheme is https.
  def self.page_in_text(text)
    page = text.gsub(BLANK, " ").split.first.to_s.sub(SENTENCE_END, "")
    page = "https://#{page}" unless MediaEmbeds::Resolver::SCHEME.match?(page)
    # A browser sends the characters ASCII lacks percent-encoded.
    uri = web_page(page.gsub(/[^[:ascii:]]+/) { URI.encode_uri_component(_1) })
    uri if uri&.host&.include?(".")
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

  private_class_method :web_page, :page_in_text, :url_param, :raw_url, :card_html
end
