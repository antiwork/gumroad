# frozen_string_literal: true

require "spec_helper"

describe UpdateCheckoutPageRatesWorker do
  let(:stored_rates) { {} }

  before do
    allow(Checkout::PagePrice).to receive(:store_rate) { |currency, rate| stored_rates[currency] = rate }
    allow(StripeFxQuote).to receive(:create) do |from_currency:, **|
      StripeFxQuote::Quote.new(id: "fxq_#{from_currency}", expires_at: 30.minutes.from_now, fx_rate: BigDecimal("0.8"))
    end
  end

  it "stores Stripe's rate for every currency we can charge except US dollars" do
    described_class.new.perform

    expect(stored_rates.keys).to include(Currency::EUR, Currency::GBP, Currency::JPY, Currency::KRW, Currency::TWD)
    expect(stored_rates.keys).not_to include(Currency::USD)
    expect(stored_rates.values.uniq).to eq([BigDecimal("0.8")])
  end

  it "stores the other rates when Stripe refuses one currency" do
    allow(StripeFxQuote).to receive(:create).with(hash_including(from_currency: Currency::EUR)).and_raise(StripeFxQuote::SettlementCurrencyMismatch, "eur")

    described_class.new.perform

    expect(stored_rates.keys).to include(Currency::GBP)
    expect(stored_rates.keys).not_to include(Currency::EUR)
  end

  it "raises when Stripe gives no rate at all, so the job is retried" do
    allow(StripeFxQuote).to receive(:create).and_raise(StandardError, "down")

    expect { described_class.new.perform }.to raise_error(described_class::NoRatesStored)
  end
end
