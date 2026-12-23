# frozen_string_literal: true

require "spec_helper"

describe Country::PayoutMinimum do
  def set_rate(currency, rate) = Redis::Namespace.new(:currencies, redis: $redis).set(currency.upcase, rate)

  def minimum(code, **) = Country.new(code).payout_minimum(**)

  describe ".for" do
    it "has an amount for each tier" do
      expect(minimum("IN")).to have_attributes(currency: "inr", amount: 1_000)
      expect(minimum("NG")).to have_attributes(currency: "ngn", amount: 35_000)
      expect(minimum("MX")).to have_attributes(currency: "mxn", amount: 1_000)
      expect(minimum("DE")).to have_attributes(currency: "eur", amount: 90)
    end

    it "has no amount for the US or an unknown country, which keep the standard minimum" do
      expect(minimum("US")).to be_nil
      expect(minimum("ZZ")).to be_nil
    end

    it "uses the higher amount for an older Indian account that is paid to a bank" do
      expect(minimum("IN", bank_account: true)).to have_attributes(currency: "inr", amount: 2_500)
    end

    it "uses Stripe's minimum in exactly the countries where it is higher than ours" do
      raised = described_class::AMOUNTS.filter_map { |code, (_, amount)| [code, minimum(code).amount.to_i] if minimum(code).amount > amount }

      expect(raised).to contain_exactly(["KH", 123_000], ["MG", 132_300], ["NA", 550], ["UZ", 343_000])
    end
  end

  describe "the table" do
    it "covers every country in one tier and in the currency its bank payouts use" do
      tiers = [described_class::PAYPAL_ONLY, described_class::LOWER_INCOME, described_class::UPPER_MIDDLE_INCOME, described_class::STANDARD]
      expect(described_class::AMOUNTS.size).to eq(tiers.sum(&:size))

      described_class::AMOUNTS.except("BR", "CN", "GE", "HN", "LS", "NI", "VE").each do |code, (currency, _)|
        expect(currency).to eq(Country.new(code).payout_currency), code
      end
    end

    it "lists only countries PayPal can pay into as PayPal-only" do
      expect(described_class::PAYPAL_ONLY.keys - PaypalPayoutProcessor::PAYOUT_RECEIVING_COUNTRY_CODES).to be_empty
    end

    it "has a rate for every currency" do
      expect(described_class::AMOUNTS.keys.map { minimum(_1).usd_cents }).to all(be_between(1_00, Payouts::MIN_AMOUNT_CENTS))
    end
  end

  describe "#usd_cents" do
    it "converts at the current rate and rounds down to whole dollars" do
      set_rate("INR", "92.82")
      expect(minimum("IN").usd_cents).to eq(10_00)

      set_rate("INR", "95")
      expect(minimum("IN").usd_cents).to eq(10_00)
    end

    it "converts a zero-decimal currency and one with large nominal amounts without rescaling" do
      set_rate("JPY", "160")
      set_rate("VND", "26000")
      set_rate("KRW", "1337.5")

      expect(minimum("JP").usd_cents).to eq(93_00)
      expect(minimum("VN").usd_cents).to eq(57_00)
      expect(minimum("KR").usd_cents).to eq(97_00)
    end

    it "never exceeds the standard minimum when a currency strengthens" do
      set_rate("EUR", "0.5")

      expect(minimum("DE").usd_cents).to eq(Payouts::MIN_AMOUNT_CENTS)
    end

    it "is nil without a usable rate" do
      payout_minimum = minimum("IN")
      allow(payout_minimum).to receive(:get_rate).and_return("0.0")

      expect(payout_minimum.usd_cents).to be_nil
    end
  end

  describe "#formatted" do
    it "uses the symbol, separators and decimals of each currency" do
      expect(minimum("IN").formatted).to eq("₹1,000")
      expect(minimum("BR").formatted).to eq("R$50")
      expect(minimum("DE").formatted).to eq("€90")
      expect(minimum("JP").formatted).to eq("¥15,000")
      expect(minimum("KR").formatted).to eq("₩130,000")
      expect(minimum("ID").formatted).to eq("Rp1,000,000")
      expect(minimum("VN").formatted).to eq("1,500,000 ₫")
      expect(minimum("EC").formatted).to eq("$50")
    end

    it "uses the currency code where the symbol would be ambiguous or unreadable" do
      expect(minimum("NG").formatted).to eq("35,000 NGN")
      expect(minimum("EG").formatted).to eq("1,500 EGP")
      expect(minimum("CL").formatted).to eq("90,000 CLP")
      expect(minimum("KW").formatted).to eq("30 KWD")
      expect(minimum("MG").formatted).to eq("132,300 MGA")
    end
  end
end
