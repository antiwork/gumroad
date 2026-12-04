# frozen_string_literal: true

require "spec_helper"

describe "message verifiers" do
  def verifier_for(salt, digest)
    ActiveSupport::MessageVerifier.new(Rails.application.key_generator.generate_key(salt), digest:)
  end

  let(:purpose) { "message_verifiers_spec" }

  it "keeps signing with HMAC-SHA1 while the switch is transitional" do
    token = Rails.application.message_verifier(purpose).generate("payload")

    expect(verifier_for(purpose, "SHA1").verified(token)).to eq("payload")
  end

  it "verifies messages signed with HMAC-SHA256 or HMAC-SHA1" do
    verifier = Rails.application.message_verifier(purpose)

    expect(verifier.verified(verifier_for(purpose, "SHA256").generate("payload"))).to eq("payload")
    expect(verifier.verified(verifier_for(purpose, "SHA1").generate("payload"))).to eq("payload")
  end

  it "finds a blob by a signed ID signed with HMAC-SHA256" do
    blob = ActiveStorage::Blob.create_before_direct_upload!(filename: "test.txt", byte_size: 1, checksum: "x", content_type: "text/plain")
    signed_id = verifier_for("ActiveStorage", "SHA256").generate(blob.id, purpose: "blob_id")

    expect(ActiveStorage::Blob.find_signed(signed_id)).to eq(blob)
  end
end
