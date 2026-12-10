# frozen_string_literal: true

require "spec_helper"

describe Serr::DryRun do
  let(:period_start) { Date.new(2025, 1, 1) }
  let(:rates) { { Date.new(2025, 1, 1) => "1.6", Date.new(2025, 4, 1) => "1.55" } }
  let(:platform) do
    Serr::Lodgment.gumroad_platform(arn: "123456789012", contact_name: "Tax Team", contact_email: "tax@example.com",
                                    signatory_name: "Jane Signer", signatory_id: "signer@example.com")
  end
  let(:dry_run) { described_class.new(period_start:, aud_per_usd_by_quarter: rates, platform:) }
  let(:complete_seller) { create(:user) }
  let(:seller_without_phone) { create(:user) }

  before do
    [complete_seller, seller_without_phone].each do |seller|
      create(:user_compliance_info, user: seller, country: "Australia", state: "Victoria", city: "Melbourne",
                                    zip_code: "3000", phone: seller == complete_seller ? "0398765432" : nil)
      create(:australian_bank_account, user: seller)
      create(:purchase, link: create(:product, user: seller), seller:, price_cents: 2_000, purchase_state: "successful",
                        created_at: Time.utc(2025, 2, 1))
    end
  end

  it "counts the reportable sellers and the missing field of each seller it leaves out" do
    summary = nil
    Dir.mktmpdir do |directory|
      summary = dry_run.run(directory, max_sellers: 100)
      rows = CSV.read(File.join(directory, "rejected_sellers.csv"))
      expect(rows).to eq([["Seller ID", "Missing"], [seller_without_phone.external_id, "phone"]])
      expect(JSON.parse(File.read(File.join(directory, "state.json")))).to include("done" => true)
    end

    expect(summary).to include(done: true, included: 2, rejected: 1, rejection_reasons: { "phone" => 1 })
  end

  it "stops at the count, resumes after the last candidate it examined, and does not count a seller twice" do
    Dir.mktmpdir do |directory|
      first = dry_run.run(directory, max_sellers: 1)
      expect(first[:done]).to be(false)
      expect(first[:included]).to eq(1)

      second = described_class.new(period_start:, aud_per_usd_by_quarter: rates, platform:).run(directory, max_sellers: 100)
      expect(second).to include(done: true, included: 2, rejected: 1, rejection_reasons: { "phone" => 1 })

      expect(CSV.read(File.join(directory, "rejected_sellers.csv")).size).to eq(2)
    end
  end

  it "finishes rather than looping when a chunk of candidates has no sale in the period" do
    create(:purchase, link: create(:product, user: create(:user)), price_cents: 2_000, purchase_state: "successful",
                      created_at: Time.utc(2020, 2, 1))
    Dir.mktmpdir do |directory|
      3.times { dry_run.run(directory, max_sellers: 1) }
      summary = dry_run.run(directory, max_sellers: 100)
      expect(summary[:done]).to be(true)
    end
  end
end
