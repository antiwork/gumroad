# frozen_string_literal: true

require "spec_helper"

describe Serr::BulkMessage do
  let(:sender) { described_class::Sender.new(identifier_name: "ARN", identifier_value: "30003814483") }
  let(:message) do
    described_class.new(message_identifier: "AU2026123456789012fixed-id", sender:,
                        generated_at: Time.utc(2026, 12, 4, 12))
  end
  let(:parent_xml) { '<SHRNGECONTXBLPMTRequest xmlns="http://www.sbr.gov.au/ato/shrngecontxblpmtrequest"><A>1</A></SHRNGECONTXBLPMTRequest>' }
  let(:child_xml) { '<SHRNGECONTXBLPMTPYERequest xmlns="http://www.sbr.gov.au/ato/shrngecontxblpmtpyerequest"><B>2</B></SHRNGECONTXBLPMTPYERequest>' }

  it "wraps the platform and seller documents in one envelope, each behind its record delimiter" do
    document = Nokogiri::XML(message.build(parent_xml, [child_xml, child_xml]))

    expect(document.errors).to be_empty
    envelope = document.at("/*[local-name()='BulkBusinessDocumentMessage']")
    expect(envelope.namespace.href).to eq(described_class::NAMESPACE)
    # Header fields keep the dots in their names, as the ATO's own samples do.
    expect(document.at("/*[local-name()='BulkBusinessDocumentMessage']/*[local-name()='BulkBusinessDocumentHeader']/*[local-name()='Message.Type.Text']").text).to eq(described_class::MESSAGE_TYPE)
    expect(document.at("/*[local-name()='BulkBusinessDocumentMessage']/*[local-name()='BulkBusinessDocumentHeader']/*[local-name()='Message.Timestamp.Generation.Datetime']").text).to eq("2026-12-04T12:00:00Z")
    expect(document.at("/*[local-name()='BulkBusinessDocumentMessage']/*[local-name()='BulkBusinessDocumentHeader']/*[local-name()='Sender']/*[local-name()='IdentificationDetails.IdentifierValue.Text']").text).to eq("30003814483")
    expect(document.at("/*[local-name()='BulkBusinessDocumentMessage']/*[local-name()='BulkBusinessDocumentHeader']/*[local-name()='Sender']/*[local-name()='Message.Identifier.Text']").text).to eq("AU2026123456789012fixed-id")

    records = document.xpath("/*[local-name()='BulkBusinessDocumentMessage']/*[local-name()='BulkBusinessDocumentBody']/*[local-name()='Record_Delimiter']")
    expect(records.map { |r| r["DocumentID"] }).to eq(["BUSID-1.0", "BUSID-1.1", "BUSID-1.2"])
    expect(records.map { |r| r["DocumentType"] }).to eq(["PARENT", "CHILD", "CHILD"])
    expect(records.map { |r| r["DocumentName"] }).to eq(%w[SHRNGECONTXBLPMT SHRNGECONTXBLPMTPYE SHRNGECONTXBLPMTPYE])
    expect(records.drop(1).map { |r| r["RelatedDocumentID"] }).to eq(["BUSID-1.0", "BUSID-1.0"])

    # Each document keeps its own namespace and sits after its delimiter.
    documents = document.xpath("/*[local-name()='BulkBusinessDocumentMessage']/*[local-name()='BulkBusinessDocumentBody']/*")
      .reject { |node| node.name == "Record_Delimiter" }
    expect(documents.map(&:name)).to eq(%w[SHRNGECONTXBLPMTRequest SHRNGECONTXBLPMTPYERequest SHRNGECONTXBLPMTPYERequest])
    expect(documents.map { |d| d.namespace.href }).to eq([Serr::ReportBuilder::PARENT_NAMESPACE,
                                                          Serr::ReportBuilder::CHILD_NAMESPACE,
                                                          Serr::ReportBuilder::CHILD_NAMESPACE])
    expect(document.at("/*[local-name()='BulkBusinessDocumentMessage']/*[local-name()='BulkBusinessDocumentBody']/*[local-name()='SHRNGECONTXBLPMTRequest']/*[local-name()='A']").text).to eq("1")
  end
end
