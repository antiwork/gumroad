# frozen_string_literal: true

require "spec_helper"

describe ExchangeRateGuard do
  let(:rates) { Redis::Namespace.new(:currencies, redis: $redis) }

  before do
    rates.del("CAD", "ZWL", "unconfirmed_jump:CAD", "unconfirmed_jump:ZWL")
    allow(Checkout::PagePrice).to receive(:stored_rate).and_return(nil)
    allow(ErrorNotifier).to receive(:notify)
  end

  after { rates.del("CAD", "ZWL", "unconfirmed_jump:CAD", "unconfirmed_jump:ZWL") }

  context "when Stripe has a rate for the currency" do
    # 1.4623 Canadian dollars for one US dollar, conversion fee included.
    before { allow(Checkout::PagePrice).to receive(:stored_rate).with("cad").and_return(1 / BigDecimal("1.4623")) }

    it "stores a rate that agrees with Stripe's" do
      rates.set("CAD", "1.444997")

      expect(described_class.store("CAD", 1.4391)).to eq(1.4391)

      expect(rates.get("CAD")).to eq("1.4391")
      expect(ErrorNotifier).not_to have_received(:notify)
    end

    it "keeps the last rate and reports when the new one is far from Stripe's" do
      rates.set("CAD", "1.444997")

      expect(described_class.store("CAD", 1.335255)).to eq("1.444997")

      expect(rates.get("CAD")).to eq("1.444997")
      expect(ErrorNotifier).to have_received(:notify).once.with(
        an_instance_of(described_class::RateRefused).and(having_attributes(message: "Refused the new CAD exchange rate")),
        currency: "CAD", new_rate: "1.335255", current: "1.444997", kept: "1.444997", stripe_rate: a_string_starting_with("1.44475")
      )
    end

    it "refuses a rate that is too high as well" do
      rates.set("CAD", "1.444997")

      described_class.store("CAD", 1.56)

      expect(rates.get("CAD")).to eq("1.444997")
    end

    it "takes Stripe's rate without its fee when the last rate is wrong too" do
      rates.set("CAD", "1.335255")

      described_class.store("CAD", 1.335255)

      expect(rates.get("CAD")).to eq("1.444752")
      expect(ErrorNotifier).to have_received(:notify).once
    end

    it "takes Stripe's rate when nothing is stored and the source is wrong or silent" do
      described_class.store("CAD", 1.335255)
      expect(rates.get("CAD")).to eq("1.444752")

      rates.del("CAD")
      described_class.store("CAD", nil)
      expect(rates.get("CAD")).to eq("1.444752")
    end

    it "follows a large move that Stripe made too" do
      rates.set("CAD", "1.2")

      described_class.store("CAD", 1.45)

      expect(rates.get("CAD")).to eq("1.45")
      expect(ErrorNotifier).not_to have_received(:notify)
    end
  end

  context "when Stripe has no rate for the currency" do
    it "stores the first rate it sees" do
      described_class.store("ZWL", 322)

      expect(rates.get("ZWL")).to eq("322")
    end

    it "stores a small move" do
      rates.set("ZWL", "322")

      described_class.store("ZWL", 350)

      expect(rates.get("ZWL")).to eq("350")
      expect(ErrorNotifier).not_to have_received(:notify)
    end

    it "refuses a jump until the source has repeated it for a day" do
      rates.set("ZWL", "322")

      freeze_time do
        described_class.store("ZWL", 500)
        travel 23.hours
        described_class.store("ZWL", 505)
        expect(rates.get("ZWL")).to eq("322")
        expect(ErrorNotifier).to have_received(:notify).twice

        travel 1.hour
        described_class.store("ZWL", 503)
        expect(rates.get("ZWL")).to eq("503")
        expect(ErrorNotifier).to have_received(:notify).twice
      end
    end

    it "starts the wait again when the source goes back or jumps elsewhere" do
      rates.set("ZWL", "322")

      freeze_time do
        described_class.store("ZWL", 500)
        travel 12.hours
        described_class.store("ZWL", 322)
        travel 12.hours
        described_class.store("ZWL", 500)
        expect(rates.get("ZWL")).to eq("322")

        travel 12.hours
        described_class.store("ZWL", 900)
        travel 12.hours
        described_class.store("ZWL", 900)
        expect(rates.get("ZWL")).to eq("322")
      end
    end

    it "never stores a missing, zero or unreadable rate" do
      [nil, 0, -1, "abc"].each { |rate| expect(described_class.store("ZWL", rate)).to be_nil }
      expect(rates.get("ZWL")).to be_nil

      rates.set("ZWL", "322")
      [nil, 0, -1, "abc"].each { |rate| described_class.store("ZWL", rate) }
      expect(rates.get("ZWL")).to eq("322")
    end
  end
end
