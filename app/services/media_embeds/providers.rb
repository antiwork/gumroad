# frozen_string_literal: true

# The media a seller can embed from a link. Each provider reads a link to one of its pages and
# answers the frame it serves for embedding; its frame pattern is also what the description
# scrubber lets through, so only frames of these hosts can be stored.
module MediaEmbeds::Providers
  Provider = Data.define(:name, :hosts, :parse, :frame, :size, :oembed, :oembed_ratio, :oembed_src, :frame_style) do
    def initialize(oembed: nil, oembed_ratio: false, oembed_src: false, frame_style: nil, **)
      super
    end

    def serves?(host) = hosts.any? { |served| host == served || host.end_with?(".#{served}") }
  end

  Page = Data.define(:url, :host, :segments, :path, :query)
  Embed = Data.define(:provider, :src, :size, :oembed_url)

  # The query a frame src may carry: no space, quote or angle bracket can end the attribute early.
  QUERY = %q{(?:\?[^\s"'<>]*)?}
  ID = /\A[\w-]+\z/
  NUMBER = /\A\d+\z/
  VIDEO = { ratio: 56.25 }.freeze

  # YouTube reads an ID's eleven characters, so text glued on after them, such as a full stop, names the same video.
  YOUTUBE_VIDEO_ID = /\A[\w-]{11}(?![\w-])/
  YOUTUBE_START_TIME = /\A(?=\d)(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s?)?\z/
  # Also eleven characters long, so it reads as a video ID unless it is checked first.
  YOUTUBE_PLAYLIST_FRAME = "videoseries"
  VIMEO_VIDEO = %r{\A(?:(?:channels/[\w-]+|groups/[\w-]+/videos|(?:album|showcase)/\d+/video|manage/videos)/)?(?<id>\d+)(?:/(?<hash>\h+))?\z}
  VIMEO_COLLECTION = %r{\A(?<kind>showcase|album|event)/(?<id>\d+)(?:/embed)?\z}
  LOOM_VIDEO = %r{\A(?:share|embed)/(?:[\w-]*-)?(?<id>\h{32})\z}
  WISTIA_MEDIA = %r{\A(?:medias|embed/iframe|embed/medias)/(?<id>[a-z0-9]+)\z}
  DAILYMOTION_VIDEO = %r{\A(?:embed/)?video/(?<id>[a-z0-9]+)}i
  CLOUDFLARE_STREAM_HOST = /\Acustomer-[a-z0-9]+\.cloudflarestream\.com\z/
  CLOUDFLARE_STREAM_VIDEO = %r{\A(?<id>\h{32})(?:/(?:watch|iframe))?\z}
  # How the seller set the player up: a silent loop without controls is a moving picture, not a video to start.
  CLOUDFLARE_STREAM_OPTIONS = %w[autoplay controls defaultTextTrack letterboxColor loop muted poster preload primaryColor startTime].freeze
  SPOTIFY_ITEM = %r{\A(?:intl-[\w-]+/)?(?:embed/)?(?<type>track|episode|show|chapter|album|playlist|artist|audiobook)/(?<id>[a-z0-9]+)\z}i
  # Spotify's compact player fits one item; a list gets the tall one.
  SPOTIFY_COMPACT_TYPES = %w[track episode show chapter].freeze
  X_POST = %r{\A(?:\w+/status(?:es)?|i(?:/web)?/status)/(?<id>\d+)(?:/|\z)}
  INSTAGRAM_POST = %r{\A(?:[\w.]+/)?(?<kind>p|reels?|tv)/(?<code>[\w-]+)(?:/|\z)}
  TIKTOK_VIDEO = %r{\A(?:@[\w.-]+/video|embed(?:/v2)?|player/v1)/(?<id>\d+)\z}
  TALLY_FORM = %r{\A(?:r|embed)/(?<id>[\w-]+)\z}
  HEYZINE_BOOK = %r{\A(?:flip-book/[\w-]+\.html|shelf/[\w-]+(?:\.html)?)\z}
  TYPEFORM_FORM = %r{\Ato/(?<id>[\w-]+)\z}
  CANVA_DESIGN = %r{\Adesign/(?<id>[\w-]+)/(?:(?<key>[\w-]+)/)?view\z}
  FIGMA_FILE = %r{\A(?:file|design|proto|board|slides|deck)/[\w-]+(?:/|\z)}
  CALENDLY_PAGES = %w[app login signup event_types].freeze
  CODEPEN_PEN = %r{\A(?<user>[\w-]+)/(?:pen|full|details|embed)/(?<id>[\w-]+)\z}
  APPLE_PATH_SEGMENT = /\A[\w.%-]+\z/
  APPLE_SINGLE_KINDS = %w[song music-video].freeze

  def self.youtube(page)
    list = page.query["list"] if ID.match?(page.query["list"].to_s)
    id = if page.host == "youtu.be"
      page.segments.first
    elsif page.segments.first == "watch"
      page.query["v"]
    elsif %w[shorts embed live v].include?(page.segments.first)
      page.segments.second
    end

    if id == YOUTUBE_PLAYLIST_FRAME || (id.nil? && page.segments == ["playlist"])
      return unless list
      return { src: "https://www.youtube-nocookie.com/embed/videoseries?#{{ list: }.to_query}", oembed_url: "https://www.youtube.com/playlist?#{{ list: }.to_query}" }
    end
    id = id.to_s[YOUTUBE_VIDEO_ID]
    return unless id

    params = { list:, start: youtube_start_seconds(page.query["t"] || page.query["start"]) }.compact
    src = "https://www.youtube-nocookie.com/embed/#{id}"
    src += "?#{params.to_query}" if params.any?
    { src:, oembed_url: "https://www.youtube.com/watch?#{{ v: id }.to_query}" }
  end

  def self.youtube_start_seconds(value)
    match = YOUTUBE_START_TIME.match(value.to_s)
    return unless match

    seconds = match[1].to_i * 3600 + match[2].to_i * 60 + match[3].to_i
    seconds if seconds.positive?
  end

  def self.vimeo(page)
    if page.host == "player.vimeo.com"
      return unless page.segments.length == 2 && page.segments.first == "video" && NUMBER.match?(page.segments.second)

      return vimeo_video(page.segments.second, page.query["h"])
    end
    return unless page.host == "vimeo.com"

    if (collection = VIMEO_COLLECTION.match(page.path))
      kind = collection[:kind] == "album" ? "showcase" : collection[:kind]
      return { src: "https://vimeo.com/#{kind}/#{collection[:id]}/embed", oembed_url: "https://vimeo.com/#{kind}/#{collection[:id]}" }
    end
    video = VIMEO_VIDEO.match(page.path)
    vimeo_video(video[:id], video[:hash] || page.query["h"]) if video
  end

  # An unlisted video only plays with the hash from its share link.
  def self.vimeo_video(id, hash)
    hash = nil unless /\A\h+\z/.match?(hash.to_s)
    src = "https://player.vimeo.com/video/#{id}"
    src += "?#{{ h: hash }.to_query}" if hash
    { src:, oembed_url: ["https://vimeo.com/#{id}", hash].compact.join("/") }
  end

  def self.loom(page)
    video = LOOM_VIDEO.match(page.path)
    { src: "https://www.loom.com/embed/#{video[:id]}", oembed_url: "https://www.loom.com/share/#{video[:id]}" } if video
  end

  def self.wistia(page)
    media = WISTIA_MEDIA.match(page.path)
    { src: "https://fast.wistia.net/embed/iframe/#{media[:id]}", oembed_url: "https://home.wistia.com/medias/#{media[:id]}" } if media
  end

  def self.dailymotion(page)
    id = if page.host == "dai.ly"
      page.segments.first if page.segments.length == 1
    elsif page.host == "geo.dailymotion.com"
      page.query["video"]
    else
      DAILYMOTION_VIDEO.match(page.path)&.[](:id)
    end
    return unless /\A[a-z0-9]+\z/i.match?(id.to_s)

    { src: "https://geo.dailymotion.com/player.html?#{{ video: id }.to_query}", oembed_url: "https://www.dailymotion.com/video/#{id}" }
  end

  # Each Cloudflare account serves its videos from a host of its own, and that host's oEmbed answers
  # only for itself. The shared player host answers for the videos of every account.
  def self.cloudflare_stream(page)
    return unless CLOUDFLARE_STREAM_HOST.match?(page.host)

    video = CLOUDFLARE_STREAM_VIDEO.match(page.path)
    return unless video

    options = page.query.slice(*CLOUDFLARE_STREAM_OPTIONS)
    src = "https://#{page.host}/#{video[:id]}/iframe"
    src += "?#{options.to_query}" if options.any?
    { src:, oembed_url: "https://iframe.cloudflarestream.com/#{video[:id]}" }
  end

  def self.spotify(page)
    item = SPOTIFY_ITEM.match(page.path) if page.host == "open.spotify.com"
    return unless item

    type = item[:type].downcase
    {
      src: "https://open.spotify.com/embed/#{type}/#{item[:id]}",
      size: { height: SPOTIFY_COMPACT_TYPES.include?(type) ? 152 : 352 },
      oembed_url: "https://open.spotify.com/#{type}/#{item[:id]}",
    }
  end

  # A link to a profile, a track or a set; on.soundcloud.com short links are followed to one.
  def self.soundcloud(page)
    return unless %w[soundcloud.com m.soundcloud.com].include?(page.host)
    return unless page.segments.length.between?(1, 4) && page.segments.all? { |segment| ID.match?(segment) }

    permalink = "https://soundcloud.com/#{page.path}"
    {
      src: "https://w.soundcloud.com/player/?#{{ url: permalink, visual: true, show_artwork: true }.to_query}",
      size: { height: page.segments.second == "sets" ? 450 : 400 },
      oembed_url: permalink,
    }
  end

  def self.x(page)
    post = X_POST.match(page.path)
    { src: "https://platform.twitter.com/embed/Tweet.html?#{{ dnt: true, id: post[:id] }.to_query}" } if post
  end

  def self.instagram(page)
    post = INSTAGRAM_POST.match(page.path)
    return unless post

    kind = post[:kind] == "reels" ? "reel" : post[:kind]
    { src: "https://www.instagram.com/#{kind}/#{post[:code]}/embed/captioned/" }
  end

  # vm.tiktok.com and tiktok.com/t/ short links are followed to the video.
  def self.tiktok(page)
    video = TIKTOK_VIDEO.match(page.path)
    { src: "https://www.tiktok.com/player/v1/#{video[:id]}", oembed_url: ("https://www.tiktok.com/#{page.path}" if page.path.start_with?("@")) } if video
  end

  def self.tally(page)
    form = TALLY_FORM.match(page.path)
    { src: "https://tally.so/embed/#{form[:id]}" } if form
  end

  # A book or a shelf of books, framed at its own page. Matched without a query, as before.
  def self.heyzine(page)
    { src: "https://heyzine.com/#{page.path}" } if page.host == "heyzine.com" && HEYZINE_BOOK.match?(page.path)
  end

  def self.typeform(page)
    form = TYPEFORM_FORM.match(page.path)
    { src: "https://form.typeform.com/to/#{form[:id]}" } if form
  end

  def self.google_docs(page) = google_file(page, "document", shared: "preview", published: "pub?embedded=true")
  def self.google_slides(page) = google_file(page, "presentation", shared: "embed", published: "embed")
  def self.google_sheets(page) = google_file(page, "spreadsheets", shared: "preview", published: "pubhtml?widget=true&headers=false")
  def self.google_forms(page) = google_file(page, "forms", shared: nil, published: "viewform?embedded=true")

  # A shared file at docs.google.com/<kind>/d/<id>/…, or one published to the web at /d/e/<id>/….
  def self.google_file(page, kind, shared:, published:)
    return unless page.host == "docs.google.com"

    case page.segments
    in [^kind, "d", "e", ID => id, *]
      { src: "https://docs.google.com/#{kind}/d/e/#{id}/#{published}" }
    in [^kind, "d", ID => id, *] if shared && id != "e"
      { src: "https://docs.google.com/#{kind}/d/#{id}/#{shared}" }
    else
      nil
    end
  end

  def self.google_drive(page)
    id = case page.segments
         in ["file", "d", id, *] then id
         in ["open"] then page.query["id"]
         else nil
    end
    { src: "https://drive.google.com/file/d/#{id}/preview" } if page.host == "drive.google.com" && ID.match?(id.to_s)
  end

  def self.canva(page)
    design = CANVA_DESIGN.match(page.path)
    { src: "https://www.canva.com/design/#{[design[:id], design[:key]].compact.join("/")}/view?embed" } if design
  end

  def self.figma(page)
    { src: "https://www.figma.com/embed?#{{ embed_host: "gumroad", url: page.url }.to_query}" } if FIGMA_FILE.match?(page.path)
  end

  def self.calendly(page)
    return unless page.segments.length.between?(1, 2) && page.segments.all? { |segment| ID.match?(segment) }
    return if CALENDLY_PAGES.include?(page.segments.first)

    { src: "https://calendly.com/#{page.path}?#{{ embed_domain: "gumroad.com", embed_type: "Inline" }.to_query}" }
  end

  def self.codepen(page)
    pen = CODEPEN_PEN.match(page.path)
    { src: "https://codepen.io/#{pen[:user]}/embed/#{pen[:id]}?default-tab=result" } if pen
  end

  def self.apple_music(page) = apple(page, "music.apple.com")
  def self.apple_podcasts(page) = apple(page, "podcasts.apple.com")

  # Apple serves the embed at the same path on embed.<host>; ?i= picks one song or episode of it.
  def self.apple(page, host)
    return unless [host, "embed.#{host}"].include?(page.host) && page.segments.length.between?(3, 4) && /\A[a-z]{2}\z/.match?(page.segments.first)
    return unless page.segments.all? { |segment| APPLE_PATH_SEGMENT.match?(segment) }

    item = page.query["i"] if NUMBER.match?(page.query["i"].to_s)
    src = "https://embed.#{host}/#{page.path}"
    src += "?#{{ i: item }.to_query}" if item
    single = item.present? || APPLE_SINGLE_KINDS.include?(page.segments.second)
    { src:, size: { height: single ? 175 : 450, max_width: "660px" } }
  end

  ALL = [
    Provider.new(name: "YouTube", hosts: %w[youtube.com youtu.be youtube-nocookie.com], parse: method(:youtube), size: VIDEO,
                 frame: %r{\Ahttps://www\.youtube-nocookie\.com/embed/[\w-]+#{QUERY}\z},
                 oembed: "https://www.youtube.com/oembed?format=json&url="),
    Provider.new(name: "Vimeo", hosts: %w[vimeo.com], parse: method(:vimeo), size: VIDEO,
                 frame: %r{\Ahttps://(?:player\.vimeo\.com/video/\d+|vimeo\.com/(?:showcase|event)/\d+/embed)#{QUERY}\z},
                 oembed: "https://vimeo.com/api/oembed.json?url=", oembed_ratio: true),
    # Loom's oEmbed answers 4:3 for every video, so it cannot size the frame.
    Provider.new(name: "Loom", hosts: %w[loom.com], parse: method(:loom), size: VIDEO,
                 frame: %r{\Ahttps://www\.loom\.com/embed/\h{32}#{QUERY}\z},
                 oembed: "https://www.loom.com/v1/oembed?url="),
    Provider.new(name: "Wistia, Inc.", hosts: %w[wistia.com wistia.net wi.st], parse: method(:wistia), size: VIDEO,
                 frame: %r{\Ahttps://fast\.wistia\.net/embed/iframe/[a-z0-9]+#{QUERY}\z},
                 oembed: "https://fast.wistia.com/oembed?url=", oembed_ratio: true),
    Provider.new(name: "Dailymotion", hosts: %w[dailymotion.com dai.ly], parse: method(:dailymotion), size: VIDEO,
                 frame: %r{\Ahttps://(?:geo\.dailymotion\.com/player(?:/\w+)?\.html|www\.dailymotion\.com/embed/video/[a-z0-9]+)#{QUERY}\z}i,
                 oembed: "https://www.dailymotion.com/services/oembed?url="),
    Provider.new(name: "Cloudflare Stream", hosts: %w[cloudflarestream.com], parse: method(:cloudflare_stream), size: VIDEO,
                 frame: %r{\Ahttps://customer-[a-z0-9]+\.cloudflarestream\.com/\h{32}/iframe#{QUERY}\z},
                 oembed: "https://iframe.cloudflarestream.com/oembed?url=", oembed_ratio: true),
    Provider.new(name: "Spotify", hosts: %w[open.spotify.com], parse: method(:spotify), size: { height: 352 },
                 frame: %r{\Ahttps://open\.spotify\.com/embed/\w+/[a-z0-9]+#{QUERY}\z}i,
                 oembed: "https://open.spotify.com/oembed?url=", frame_style: "border-radius: 12px;"),
    Provider.new(name: "SoundCloud", hosts: %w[soundcloud.com], parse: method(:soundcloud), size: { height: 400 },
                 frame: %r{\Ahttps://w\.soundcloud\.com/player/#{QUERY}\z},
                 oembed: "https://soundcloud.com/oembed?format=json&url=", oembed_src: true),
    Provider.new(name: "X", hosts: %w[x.com twitter.com], parse: method(:x), size: { height: 600, max_width: "550px" },
                 frame: %r{\Ahttps://platform\.twitter\.com/embed/Tweet\.html#{QUERY}\z},
                 oembed: "https://publish.x.com/oembed?omit_script=true&dnt=true&url="),
    Provider.new(name: "Instagram", hosts: %w[instagram.com], parse: method(:instagram), size: { height: 800, max_width: "540px" },
                 frame: %r{\Ahttps://www\.instagram\.com/(?:p|reel|tv)/[\w-]+/embed/(?:captioned/)?#{QUERY}\z}),
    Provider.new(name: "TikTok", hosts: %w[tiktok.com], parse: method(:tiktok), size: { ratio: 177.7778 },
                 frame: %r{\Ahttps://www\.tiktok\.com/player/v1/\d+#{QUERY}\z},
                 oembed: "https://www.tiktok.com/oembed?url="),
    Provider.new(name: "Tally Forms", hosts: %w[tally.so], parse: method(:tally), size: { height: 800 },
                 frame: %r{\Ahttps://tally\.so/embed/[\w-]+#{QUERY}\z}),
    Provider.new(name: "Heyzine", hosts: %w[heyzine.com], parse: method(:heyzine), size: { height: 800 },
                 frame: %r{\Ahttps://heyzine\.com/(?:flip-book/[\w-]+\.html|shelf/[\w-]+(?:\.html)?)\z}),
    Provider.new(name: "Typeform", hosts: %w[typeform.com], parse: method(:typeform), size: { height: 600 },
                 frame: %r{\Ahttps://form\.typeform\.com/to/[\w-]+#{QUERY}\z}),
    Provider.new(name: "Google Docs", hosts: %w[docs.google.com], parse: method(:google_docs), size: { height: 800 },
                 frame: %r{\Ahttps://docs\.google\.com/document/d/(?:e/)?[\w-]+/(?:preview|pub)#{QUERY}\z}),
    Provider.new(name: "Google Slides", hosts: %w[docs.google.com], parse: method(:google_slides), size: { ratio: 59.27 },
                 frame: %r{\Ahttps://docs\.google\.com/presentation/d/(?:e/)?[\w-]+/embed#{QUERY}\z}),
    Provider.new(name: "Google Sheets", hosts: %w[docs.google.com], parse: method(:google_sheets), size: { height: 600 },
                 frame: %r{\Ahttps://docs\.google\.com/spreadsheets/d/(?:e/)?[\w-]+/(?:preview|pubhtml)#{QUERY}\z}),
    Provider.new(name: "Google Forms", hosts: %w[docs.google.com], parse: method(:google_forms), size: { height: 800 },
                 frame: %r{\Ahttps://docs\.google\.com/forms/d/e/[\w-]+/viewform#{QUERY}\z}),
    Provider.new(name: "Google Drive", hosts: %w[drive.google.com], parse: method(:google_drive), size: VIDEO,
                 frame: %r{\Ahttps://drive\.google\.com/file/d/[\w-]+/preview#{QUERY}\z}),
    Provider.new(name: "Canva", hosts: %w[canva.com], parse: method(:canva), size: VIDEO,
                 frame: %r{\Ahttps://www\.canva\.com/design/[\w-]+/(?:[\w-]+/)?view#{QUERY}\z}),
    Provider.new(name: "Figma", hosts: %w[figma.com], parse: method(:figma), size: { height: 600 },
                 frame: %r{\Ahttps://www\.figma\.com/embed#{QUERY}\z}),
    Provider.new(name: "Calendly", hosts: %w[calendly.com], parse: method(:calendly), size: { height: 750 },
                 frame: %r{\Ahttps://calendly\.com/[\w-]+(?:/[\w-]+)?#{QUERY}\z}),
    Provider.new(name: "CodePen", hosts: %w[codepen.io], parse: method(:codepen), size: { height: 400 },
                 frame: %r{\Ahttps://codepen\.io/[\w-]+/embed/[\w-]+#{QUERY}\z}),
    Provider.new(name: "Apple Music", hosts: %w[music.apple.com], parse: method(:apple_music), size: { height: 450, max_width: "660px" },
                 frame: %r{\Ahttps://embed\.music\.apple\.com/[a-z]{2}/[\w./%-]+#{QUERY}\z}, frame_style: "border-radius: 12px;"),
    Provider.new(name: "Apple Podcasts", hosts: %w[podcasts.apple.com], parse: method(:apple_podcasts), size: { height: 450, max_width: "660px" },
                 frame: %r{\Ahttps://embed\.podcasts\.apple\.com/[a-z]{2}/[\w./%-]+#{QUERY}\z}, frame_style: "border-radius: 12px;"),
  ].freeze

  # The embed for a link to a provider's page, or nil when no provider frames it.
  def self.for_page(uri)
    page = page_of(uri)
    return unless page

    ALL.each do |provider|
      next unless provider.serves?(page.host)

      found = provider.parse.call(page)
      return Embed.new(provider:, src: found[:src], size: found[:size] || provider.size, oembed_url: found[:oembed_url]) if found
    end
    nil
  end

  # The embed for a frame src a page or an oEmbed answer pointed at.
  def self.for_frame(src)
    uri = URI.parse(src.to_s)
    embed = for_page(uri)
    return embed if embed

    provider = ALL.find { |candidate| candidate.frame.match?(src.to_s) }
    Embed.new(provider:, src: src.to_s, size: provider.size, oembed_url: nil) if provider
  rescue URI::Error
    nil
  end

  def self.frame?(src) = src.is_a?(String) && ALL.any? { |provider| provider.frame.match?(src) }

  def self.page_of(uri)
    return unless uri.is_a?(URI::HTTP) && uri.host.present?

    segments = uri.path.to_s.split("/").reject(&:empty?)
    Page.new(url: uri.to_s, host: uri.host.downcase.delete_prefix("www."), segments:, path: segments.join("/"), query: query_of(uri))
  end

  def self.query_of(uri)
    URI.decode_www_form(uri.query.to_s).to_h
  rescue ArgumentError
    {}
  end

  private_class_method :page_of, :query_of
end
