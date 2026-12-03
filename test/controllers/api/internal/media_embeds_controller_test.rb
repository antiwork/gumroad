# frozen_string_literal: true

require "test_helper"

class Api::Internal::MediaEmbedsControllerTest < ActionController::TestCase
  tests Api::Internal::MediaEmbedsController

  EMBED = { html: "<div></div>", title: "Launch", url: "https://vimeo.com/76979871", provider_name: "Vimeo" }.freeze

  test "GET show answers the embed for the link" do
    sign_in create_user
    MediaEmbeds::Resolver.expects(:resolve).with("https://vimeo.com/76979871").returns(EMBED)

    get :show, params: { url: "https://vimeo.com/76979871" }, format: :json

    assert_equal 200, response.status
    assert_equal({ "embed" => EMBED.stringify_keys }, response.parsed_body)
  end

  test "GET show answers no embed for a link it cannot embed" do
    sign_in create_user
    MediaEmbeds::Resolver.expects(:resolve).with("https://example.com/post").returns(nil)

    get :show, params: { url: "https://example.com/post" }, format: :json

    assert_equal 200, response.status
    assert_equal({ "embed" => nil }, response.parsed_body)
  end

  test "GET show rejects a request without a link" do
    sign_in create_user

    assert_raises(ActionController::ParameterMissing) { get :show, format: :json }
  end

  test "GET show fetches nothing for a visitor who is not signed in" do
    MediaEmbeds::Resolver.expects(:resolve).never

    get :show, params: { url: "https://vimeo.com/76979871" }, format: :json

    assert_equal 404, response.status
  end
end
