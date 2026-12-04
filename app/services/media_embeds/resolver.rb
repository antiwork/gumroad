# frozen_string_literal: true

# What the editor embeds for a link a seller pastes: the provider's own player, in the wrapper that
# sizes it, or nil when the link has none. A link to a provider's page maps to its player without a
# request; any other link is followed, through SsrfFilter, to the player its page names.
class MediaEmbeds::Resolver
  OPEN_TIMEOUT_SECONDS = 5
  READ_TIMEOUT_SECONDS = 10
  MAX_REDIRECTS = 3
  MAX_URL_LENGTH = 2_048
  CACHE_EXPIRY = 1.day
  HEADERS = { "User-Agent" => "Mozilla/5.0 (compatible; Gumroad/1.0; +https://gumroad.com)" }.freeze
  FRAME_STYLE = "top: 0; left: 0; width: 100%; height: 100%; position: absolute; border: 0;"
  FRAME_ALLOW = "accelerometer *; clipboard-write *; encrypted-media *; fullscreen *; gyroscope *; picture-in-picture *; web-share *;"
  SCHEME = %r{\A[a-z][a-z\d+.-]*://}i
  FETCH_ERRORS = [*INTERNET_EXCEPTIONS, SystemCallError, IOError, JSON::ParserError, URI::Error, Zlib::Error, Net::ProtocolError].freeze

  # The page an embed was found for, with what that page said about it.
  Found = Data.define(:embed, :url, :oembed, :title) do
    def initialize(oembed: {}, title: nil, **) = super
  end

  def self.resolve(url) = new(url).resolve

  # The wrapper sizes the frame: a padding ratio for video, a fixed height for the rest. A portrait
  # video is also capped to the height of the screen.
  def self.html(src:, size:, title:, frame_style: nil)
    style = [FRAME_STYLE, frame_style].compact.join(" ")
    frame = %(<iframe src="#{ERB::Util.html_escape(src)}" title="#{ERB::Util.html_escape(title)}" style="#{style}" allowfullscreen allow="#{FRAME_ALLOW}"></iframe>)
    ratio = size[:ratio]
    box = if ratio
      %(<div style="left: 0; width: 100%; height: 0; position: relative; padding-bottom: #{number(ratio)}%;">#{frame}</div>)
    else
      %(<div style="left: 0; width: 100%; height: #{number(size[:height])}px; position: relative;">#{frame}</div>)
    end
    max_width = size[:max_width] || ("#{number(10_000.0 / ratio)}vh" if ratio.to_f > 100)
    max_width ? %(<div style="max-width: #{max_width};">#{box}</div>) : box
  end

  def self.number(value) = value.to_f.round(4).to_s.delete_suffix(".0")
  private_class_method :number

  def initialize(url)
    @url = url.to_s.strip
  end

  def resolve
    uri = parsed_url
    return unless uri

    Rails.cache.fetch(["media_embed", uri.to_s], expires_in: CACHE_EXPIRY, skip_nil: true) do
      embed = MediaEmbeds::Providers.for_page(uri)
      found = embed ? Found.new(embed:, url: uri) : discover(uri)
      present(found) if found
    end
  end

  # The provider's embed for the URL, found as #resolve finds it, without the cache or the page's title.
  def embed
    uri = parsed_url
    return unless uri

    MediaEmbeds::Providers.for_page(uri) || discover(uri)&.embed
  end

  private
    def parsed_url
      return if @url.empty? || @url.length > MAX_URL_LENGTH

      uri = URI.parse(SCHEME.match?(@url) ? @url : "https://#{@url}")
      uri if uri.is_a?(URI::HTTP) && uri.host.present? && uri.userinfo.nil?
    rescue URI::Error
      nil
    end

    # A short link is followed to the provider's page; any other page names its player in its
    # canonical link, its oEmbed or its player card.
    def discover(uri)
      (MAX_REDIRECTS + 1).times do
        response = fetch(uri)
        return from_page(uri, Nokogiri::HTML(response.body.to_s)) if response.is_a?(Net::HTTPSuccess) && response["content-type"].to_s.include?("html")
        return unless response.is_a?(Net::HTTPRedirection)

        uri = join(uri, response["location"])
        return unless uri

        embed = MediaEmbeds::Providers.for_page(uri)
        return Found.new(embed:, url: uri) if embed
      end
      nil
    rescue *FETCH_ERRORS
      nil
    end

    def from_page(uri, document)
      title = document.at_css('meta[property="og:title"]')&.[]("content").presence || document.title
      canonical = [document.at_css('link[rel="canonical"]')&.[]("href"), document.at_css('meta[property="og:url"]')&.[]("content")]
      canonical.filter_map { |href| join(uri, href) }.each do |page_uri|
        embed = MediaEmbeds::Providers.for_page(page_uri)
        return Found.new(embed:, url: page_uri, title:) if embed
      end

      oembed_uri = join(uri, document.at_css('link[type="application/json+oembed"]')&.[]("href"))
      if oembed_uri
        oembed = oembed_of(oembed_uri)
        embed = MediaEmbeds::Providers.for_frame(join(uri, frame_src(oembed["html"])).to_s)
        return Found.new(embed:, url: uri, oembed:, title:) if embed
      end

      player = join(uri, document.at_css('meta[name="twitter:player"], meta[property="twitter:player"]')&.[]("content"))
      embed = MediaEmbeds::Providers.for_frame(player.to_s) if player
      Found.new(embed:, url: uri, title:) if embed
    end

    def present(found)
      embed = found.embed
      provider = embed.provider
      url = found.url.to_s
      oembed = found.oembed.presence || provider_oembed(embed, url)

      src = embed.src
      oembed_src = frame_src(oembed["html"]) if provider.oembed_src
      src = oembed_src if provider.frame.match?(oembed_src.to_s)
      size = embed.size
      ratio = ratio_of(oembed) if provider.oembed_ratio
      size = size.merge(ratio:) if ratio

      author = oembed["author_name"].to_s.strip.presence
      title = oembed["title"].to_s.strip.presence || ("#{author} on #{provider.name}" if author) || found.title.to_s.strip.presence || url
      thumbnail_url = oembed["thumbnail_url"] if oembed["thumbnail_url"].is_a?(String) && oembed["thumbnail_url"].start_with?("https://")

      { html: self.class.html(src:, size:, title:, frame_style: provider.frame_style), title:, url:, provider_name: provider.name, thumbnail_url: }.compact
    end

    # The provider's own description of the page, for its title and, for some, the frame's shape.
    # The embed stands without it: an oEmbed that fails or refuses a private video changes nothing else.
    def provider_oembed(embed, url)
      return {} unless embed.provider.oembed

      oembed_of(URI.parse("#{embed.provider.oembed}#{CGI.escape(embed.oembed_url || url)}"))
    end

    def oembed_of(uri)
      response = fetch(uri, max_redirects: MAX_REDIRECTS)
      data = JSON.parse(response.body) if response.is_a?(Net::HTTPSuccess)
      data.is_a?(Hash) ? data : {}
    rescue *FETCH_ERRORS
      {}
    end

    def fetch(uri, max_redirects: 0)
      SsrfFilter.get(uri, max_redirects:, allow_unfollowed_redirects: max_redirects.zero?, headers: HEADERS,
                          http_options: { open_timeout: OPEN_TIMEOUT_SECONDS, read_timeout: READ_TIMEOUT_SECONDS })
    end

    def join(uri, href)
      uri.merge(href.strip) if href.is_a?(String) && href.strip.present?
    rescue URI::Error
      nil
    end

    def frame_src(html)
      Nokogiri::HTML.fragment(html).at_css("iframe")&.[]("src") if html.is_a?(String)
    end

    def ratio_of(oembed)
      width = Float(oembed["width"], exception: false)
      height = Float(oembed["height"], exception: false)
      (height / width * 100).round(4) if width&.positive? && height&.positive?
    end
end
