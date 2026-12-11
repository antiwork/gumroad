# frozen_string_literal: true

# Builds the ATO Sharing Economy Reporting Regime (SERR) documents for one half-year reporting
# period: a parent SHRNGECONTXBLPMT document describing Gumroad as the reporting platform, and one
# child SHRNGECONTXBLPMTPYE document per seller. Element names and order follow the ATO's
# SHRNGECONTXBLPMT v1.5 schema package; spec/fixtures/serr holds the XSDs we validate against.
#
# Sellers that cannot satisfy the schema's mandatory fields are left out of the documents and
# returned in #rejections, so one incomplete seller never gets the whole lodgment rejected.
class Serr::ReportBuilder
  PARENT_NAMESPACE = "http://www.sbr.gov.au/ato/shrngecontxblpmtrequest"
  CHILD_NAMESPACE = "http://www.sbr.gov.au/ato/shrngecontxblpmtpyerequest"

  # BIG 4.5 lists content creation under Service; the adviser signs off on this mapping.
  ACTIVITY_CODE = "Service"
  ACTIVITY_SUB_CODE = "Content creation"
  CURRENCY = "AUD"

  # The ATO's name fields accept only this character set; anything else is transliterated or dropped.
  PERSON_NAME_DISALLOWED = /[^0-9a-zA-Z .,?(){}:;'|\-_=\\\/@#$%*=&"]/
  ORGANISATION_NAME_DISALLOWED = /[^0-9a-zA-Z .,?!(){}\[\]:;'`|\-_=\\\/@#$%&"]/

  # The signatory is the person declaring the report true and correct; the ATO requires it
  # whenever the platform lodges for itself.
  Platform = Data.define(:arn, :name, :contact_name, :contact_email, :address, :signatory_name, :signatory_id)
  Address = Data.define(:line1, :line2, :locality, :state, :postcode, :country_code)
  Phone = Data.define(:country_code, :area_code, :landline, :mobile)
  # kind is :domestic (BSB + account), :international (bank id + account) or :online (e.g. PayPal).
  FinancialAccount = Data.define(:kind, :name, :bank_identifier, :account_identifier)
  # A quarter of the reporting period; amounts are already in AUD. gross_aud includes gst_aud, the
  # Australian GST collected on the sales.
  Transaction = Data.define(:period_start, :period_end, :gross_aud, :gst_aud, :fees_aud, :activity_count)
  Seller = Data.define(:id, :individual, :first_name, :last_name, :birthday, :organisation_name,
                       :abn, :tin, :tin_country_code, :email, :phone, :address,
                       :financial_account, :transactions)
  Rejection = Data.define(:seller_id, :reasons)

  attr_reader :rejections

  def initialize(platform:, period_start:, period_end:, generated_at: Time.current, unique_id: -> { SecureRandom.uuid })
    @platform = platform
    @period_start = period_start
    @period_end = period_end
    @generated_at = generated_at
    @unique_id = unique_id
    @rejections = []
  end

  def parent_document
    build(PARENT_NAMESPACE, "SHRNGECONTXBLPMTRequest") do |xml|
      xml.BusinessDocumentBusinessGeneratedId(reference_id)
      xml.LodgmentTypeC("New")
      xml.MessageTimestampGenerationDt(@generated_at.utc.iso8601)
      xml.RP do
        xml.BusinessDocumentBusinessGeneratedId(reference_id)
        xml.LodgmentTypeC("New")
        xml.PeriodStartD(@period_start.iso8601)
        xml.PeriodEndD(@period_end.iso8601)
        xml.AustralianTaxationOfficeReferenceNumberId(@platform.arn)
        xml.BusinessNameOrganisationNameDetailsOrganisationalNameT(clean(@platform.name, ORGANISATION_NAME_DISALLOWED, 200))
        address(xml, @platform.address, "ReporterStreetAddress")
        xml.ReporterContactDetails do
          xml.PersonUnstructuredNameFullNameT(clean(@platform.contact_name, PERSON_NAME_DISALLOWED, 200))
          xml.ElectronicContactElectronicMailAddressT(@platform.contact_email)
        end
        xml.ResidentialAddressDetailsCountryC(@platform.address.country_code)
        xml.ReporterDeclaration do
          xml.StatementTypeC("TrueAndCorrect")
          xml.StatementAcceptedI("true")
          xml.SignatureD(@generated_at.to_date.iso8601)
          xml.SignatoryIdentifierT(clean(@platform.signatory_id, ORGANISATION_NAME_DISALLOWED, 200))
          xml.PersonUnstructuredNameFullNameT(clean(@platform.signatory_name, PERSON_NAME_DISALLOWED, 200))
        end
      end
    end
  end

  # Returns [seller, xml] pairs for every seller that passes the mandatory-field checks.
  def child_documents(sellers)
    sellers.filter_map do |seller|
      reasons = missing_fields(seller)
      if reasons.any?
        @rejections << Rejection.new(seller_id: seller.id, reasons:)
        next
      end
      [seller, child_document(seller)]
    end
  end

  # The reasons a seller would be left out of the lodgment, empty when the seller is reportable.
  # Public so a dry run can count them without building a document nobody reads.
  def missing_fields(seller)
    missing_field_reasons(seller)
  end

  private
    # Every SETP1, SETP30 and SETPP1 is used once, ever. The ATO checks SETPP1 starts with "AU",
    # a four-digit year, then the platform's ARN.
    def reference_id
      "AU#{@period_end.year}#{@platform.arn}#{@unique_id.call}"
    end

    def child_document(seller)
      build(CHILD_NAMESPACE, "SHRNGECONTXBLPMTPYERequest") do |xml|
        xml.BusinessDocumentBusinessGeneratedId(reference_id)
        xml.LodgmentTypeC("New")
        xml.SellerCollection do
          xml.Seller do
            xml.EntityId(seller.id)
            seller.individual ? individual(xml, seller) : non_individual(xml, seller)
            if seller.tin.present? && !(seller.individual == false && seller.abn.present?)
              xml.TIN do
                xml.TaxIdentificationNumberId(seller.tin)
                xml.AddressDetailsCountryC(seller.tin_country_code)
              end
            end
            xml.SellerAddressCollection { address(xml, seller.address, "SellerAddress") }
            contact(xml, seller)
            financial_account(xml, seller.financial_account)
          end
        end
        xml.TransactionCollection do
          seller.transactions.each { |transaction| transaction(xml, seller, transaction) }
        end
      end
    end

    def individual(xml, seller)
      xml.Individual do
        xml.PersonNameDetailsFamilyNameT(clean(seller.last_name, PERSON_NAME_DISALLOWED, 40))
        xml.PersonNameDetailsGivenNameT(clean(seller.first_name, PERSON_NAME_DISALLOWED, 40))
        xml.PersonDemographicDetailsBirthD(seller.birthday.iso8601)
        xml.AustralianBusinessNumberId(seller.abn) if seller.abn.present?
      end
    end

    # The ATO wants an ABN or a TIN for a business, never both.
    def non_individual(xml, seller)
      xml.NonIndividual do
        xml.AustralianBusinessNumberId(seller.abn) if seller.abn.present?
        xml.OrganisationNameDetailsOrganisationalNameT(clean(seller.organisation_name, ORGANISATION_NAME_DISALLOWED, 200))
      end
    end

    def contact(xml, seller)
      phone = seller.phone
      xml.ContactDetails do
        xml.ElectronicContactTelephoneCountryC(phone.country_code) if phone.country_code.present?
        xml.ElectronicContactTelephoneAreaC(phone.area_code) if phone.area_code.present?
        xml.ElectronicContactTelephoneMinimalN(phone.landline) if phone.landline.present?
        xml.ElectronicContactTelephoneMobileN(phone.mobile) if phone.mobile.present?
        xml.ElectronicContactElectronicMailAddressT(seller.email)
      end
    end

    def financial_account(xml, account)
      name = account.name.to_s.first(32)
      case account.kind
      when :domestic
        xml.DomesticFinancialIdentifiersCollection do
          xml.DomesticFinancialIdentifiers do
            xml.FinancialInstitutionAccountFinancialInstitutionAccountNameT(name) if name.present?
            xml.FinancialInstitutionAccountBankStateBranchN(account.bank_identifier)
            xml.FinancialInstitutionAccountFinancialInstitutionAccountN(account.account_identifier)
          end
        end
      when :international
        xml.InternationalFinancialIdentifiersCollection do
          xml.InternationalFinancialIdentifiers do
            xml.FinancialInstitutionAccountFinancialInstitutionAccountNameT(name) if name.present?
            xml.FinancialInstitutionAccountFinancialInstitutionId(account.bank_identifier.to_s.first(20)) if account.bank_identifier.present?
            xml.FinancialInstitutionAccountFinancialInstitutionAccountN(account.account_identifier)
          end
        end
      when :online
        xml.OnlineAccountCollection do
          xml.OnlineAccount do
            xml.FinancialInstitutionAccountFinancialInstitutionAccountNameT(name) if name.present?
            xml.FinancialInstitutionAccountFinancialInstitutionAccountN(account.account_identifier)
          end
        end
      end
    end

    def transaction(xml, seller, transaction)
      xml.Transaction do
        xml.OrganisationDetailsMainIncomeActivityC(ACTIVITY_CODE)
        xml.FinancialInstitutionAccountFinancialInstitutionAccountN(seller.financial_account.account_identifier)
        xml.ActivitySubCodeOrganisationDetailsMainIncomeActivityC(ACTIVITY_SUB_CODE)
        xml.PeriodStartD(transaction.period_start.iso8601)
        xml.PeriodEndD(transaction.period_end.iso8601)
        xml.MiscellaneousFunctionalCurrencyC(CURRENCY)
        xml.IncomeGrossA(money(transaction.gross_aud))
        xml.GoodsAndServicesTaxPayableA(money(transaction.gst_aud)) unless transaction.gst_aud.to_d.round(2).zero?
        xml.MiscellaneousActivityConductedCt(transaction.activity_count)
        xml.ExpenseFeesCommissionsA(money(transaction.fees_aud))
      end
    end

    def address(xml, address, element)
      line1, overflow = split_line(address.line1)
      line2 = [overflow, address.line2].compact_blank.join(" ").first(50)
      xml.send(element) do
        xml.AddressDetailsLine1T(line1)
        xml.AddressDetailsLine2T(line2) if line2.present?
        xml.AddressDetailsLocalityNameT(address.locality.to_s.first(60))
        xml.AddressDetailsStateOrTerritoryC(address.state.to_s.first(40)) if address.state.present?
        xml.AddressDetailsPostcodeT(address.postcode.to_s.first(20)) if address.postcode.present?
        xml.AddressDetailsCountryC(address.country_code)
      end
    end

    def split_line(line)
      line = line.to_s.squish
      return [line, nil] if line.length <= 50

      cut = line.rindex(" ", 50) || 50
      [line[0...cut].strip, line[cut..].strip]
    end

    def missing_field_reasons(seller)
      reasons = []
      if seller.individual
        reasons << "first name" if clean(seller.first_name, PERSON_NAME_DISALLOWED, 40).blank?
        reasons << "last name" if clean(seller.last_name, PERSON_NAME_DISALLOWED, 40).blank?
        reasons << "date of birth" if seller.birthday.blank?
      else
        reasons << "business name" if clean(seller.organisation_name, ORGANISATION_NAME_DISALLOWED, 200).blank?
        reasons << "ABN or TIN" if seller.abn.blank? && seller.tin.blank?
      end
      reasons << "email" if seller.email.blank?
      reasons << "phone" if seller.phone.nil? || (seller.phone.landline.blank? && seller.phone.mobile.blank?)
      address = seller.address
      reasons << "address" if address.nil? || address.line1.blank? || address.locality.blank? || address.country_code.blank?
      reasons << "payout account" if seller.financial_account.nil? || seller.financial_account.account_identifier.blank?
      reasons << "transactions" if seller.transactions.blank?
      reasons
    end

    def clean(value, disallowed, limit)
      ActiveSupport::Inflector.transliterate(value.to_s).gsub(disallowed, "").squish.first(limit)
    end

    def money(amount)
      format("%.2f", amount.to_d.round(2))
    end

    def build(namespace, root, &block)
      Nokogiri::XML::Builder.new(encoding: "UTF-8") do |xml|
        xml.send(root, xmlns: namespace) { block.call(xml) }
      end.to_xml
    end
end
