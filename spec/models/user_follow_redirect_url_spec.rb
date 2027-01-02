# frozen_string_literal: true

require "spec_helper"

describe User, "#follow_redirect_url" do
  let(:seller) { create(:user) }

  {
    "https://example.com/welcome?a=1#top" => "https://example.com/welcome?a=1#top",
    "  http://example.com  " => "http://example.com",
    "example.com/welcome" => "https://example.com/welcome",
    "example.com:8080/welcome" => "https://example.com:8080/welcome",
    "https://münchen.example/grüße" => "https://xn--mnchen-3ya.example/gr%C3%BC%C3%9Fe",
    "   " => nil,
  }.each do |typed, saved|
    it "saves #{typed.inspect} as #{saved.inspect}" do
      seller.update!(follow_redirect_url: typed)

      expect(seller.reload.follow_redirect_url).to eq(saved)
    end
  end

  [
    "javascript:alert(1)",
    "data:text/html,hi",
    "mailto:me@example.com",
    "ftp://example.com",
    "https:/example.com",
    "https://gumroad.com@example.com/",
    "not a url",
    "https://ü ber.example:port/",
    "https://example.com/#{"a" * User::MAX_LENGTH_FOLLOW_REDIRECT_URL}",
  ].each do |typed|
    it "refuses #{typed.truncate(50).inspect}" do
      expect(seller.update(follow_redirect_url: typed)).to be(false)
      expect(seller.errors.full_messages.to_sentence).to include("Please enter a valid URL")
    end
  end

  it "doesn't block an unrelated save when the saved URL is no longer valid" do
    seller.follow_redirect_url = "javascript:alert(1)"
    seller.save!(validate: false)

    expect(seller.reload.update(json_data: seller.json_data.merge("hide_wishlist_button" => true))).to be(true)
  end
end
