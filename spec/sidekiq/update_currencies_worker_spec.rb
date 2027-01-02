# frozen_string_literal: true

require "spec_helper"

describe UpdateCurrenciesWorker do
  # In test the source is a file with fixed rates, where AUD is 0.969509.
  let(:rates) { Redis::Namespace.new(:currencies, redis: $redis) }

  before { allow(ErrorNotifier).to receive(:notify) }

  after { rates.del("AUD", "unconfirmed_jump:AUD") }

  it "stores the rates of the source" do
    rates.set("AUD", "0.95")

    described_class.new.perform

    expect(rates.get("AUD")).to eq("0.969509")
  end

  it "does not store a rate that cannot be true, and stores the others" do
    rates.set("AUD", "1.5")
    rates.del("JPY")

    described_class.new.perform

    expect(rates.get("AUD")).to eq("1.5")
    expect(rates.get("JPY")).to eq("78.3932")
    expect(ErrorNotifier).to have_received(:notify).with(an_instance_of(ExchangeRateGuard::RateRefused), hash_including(currency: "AUD"))
  end
end
