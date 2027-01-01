# frozen_string_literal: true

require "spec_helper"

describe Checkout::CleanPrice do
  def clean(exact_cents, listed:, currency: Currency::EUR, max_down_per_thousand: 68)
    described_class.call(
      exact_cents:,
      listed_cents: listed,
      unit: StripeChargeProcessor.charge_subunit_to_unit(currency),
      whole_units: StripeChargeProcessor::AMOUNT_DIVISIBLE_BY_100_CURRENCIES.include?(currency),
      rules: described_class.rules_for(currency, max_down_per_thousand:)
    )
  end

  it "keeps a just-below price just below" do
    expect(clean(8_53, listed: 9_99)).to eq(8_99)
    expect(clean(169_95, listed: 199_00)).to eq(169_00)
  end

  it "gives a round price for a round listed price" do
    expect(clean(8_54, listed: 10_00)).to eq(9_00)
    expect(clean(427_00, listed: 500_00)).to eq(430_00)
  end

  it "does not copy an uneven listed price" do
    expect(clean(10_54, listed: 12_34)).to eq(11_00)
  end

  it "fits the size of the currency's numbers" do
    expect(clean(897_10, listed: 9_99, currency: Currency::INR)).to eq(899_00)
    expect(clean(163_240_00, listed: 10_00, currency: Currency::IDR)).to eq(165_000_00)
    expect(clean(1_483, listed: 9_99, currency: Currency::JPY)).to eq(1_499)
    expect(clean(1_483, listed: 10_00, currency: Currency::JPY)).to eq(1_500)
  end

  it "keeps an amount below one unit" do
    expect(clean(95, listed: 1_05)).to eq(95)
  end

  it "goes up when Gumroad's fee cannot pay for a lower price" do
    expect(clean(22_40, listed: 25_00)).to eq(22_00)
    expect(clean(22_40, listed: 25_00, max_down_per_thousand: 0)).to eq(23_00)
  end

  [Currency::EUR, Currency::INR, Currency::JPY, Currency::IDR, Currency::TWD].each do |currency|
    it "stays inside the limits in #{currency.upcase}, and a lower exact price never costs more" do
      unit = StripeChargeProcessor.charge_subunit_to_unit(currency)
      whole_units = StripeChargeProcessor::AMOUNT_DIVISIBLE_BY_100_CURRENCIES.include?(currency)

      [9_99, 10_00, 49_00].each do |listed|
        previous = 0
        (unit..(1_100 * unit)).step(whole_units || unit == 1 ? unit : 7) do |exact_cents|
          price = clean(exact_cents, listed:, currency:)
          max_percent = if unit == 1 || exact_cents >= 25_00
            3
          else
            exact_cents < 5_00 ? 10 : 6
          end

          raise "#{exact_cents} became #{price}" if (price - exact_cents).abs * 100 > exact_cents * max_percent
          raise "#{exact_cents} costs #{price}, less than a lower amount" if price < previous
          previous = price
        end
      end
    end
  end
end
