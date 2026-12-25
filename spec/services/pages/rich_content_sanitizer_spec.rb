# frozen_string_literal: true

require "spec_helper"

describe Pages::RichContentSanitizer do
  def sanitize(html) = Nokogiri::HTML5.fragment(described_class.sanitize(html).to_s)

  # What the editor saves for an inserted link: the resolver's HTML in its "raw" node.
  def inserted(url)
    embed = MediaEmbeds::Providers.for_page(URI.parse(url)) || raise("no provider for #{url}")
    size = embed.size
    box = size[:ratio] ? "height: 0; position: relative; padding-bottom: #{size[:ratio]}%;" : "height: #{size[:height]}px; position: relative;"
    html = %(<div style="left: 0; width: 100%; #{box}"><iframe src="#{ERB::Util.h(embed.src)}" title="A title" style="#{MediaEmbeds::Resolver::FRAME_STYLE}" allowfullscreen allow="#{MediaEmbeds::Resolver::FRAME_ALLOW}"></iframe></div>)
    html = %(<div style="max-width: #{size[:max_width]};">#{html}</div>) if size[:max_width]
    %(<div class="tiptap__raw" data-title="A title" data-url="#{url}" data-thumbnail="https://i.ytimg.com/t.jpg">#{html}</div>)
  end

  let(:video) { inserted("https://www.youtube.com/watch?v=dQw4w9WgXcQ") }
  let(:post) { inserted("https://x.com/gumroad/status/1234567890") }

  it "keeps an inserted video with its size and the attributes the editor reads back" do
    result = sanitize("<p>Before</p>#{video}<p>After</p>")

    frame = result.at_css(".tiptap__raw iframe")
    expect(frame["src"]).to start_with("https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ")
    expect(frame["title"]).to eq("A title")
    expect(frame["style"]).to eq(MediaEmbeds::Resolver::FRAME_STYLE)
    expect(frame["allow"]).to eq(MediaEmbeds::Resolver::FRAME_ALLOW)
    expect(frame.key?("allowfullscreen")).to be(true)
    expect(frame.parent["style"]).to eq("left: 0; width: 100%; height: 0; position: relative; padding-bottom: 56.25%;")
    expect(result.at_css(".tiptap__raw").to_h).to include(
      "data-title" => "A title", "data-url" => "https://www.youtube.com/watch?v=dQw4w9WgXcQ", "data-thumbnail" => "https://i.ytimg.com/t.jpg"
    )
    expect(result.css("p").map(&:text)).to eq(%w[Before After])
  end

  it "keeps an inserted X post with its height and width" do
    frame = sanitize(post).at_css(".tiptap__raw iframe")

    expect(frame["src"]).to start_with("https://platform.twitter.com/embed/Tweet.html")
    expect(frame.parent["style"]).to eq("left: 0; width: 100%; height: 600px; position: relative;")
    expect(frame.parent.parent["style"]).to eq("max-width: 550px;")
  end

  it "keeps the height a seller gave an embed" do
    resized = post.sub("height: 600px", "height: 412.5px").sub('<div style="left', '<div data-original-height="600px" style="left')
    box = sanitize(resized).at_css("iframe").parent

    expect(box["style"]).to include("height: 412.5px")
    expect(box["data-original-height"]).to eq("600px")
  end

  it "returns the same markup when it runs again" do
    once = described_class.sanitize(video + post)

    expect(described_class.sanitize(once)).to eq(once)
  end

  it "drops frames that are not a known player" do
    [
      %(<iframe src="https://evil.example/embed"></iframe>),
      %(<iframe src="https://www.youtube-nocookie.com.evil.example/embed/dQw4w9WgXcQ"></iframe>),
      %(<iframe src="javascript:alert(1)"></iframe>),
      %(<iframe srcdoc="<script>alert(1)</script>"></iframe>),
      %(<iframe></iframe>),
    ].each do |html|
      expect(sanitize("<p>Hi</p>#{html}").css("iframe, script")).to be_empty, html
    end
  end

  it "drops srcdoc, handlers and children from a known player" do
    frame = sanitize(video.sub("<iframe ", %(<iframe srcdoc="<script>alert(1)</script>" onload="alert(1)" name="top" ))
                          .sub("</iframe>", "<img src=x onerror=alert(1)></iframe>")).at_css("iframe")

    expect(frame.keys).to contain_exactly("src", "title", "style", "allow", "allowfullscreen")
    expect(frame.children).to be_empty
  end

  it "never keeps a style that would place a frame over the page" do
    overlay = "position: fixed; top: 0; left: 0; width: 100vw; height: 900px; z-index: 9999; margin-top: -500px;"
    src = "https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ"

    expect(sanitize(%(<iframe src="#{src}" style="#{overlay}"></iframe>)).at_css("iframe")["style"]).to be_nil
    expect(sanitize(%(<div style="#{overlay}"><iframe src="#{src}"></iframe></div>)).at_css("div")["style"])
      .to eq("left: 0; width: 100%; height: 900px; position: relative;")
    expect(sanitize(%(<p style="#{overlay}">Hi</p><div style="#{overlay}">Hi</div>)).css("[style]")).to be_empty
  end

  it "keeps only a web link as the address of an embed" do
    expect(sanitize(video.sub(/data-url="[^"]*"/, 'data-url="javascript:alert(1)"')).at_css(".tiptap__raw")["data-url"]).to be_nil
  end
end
