# frozen_string_literal: true

require "spec_helper"

describe Serr::SellerRecords do
  let(:period_start) { Date.new(2024, 7, 1) }
  let(:rates) { { Date.new(2024, 7, 1) => "1.5", Date.new(2024, 10, 1) => "2" } }
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }

  let(:before_period) { Time.utc(2024, 6, 1) }

  before do
    create(:user_compliance_info, user: seller, first_name: "Ann", last_name: "Lee", country: "Australia",
                                  state: "New South Wales", city: "Sydney", zip_code: "2000", phone: "+61 412 345 678",
                                  created_at: before_period)
    create(:australian_bank_account, user: seller, created_at: before_period)
  end

  def sale(created_at:, price_cents: 1_000, link: product, **attributes)
    create(:purchase, link:, seller: link.user, price_cents:, purchase_state: "successful", created_at:, **attributes)
  end

  def records(start = period_start, aud_per_usd = rates)
    described_class.new(period_start: start, aud_per_usd_by_quarter: aud_per_usd).each.to_a
  end

  def seller_in(country, **attributes)
    create(:user).tap { |user| create(:user_compliance_info, user:, country:, created_at: before_period, **attributes) }
  end

  it "uses the personal details a connected seller supplies after the period without changing the historical record" do
    user = create(:user, payment_address: nil)
    original = create(:user_compliance_info_empty, user:, country: "Australia", created_at: before_period)
    create(:merchant_account_stripe_connect, user:, country: "AU", created_at: before_period)
    sale(created_at: Time.utc(2024, 10, 1), link: create(:product, user:))
    before = records.sole
    expect(before.first_name).to be_blank

    params = {
      first_name: "Example", last_name: "Seller", country: "AU", state: "NSW", city: "Sydney", zip_code: "2000",
      street_address: "1 Example Street", phone: "+61412345678", dob_year: 1980, dob_month: 1, dob_day: 1
    }
    expect(UpdateUserComplianceInfo.new(user:, compliance_params: params.with_indifferent_access).process).to include(success: true)

    record = records.sole
    expect(record).to have_attributes(first_name: "Example", last_name: "Seller", birthday: Date.new(1980, 1, 1),
                                      financial_account: before.financial_account, transactions: before.transactions)
    expect(record.phone.mobile).to eq("0412345678")
    expect(record.address).to have_attributes(line1: "1 Example Street", locality: "Sydney", postcode: "2000", country_code: "au")
    expect(original.reload.first_name).to be_blank
  end

  it "keeps historical contact details and never combines conflicting addresses or identities" do
    seller_ids = [{}, { first_name: "Other" }, { is_business: true }, { country: "United States" }].map do |changes|
      user = create(:user)
      create(:user_compliance_info_empty, user:, country: "Australia", first_name: "Ann", city: "Sydney", telephone_number: "0412345678",
                                          created_at: before_period, deleted_at: Time.utc(2025, 3, 1))
      create(:user_compliance_info, user:, country: "Australia", first_name: "Ann", last_name: "Lee", city: "Perth",
                                    created_at: Time.utc(2025, 3, 1), **changes)
      sale(created_at: Time.utc(2024, 8, 1), link: create(:product, user:))
      user.external_id
    end

    reported = records.index_by(&:id)
    matching = reported.fetch(seller_ids.first)
    expect(matching.last_name).to eq("Lee")
    expect(matching.phone.mobile).to eq("0412345678")
    expect(matching.address.locality).to eq("Sydney")
    expect(matching.address.line1).to be_blank
    seller_ids.drop(1).each { |id| expect(reported.fetch(id).last_name).to be_blank }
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

  it "includes the Australian GST collected on a sale in gross, net of the GST refunded, and reports it on its own" do
    sale(created_at: Time.utc(2024, 8, 1), country: "Australia", gumroad_tax_cents: 100)
    refunded = sale(created_at: Time.utc(2024, 8, 2), ip_country: "Australia", gumroad_tax_cents: 100)
    create(:refund, purchase: refunded, amount_cents: 1_000, gumroad_tax_cents: 100)
    sale(created_at: Time.utc(2024, 8, 3), country: "Germany", gumroad_tax_cents: 190)

    transaction = records.first.transactions.sole

    expect(transaction.gross_aud).to eq(BigDecimal("31.5"))
    expect(transaction.gst_aud).to eq(BigDecimal("1.5"))
  end

  it "judges a seller on the records live in the period, not only on today's" do
    moved_away = seller_in("Australia")
    moved_away.user_compliance_infos.sole.update_columns(deleted_at: Time.utc(2025, 3, 1))
    create(:user_compliance_info, user: moved_away, country: "United States", created_at: Time.utc(2025, 3, 1))
    sale(created_at: Time.utc(2024, 8, 1), link: create(:product, user: moved_away))

    moved_in = seller_in("United States")
    moved_in.user_compliance_infos.sole.update_columns(deleted_at: Time.utc(2025, 3, 1))
    create(:user_compliance_info, user: moved_in, country: "Australia", created_at: Time.utc(2025, 3, 1))
    sale(created_at: Time.utc(2024, 8, 1), link: create(:product, user: moved_in))

    reported = records.index_by(&:id)

    expect(reported.keys).to eq([moved_away.external_id])
    expect(reported[moved_away.external_id].address.locality).to eq("San Francisco")
  end

  it "counts a seller in Australia by any address, bank account or payout account there" do
    business_address = seller_in("United States", is_business: true, business_country: "Australia")
    bank_account = seller_in("United States")
    create(:australian_bank_account, user: bank_account, created_at: before_period)
    stripe_account = seller_in("United States")
    create(:merchant_account, user: stripe_account, country: "AU", created_at: before_period)
    first_record_after = create(:user)
    create(:user_compliance_info, user: first_record_after, country: "Australia", created_at: Time.utc(2025, 2, 1))
    elsewhere = seller_in("United States")
    [business_address, bank_account, stripe_account, first_record_after, elsewhere].each do |user|
      sale(created_at: Time.utc(2024, 8, 1), link: create(:product, user:))
    end

    expect(records.map(&:id)).to contain_exactly(business_address.external_id, bank_account.external_id,
                                                 stripe_account.external_id, first_record_after.external_id)
  end

  it "reports a foreign seller's sales to buyers in Australia, and only those, before July 2025" do
    foreign = seller_in("United States")
    foreign_product = create(:product, user: foreign)
    sale(created_at: Time.utc(2024, 8, 1), link: foreign_product, country: "Australia", gumroad_tax_cents: 100)
    sale(created_at: Time.utc(2024, 8, 2), link: foreign_product, country: "United States")
    sale(created_at: Time.utc(2024, 11, 2), link: foreign_product, country: "United States")
    sale(created_at: Time.utc(2025, 8, 1), link: foreign_product, country: "Australia")
    later_rates = { Date.new(2025, 7, 1) => "1.5", Date.new(2025, 10, 1) => "1.5" }

    foreign_record = records.find { _1.id == foreign.external_id }

    expect(foreign_record.transactions.map { [_1.period_start, _1.gross_aud, _1.gst_aud, _1.activity_count] })
      .to eq([[Date.new(2024, 7, 1), BigDecimal("16.5"), BigDecimal("1.5"), 1]])
    expect(records(Date.new(2025, 7, 1), later_rates).map(&:id)).not_to include(foreign.external_id)
  end

  it "keeps only the sellers in Australia when asked for residents only" do
    foreign = seller_in("United States")
    sale(created_at: Time.utc(2024, 8, 1), link: create(:product, user: foreign), country: "Australia")
    sale(created_at: Time.utc(2024, 8, 1), country: "United States")

    residents = described_class.new(period_start:, aud_per_usd_by_quarter: rates, residents_only: true).each.map(&:id)

    expect(residents).to eq([seller.external_id])
    expect(records.map(&:id)).to contain_exactly(seller.external_id, foreign.external_id)
  end

  it "leaves out a substantial supplier, pro-rating the threshold for a seller new in the period" do
    sale(created_at: Time.utc(2024, 8, 1), price_cents: 70_000_000)
    newcomer = seller_in("Australia")
    sale(created_at: Time.utc(2024, 12, 1), link: create(:product, user: newcomer), price_cents: 20_000_000)
    smaller = seller_in("Australia")
    sale(created_at: Time.utc(2024, 7, 2), link: create(:product, user: smaller), price_cents: 20_000_000)

    expect(records.map(&:id)).to eq([smaller.external_id])
  end

  describe "the payout account" do
    let(:connected_seller) { seller_in("Australia", phone: "+61 412 345 678").tap { _1.update!(payment_address: nil) } }

    def connect_stripe(user, merchant_id, **attributes)
      create(:merchant_account_stripe_connect, user:, country: "AU", charge_processor_merchant_id: merchant_id, created_at: before_period, **attributes)
    end

    def stripe_payout(user, account_id, **attributes)
      create(:payment_completed, user:, processor: PayoutProcessorType::STRIPE, stripe_transfer_id: "po_1",
                                 stripe_connect_account_id: account_id, created_at: Time.utc(2024, 9, 1), **attributes)
    end

    def account_of(user)
      sale(created_at: Time.utc(2024, 8, 1), link: create(:product, user:))
      records.find { _1.id == user.external_id }.financial_account
    end

    it "is the seller's connected Stripe account when Gumroad made no payout, so the record is complete" do
      connect_stripe(connected_seller, "acct_connected")

      account = account_of(connected_seller)

      expect(account).to have_attributes(kind: :online, account_identifier: "acct_connected")
      builder = Serr::ReportBuilder.new(platform: nil, period_start:, period_end: Date.new(2024, 12, 31))
      expect(builder.missing_fields(records.find { _1.id == connected_seller.external_id })).not_to include("payout account")
    end

    it "is the connected account live in the period, not one removed before it or added after it" do
      connect_stripe(connected_seller, "acct_removed", created_at: Time.utc(2024, 1, 1), deleted_at: before_period)
      connect_stripe(connected_seller, "acct_live", deleted_at: Time.utc(2025, 2, 1))
      connect_stripe(connected_seller, "acct_later", created_at: Time.utc(2025, 3, 1))

      expect(account_of(connected_seller).account_identifier).to eq("acct_live")
    end

    it "stays missing when the only Stripe account is one Gumroad manages" do
      create(:merchant_account, user: connected_seller, country: "AU", created_at: before_period)

      expect(account_of(connected_seller)).to be_nil
    end

    it "is the bank account a payout went to, not the Stripe account Gumroad manages for it" do
      create(:merchant_account, user: seller, country: "AU", charge_processor_merchant_id: "acct_managed", created_at: before_period)
      bank_account = seller.active_bank_account
      stripe_payout(seller, "acct_managed", bank_account:)

      expect(account_of(seller)).to have_attributes(kind: :domestic, bank_identifier: bank_account.routing_number)
    end

    it "is the connected account a payout went to, also when the seller has a bank account" do
      connect_stripe(seller, "acct_connected")
      stripe_payout(seller, "acct_connected", bank_account: seller.active_bank_account)

      expect(account_of(seller)).to have_attributes(kind: :online, account_identifier: "acct_connected")
    end

    it "is the connected account when its sales came after the last bank payout" do
      connected = connect_stripe(seller, "acct_connected")
      stripe_payout(seller, "acct_managed", bank_account: seller.active_bank_account, created_at: Time.utc(2024, 3, 1))
      sale(created_at: Time.utc(2024, 10, 1), merchant_account: connected)

      expect(account_of(seller)).to have_attributes(kind: :online, account_identifier: "acct_connected")
    end

    it "is the connected account when its sales came after the last PayPal payout" do
      connected = connect_stripe(connected_seller, "acct_connected")
      create(:payment_completed, user: connected_seller, payment_address: "old@example.com", created_at: Time.utc(2024, 3, 1))
      sale(created_at: Time.utc(2024, 10, 1), link: create(:product, user: connected_seller), merchant_account: connected)

      expect(account_of(connected_seller).account_identifier).to eq("acct_connected")
    end

    it "is the bank account on file when nothing was paid out and the connected account took no sale" do
      connect_stripe(seller, "acct_unused")

      expect(account_of(seller).kind).to eq(:domestic)
    end

    it "is the connected account when its sales are the only payments, also with a bank account on file" do
      connected = connect_stripe(seller, "acct_connected")
      sale(created_at: Time.utc(2024, 10, 1), merchant_account: connected)

      expect(account_of(seller).account_identifier).to eq("acct_connected")
    end

    it "is the bank account when a payout to it came after the last sale on the connected account" do
      connected = connect_stripe(seller, "acct_connected", deleted_at: Time.utc(2024, 8, 15))
      sale(created_at: Time.utc(2024, 8, 1), merchant_account: connected)
      stripe_payout(seller, "acct_managed", bank_account: seller.active_bank_account, created_at: Time.utc(2024, 11, 1))
      sale(created_at: Time.utc(2025, 1, 5), merchant_account: connected)

      expect(account_of(seller).kind).to eq(:domestic)
    end
  end

  it "refuses to run without a rate for every quarter" do
    expect do
      described_class.new(period_start:, aud_per_usd_by_quarter: rates.except(Date.new(2024, 10, 1)))
    end.to raise_error(ArgumentError, /2024-10-01/)
  end
end
