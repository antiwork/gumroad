# frozen_string_literal: true

describe StripeCurrencyBalancesReport do
  describe ".stripe_currency_balances_report" do
    before do
      balance = {
        available: [
          { currency: "usd", amount: 617_402_08 },
          { currency: "gbp", amount: -50_000_00 },
          { currency: "jpy", amount: 12_345 },
        ],
        pending: [
          { currency: "usd", amount: 10_000_00 },
          { currency: "gbp", amount: -1_000_00 },
        ],
        connect_reserved: [
          { currency: "usd", amount: 5_000_00 },
        ],
      }
      allow(Stripe::Balance).to receive(:retrieve).and_return(double("balance", to_hash: balance))

      allow(described_class).to receive(:cached_usd_rate).and_return(nil)
      allow(described_class).to receive(:cached_usd_rate).with("usd").and_return(BigDecimal("1"))
      allow(described_class).to receive(:cached_usd_rate).with("gbp").and_return(BigDecimal("0.8"))
    end

    it "sums available, pending, and connect_reserved per currency and converts totals to USD" do
      rows = CSV.parse(described_class.stripe_currency_balances_report)

      expect(rows.first).to eq(["Currency", "Available", "Pending", "Connect reserved", "Total", "USD equivalent"])
      expect(rows).to include(["usd", "617402.08", "10000.0", "5000.0", "632402.08", "632402.08"])
      expect(rows).to include(["gbp", "-50000.0", "-1000.0", "0.0", "-51000.0", "-63750.0"])
    end

    it "reports single-unit currencies without dividing by 100 and leaves the USD column blank when no rate is cached" do
      rows = CSV.parse(described_class.stripe_currency_balances_report)

      jpy_row = rows.find { |row| row.first == "jpy" }
      expect(jpy_row).to eq(["jpy", "12345", "0", "0", "12345", nil])
    end

    it "reports every Stripe zero-decimal currency in whole units, including ones sellers can't price in" do
      balance = {
        available: [
          { currency: "krw", amount: -1_500_000 },
          { currency: "clp", amount: -100_000 },
          { currency: "pyg", amount: 30_000 },
        ],
        pending: [
          { currency: "krw", amount: 200_000 },
        ],
      }
      allow(Stripe::Balance).to receive(:retrieve).and_return(double("balance", to_hash: balance))
      allow(described_class).to receive(:cached_usd_rate).with("krw").and_return(BigDecimal("1300"))
      allow(described_class).to receive(:cached_usd_rate).with("clp").and_return(BigDecimal("1000"))
      allow(described_class).to receive(:cached_usd_rate).with("pyg").and_return(BigDecimal("7500"))

      rows = CSV.parse(described_class.stripe_currency_balances_report)

      expect(rows.drop(1)).to eq([
                                   ["clp", "-100000", "0", "0", "-100000", "-100.0"],
                                   ["krw", "-1500000", "200000", "0", "-1300000", "-1000.0"],
                                   ["pyg", "30000", "0", "0", "30000", "4.0"],
                                 ])
    end

    it "reports three-decimal currencies in thousandths and UGX in hundredths, as Stripe counts them" do
      balance = {
        available: [
          { currency: "bhd", amount: -12_340 },
          { currency: "jod", amount: 7_100 },
          { currency: "omr", amount: 3_850 },
          { currency: "ugx", amount: 400_000 },
        ],
      }
      allow(Stripe::Balance).to receive(:retrieve).and_return(double("balance", to_hash: balance))
      allow(described_class).to receive(:cached_usd_rate).with("bhd").and_return(BigDecimal("0.4"))
      allow(described_class).to receive(:cached_usd_rate).with("jod").and_return(BigDecimal("0.71"))
      allow(described_class).to receive(:cached_usd_rate).with("omr").and_return(BigDecimal("0.385"))
      allow(described_class).to receive(:cached_usd_rate).with("ugx").and_return(BigDecimal("4000"))

      rows = CSV.parse(described_class.stripe_currency_balances_report)

      expect(rows.drop(1)).to eq([
                                   ["bhd", "-12.34", "0.0", "0.0", "-12.34", "-30.85"],
                                   ["jod", "7.1", "0.0", "0.0", "7.1", "10.0"],
                                   ["omr", "3.85", "0.0", "0.0", "3.85", "10.0"],
                                   ["ugx", "4000.0", "0.0", "0.0", "4000.0", "1.0"],
                                 ])
    end

    it "sorts rows by currency code" do
      rows = CSV.parse(described_class.stripe_currency_balances_report)

      expect(rows.drop(1).map(&:first)).to eq(%w[gbp jpy usd])
    end
  end
end
