# frozen_string_literal: true

require "spec_helper"

describe "message verifiers" do
  def verifier_for(salt, digest, **options)
    ActiveSupport::MessageVerifier.new(Rails.application.key_generator.generate_key(salt), digest:, **options)
  end

  let(:purpose) { "message_verifiers_spec" }

  it "signs new messages with HMAC-SHA256" do
    token = Rails.application.message_verifier(purpose).generate("payload")

    expect(verifier_for(purpose, "SHA256").verified(token)).to eq("payload")
  end

  it "still verifies messages signed with HMAC-SHA1" do
    token = verifier_for(purpose, "SHA1").generate("payload")

    expect(Rails.application.message_verifier(purpose).verified(token)).to eq("payload")
  end

  it "signs blob signed IDs with HMAC-SHA256 and still finds blobs by HMAC-SHA1 ones" do
    blob = ActiveStorage::Blob.create_before_direct_upload!(filename: "test.txt", byte_size: 1, checksum: "x", content_type: "text/plain")
    sha1_signed_id = verifier_for("ActiveStorage", "SHA1").generate(blob.id, purpose: "blob_id")

    expect(verifier_for("ActiveStorage", "SHA256").verified(blob.signed_id, purpose: "blob_id")).to eq(blob.id)
    expect(ActiveStorage::Blob.find_signed(sha1_signed_id)).to eq(blob)
  end

  it "keeps Active Record signed IDs on Rails' legacy options" do
    legacy = verifier_for("active_record/signed_id", "SHA256", serializer: JSON, url_safe: true)

    expect(ActiveRecord::Base.signed_id_verifier.generate(42, purpose: "spec")).to eq(legacy.generate(42, purpose: "spec"))
  end
end
