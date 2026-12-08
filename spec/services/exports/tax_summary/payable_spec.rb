# frozen_string_literal: true

require "spec_helper"

describe Exports::TaxSummary::Payable, :vcr do
  include PaymentsHelper

  describe "perform" do
    let!(:year) { 2019 }
    before do
      date_in_year = Date.new(year)
      @user = create(:user, timezone: "UTC")
      @compliance_info = create(:user_compliance_info, user: @user)
      @merchant_account_stripe = create(:merchant_account_stripe, user: @user)
      create(:tos_agreement, user: @user)
      @payments = {}
      @payments[date_in_year] = create_payment_with_purchase(@user, date_in_year)[:payment]
      11.downto(1).each do |i|
        @payments[date_in_year + i.months] = create_payment_with_purchase(@user, date_in_year + i.months)[:payment]
      end
    end

    it "generates total transactions count" do
      csv = Exports::TaxSummary::Payable.new(user: @user, year:).perform
      parsed_csv = CSV.parse(csv)
      expect(parsed_csv[1][24]).to eq "12"
    end

    it "generates total transactions amount" do
      csv = Exports::TaxSummary::Payable.new(user: @user, year:).perform
      parsed_csv = CSV.parse(csv)
      total_amount = @payments.values.collect(&:amount_cents).sum(0) / 100.0
      expect(parsed_csv[1][21]).to eq(total_amount.to_s)
    end

    it "creates monthly breakdown with transaction amount" do
      csv = Exports::TaxSummary::Payable.new(user: @user, year:).perform
      parsed_csv = CSV.parse(csv)
      expect(parsed_csv[1][26..37].sort).to eq @payments.values.collect { |payment| (payment.amount_cents / 100.0).to_s }.sort
    end

    it "adds compliance and other user related fields" do
      csv = Exports::TaxSummary::Payable.new(user: @user, year:).perform
      parsed_csv = CSV.parse(csv)
      row = parsed_csv[1]
      expect(row[1]).to eq(@user.external_id)
      expect(row[2]).to eq(@merchant_account_stripe.charge_processor_merchant_id)
      expect(row[3..6]).to eq([@compliance_info.first_and_last_name, @compliance_info.first_name, @compliance_info.last_name, @compliance_info.legal_entity_name])
      expect(row[7]).to eq(@user.email)
      expect(row[8..13]).to eq([@compliance_info.legal_entity_street_address, nil, @compliance_info.legal_entity_city, @compliance_info.legal_entity_state_code, @compliance_info.legal_entity_zip_code, @compliance_info.legal_entity_country_code,])
      expect(row[14]).to eq(@compliance_info.legal_entity_payable_business_type)

      expect(row[17]).to eq "EPF Other"
      expect(row[18]).to eq "Third Party Network"
      expect(row[19]).to eq "Gumroad"
      expect(row[20]).to eq "(650) 204-3486"
    end

    it "adds tax id if user is an individual" do
      csv = Exports::TaxSummary::Payable.new(user: @user, year:).perform
      parsed_csv = CSV.parse(csv)
      row = parsed_csv[1]
      expect(row[15]).to eq(@compliance_info.individual_tax_id)
    end

    context "when user is a business" do
      before do
        @user.user_compliance_infos.delete_all
        @compliance_info = create(:user_compliance_info_business, user: @user)
      end

      it "adds individual tax id and business tax id if user is a business" do
        csv = Exports::TaxSummary::Payable.new(user: @user, year:).perform
        parsed_csv = CSV.parse(csv)
        row = parsed_csv[1]
        expect(row[15]).to eq(@compliance_info.individual_tax_id)
        expect(row[16]).to eq(@compliance_info.business_tax_id)
      end
    end


    it "returns no data if no payments exist" do
      csv = Exports::TaxSummary::Payable.new(user: create(:user), year:).perform
      expect(csv).to be_nil
    end
  end

  describe "sales counted" do
    let(:year) { 2025 }
    let(:user) { create(:user, timezone: "UTC") }
    let(:product) { create(:product, user:) }

    before do
      create(:user_compliance_info, user:)
      create(:tos_agreement, user:)
    end

    def create_sale(created_at, **attributes)
      create(:purchase, seller: user, link: product, price_cents: 1000, total_transaction_cents: 1000,
                        created_at:, succeeded_at: created_at, **attributes)
    end

    def summary
      described_class.new(user:, year:).send(:payouts_summary)
    end

    it "counts a sale made late on the last day of a month in that month" do
      create_sale(Time.utc(2025, 2, 28, 18))

      expect(summary[:transaction_cents_by_month][1]).to eq(1000)
      expect(summary[:total_transaction_cents]).to eq(1000)
    end

    it "counts a sale made late on December 31" do
      create_sale(Time.utc(2025, 12, 31, 23, 30))

      expect(summary[:transaction_cents_by_month][11]).to eq(1000)
      expect(summary[:transactions_count]).to eq(1)
    end

    it "counts only the sales the 1099-K filing check counts" do
      create_sale(Time.utc(2025, 3, 10))
      create_sale(Time.utc(2025, 3, 11), purchase_state: "preorder_authorization_successful")
      create_sale(Time.utc(2025, 3, 12), paypal_order_id: "PAYPAL-ORDER")
      create_sale(Time.utc(2025, 3, 13), merchant_account: create(:merchant_account_stripe_connect, user:))

      expect(summary[:total_transaction_cents]).to eq(1000)
      expect(summary[:transactions_count]).to eq(1)
      expect(summary[:total_transaction_cents]).to eq(user.send(:sales_scope_for, year).sum(:total_transaction_cents))
    end

    it "returns nothing when the only sale is an uncharged preorder authorization" do
      create_sale(Time.utc(2025, 3, 11), purchase_state: "preorder_authorization_successful")

      expect(described_class.new(user:, year:).perform).to be_nil
    end

    context "when the seller is not in UTC" do
      let(:user) { create(:user, timezone: "Pacific Time (US & Canada)") }

      it "places sales by the seller's own months and year" do
        create_sale(Time.utc(2025, 1, 1, 3)) # December 31, 2024 in Pacific time
        create_sale(Time.utc(2026, 1, 1, 3)) # December 31, 2025 in Pacific time

        expect(summary[:transaction_cents_by_month][0]).to eq(0)
        expect(summary[:transaction_cents_by_month][11]).to eq(1000)
        expect(summary[:transactions_count]).to eq(1)
      end
    end
  end

  describe "Business Type column" do
    let(:year) { 2019 }
    let(:user) { create(:user, timezone: "UTC") }

    before do
      create_payment_with_purchase(user, Date.new(year))
    end

    {
      UserComplianceInfo::BusinessTypes::LLC => "LLC_PARTNER",
      UserComplianceInfo::BusinessTypes::SINGLE_MEMBER_LLC => "LLC_PARTNER",
      UserComplianceInfo::BusinessTypes::MULTI_MEMBER_LLC => "LLC_PARTNER",
    }.each do |business_type, payable_type|
      it "writes #{payable_type} for a #{business_type} business" do
        create(:user_compliance_info_business, user:, business_type:)

        parsed_csv = CSV.parse(Exports::TaxSummary::Payable.new(user:, year:).perform)
        expect(parsed_csv[0][14]).to eq("Business Type")
        expect(parsed_csv[1][14]).to eq(payable_type)
      end
    end
  end
end
