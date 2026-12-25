# frozen_string_literal: true

require "spec_helper"

describe RevokeLeakedAccessTokens do
  let(:seller) { create(:user) }
  let(:application) { create(:oauth_application, owner: seller) }
  let(:access_token) { create("doorkeeper/access_token", application:, resource_owner_id: seller.id, scopes: "view_sales") }
  let(:url) { "https://github.com/octocat/store/blob/main/config.js" }

  def report(token) = { "token" => token, "type" => "gumroad_access_token", "url" => url }

  it "revokes a reported token and emails its owner" do
    expect do
      described_class.new([report(access_token.plaintext_token || access_token.token)]).perform
    end.to have_enqueued_mail(ContactingCreatorMailer, :api_token_leaked).with(access_token.id, url)

    expect(access_token.reload).to be_revoked
  end

  it "emails once when a token is reported twice" do
    token = access_token.plaintext_token || access_token.token

    expect do
      described_class.new([report(token), report(token)]).perform
      described_class.new([report(token)]).perform
    end.to have_enqueued_mail(ContactingCreatorMailer, :api_token_leaked).once
  end

  it "emails the owner when the report comes again after the email could not be queued" do
    token = access_token.plaintext_token || access_token.token
    allow(ContactingCreatorMailer).to receive(:api_token_leaked).and_raise(RedisClient::CannotConnectError)
    expect { described_class.new([report(token)]).perform }.to raise_error(RedisClient::CannotConnectError)
    expect(access_token.reload).to be_revoked
    allow(ContactingCreatorMailer).to receive(:api_token_leaked).and_call_original

    expect do
      2.times { described_class.new([report(token)]).perform }
    end.to have_enqueued_mail(ContactingCreatorMailer, :api_token_leaked).with(access_token.id, url).once
  end

  it "sends no email for a token its owner turned off before the report" do
    access_token.revoke

    expect do
      described_class.new([report(access_token.plaintext_token || access_token.token)]).perform
    end.not_to have_enqueued_mail
  end

  it "ignores reports that match no token" do
    expect do
      described_class.new([report("gmrd_at_unknown"), report(nil), report(""), {}]).perform
    end.not_to have_enqueued_mail
  end
end
