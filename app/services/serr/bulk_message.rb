# frozen_string_literal: true

# Wraps the SERR documents for one reporting period in the ATO's bulk message envelope, the way
# the ATO's own sample files are shaped (`BulkBusinessDocumentMessage` in the bde namespace): a
# header naming the electronic data provider and its software, then a body made of the platform
# (parent) document and one child document per seller, each preceded by a `Record_Delimiter` element
# that gives the document a local id and, for a child, points back at the parent's id.
#
# The samples the ATO sent on 2026-12-07 show structure only and are not valid for lodging; the
# element names and order below follow them. The documents themselves are built by
# Serr::ReportBuilder and are unchanged.
class Serr::BulkMessage
  NAMESPACE = "http://ato.gov.au/bde/bbdm"
  MESSAGE_TYPE = "shrngecontxblpmt.0001.lodge.request"
  PARENT_DOCUMENT_NAME = "SHRNGECONTXBLPMT"
  CHILD_DOCUMENT_NAME = "SHRNGECONTXBLPMTPYE"
  # The organisation that wrote the software, which is not the sender when another provider lodges.
  SOFTWARE_ORGANISATION = "Gumroad, Inc."
  SOFTWARE_NAME = "Gumroad SERR lodgment"
  SOFTWARE_VERSION = "1.0"

  # The electronic data provider the header names: the party the ATO holds responsible for the
  # message. identifier_name is the kind of reference number given and identifier_value is the
  # number, so a platform lodging for itself passes its own number and the kind it is.
  Sender = Data.define(:identifier_name, :identifier_value)
  IDENTIFIER_NAME_ARN = "ARN"

  attr_reader :message_identifier

  def initialize(message_identifier:, sender:, generated_at: Time.current)
    @message_identifier = message_identifier
    @sender = sender
    @generated_at = generated_at
  end

  # parent_xml and children_xml are document strings as Serr::ReportBuilder returns them.
  def build(parent_xml, children_xml)
    builder = Nokogiri::XML::Builder.new(encoding: "UTF-8") do |xml|
      xml.BulkBusinessDocumentMessage(xmlns: NAMESPACE) do
        xml.BulkBusinessDocumentHeader do
          xml.send("Message.Type.Text", MESSAGE_TYPE)
          xml.send("Message.Timestamp.Generation.Datetime", @generated_at.utc.iso8601)
          xml.Sender do
            xml.send("IdentificationDetails.IdentifierName.Text", @sender.identifier_name)
            xml.send("IdentificationDetails.IdentifierValue.Text", @sender.identifier_value)
            xml.send("Message.Identifier.Text", @message_identifier)
          end
          xml.SoftwareInformation do
            xml.send("OrganisationNameDetails.OrganisationalName.Text", SOFTWARE_ORGANISATION)
            xml.send("SoftwareInformation.ProductName.Text", SOFTWARE_NAME)
            xml.send("SoftwareInformation.ProductVersion.Text", SOFTWARE_VERSION)
          end
        end
        xml.BulkBusinessDocumentBody do
          write_record(xml, "1.0", PARENT_DOCUMENT_NAME, parent_xml)
          children_xml.each_with_index do |child_xml, index|
            write_record(xml, "1.#{index + 1}", CHILD_DOCUMENT_NAME, child_xml, related_to: record_id("1.0"))
          end
        end
      end
    end
    builder.to_xml
  end

  private
    def record_id(suffix)
      "BUSID-#{suffix}"
    end

    def write_record(xml, suffix, document_name, document_xml, related_to: nil)
      attributes = { DocumentID: record_id(suffix), DocumentName: document_name,
                     DocumentType: related_to ? "CHILD" : "PARENT" }
      attributes[:RelatedDocumentID] = related_to if related_to
      xml.Record_Delimiter(**attributes)
      # The document carries its own default namespace, so it is inserted as a parsed node rather
      # than nested inside the envelope builder's namespace.
      xml << Nokogiri::XML(document_xml).root.to_xml
    end
end
