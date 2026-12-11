# frozen_string_literal: true

require "spec_helper"

describe Serr::ReportBuilder do
  let(:parent_schema) { Nokogiri::XML::Schema(File.read(Rails.root.join("spec/fixtures/serr/shrngecontxblpmt.xsd"))) }
  let(:child_schema) { Nokogiri::XML::Schema(File.read(Rails.root.join("spec/fixtures/serr/shrngecontxblpmtpye.xsd"))) }
  let(:platform) do
    Serr::Lodgment.gumroad_platform(arn: "123456789012", contact_name: "Tax Team", contact_email: "tax@example.com",
                                    signatory_name: "Jane Signer", signatory_id: "signer@example.com")
  end
  let(:builder) do
    described_class.new(platform:, period_start: Date.new(2024, 7, 1), period_end: Date.new(2024, 12, 31),
                        generated_at: Time.utc(2026, 12, 4, 12), unique_id: -> { "fixed-id" })
  end
  let(:address) do
    described_class::Address.new(line1: "1 George Street", line2: nil, locality: "Sydney", state: "NSW", postcode: "2000", country_code: "au")
  end
  let(:transaction) do
    described_class::Transaction.new(period_start: Date.new(2024, 7, 1), period_end: Date.new(2024, 9, 30),
                                     gross_aud: BigDecimal("150.456"), gst_aud: BigDecimal("13.678"), fees_aud: BigDecimal("15.1"), activity_count: 3)
  end
  let(:individual) do
    described_class::Seller.new(
      id: "seller-1", individual: true, first_name: "Zoë", last_name: "O'Brien", birthday: Date.new(1990, 5, 1),
      organisation_name: nil, abn: nil, tin: nil, tin_country_code: nil, email: "zoe@example.com",
      phone: described_class::Phone.new(country_code: "61", area_code: nil, landline: nil, mobile: "0412345678"),
      address:,
      financial_account: described_class::FinancialAccount.new(kind: :domestic, name: "Zoe OBrien", bank_identifier: "062000", account_identifier: "12345678"),
      transactions: [transaction]
    )
  end

  def errors(schema, xml)
    schema.validate(Nokogiri::XML(xml)).map(&:message)
  end

  it "builds a platform document that satisfies the ATO schema" do
    xml = builder.parent_document

    expect(errors(parent_schema, xml)).to be_empty
    document = Nokogiri::XML(xml).remove_namespaces!
    expect(document.at("/SHRNGECONTXBLPMTRequest/BusinessDocumentBusinessGeneratedId").text).to eq("AU2024123456789012fixed-id")
    expect(document.at("RP/AustralianTaxationOfficeReferenceNumberId").text).to eq("123456789012")
    expect(document.at("RP/ReporterDeclaration/SignatureD").text).to eq("2026-12-04")
  end

  it "builds a seller document that satisfies the ATO schema, in AUD, with names reduced to the allowed characters" do
    (_, xml), = builder.child_documents([individual])

    expect(errors(child_schema, xml)).to be_empty
    document = Nokogiri::XML(xml).remove_namespaces!
    expect(document.at("Individual/PersonNameDetailsGivenNameT").text).to eq("Zoe")
    expect(document.at("Individual/PersonNameDetailsFamilyNameT").text).to eq("O'Brien")
    expect(document.at("DomesticFinancialIdentifiers/FinancialInstitutionAccountBankStateBranchN").text).to eq("062000")
    expect(document.at("Transaction/MiscellaneousFunctionalCurrencyC").text).to eq("AUD")
    expect(document.at("Transaction/IncomeGrossA").text).to eq("150.46")
    expect(document.at("Transaction/GoodsAndServicesTaxPayableA").text).to eq("13.68")
    expect(document.at("Transaction/ExpenseFeesCommissionsA").text).to eq("15.10")
    expect(document.at("Transaction/FinancialInstitutionAccountFinancialInstitutionAccountN").text).to eq("12345678")
  end

  it "reports a business by ABN when it has one, and by TIN otherwise, never both" do
    business = individual.with(individual: false, organisation_name: "Acme Pty Ltd", abn: "51824753556", tin: nil,
                               financial_account: described_class::FinancialAccount.new(kind: :online, name: nil, bank_identifier: nil, account_identifier: "acme@example.com"))
    with_tin = business.with(id: "seller-2", abn: nil, tin: "123456789", tin_country_code: "au")

    (_, abn_xml), (_, tin_xml) = builder.child_documents([business, with_tin])

    expect(errors(child_schema, abn_xml)).to be_empty
    expect(errors(child_schema, tin_xml)).to be_empty
    expect(Nokogiri::XML(abn_xml).remove_namespaces!.at("TIN")).to be_nil
    expect(Nokogiri::XML(tin_xml).remove_namespaces!.at("NonIndividual/AustralianBusinessNumberId")).to be_nil
    expect(Nokogiri::XML(tin_xml).remove_namespaces!.at("TIN/TaxIdentificationNumberId").text).to eq("123456789")
  end

  it "splits a long street address across both lines instead of overflowing the first" do
    long = individual.with(address: address.with(line1: "Unit 12, Level 3, 123 Very Long Street Name Boulevard Extension"))

    (_, xml), = builder.child_documents([long])

    expect(errors(child_schema, xml)).to be_empty
    document = Nokogiri::XML(xml).remove_namespaces!
    expect(document.at("SellerAddress/AddressDetailsLine1T").text.length).to be <= 50
    expect(document.at("SellerAddress/AddressDetailsLine2T").text).to be_present
  end

  it "leaves out sellers missing mandatory fields and says what each is missing" do
    no_phone = individual.with(id: "seller-3", phone: nil, birthday: nil)
    business_without_ids = individual.with(id: "seller-4", individual: false, organisation_name: "Acme", abn: nil, tin: nil)

    documents = builder.child_documents([individual, no_phone, business_without_ids])

    expect(documents.map { |seller, _| seller.id }).to eq(["seller-1"])
    expect(builder.rejections.map(&:to_h)).to eq([
                                                   { seller_id: "seller-3", reasons: ["date of birth", "phone"] },
                                                   { seller_id: "seller-4", reasons: ["ABN or TIN"] }
                                                 ])
  end
end
