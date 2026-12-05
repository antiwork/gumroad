# frozen_string_literal: true

require "spec_helper"

describe Serr::Lodgment do
  let(:complete_seller) { create(:user) }
  let(:seller_without_phone) { create(:user) }
  let(:platform) do
    described_class.gumroad_platform(arn: "123456789012", contact_name: "Tax Team", contact_email: "tax@example.com",
                                     signatory_name: "Jane Signer", signatory_id: "signer@example.com")
  end

  before do
    [complete_seller, seller_without_phone].each do |seller|
      create(:user_compliance_info, user: seller, country: "Australia", state: "Victoria", city: "Melbourne", zip_code: "3000",
                                    phone: seller == complete_seller ? "0398765432" : nil)
      create(:australian_bank_account, user: seller)
      create(:purchase, link: create(:product, user: seller), seller:, price_cents: 2_000, purchase_state: "successful",
                        created_at: Time.utc(2025, 2, 1))
    end
  end

  it "zips the platform document, one document per complete seller, and the sellers left out" do
    summary = nil
    Dir.mktmpdir do |directory|
      summary = described_class.new(
        period_start: Date.new(2025, 1, 1),
        aud_per_usd_by_quarter: { Date.new(2025, 1, 1) => "1.6", Date.new(2025, 4, 1) => "1.55" },
        platform:
      ).write(directory)

      Zip::File.open(summary[:path]) do |zip|
        expect(zip.entries.map(&:name)).to contain_exactly("SHRNGECONTXBLPMT.xml", "SHRNGECONTXBLPMTPYE/000001.xml", "rejected_sellers.csv")
        child = Nokogiri::XML(zip.read("SHRNGECONTXBLPMTPYE/000001.xml")).remove_namespaces!
        expect(child.at("EntityId").text).to eq(complete_seller.external_id)
        expect(child.at("ContactDetails/ElectronicContactTelephoneAreaC").text).to eq("03")
        expect(CSV.parse(zip.read("rejected_sellers.csv"))).to eq([["Seller ID", "Missing"], [seller_without_phone.external_id, "phone"]])
      end
    end

    expect(summary).to include(included: 1, rejected: 1, gross_aud: BigDecimal("32"), rejection_reasons: { "phone" => 1 })
  end
end
