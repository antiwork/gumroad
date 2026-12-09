# frozen_string_literal: true

require "spec_helper"

describe InstagramProfileFetcher do
  let(:token) { "instagram-test-token" }

  def stub_accounts(body: accounts_body, status: 200)
    WebMock.stub_request(:get, %r{graph\.facebook\.com/v25\.0/me/assigned_instagram_accounts\?})
           .to_return(status:, body: body.to_json, headers: { "Content-Type" => "application/json" })
  end

  def stub_media(body: media_body)
    WebMock.stub_request(:get, %r{graph\.facebook\.com/v25\.0/17841400000000000/media\?})
           .to_return(status: 200, body: body.to_json, headers: { "Content-Type" => "application/json" })
  end

  def account(id: "17841400000000000", username: "gumroad")
    { id:, username:, followers_count: 250_000, media_count: 1_200 }
  end

  def accounts_body = { data: [account] }

  def media_body
    { data: [{ id: "18000000000000000", timestamp: "2026-09-01T12:00:00+0000" }] }
  end

  it "returns the shared Instagram account's profile and latest post time" do
    stub_accounts
    stub_media

    result = described_class.new(token).fetch

    expect(result).to include(
      "user_id" => "17841400000000000",
      "username" => "gumroad",
      "followers_count" => 250_000,
      "media_count" => 1_200,
      "last_posted_at" => "2026-09-01T12:00:00+0000",
    )
    expect(WebMock).to have_requested(:get, %r{/me/assigned_instagram_accounts\?})
      .with(headers: { "Authorization" => "Bearer #{token}" })
  end

  it "links the first account when the seller shared several" do
    stub_accounts(body: { data: [account, account(id: "17841400000000999", username: "other")] })
    stub_media

    expect(described_class.new(token).fetch).to include("user_id" => "17841400000000000", "username" => "gumroad")
  end

  it "returns nil when no Instagram account was shared" do
    stub_accounts(body: { data: [] })

    expect(described_class.new(token).fetch).to be_nil
  end

  it "returns nil when the account has no id" do
    stub_accounts(body: { data: [{ username: "gumroad" }] })

    expect(described_class.new(token).fetch).to be_nil
  end

  it "returns nil when the token is blank" do
    expect(described_class.new(nil).fetch).to be_nil
  end

  it "returns nil when the body is not a Hash" do
    stub_accounts(body: ["not", "a", "profile"])

    expect(described_class.new(token).fetch).to be_nil
  end

  it "does not log the response body or token on an HTTP error" do
    stub_accounts(body: { error: { message: "private failure" } }, status: 403)
    logged = []
    allow(Rails.logger).to receive(:error) { |message| logged << message.to_s }

    expect(described_class.new(token).fetch).to be_nil
    expect(logged.join).to include("HTTP 403")
    expect(logged.join).not_to include("private failure")
    expect(logged.join).not_to include(token)
  end
end
