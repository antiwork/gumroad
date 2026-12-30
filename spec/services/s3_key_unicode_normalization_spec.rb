# frozen_string_literal: true

require "spec_helper"

describe S3KeyUnicodeNormalization do
  # "música.pdf" with the "ú" as a single precomposed character (NFC form)
  let(:nfc_key) { "attachments/#{SecureRandom.hex}/original/m\u00FAsica.pdf" }
  # The same key with the "ú" decomposed into "u" + combining acute accent (NFD form)
  let(:nfd_key) { nfc_key.unicode_normalize(:nfd) }

  describe ".variants" do
    it "returns the other normalization forms of a key with accented characters" do
      expect(described_class.variants(nfc_key)).to eq([nfd_key])
      expect(described_class.variants(nfd_key)).to eq([nfc_key])
    end

    it "returns an empty array for plain-ASCII keys" do
      expect(described_class.variants("attachments/abc123/original/plain.pdf")).to eq([])
    end

    it "returns an empty array for keys that cannot be normalized" do
      invalid = "attachments/\xC3(".dup.force_encoding(Encoding::UTF_8)
      expect(described_class.variants(invalid)).to eq([])
    end

    it "includes the percent-decoded form of a key that stores a percent-encoded filename" do
      encoded_key = "attachments/3b64aa5d254bf341c075700d302cf19d/original/iGdP%202012%20Agosto%20(HD).mp4"
      decoded_key = "attachments/3b64aa5d254bf341c075700d302cf19d/original/iGdP 2012 Agosto (HD).mp4"

      expect(described_class.variants(encoded_key)).to eq([decoded_key])
    end

    it "keeps a plus sign as it is in the percent-decoded form" do
      encoded_key = "attachments/abc123/original/BootCamp%20Q%26A%20Monday+16.mp4"

      expect(described_class.variants(encoded_key)).to eq(["attachments/abc123/original/BootCamp Q&A Monday+16.mp4"])
    end

    it "returns no variants for a key with an encoded path separator or a dot segment" do
      expect(described_class.variants("attachments/abc123/original/%2e%2e%2fother/file.pdf")).to eq([])
      expect(described_class.variants("attachments/abc123/original/%2e%2e/file.pdf")).to eq([])
    end

    it "includes the HTML-entity-decoded form of a key that stores an escaped filename" do
      escaped_key = "attachments/8630630060343/d0b2c3883f2e4853b723485daba443f9/original/Claude_Beginner&#39;s_Guide.pdf"
      decoded_key = "attachments/8630630060343/d0b2c3883f2e4853b723485daba443f9/original/Claude_Beginner's_Guide.pdf"

      expect(described_class.variants(escaped_key)).to eq([decoded_key])
    end

    it "returns no variants for a key whose entity-decoded form has an encoded slash or backslash" do
      expect(described_class.variants("attachments/abc123/original/&#46;&#46;/file.pdf")).to eq([])
      expect(described_class.variants("attachments/abc123/original/a&#92;b.pdf")).to eq([])
      expect(described_class.variants("attachments/abc123/original/a&#47;b.pdf")).to eq([])
    end
  end

  describe ".existing_variant" do
    it "returns the normalization form under which the object actually exists" do
      Aws::S3::Resource.new.bucket(S3_BUCKET).object(nfd_key).upload_file(
        File.new("spec/support/fixtures/test.pdf"),
        content_type: "application/pdf"
      )

      expect(described_class.existing_variant(nfc_key)).to eq(nfd_key)
    end

    it "returns nil when no variant exists in the bucket" do
      expect(described_class.existing_variant(nfc_key)).to be_nil
    end

    it "returns nil without calling S3 for plain-ASCII keys" do
      expect(Aws::S3::Resource).not_to receive(:new)
      expect(described_class.existing_variant("attachments/abc123/original/plain.pdf")).to be_nil
    end

    it "returns the HTML-entity-decoded key when the object exists under the decoded name" do
      escaped_key = "attachments/#{SecureRandom.hex}/original/Claude_Beginner&#39;s_Guide.pdf"
      decoded_key = escaped_key.sub("Claude_Beginner&#39;s_Guide.pdf", "Claude_Beginner's_Guide.pdf")
      Aws::S3::Resource.new.bucket(S3_BUCKET).object(decoded_key).upload_file(
        File.new("spec/support/fixtures/test.pdf"),
        content_type: "application/pdf"
      )

      expect(described_class.existing_variant(escaped_key)).to eq(decoded_key)
    end

    it "returns the percent-decoded key when the object exists under the decoded name" do
      encoded_key = "attachments/#{SecureRandom.hex}/original/iGdP%202012%20Agosto%20(HD).mp4"
      decoded_key = encoded_key.sub("iGdP%202012%20Agosto%20(HD).mp4", "iGdP 2012 Agosto (HD).mp4")
      Aws::S3::Resource.new.bucket(S3_BUCKET).object(decoded_key).upload_file(
        File.new("spec/support/fixtures/test.pdf"),
        content_type: "application/pdf"
      )

      expect(described_class.existing_variant(encoded_key)).to eq(decoded_key)
    end
  end
end
