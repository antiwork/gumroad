# frozen_string_literal: true

require "test_helper"

class MediaEmbeds::ResolverTest < ActiveSupport::TestCase
  YOUTUBE_URL = "https://www.youtube.com/watch?v=Qku-fDzi3Os"
  FRAME_ATTRIBUTES = %(style="top: 0; left: 0; width: 100%; height: 100%; position: absolute; border: 0;" allowfullscreen allow="accelerometer *; clipboard-write *; encrypted-media *; fullscreen *; gyroscope *; picture-in-picture *; web-share *;")

  setup do
    Rails.cache.clear
    Resolv.stubs(:getaddresses).returns(["93.184.216.34"])
  end

  test "embeds a YouTube link as its privacy-enhanced player, titled by its oEmbed" do
    stub_oembed("https://www.youtube.com/oembed", YOUTUBE_URL, title: "Making Your Own Path", thumbnail_url: "https://i.ytimg.com/vi/Qku-fDzi3Os/hqdefault.jpg")

    assert_equal({
                   html: %(<div style="left: 0; width: 100%; height: 0; position: relative; padding-bottom: 56.25%;"><iframe src="https://www.youtube-nocookie.com/embed/Qku-fDzi3Os?start=42" title="Making Your Own Path" #{FRAME_ATTRIBUTES}></iframe></div>),
                   title: "Making Your Own Path",
                   url: "https://youtu.be/Qku-fDzi3Os?t=42",
                   provider_name: "YouTube",
                   thumbnail_url: "https://i.ytimg.com/vi/Qku-fDzi3Os/hqdefault.jpg",
                 }, MediaEmbeds::Resolver.resolve(" youtu.be/Qku-fDzi3Os?t=42 "))
  end

  test "sizes a Vimeo player by the shape its oEmbed reports" do
    stub_oembed("https://vimeo.com/api/oembed.json", "https://vimeo.com/76979871", title: "Wide", width: 1920, height: 804)

    assert_includes MediaEmbeds::Resolver.resolve("https://vimeo.com/76979871")[:html], "padding-bottom: 41.875%;"
  end

  test "sizes a Cloudflare Stream player by the shape the shared player host's oEmbed reports" do
    page = "https://customer-f33zs165nr7gyfy4.cloudflarestream.com/6b9e68b07dfee8cc2d116e4c51d6a957/watch"
    thumbnail_url = "https://customer-f33zs165nr7gyfy4.cloudflarestream.com/6b9e68b07dfee8cc2d116e4c51d6a957/thumbnails/thumbnail.jpg?height=1920&width=1080"
    stub_oembed("https://iframe.cloudflarestream.com/oembed", "https://iframe.cloudflarestream.com/6b9e68b07dfee8cc2d116e4c51d6a957", width: 1080, height: 1920, thumbnail_url:)

    embed = MediaEmbeds::Resolver.resolve(page)

    assert_equal [page, page, "Cloudflare Stream", thumbnail_url], embed.values_at(:title, :url, :provider_name, :thumbnail_url)
    assert_includes embed[:html], %(padding-bottom: 177.7778%;"><iframe src="https://customer-f33zs165nr7gyfy4.cloudflarestream.com/6b9e68b07dfee8cc2d116e4c51d6a957/iframe")
  end

  test "embeds a video its oEmbed refuses, titled by its link" do
    stub_request(:get, %r{\Ahttps://vimeo\.com/api/oembed\.json}).to_return(status: 404)

    embed = MediaEmbeds::Resolver.resolve("https://vimeo.com/76979871")

    assert_equal "https://vimeo.com/76979871", embed[:title]
    assert_includes embed[:html], %(padding-bottom: 56.25%;"><iframe src="https://player.vimeo.com/video/76979871" title="https://vimeo.com/76979871")
  end

  test "uses the player SoundCloud's oEmbed names only when it is a SoundCloud player" do
    src = "https://w.soundcloud.com/player/?visual=true&url=https%3A%2F%2Fapi.soundcloud.com%2Ftracks%2F293&show_artwork=true"
    stub_oembed("https://soundcloud.com/oembed", "https://soundcloud.com/forss/flickermood", html: %(<iframe src="#{src}"></iframe>))
    stub_oembed("https://soundcloud.com/oembed", "https://soundcloud.com/forss/sets/soulhack", html: %(<iframe src="https://example.com/player"></iframe>))

    assert_includes MediaEmbeds::Resolver.resolve("https://soundcloud.com/forss/flickermood")[:html], %(src="#{ERB::Util.html_escape(src)}")
    assert_includes MediaEmbeds::Resolver.resolve("https://soundcloud.com/forss/sets/soulhack")[:html],
                    %(height: 450px; position: relative;"><iframe src="https://w.soundcloud.com/player/?show_artwork=true&amp;url=https%3A%2F%2Fsoundcloud.com%2Fforss%2Fsets%2Fsoulhack&amp;visual=true")
  end

  test "titles a post that has no title after its author" do
    stub_oembed("https://publish.x.com/oembed", "https://x.com/gumroad/status/1380521414818557955", author_name: "Gumroad", html: "<blockquote></blockquote>")

    embed = MediaEmbeds::Resolver.resolve("https://x.com/gumroad/status/1380521414818557955")

    assert_equal "Gumroad on X", embed[:title]
    assert_equal %(<div style="max-width: 550px;"><div style="left: 0; width: 100%; height: 600px; position: relative;"><iframe src="https://platform.twitter.com/embed/Tweet.html?dnt=true&amp;id=1380521414818557955" title="Gumroad on X" #{FRAME_ATTRIBUTES}></iframe></div></div>), embed[:html]
  end

  test "rounds the corners of a Spotify player" do
    stub_oembed("https://open.spotify.com/oembed", "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC", title: "Never Gonna Give You Up")

    assert_includes MediaEmbeds::Resolver.resolve("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC")[:html],
                    %(height: 152px; position: relative;"><iframe src="https://open.spotify.com/embed/track/4uLU6hMCjMI75M1A2tKUQC" title="Never Gonna Give You Up" style="top: 0; left: 0; width: 100%; height: 100%; position: absolute; border: 0; border-radius: 12px;")
  end

  test "caps a portrait video to the height of the screen" do
    stub_request(:get, %r{\Ahttps://www\.tiktok\.com/oembed}).to_return(status: 404)

    assert_match %r{\A<div style="max-width: 56.25vh;"><div style="left: 0; width: 100%; height: 0; position: relative; padding-bottom: 177.7778%;">},
                 MediaEmbeds::Resolver.resolve("https://www.tiktok.com/@scout2015/video/6718335390845095173")[:html]
  end

  test "embeds a provider that has no oEmbed without a request" do
    embed = MediaEmbeds::Resolver.resolve("https://tally.so/r/w4Qxyz")

    assert_equal ["https://tally.so/r/w4Qxyz", "Tally Forms"], embed.values_at(:title, :provider_name)
    assert_includes embed[:html], %(height: 800px; position: relative;"><iframe src="https://tally.so/embed/w4Qxyz")
  end

  test "follows a short link to the provider's page" do
    stub_request(:get, "https://short.example.com/launch").to_return(status: 301, headers: { "Location" => YOUTUBE_URL })
    stub_oembed("https://www.youtube.com/oembed", YOUTUBE_URL, title: "Launch")

    embed = MediaEmbeds::Resolver.resolve("https://short.example.com/launch")

    assert_equal [YOUTUBE_URL, "Launch"], embed.values_at(:url, :title)
    assert_includes embed[:html], %(src="https://www.youtube-nocookie.com/embed/Qku-fDzi3Os")
  end

  test "embeds the provider's page a page names as its canonical" do
    stub_page("https://videos.example.com/launch", %(<title>Launch</title><link rel="canonical" href="https://vimeo.com/76979871">))
    stub_request(:get, %r{\Ahttps://vimeo\.com/api/oembed\.json}).to_return(status: 403)

    embed = MediaEmbeds::Resolver.resolve("https://videos.example.com/launch")

    assert_equal ["https://vimeo.com/76979871", "Launch", "Vimeo"], embed.values_at(:url, :title, :provider_name)
  end

  test "embeds the player a page's oEmbed names" do
    stub_page("https://videos.example.com/launch", %(<link rel="alternate" type="application/json+oembed" href="/oembed?id=7">))
    stub_request(:get, "https://videos.example.com/oembed?id=7")
      .to_return(body: { title: "Launch", html: %(<iframe src="https://fast.wistia.net/embed/iframe/abc123xyz?seo=false"></iframe>) }.to_json)

    embed = MediaEmbeds::Resolver.resolve("https://videos.example.com/launch")

    assert_equal ["https://videos.example.com/launch", "Launch", "Wistia, Inc."], embed.values_at(:url, :title, :provider_name)
    assert_includes embed[:html], %(<iframe src="https://fast.wistia.net/embed/iframe/abc123xyz" title="Launch")
  end

  test "embeds the player a page's player card names, titled by the page" do
    stub_page("https://videos.example.com/launch", %(<title>Videos</title><meta property="og:title" content="Launch"><meta name="twitter:player" content="https://player.vimeo.com/video/76979871">))
    stub_request(:get, %r{\Ahttps://vimeo\.com/api/oembed\.json}).to_return(status: 404)

    embed = MediaEmbeds::Resolver.resolve("https://videos.example.com/launch")

    assert_equal ["Launch", "Vimeo"], embed.values_at(:title, :provider_name)
    assert_includes embed[:html], %(<iframe src="https://player.vimeo.com/video/76979871" title="Launch")
  end

  test "embeds nothing for a page that names no player it can embed" do
    stub_page("https://example.com/post", %(<title>Post</title><meta name="twitter:player" content="https://example.com/player">))

    assert_nil MediaEmbeds::Resolver.resolve("https://example.com/post")
  end

  test "requests nothing from a private address" do
    Resolv.stubs(:getaddresses).with("intranet.example.com").returns(["10.0.0.5"])

    assert_nil MediaEmbeds::Resolver.resolve("https://intranet.example.com/video")
  end

  test "follows no more than three redirects" do
    stub_request(:get, "https://example.com/loop").to_return(status: 302, headers: { "Location" => "/loop" })

    assert_nil MediaEmbeds::Resolver.resolve("https://example.com/loop")
    assert_requested :get, "https://example.com/loop", times: 4
  end

  test "embeds nothing for a link that is not to a web page" do
    ["", "javascript:alert(1)", "mailto:hi@example.com", "ftp://example.com/video.mp4", "https://example.com/#{"a" * 2_048}"].each do |url|
      assert_nil MediaEmbeds::Resolver.resolve(url), url
    end
  end

  test "remembers an embed it resolved" do
    oembed = stub_oembed("https://www.youtube.com/oembed", YOUTUBE_URL, title: "Launch")

    2.times { MediaEmbeds::Resolver.resolve(YOUTUBE_URL) }

    assert_requested oembed, times: 1
  end

  test "escapes the title it puts in the frame and drops a thumbnail not served over https" do
    stub_oembed("https://www.youtube.com/oembed", YOUTUBE_URL, title: %(Tips "&" <tricks>), thumbnail_url: "http://i.ytimg.com/vi/Qku-fDzi3Os/hqdefault.jpg")

    embed = MediaEmbeds::Resolver.resolve(YOUTUBE_URL)

    assert_equal %(Tips "&" <tricks>), embed[:title]
    assert_includes embed[:html], %(title="Tips &quot;&amp;&quot; &lt;tricks&gt;")
    assert_not embed.key?(:thumbnail_url)
  end

  private
    def stub_oembed(endpoint, url, **body)
      stub_request(:get, endpoint).with(query: hash_including(url:)).to_return(body: body.to_json, headers: { "Content-Type" => "application/json" })
    end

    def stub_page(url, head)
      stub_request(:get, url).to_return(body: "<!DOCTYPE html><html><head>#{head}</head><body></body></html>", headers: { "Content-Type" => "text/html; charset=utf-8" })
    end
end
