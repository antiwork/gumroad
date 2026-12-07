# frozen_string_literal: true

require "spec_helper"

RSpec.describe DnsHostname do
  describe ".valid?" do
    it "accepts an ordinary host" do
      expect(DnsHostname.valid?("example.com")).to eq(true)
    end

    it "accepts a label of exactly 63 bytes" do
      expect(DnsHostname.valid?("#{"a" * 63}.example.com")).to eq(true)
    end

    it "refuses a label of 64 bytes" do
      expect(DnsHostname.valid?("#{"a" * 64}.example.com")).to eq(false)
    end

    it "refuses the label in the reported Sentry event" do
      expect(DnsHostname.valid?("#{"uc59f7" * 11}.example.com")).to eq(false)
    end

    it "refuses a name whose labels add up past 253 bytes" do
      expect(DnsHostname.valid?(("#{"a" * 60}." * 5) + "com")).to eq(false)
    end

    it "accepts a name of exactly 253 bytes" do
      expect(DnsHostname.valid?(("#{"a" * 49}." * 5) + "abc")).to eq(true)
    end

    it "ignores the trailing dot of a fully qualified name" do
      expect(DnsHostname.valid?("example.com.")).to eq(true)
      expect(DnsHostname.valid?("#{"a" * 63}.example.com.")).to eq(true)
    end

    it "accepts a numeric host, which never goes through DNS" do
      expect(DnsHostname.valid?("198.51.100.7")).to eq(true)
      expect(DnsHostname.valid?("::1")).to eq(true)
    end

    it "accepts an empty host, which the caller refuses on its own" do
      expect(DnsHostname.valid?("")).to eq(true)
    end
  end
end
