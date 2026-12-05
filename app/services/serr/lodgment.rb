# frozen_string_literal: true

# Writes one SERR reporting period to a zip: the platform document, one document per seller, and
# a CSV of sellers left out for missing mandatory fields. Run it from a production console; the
# zip holds seller PII and bank details, so move it straight to the lodging machine and delete it.
# The ARN is Gumroad's ATO reference number from Online services for non-residents.
#
#   Serr::Lodgment.new(
#     period_start: Date.new(2024, 7, 1),
#     aud_per_usd_by_quarter: { Date.new(2024, 7, 1) => "1.4892", Date.new(2024, 10, 1) => "1.5321" },
#     platform: Serr::Lodgment.gumroad_platform(arn: "...", contact_name: "...", contact_email: "...",
#                                               signatory_name: "...", signatory_id: "..."),
#   ).write(Rails.root.join("tmp"))
class Serr::Lodgment
  GUMROAD_NAME = "Gumroad, Inc."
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

  def initialize(period_start:, aud_per_usd_by_quarter:, platform:)
    @period_start = period_start
    @records = Serr::SellerRecords.new(period_start:, aud_per_usd_by_quarter:)
    @builder = Serr::ReportBuilder.new(platform:, period_start:, period_end: period_start.advance(months: 6) - 1.day)
  end

  # Returns the zip path and a summary of what went in and what was left out.
  def write(directory)
    path = File.join(directory, "serr-#{@period_start.strftime("%Y-%m")}.zip")
    included = 0
    gross_aud = 0.to_d

    Zip::File.open(path, Zip::File::CREATE) do |zip|
      zip.get_output_stream("SHRNGECONTXBLPMT.xml") { |file| file.write(@builder.parent_document) }
      @builder.child_documents(@records.each).each do |seller, xml|
        included += 1
        gross_aud += seller.transactions.sum(&:gross_aud)
        zip.get_output_stream(format("SHRNGECONTXBLPMTPYE/%06d.xml", included)) { |file| file.write(xml) }
      end
      zip.get_output_stream("rejected_sellers.csv") { |file| file.write(rejections_csv) }
    end

    { path:, included:, rejected: @builder.rejections.size, gross_aud: gross_aud.round(2), rejection_reasons: rejection_reason_counts }
  end

  private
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
