# frozen_string_literal: true

require "test_helper"

# Through the router, which serves the frame only on Gumroad's own domain: a controller test
# would skip that constraint.
class MediaEmbedsFrameTest < ActionDispatch::IntegrationTest
  PAGE_URL = "https://example.com/posts/launch"

  setup do
    host! "app.test.gumroad.com"
  end

  test "sends a page a provider plays to the provider's player" do
    get "/media_embeds/frame", params: { url: "https://www.youtube.com/watch?v=Qku-fDzi3Os" }

    assert_redirected_to "https://www.youtube-nocookie.com/embed/Qku-fDzi3Os"
  end

  test "shows any other page as a card that links to it, the same for every visitor" do
    get "/media_embeds/frame", params: { url: PAGE_URL }

    assert_response :ok
    assert_select "a[href=?][target=_blank]", PAGE_URL do
      assert_select ".host", "example.com"
      assert_select ".url", PAGE_URL
    end
    assert_nil response.headers["Set-Cookie"]
    assert_nil response.headers["X-Frame-Options"]
    assert_equal "max-age=86400, public", response.headers["Cache-Control"]
  end

  test "finds no frame for a URL that is not a web page" do
    ["javascript:alert(1)", "ftp://example.com/file", "not a URL", nil].each do |url|
      get "/media_embeds/frame", params: { url: }.compact

      assert_response :not_found, url.inspect
    end
  end
end
