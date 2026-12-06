# frozen_string_literal: true

require "spec_helper"

describe Serr::SellerRecords do
  let(:period_start) { Date.new(2024, 7, 1) }
  let(:rates) { { Date.new(2024, 7, 1) => "1.5", Date.new(2024, 10, 1) => "2" } }
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }

  before do
    create(:user_compliance_info, user: seller, first_name: "Ann", last_name: "Lee", country: "Australia",
                                  state: "New South Wales", city: "Sydney", zip_code: "2000", phone: "+61 412 345 678")
    create(:australian_bank_account, user: seller)
  end

  def sale(created_at:, price_cents: 1_000, **attributes)
    create(:purchase, link: product, seller:, price_cents:, purchase_state: "successful", created_at:, **attributes)
  end

  it "reports an Australian seller once per quarter with sales, net of refunds and converted to AUD" do
    first = sale(created_at: Time.utc(2024, 8, 1))
    refunded = sale(created_at: Time.utc(2024, 8, 2))
    create(:refund, purchase: refunded, amount_cents: 400)
    fourth_quarter = sale(created_at: Time.utc(2024, 11, 1))
    sale(created_at: Time.utc(2024, 11, 2), chargeback_date: Time.utc(2024, 11, 20))
    sale(created_at: Time.utc(2025, 1, 5))

    records = described_class.new(period_start:, aud_per_usd_by_quarter: rates).each.to_a

    expect(records.size).to eq(1)
    record = records.first
    expect(record.id).to eq(seller.external_id)
    expect(record.phone.mobile).to eq("0412345678")
    expect(record.financial_account.kind).to eq(:domestic)
    third_quarter_fees = (first.reload.fee_cents + refunded.reload.fee_cents).to_d / 100 * BigDecimal("1.5")
    fourth_quarter_fees = fourth_quarter.reload.fee_cents.to_d / 100 * 2
    expect(record.transactions.map { [_1.period_start, _1.period_end, _1.gross_aud, _1.fees_aud, _1.activity_count] }).to eq(
      [
        [Date.new(2024, 7, 1), Date.new(2024, 9, 30), BigDecimal("24"), third_quarter_fees, 2],
        [Date.new(2024, 10, 1), Date.new(2024, 12, 31), BigDecimal("20"), fourth_quarter_fees, 1],
      ]
    )
  end

  it "keeps the sale of a chargeback the seller won, and drops only a lost one" do
    kept = sale(created_at: Time.utc(2024, 8, 1))
    won = sale(created_at: Time.utc(2024, 11, 2), chargeback_date: Time.utc(2024, 11, 20), chargeback_reversed: true)
    sale(created_at: Time.utc(2024, 11, 3), chargeback_date: Time.utc(2024, 11, 21))

    records = described_class.new(period_start:, aud_per_usd_by_quarter: rates).each.to_a

    expect(records.size).to eq(1)
    expect(records.first.transactions.map { [_1.period_start, _1.gross_aud, _1.fees_aud, _1.activity_count] }).to eq(
      [
        [Date.new(2024, 7, 1), BigDecimal("15"), kept.reload.fee_cents.to_d / 100 * BigDecimal("1.5"), 1],
        [Date.new(2024, 10, 1), BigDecimal("20"), won.reload.fee_cents.to_d / 100 * 2, 1],
      ]
    )
  end

  it "skips sellers whose current compliance record is not Australian" do
    create(:user_compliance_info, user: seller, country: "United States")
    sale(created_at: Time.utc(2024, 8, 1))

    expect(described_class.new(period_start:, aud_per_usd_by_quarter: rates).each.to_a).to be_empty
  end

  it "refuses to run without a rate for every quarter" do
    expect do
      described_class.new(period_start:, aud_per_usd_by_quarter: rates.except(Date.new(2024, 10, 1)))
    end.to raise_error(ArgumentError, /2024-10-01/)
  end
end
