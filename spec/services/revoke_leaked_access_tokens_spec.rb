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

  it "ignores reports that match no token" do
    expect do
      described_class.new([report("gmrd_at_unknown"), report(nil), report(""), {}]).perform
    end.not_to have_enqueued_mail
  end
end
