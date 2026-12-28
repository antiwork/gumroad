# frozen_string_literal: true

require "spec_helper"

describe MailerHelper do
  describe "#from_email_address_name" do
    context "when name doesn't contain special characters" do
      it "returns the name" do
        expect(from_email_address_name("John The Creator")).to eq("John The Creator")
      end
    end

    context "when name contains colon character" do
      it "strips the colon and returns the cleaned name" do
        expect(from_email_address_name("John: The Creator")).to eq("John The Creator")
      end
    end

    context "when name contains a pipe and another symbol but no accented letters" do
      it "returns the name" do
        expect(from_email_address_name("Jane Doe | Design Co.")).to eq("Jane Doe | Design Co.")
        expect(from_email_address_name("Books | Music | Art")).to eq("Books | Music | Art")
      end
    end

    context "when name contains an accented letter and a symbol" do
      it "falls back to Gumroad" do
        # One name per Unicode block in EXTENDED_LATIN_REGEX
        ["Müller & Co", "Łukasz, Inc.", "Ștefan | Design"].each do |name|
          expect(from_email_address_name(name)).to eq("Gumroad")
        end
      end
    end

    context "when name contains an accented letter but no symbol" do
      it "returns the name" do
        expect(from_email_address_name("José Müller")).to eq("José Müller")
      end
    end

    context "when name is too long once encoded for the From header" do
      # Full-width mathematical letters: 4 UTF-8 bytes each, so 59 characters is 212 bytes,
      # and the RFC 2047 base64 encoding pushes the From header past Resend's 320-character limit.
      let(:seller_name) { "𝗣𝗮𝘁𝗿𝗶𝗰𝗸 𝗛𝗲𝗹𝗺 - 𝗗𝗲𝗿 𝘇𝘄𝗲𝗶𝘁𝗯𝗲𝘀𝘁𝗲 𝗩𝗲𝗿𝗸𝗮𝘂𝗳𝘀𝘁𝗿𝗮𝗶𝗻𝗲𝗿 𝗗𝗲𝘂𝘁𝘀𝗰𝗵𝗹𝗮𝗻𝗱𝘀." }

      it "shortens the name at a character boundary" do
        shortened = from_email_address_name(seller_name)

        expect(shortened).not_to eq(seller_name)
        expect(shortened).to be_valid_encoding
        expect(shortened.bytesize).to be <= MailerHelper.const_get(:MAX_FROM_EMAIL_NAME_BYTES)
        expect(shortened).to start_with("𝗣𝗮𝘁𝗿𝗶𝗰𝗸 𝗛𝗲𝗹𝗺")
      end

      it "gives a From header Resend accepts" do
        from = from_address_with_name(seller_name, "patrickhelm@creators.gumroad.com")
        expect(Mail::Field.new("From", from).encoded.length).to be <= 320
      end

      it "keeps a long name that still fits the encoded header" do
        name = "𝗣" * 30
        from = from_address_with_name(name, "#{"a" * 20}@creators.gumroad.com")

        expect(from_email_address_name(name)).to eq(name)
        expect(Mail::Field.new("From", from).encoded.length).to be <= 320
      end

      it "keeps a long ASCII name" do
        name = "A" * 100
        expect(from_email_address_name(name)).to eq(name)
      end
    end
  end

  describe "#from_address_with_name" do
    it "leaves a name without RFC 5322 specials unquoted" do
      expect(from_address_with_name("Bob", "bob@example.com")).to eq("Bob <bob@example.com>")
    end

    it "quotes a name containing a comma" do
      expect(from_address_with_name("Smith, John", "bob@example.com")).to eq(%("Smith, John" <bob@example.com>))
    end

    it "quotes a name containing angle brackets" do
      expect(from_address_with_name("i27312TAG<b>x</b>", "bob@example.com")).to eq(%("i27312TAG<b>x</b>" <bob@example.com>))
    end

    it "falls back to Gumroad when the name has no usable value" do
      expect(from_address_with_name(nil, "bob@example.com")).to eq("Gumroad <bob@example.com>")
    end
  end
end
