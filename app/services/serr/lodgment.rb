# frozen_string_literal: true

# Packages one SERR reporting period as the ATO accepts it: a single bulk message holding the
# platform document and one document per seller, plus a CSV of the sellers left out for missing
# mandatory fields. Run it from a production console; the output holds seller PII and bank
# details, so move it straight to the lodging machine and delete it. The ARN is Gumroad's ATO
# reference number from Online services for non-residents.
#
#   Serr::Lodgment.new(
#     period_start: Date.new(2024, 7, 1),
#     aud_per_usd_by_quarter: { Date.new(2024, 7, 1) => "1.4892", Date.new(2024, 10, 1) => "1.5321" },
#     platform: Serr::Lodgment.gumroad_platform(arn: "...", contact_name: "...", contact_email: "...",
#                                               signatory_name: "...", signatory_id: "..."),
#   ).write(Rails.root.join("tmp"))
class Serr::Lodgment
  GUMROAD_NAME = "Gumroad, Inc."
  REJECTED_CSV_NAME = "rejected_sellers.csv"
  GUMROAD_ADDRESS = Serr::ReportBuilder::Address.new(
    line1: "548 Market St, PMB 41309",
    line2: nil,
    locality: "San Francisco",
    state: "CA",
    postcode: "94104-5401",
    country_code: "us"
  )

  def self.gumroad_platform(arn:, contact_name:, contact_email:, signatory_name:, signatory_id:)
    Serr::ReportBuilder::Platform.new(
      arn:,
      name: GUMROAD_NAME,
      contact_name:,
      contact_email:,
      address: GUMROAD_ADDRESS,
      signatory_name:,
      signatory_id:
    )
  end

  # sender: the electronic data provider named in the bulk message header. A platform lodging for
  # itself is its own provider, so the default is the ARN as the identifier value and ARN as the kind
  # of number it is; pass one in when the ATO expects another number or kind.
  def initialize(period_start:, aud_per_usd_by_quarter:, platform:, sender: nil, generated_at: Time.current,
                 unique_id: -> { SecureRandom.hex(8) })
    @period_start = period_start
    @period_end = period_start.advance(months: 6) - 1.day
    @platform = platform
    @generated_at = generated_at
    @records = Serr::SellerRecords.new(period_start:, aud_per_usd_by_quarter:)
    @builder = Serr::ReportBuilder.new(platform:, period_start:, period_end: @period_end, generated_at:)
    @sender = sender || Serr::BulkMessage::Sender.new(
      identifier_name: Serr::BulkMessage::IDENTIFIER_NAME_ARN,
      identifier_value: platform.arn
    )
    @unique_id = unique_id
  end

  # Writes the period as one ATO bulk message: one BulkBusinessDocumentMessage holding the platform
  # document and one document per complete seller, each behind its Record_Delimiter, plus the CSV of
  # sellers left out. Returns the file path and a summary of what went in and what was left out.
  def write(directory)
    children = @builder.child_documents(@records.each)
    message = Serr::BulkMessage.new(message_identifier: message_identifier, sender: @sender,
                                    generated_at: @generated_at)

    path = File.join(directory, "#{Serr::BulkMessage::PARENT_DOCUMENT_NAME}.xml")
    File.write(path, message.build(@builder.parent_document, children.map(&:last)))
    rejected_path = File.join(directory, REJECTED_CSV_NAME)
    File.write(rejected_path, rejections_csv)

    { path:, rejected_csv_path: rejected_path, included: children.size, rejected: @builder.rejections.size,
      gross_aud: children.sum { |seller, _| seller.transactions.sum(&:gross_aud) }.round(2),
      rejection_reasons: rejection_reason_counts }
  end

  private
    # Every generated id starts with "AU", the year of the period, then the platform's ARN, and each
    # is used once, ever. The ATO checks that shape.
    def message_identifier
      "AU#{@period_end.year}#{@platform.arn}#{@unique_id.call}"
    end

    def rejections_csv
      CSV.generate do |csv|
        csv << ["Seller ID", "Missing"]
        @builder.rejections.each { |rejection| csv << [rejection.seller_id, rejection.reasons.join("; ")] }
      end
    end

    def rejection_reason_counts
      @builder.rejections.flat_map(&:reasons).tally
    end
end
