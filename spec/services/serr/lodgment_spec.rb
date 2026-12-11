# frozen_string_literal: true

require "spec_helper"

describe Serr::Lodgment do
  let(:parent_schema) { Nokogiri::XML::Schema(File.read(Rails.root.join("spec/fixtures/serr/shrngecontxblpmt.xsd"))) }
  let(:child_schema) { Nokogiri::XML::Schema(File.read(Rails.root.join("spec/fixtures/serr/shrngecontxblpmtpye.xsd"))) }
  let(:complete_seller) { create(:user) }
  let(:seller_without_phone) { create(:user) }
  let(:platform) do
    described_class.gumroad_platform(arn: "123456789012", contact_name: "Tax Team", contact_email: "tax@example.com",
                                     signatory_name: "Jane Signer", signatory_id: "signer@example.com")
  end

  before do
    [complete_seller, seller_without_phone].each do |seller|
      create(:user_compliance_info, user: seller, created_at: Time.utc(2024, 12, 1), country: "Australia", state: "Victoria", city: "Melbourne", zip_code: "3000",
                                    phone: seller == complete_seller ? "0398765432" : nil)
      create(:australian_bank_account, user: seller, created_at: Time.utc(2024, 12, 1))
      create(:purchase, link: create(:product, user: seller), seller:, price_cents: 2_000, purchase_state: "successful",
                        created_at: Time.utc(2025, 2, 1))
    end
  end

  it "writes the platform and complete sellers as one ATO bulk message, plus the sellers left out" do
    summary = nil
    Dir.mktmpdir do |directory|
      summary = described_class.new(
        period_start: Date.new(2025, 1, 1),
        aud_per_usd_by_quarter: { Date.new(2025, 1, 1) => "1.6", Date.new(2025, 4, 1) => "1.55" },
        platform:,
        generated_at: Time.utc(2026, 12, 4, 12),
        unique_id: -> { "fixed-id" }
      ).write(directory)

      expect(File.basename(summary[:path])).to eq("SHRNGECONTXBLPMT.xml")
      document = Nokogiri::XML(File.read(summary[:path]))
      expect(document.errors).to be_empty

      body = document.at("/*[local-name()='BulkBusinessDocumentMessage']/*[local-name()='BulkBusinessDocumentBody']")
      expect(body.element_children.map(&:name)).to eq(%w[Record_Delimiter SHRNGECONTXBLPMTRequest Record_Delimiter SHRNGECONTXBLPMTPYERequest])

      delimiters = body.element_children.select { |node| node.name == "Record_Delimiter" }
      expect(delimiters.map { |node| node["DocumentType"] }).to eq(%w[PARENT CHILD])
      expect(delimiters.last["RelatedDocumentID"]).to eq(delimiters.first["DocumentID"])

      header = document.at("/*[local-name()='BulkBusinessDocumentMessage']/*[local-name()='BulkBusinessDocumentHeader']")
      # Header element names hold dots, so they are found by name rather than by XPath.
      sender = header.element_children.find { |node| node.name == "Sender" }
      fields = sender.element_children.to_h { |node| [node.name, node.text] }
      expect(fields["Message.Identifier.Text"]).to eq("AU2025123456789012fixed-id")
      # Gumroad lodges for itself, so the sender is its own ARN: the kind of number, then the number.
      expect(fields["IdentificationDetails.IdentifierName.Text"]).to eq("ARN")
      expect(fields["IdentificationDetails.IdentifierValue.Text"]).to eq("123456789012")

      # The documents carry their own default namespaces, so they are found by name, not XPath.
      parent = body.element_children.find { |node| node.name == "SHRNGECONTXBLPMTRequest" }
      child = body.element_children.find { |node| node.name == "SHRNGECONTXBLPMTPYERequest" }
      expect(parent_schema.validate(Nokogiri::XML(parent.to_xml)).map(&:message)).to be_empty
      expect(child_schema.validate(Nokogiri::XML(child.to_xml)).map(&:message)).to be_empty
      seller_document = Nokogiri::XML(child.to_xml).remove_namespaces!
      expect(seller_document.at("EntityId").text).to eq(complete_seller.external_id)
      expect(seller_document.at("ContactDetails/ElectronicContactTelephoneAreaC").text).to eq("03")

      expect(CSV.parse(File.read(summary[:rejected_csv_path]))).to eq(
        [["Seller ID", "Missing"], [seller_without_phone.external_id, "phone"]]
      )
    end

    expect(summary).to include(included: 1, rejected: 1, gross_aud: BigDecimal("32"), rejection_reasons: { "phone" => 1 })
  end
end
