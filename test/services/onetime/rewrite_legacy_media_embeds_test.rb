# frozen_string_literal: true

require "test_helper"

class Onetime::RewriteLegacyMediaEmbedsTest < ActiveSupport::TestCase
  YOUTUBE_URL = "https://www.youtube.com/watch?v=Qku-fDzi3Os"
  YOUTUBE_PLAYER = "https://www.youtube-nocookie.com/embed/Qku-fDzi3Os"
  VIDEO_PAGE_URL = "https://videos.example.com/launch"
  WISTIA_PLAYER = "https://fast.wistia.net/embed/iframe/abc123xyz"
  PAGE_URL = "https://example.com/posts/launch"
  PAGE_FRAME = "#{PROTOCOL}://#{DOMAIN}/media_embeds/frame?url=#{CGI.escape(PAGE_URL)}"

  setup do
    Resolv.stubs(:getaddresses).returns(["93.184.216.34"])
    stub_page(VIDEO_PAGE_URL, %(<link rel="alternate" type="application/json+oembed" href="/oembed?id=7">))
    stub_request(:get, "https://videos.example.com/oembed?id=7").to_return(body: { title: "Launch", html: %(<iframe src="#{WISTIA_PLAYER}"></iframe>) }.to_json)
    stub_page(PAGE_URL, "<title>Launch</title>")
  end

  test "a dry run counts what it would rewrite and writes nothing" do
    product = create_product(description: legacy_frame(YOUTUBE_URL) + legacy_frame(PAGE_URL))

    result = nil
    assert_no_changes -> { product.reload.description } do
      capture_io { result = Onetime::RewriteLegacyMediaEmbeds.process }
    end

    assert_equal({ records: { "Link" => 1 }, embeds: { ["YouTube", "www.youtube.com"] => 1, ["Gumroad frame", "example.com"] => 1 } }, result)
  end

  test "rewrites the legacy embeds of every source, following each page to its player, and leaves the rest" do
    product = create_product(description: "<p>Launch</p>#{legacy_frame(YOUTUBE_URL)}")
    deleted_product = create_product(description: legacy_frame(YOUTUBE_URL), deleted_at: Time.current)
    other_product = create_product(description: "<p>No embeds</p>")
    post = create_installment(message: %(<div class="tiptap__raw" data-url="#{VIDEO_PAGE_URL}"><div class="iframely-embed"><div class="iframely-responsive"><a href="#{VIDEO_PAGE_URL}"></a></div></div><script async src="https://cdn.iframe.ly/embed.js"></script></div>))
    rich_content_nodes = [
      { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Watch on iframe.ly" }] },
      { "type" => "mediaEmbed", "attrs" => { "url" => PAGE_URL, "html" => %(<iframe src="//cdn.iframe.ly/api/iframe"></iframe>) } },
    ]
    rich_content = create_rich_content(entity: other_product, description: rich_content_nodes)
    section_doc = { "type" => "doc", "content" => [{ "type" => "raw", "attrs" => { "url" => YOUTUBE_URL, "html" => legacy_frame(YOUTUBE_URL) } }] }
    section = SellerProfileRichTextSection.create!(seller: other_product.user, json_data: { "text" => section_doc })

    result = nil
    assert_no_changes -> { [product.reload.updated_at, other_product.reload.description] } do
      capture_io { result = Onetime::RewriteLegacyMediaEmbeds.process(dry_run: false, batch_size: 2) }
    end

    assert_equal({ "Link" => 2, "Installment" => 1, "RichContent" => 1, "SellerProfileRichTextSection" => 1 }, result[:records])
    assert_equal %(<p>Launch</p><iframe src="#{YOUTUBE_PLAYER}"></iframe>), product.reload.description
    assert_equal %(<iframe src="#{YOUTUBE_PLAYER}"></iframe>), deleted_product.reload.description
    assert_equal [WISTIA_PLAYER], frame_srcs(post.reload.message)
    assert_empty Nokogiri::HTML.fragment(post.message).css("script, .iframely-embed")
    paragraph, embed = rich_content.reload.description
    assert_equal "Watch on iframe.ly", paragraph["content"].first["text"]
    assert_equal [PAGE_URL, %(<iframe src="#{PAGE_FRAME}"></iframe>)], embed["attrs"].values_at("url", "html")
    assert_equal %(<iframe src="#{YOUTUBE_PLAYER}"></iframe>), section.reload.json_data.dig("text", "content", 0, "attrs", "html")
  end

  test "asks Iframely for the page of each of its short links, and leaves one Iframely doesn't know" do
    stub_page("https://iframely.net/AbCd1234", %(<meta name="canonical" content="#{YOUTUBE_URL}">))
    stub_page("https://cdn.iframe.ly/Zz9qQ0xw", %(<meta name="canonical" content="https://iframely.com/">))
    unknown = %(<iframe src="//cdn.iframe.ly/Zz9qQ0xw"></iframe>)
    product = create_product(description: %(<iframe src="https://iframely.net/AbCd1234?theme=dark"></iframe>#{unknown}))

    result = nil
    capture_io { result = Onetime::RewriteLegacyMediaEmbeds.process(dry_run: false) }

    assert_equal({ records: { "Link" => 1 }, embeds: { ["YouTube", "www.youtube.com"] => 1, ["no URL"] => 1 } }, result)
    assert_equal %(<iframe src="#{YOUTUBE_PLAYER}"></iframe>#{unknown}), product.reload.description
  end

  private
    def legacy_frame(page) = %(<iframe src="https://iframely.net/api/iframe?url=#{CGI.escape(page)}&amp;key=0123abcd"></iframe>)

    def frame_srcs(html) = Nokogiri::HTML.fragment(html).css("iframe").map { _1["src"] }

    def stub_page(url, head)
      stub_request(:get, url).to_return(body: "<!DOCTYPE html><html><head>#{head}</head><body></body></html>", headers: { "Content-Type" => "text/html; charset=utf-8" })
    end
end
