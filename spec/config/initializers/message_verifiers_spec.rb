# frozen_string_literal: true

require "spec_helper"

describe "message verifiers" do
  let(:purpose) { "message_verifiers_spec" }
  let(:secret) { Rails.application.key_generator.generate_key(purpose) }

  it "signs new messages with HMAC-SHA256" do
    token = Rails.application.message_verifier(purpose).generate("payload")

    expect(ActiveSupport::MessageVerifier.new(secret, digest: "SHA256").verified(token)).to eq("payload")
    expect(ActiveSupport::MessageVerifier.new(secret, digest: "SHA1").verified(token)).to be_nil
  end

  it "still verifies messages signed with HMAC-SHA1" do
    legacy_token = ActiveSupport::MessageVerifier.new(secret, digest: "SHA1").generate("payload")

    expect(Rails.application.message_verifier(purpose).verified(legacy_token)).to eq("payload")
  end
end
