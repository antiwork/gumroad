# frozen_string_literal: true

require "test_helper"

# Through the router, which serves the frame only on Gumroad's own domain: a controller test
# would skip that constraint.
class MediaEmbedsFrameTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  PAGE_URL = "https://example.com/posts/launch"
  VIDEO_URL = "https://example.com/media/clip.mp4"

  setup do
    host! "app.test.gumroad.com"
  end

  test "sends a page a provider plays to the provider's player" do
    get "/media_embeds/frame", params: { url: "https://www.youtube.com/watch?v=Qku-fDzi3Os" }

    assert_redirected_to "https://www.youtube-nocookie.com/embed/Qku-fDzi3Os"
  end

  test "sends a Cloudflare Stream watch page to its player" do
    get "/media_embeds/frame", params: { url: "https://customer-f33zs165nr7gyfy4.cloudflarestream.com/6b9e68b07dfee8cc2d116e4c51d6a957/watch" }

    assert_redirected_to "https://customer-f33zs165nr7gyfy4.cloudflarestream.com/6b9e68b07dfee8cc2d116e4c51d6a957/iframe"
  end

  test "sends a page saved with the rest of the pasted tag after it to the provider's player" do
    get "/media_embeds/frame", params: { url: %(https://www.youtube.com/embed/Qku-fDzi3Os" frameborder="0") }

    assert_redirected_to "https://www.youtube-nocookie.com/embed/Qku-fDzi3Os"
  end

  test "sends a page saved with the text pasted after it to the provider's player" do
    get "/media_embeds/frame", params: { url: "https://youtu.be/Qku-fDzi3Os\u00A0How we launched" }

    assert_redirected_to "https://www.youtube-nocookie.com/embed/Qku-fDzi3Os"
  end

  test "shows any other page as a card that links to it, the same for every visitor" do
    get "/media_embeds/frame", params: { url: PAGE_URL }

    assert_response :ok
    assert_select "a[href=?][target=_blank]", PAGE_URL do
      assert_select ".host", "example.com"
      assert_select ".path", "/posts/launch"
    end
    assert_nil response.headers["Set-Cookie"]
    assert_nil response.headers["X-Frame-Options"]
    assert_equal "max-age=86400, public", response.headers["Cache-Control"]
  end

  test "sets no cookie for a signed-in team member either" do
    sign_in create_user(is_team_member: true)

    get "/media_embeds/frame", params: { url: PAGE_URL }

    assert_response :ok
    assert_nil response.headers["Set-Cookie"]
  end

  test "shows under the host only what follows it in the URL" do
    {
      "https://www.example.com/posts/launch?ref=feed#comments" => "/posts/launch?ref=feed#comments",
      "https://example.com/" => nil,
      "https://example.com" => nil,
    }.each do |url, path|
      get "/media_embeds/frame", params: { url: }

      assert_select ".host", "example.com"
      if path
        assert_select ".path", path
      else
        assert_select ".path", false, url
      end
    end
  end

  test "plays a link straight to a video file in the browser's own player" do
    get "/media_embeds/frame", params: { url: VIDEO_URL }

    assert_response :ok
    assert_select "video[src=?][controls][playsinline]", VIDEO_URL
    assert_select "a", false
    assert_nil response.headers["Set-Cookie"]
    assert_equal "max-age=86400, public", response.headers["Cache-Control"]
  end

  test "tells a video file by the extension that ends its path, over https only" do
    {
      "https://example.com/media/clip.MP4?token=abc" => true,
      "https://example.com/media/clip.webm#t=10" => true,
      "https://example.com/media/clip.mp4.html" => false,
      "https://example.com/watch?file=clip.mp4" => false,
      "http://example.com/media/clip.mp4" => false,
    }.each do |url, video|
      get "/media_embeds/frame", params: { url: }

      assert_response :ok, url
      assert_select "video[src=?]", url, { count: video ? 1 : 0 }, url
      assert_select "a[href=?]", url, { count: video ? 0 : 1 }, url
    end
  end

  test "plays a video file whose name holds a character ASCII lacks" do
    get "/media_embeds/frame", params: { url: "https://example.com/media/clip-1080\u00D71920.mp4" }

    assert_response :ok
    assert_select "video[src=?]", "https://example.com/media/clip-1080%C3%971920.mp4"
  end

  test "finds no frame for a URL that is not a web page" do
    ["javascript:alert(1)", "ftp://example.com/file", "not a URL", nil].each do |url|
      get "/media_embeds/frame", params: { url: }.compact

      assert_response :not_found, url.inspect
    end
  end
end
