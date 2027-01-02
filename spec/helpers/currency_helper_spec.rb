# frozen_string_literal: true

require "spec_helper"

describe CurrencyHelper do
  it "uses whole dong for VND price input and USD conversion" do
    expect(string_to_price_cents(:vnd, "25,618")).to eq(25_618)
    expect(unit_scaling_factor("vnd")).to eq(1)
    expect(usd_cents_to_currency("vnd", 100, "25000")).to eq(25_000)
    expect(get_usd_cents("vnd", 25_000, rate: "25000")).to eq(100)
    expect(currency_choices).to include(["₫ (Vietnamese Dong)", "vnd", "₫"])
  end

  describe "#get_rate" do
    # The per-process rate memory is what makes a stall survivable; flush it so each example
    # starts from what this process has actually read.
    before { CurrencyHelper::LAST_KNOWN_RATES.clear }

    it "returns the correct value" do
      expect(get_rate("JPY")).to eq "78.3932"
      expect(get_rate("GBP")).to eq "0.652571"
    end

    it "does not store a source rate that is far from Stripe's when none is stored" do
      currency_namespace.del("CAD")
      allow(Checkout::PagePrice).to receive(:stored_rate).with("cad").and_return(1 / BigDecimal("1.4623"))
      allow(ErrorNotifier).to receive(:notify)

      expect(get_rate("CAD")).to eq("1.444752")
      expect(currency_namespace.get("CAD")).to eq("1.444752")
    ensure
      currency_namespace.del("CAD")
    end

    context "when the Redis read stalls" do
      it "serves the last rate this process read instead of failing" do
        expect(get_rate("JPY")).to eq "78.3932"

        allow(self).to receive(:currency_namespace).and_raise(Redis::TimeoutError.new("Waited 1.0 seconds"))

        expect(get_rate("JPY")).to eq "78.3932"
      end

      it "raises instead of substituting a rate the process has never read" do
        allow(self).to receive(:currency_namespace).and_raise(RedisClient::Error.new("Waited 1.0 seconds"))

        expect { get_rate("NZD") }.to raise_error(CurrencyHelper::RateUnavailable, /NZD/)
      end

      it "refuses a remembered rate older than one refresh cycle" do
        # Rates are replaced in Redis hourly, so a rate older than that is stale, not last known.
        stale_at = Process.clock_gettime(Process::CLOCK_MONOTONIC) - (CurrencyHelper::MAX_RATE_AGE + 60)
        CurrencyHelper::LAST_KNOWN_RATES["JPY"] = ["78.3932", stale_at]

        allow(self).to receive(:currency_namespace).and_raise(Redis::TimeoutError.new("Waited 1.0 seconds"))

        expect { get_rate("JPY") }.to raise_error(CurrencyHelper::RateUnavailable, /JPY/)
      end
    end
  end

  describe "#cached_rate" do
    before { CurrencyHelper::LAST_KNOWN_RATES.clear }

    it "returns the cached rate" do
      currency_namespace.set("JPY", "78.3932")

      expect(cached_rate("JPY")).to eq "78.3932"
    end

    it "degrades to nil when the Redis read stalls, the same as an unset currency" do
      allow(self).to receive(:currency_namespace).and_raise(Redis::TimeoutError.new("Waited 1.0 seconds"))

      expect(cached_rate("JPY")).to be_nil
    end
  end

  describe "#get_usd_cents" do
    it "converts money amounts correctly" do
      expect(get_usd_cents("JPY", 100)).to eq 128
      expect(get_usd_cents("GBP", 100)).to eq 153
    end
  end

  describe "#usd_cents_to_currency" do
    it "converts money amounts correctly" do
      expect(usd_cents_to_currency("JPY", 127)).to eq 100
      expect(usd_cents_to_currency("GBP", 153)).to eq 100
    end
  end

  describe "#symbol_for" do
    it "returns the correct value" do
      expect(symbol_for(:usd)).to eq "$"
      expect(symbol_for(:gbp)).to eq "£"
    end

    it "uses the registry symbol for historical currencies" do
      expect(symbol_for(:pen)).to eq "S/"
      expect(symbol_for("pen")).to eq "S/"
      expect(symbol_for(:aud)).to eq "A$"
    end

    it "uses the configured pricing symbol for Nordic, Mexican and newly added currencies" do
      expect(symbol_for(:dkk)).to eq "kr"
      expect(symbol_for(:sek)).to eq "kr"
      expect(symbol_for(:nok)).to eq "kr"
      expect(symbol_for(:mxn)).to eq "MX$"
      expect(symbol_for(:thb)).to eq "฿"
      expect(symbol_for(:sar)).to eq "SAR"
    end

    it "soft-fails invalid currencies with the ISO code instead of relabeling them as USD" do
      expect(Rails.logger).to receive(:warn).with(/unknown currency :xyz/)
      symbol = symbol_for(:xyz)
      expect(symbol).to eq("XYZ")
      expect(symbol).not_to eq("$")
    end

    it "honors uppercase pricing-choice keys" do
      expect(symbol_for("AUD")).to eq "A$"
    end

    it "soft-fails blank currencies without raising" do
      expect(Rails.logger).to receive(:warn).with(/unknown currency/).twice
      expect(symbol_for(nil)).to eq ""
      expect(symbol_for("")).to eq ""
    end
  end

  describe "#min_price_for" do
    it "returns the correct value" do
      expect(min_price_for(:usd)).to eq 99
      expect(min_price_for(:gbp)).to eq 59
      expect(min_price_for(:sek)).to eq 999
      expect(min_price_for(:nok)).to eq 949
      expect(min_price_for(:dkk)).to eq 649
      expect(min_price_for(:mxn)).to eq 1699
      expect(min_price_for(:sar)).to eq 372
      expect(min_price_for(:thb)).to eq 3270
      expect(min_price_for(:idr)).to eq 1_743_007
      expect(min_price_for(:vnd)).to eq 25_618
    end

    it "falls back to USD for unknown currency types" do
      expect(min_price_for(:xyz)).to eq 99
    end
  end

  describe "#string_to_price_cents" do
    it "ignores the comma" do
      expect(string_to_price_cents(:usd, "1,200")).to eq 120_000
      expect(string_to_price_cents(:usd, "1,200.99")).to eq 120_099
    end

    it "handles multiple decimal points by keeping only the first" do
      expect(string_to_price_cents(:usd, "50.00.000")).to eq 5000
      expect(string_to_price_cents(:usd, "1.000.00")).to eq 100
      expect(string_to_price_cents(:usd, "1.2.3.4")).to eq 123
    end

    it "handles normal prices with a single decimal point" do
      expect(string_to_price_cents(:usd, "9.99")).to eq 999
      expect(string_to_price_cents(:usd, "100.00")).to eq 10_000
      expect(string_to_price_cents(:usd, "0.50")).to eq 50
    end

    it "treats strings without digits as zero" do
      expect(string_to_price_cents(:usd, ".")).to eq 0
      expect(string_to_price_cents(:usd, "..")).to eq 0
      expect(string_to_price_cents(:usd, "")).to eq 0
      expect(string_to_price_cents(:usd, "abc")).to eq 0
    end

    it "drops a minus that is not a leading sign instead of raising" do
      expect(string_to_price_cents(:usd, "100-")).to eq 10_000
      expect(string_to_price_cents(:usd, "5.00-")).to eq 500
      expect(string_to_price_cents(:usd, "5-")).to eq 500
    end

    it "keeps a leading minus sign" do
      expect(string_to_price_cents(:usd, "-5")).to eq(-500)
      expect(string_to_price_cents(:usd, "-5-")).to eq(-500)
    end

    it "drops characters a price cannot hold instead of raising" do
      expect(string_to_price_cents(:usd, "10x")).to eq 1_000
      expect(string_to_price_cents(:usd, "1e")).to eq 100
    end
  end

  describe "#unit_scaling_factor" do
    it "returns the correct value" do
      expect(unit_scaling_factor("jpy")).to eq(1)
      expect(unit_scaling_factor("usd")).to eq(100)
      expect(unit_scaling_factor("gbp")).to eq(100)
    end
  end

  describe "#formatted_amount_in_currency" do
    it "returns the formatted amount with currency code and no symbol" do
      amount_cents = 1234
      %w(usd cad aud gbp).each do |currency|
        expect(formatted_amount_in_currency(amount_cents, currency)).to eq("#{(amount_cents / 100.0)} #{currency.upcase}")
      end
    end
  end

  describe "#format_just_price_in_cents" do
    it "returns the correct value in USD" do
      expect(format_just_price_in_cents(1299, "usd")).to eq("$12.99")
      expect(format_just_price_in_cents(99, "usd")).to eq("99¢")
    end

    it "returns the correct value in other currencies" do
      expect(format_just_price_in_cents(799, "aud")).to eq("A$7.99")
      expect(format_just_price_in_cents(799, "gbp")).to eq("£7.99")
      expect(format_just_price_in_cents(799, "jpy")).to eq("¥799")
      expect(format_just_price_in_cents(1250, "pen")).to eq("S/12.50")
      expect(format_just_price_in_cents(1250, "dkk")).to eq("12.50 kr")
      expect(format_just_price_in_cents(1699, "mxn")).to eq("MX$16.99")
      expect(format_just_price_in_cents(3270, "thb")).to eq("฿32.70")
    end
  end

  describe "#formatted_price_with_recurrence" do
    let(:formatted_price) { "$19.99" }
    let(:recurrence) { BasePrice::Recurrence::MONTHLY }
    let(:charge_occurrence_count) { 2 }

    context "with format :short" do
      it "returns the correct value in short format" do
        expect(
          formatted_price_with_recurrence(formatted_price, recurrence, charge_occurrence_count, format: :short)
        ).to eq("$19.99 / month x 2")
      end
    end

    context "with format :long" do
      it "returns the correct value in long format" do
        expect(
          formatted_price_with_recurrence(formatted_price, recurrence, charge_occurrence_count, format: :long)
        ).to eq("$19.99 a month x 2")
      end
    end

    context "when there is no charge_occurrence_count" do
      let(:charge_occurrence_count) { nil }

      it "returns the correct value without count" do
        expect(
          formatted_price_with_recurrence(formatted_price, recurrence, charge_occurrence_count, format: :short)
        ).to eq("$19.99 / month")
      end
    end

    context "when the subscription only ever charges once" do
      let(:charge_occurrence_count) { 1 }

      it "renders one-time wording instead of a recurring label" do
        expect(
          formatted_price_with_recurrence(formatted_price, recurrence, charge_occurrence_count, format: :long)
        ).to eq("$19.99 once")
        expect(
          formatted_price_with_recurrence(formatted_price, recurrence, charge_occurrence_count, format: :short)
        ).to eq("$19.99 once")
      end
    end
  end

  describe "#product_card_formatted_price" do
    let(:price) { 1999 }
    let(:currency_code) { "usd" }
    let(:is_pay_what_you_want) { false }
    let(:recurrence) { nil }
    let(:duration_in_months) { nil }

    it "returns the correct value" do
      expect(
        product_card_formatted_price(price:, currency_code:, is_pay_what_you_want:, recurrence:, duration_in_months:)
      ).to eq("$19.99")
    end

    context "when the membership's duration equals a single recurrence period" do
      let(:recurrence) { BasePrice::Recurrence::YEARLY }
      let(:duration_in_months) { 12 }

      it "renders one-time wording instead of a recurring label" do
        expect(
          product_card_formatted_price(price:, currency_code:, is_pay_what_you_want:, recurrence:, duration_in_months:)
        ).to eq("$19.99 once")
      end
    end

    context "when is_pay_what_you_want is true" do
      let(:is_pay_what_you_want) { true }

      it "adds the plus sign after the price" do
        expect(
          product_card_formatted_price(price:, currency_code:, is_pay_what_you_want:, recurrence:, duration_in_months:)
        ).to eq("$19.99+")
      end

      context "with a recurrence" do
        let(:recurrence) { BasePrice::Recurrence::MONTHLY }

        it "adds recurrence" do
          expect(
            product_card_formatted_price(price:, currency_code:, is_pay_what_you_want:, recurrence:, duration_in_months:)
          ).to eq("$19.99+ a month")
        end

        context "with a duration_in_months" do
          let(:duration_in_months) { 3 }

          it "add duration in months" do
            expect(
              product_card_formatted_price(price:, currency_code:, is_pay_what_you_want:, recurrence:, duration_in_months:)
            ).to eq("$19.99+ a month x 3")
          end
        end
      end
    end
  end
end
