# frozen_string_literal: true

require "test_helper"

class MediaEmbeds::LegacyEmbedsTest < ActiveSupport::TestCase
  YOUTUBE_URL = "https://www.youtube.com/watch?v=Qku-fDzi3Os"
  YOUTUBE_PLAYER = "https://www.youtube-nocookie.com/embed/Qku-fDzi3Os"
  POST_URL = "https://x.com/gumroad/status/1917256988179804482"
  POST_PLAYER = "https://platform.twitter.com/embed/Tweet.html?dnt=true&id=1917256988179804482"
  PAGE_URL = "https://example.com/posts/launch"
  PAGE_FRAME = "#{PROTOCOL}://#{DOMAIN}/media_embeds/frame?url=#{CGI.escape(PAGE_URL)}"
  BOX_STYLE = "left: 0; width: 100%; height: 0; position: relative; padding-bottom: 56.25%;"

  test "plays a page in its provider's player, in the box Iframely sized" do
    html = %(<div style="#{BOX_STYLE}"><iframe src="//cdn.iframe.ly/api/iframe?url=#{CGI.escape(YOUTUBE_URL)}&amp;key=0123abcd" allowfullscreen></iframe></div>)

    frame = Nokogiri::HTML.fragment(MediaEmbeds::LegacyEmbeds.rewrite(html)).at_css("iframe")

    assert_equal [YOUTUBE_PLAYER, BOX_STYLE], [frame["src"], frame.parent["style"]]
  end

  test "frames a page no provider plays in Gumroad's frame" do
    html = %(<iframe src="https://iframely.net/api/iframe?app=1&amp;url=#{CGI.escape(PAGE_URL)}&amp;key=0123abcd"></iframe>)

    assert_equal %(<iframe src="#{PAGE_FRAME}"></iframe>), MediaEmbeds::LegacyEmbeds.rewrite(html)
  end

  test "replaces an embed.js card with the provider's player, titled as the seller saved it, and drops the script" do
    html = %(<div class="tiptap__raw" data-title="Gumroad on X" data-url="#{POST_URL}"><div class="iframely-embed" style="max-width: 550px;"><div class="iframely-responsive" style="padding-bottom: 100%;"><a href="https://twitter.com/gumroad/status/1917256988179804482" data-iframely-url="https://cdn.iframe.ly/api/iframe?url=#{CGI.escape(POST_URL)}&amp;key=0123abcd"></a></div></div><script async src="https://cdn.iframe.ly/embed.js" charset="utf-8"></script></div>)

    fragment = Nokogiri::HTML.fragment(MediaEmbeds::LegacyEmbeds.rewrite(html))
    frame = fragment.at_css(".tiptap__raw > div > div > iframe")

    assert_equal [POST_PLAYER, "Gumroad on X", "left: 0; width: 100%; height: 600px; position: relative;"], [frame["src"], frame["title"], frame.parent["style"]]
    assert_equal POST_URL, fragment.at_css(".tiptap__raw")["data-url"]
    assert_empty fragment.css("script, .iframely-embed")
  end

  test "replaces an embed.js card no provider plays with Gumroad's frame, titled by its host" do
    html = %(<div class="iframely-embed"><div class="iframely-responsive"><a href="#{PAGE_URL}" data-iframely-url></a></div></div>)

    frame = Nokogiri::HTML.fragment(MediaEmbeds::LegacyEmbeds.rewrite(html)).at_css("iframe")

    assert_equal [PAGE_FRAME, "example.com", "left: 0; width: 100%; height: 120px; position: relative;"], [frame["src"], frame["title"], frame.parent["style"]]
  end

  test "falls back to the page the rich text names when the frame names none" do
    in_node = %(<div class="tiptap__raw" data-url="#{YOUTUBE_URL}"><iframe src="//cdn.iframe.ly/api/iframe"></iframe></div>)
    beside_node = %(<iframe src="//cdn.iframe.ly/api/iframe"></iframe>)

    assert_equal YOUTUBE_PLAYER, Nokogiri::HTML.fragment(MediaEmbeds::LegacyEmbeds.rewrite(in_node)).at_css("iframe")["src"]
    assert_equal %(<iframe src="#{PAGE_FRAME}"></iframe>), MediaEmbeds::LegacyEmbeds.rewrite(beside_node, url: PAGE_URL)
  end

  test "plays a page saved with the rest of the pasted tag after it" do
    ["https://www.youtube.com/embed/Qku-fDzi3Os", YOUTUBE_URL].each do |page|
      html = %(<iframe src="//cdn.iframe.ly/api/iframe?url=#{CGI.escape(%(#{page}" frameborder="0"))}&amp;key=0123abcd"></iframe>)

      assert_equal %(<iframe src="#{YOUTUBE_PLAYER}"></iframe>), MediaEmbeds::LegacyEmbeds.rewrite(html), page
    end
  end

  test "asks for the page of a frame that names none" do
    short_link = "https://iframely.net/AbCd1234?theme=dark"
    named = %(<iframe src="//cdn.iframe.ly/api/iframe?url=#{CGI.escape(PAGE_URL)}"></iframe>)
    asked = []
    page_for = lambda do |src|
      asked << src
      URI.parse(YOUTUBE_URL)
    end

    rewritten = MediaEmbeds::LegacyEmbeds.rewrite(%(<iframe src="#{short_link}"></iframe>#{named}), page_for:)

    assert_equal %(<iframe src="#{YOUTUBE_PLAYER}"></iframe><iframe src="#{PAGE_FRAME}"></iframe>), rewritten
    assert_equal [short_link], asked
  end

  test "returns HTML without a legacy embed as the same string" do
    [
      "<p>Launch day</p>",
      %(<p>We used iframely.</p><iframe src="#{YOUTUBE_PLAYER}"></iframe>),
      %(<iframe src="https://iframely.net.example.com/api/iframe?url=#{CGI.escape(PAGE_URL)}"></iframe>),
    ].each { |html| assert_same html, MediaEmbeds::LegacyEmbeds.rewrite(html) }
    assert_nil MediaEmbeds::LegacyEmbeds.rewrite(nil)
  end

  test "yields each embed with its page and the embed it became, and leaves one that names no page" do
    no_page = %(<iframe src="https://cdn.iframe.ly/api/iframe?key=0123abcd"></iframe>)
    html = %(<iframe src="//cdn.iframe.ly/api/iframe?url=#{CGI.escape(YOUTUBE_URL)}"></iframe>#{no_page}<iframe src="https://iframely.net/api/iframe?url=#{CGI.escape(PAGE_URL)}"></iframe>)
    yielded = []

    rewritten = MediaEmbeds::LegacyEmbeds.rewrite(html) { |page, embed| yielded << [page&.to_s, embed&.provider&.name] }

    assert_equal [[YOUTUBE_URL, "YouTube"], [nil, nil], [PAGE_URL, nil]], yielded
    assert_includes rewritten, no_page
  end

  test "plays a page in the embed it is given for it" do
    html = %(<iframe src="https://iframely.net/api/iframe?url=#{CGI.escape(PAGE_URL)}"></iframe>)
    youtube = MediaEmbeds::Providers.for_page(URI.parse(YOUTUBE_URL))

    rewritten = MediaEmbeds::LegacyEmbeds.rewrite(html, embed_for: ->(page) { youtube if page.to_s == PAGE_URL })

    assert_equal %(<iframe src="#{YOUTUBE_PLAYER}"></iframe>), rewritten
  end

  test "knows Gumroad's frame by its whole address" do
    frame = MediaEmbeds::LegacyEmbeds.frame_url(URI.parse(PAGE_URL))

    assert_equal PAGE_FRAME, frame
    assert MediaEmbeds::LegacyEmbeds.frame?(frame)
    assert_not MediaEmbeds::LegacyEmbeds.frame?("https://example.com/media_embeds/frame?url=#{CGI.escape(PAGE_URL)}")
    assert_not MediaEmbeds::LegacyEmbeds.frame?(%(#{frame}" onload="alert(1)))
  end

  test "takes only a web page as the page" do
    assert_equal PAGE_URL, MediaEmbeds::LegacyEmbeds.page_uri(" #{PAGE_URL} ").to_s
    ["javascript:alert(1)", "ftp://example.com/file", "https://user:secret@example.com/", "https:///launch", "#{PAGE_URL}/#{"a" * 2_048}", "https://exa mple.com", nil].each do |url|
      assert_nil MediaEmbeds::LegacyEmbeds.page_uri(url), url
    end
  end

  test "reads the page a seller pasted a title onto, or a sentence after" do
    {
      "#{YOUTUBE_URL} Making $100,000 with bots" => YOUTUBE_URL,
      "#{YOUTUBE_URL}    #{YOUTUBE_URL}" => YOUTUBE_URL,
      "www.youtube.com/watch?v=Qku-fDzi3Os" => YOUTUBE_URL,
      # A title pasted on with no space at all is cut only when a provider plays the page before it.
      "#{YOUTUBE_URL}中文简介：" => YOUTUBE_URL,
    }.each do |saved, page|
      assert_equal page, MediaEmbeds::LegacyEmbeds.page_uri(saved).to_s, saved
    end
  end

  test "keeps a name in another script that ends the address itself" do
    assert_equal "https://example.com/products/%D8%AD%D9%82%D9%8A%D8%A8%D8%A9",
                 MediaEmbeds::LegacyEmbeds.page_uri("https://example.com/products/حقيبة").to_s
    assert_equal "https://example.com/%D8%B5%D9%88%D8%B1",
                 MediaEmbeds::LegacyEmbeds.page_uri("https://example.com/صور").to_s
  end

  test "drops the invisible characters a copy brings along, and escapes the rest of the address" do
    {
      "#{YOUTUBE_URL}\u00a0" => YOUTUBE_URL,
      "#{YOUTUBE_URL}\u00a0Who this video is for" => YOUTUBE_URL,
      "#{YOUTUBE_URL}\u200f" => YOUTUBE_URL,
      "https://example.com/حقيبة" => "https://example.com/%D8%AD%D9%82%D9%8A%D8%A8%D8%A9",
      "https://example.com/x?text=هلا+" => "https://example.com/x?text=%D9%87%D9%84%D8%A7+",
    }.each do |saved, page|
      assert_equal page, MediaEmbeds::LegacyEmbeds.page_uri(saved).to_s, saved
    end
  end

  test "reads no page out of a sentence that merely starts with a word and a dot" do
    ["Launch day", "Ship 1.2 today", "e.g. this one", "https://exa mple.com", "blob:https://www.youtube.com/a1787b9b"].each do |saved|
      assert_nil MediaEmbeds::LegacyEmbeds.page_uri(saved), saved
    end
  end
end
