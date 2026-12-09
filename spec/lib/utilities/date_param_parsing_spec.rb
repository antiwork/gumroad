# frozen_string_literal: true

require "spec_helper"

RSpec.describe DateParamParsing do
  describe ".parse" do
    it "parses a well-formed date string" do
      expect(described_class.parse("2023-06-10")).to eq(Date.new(2023, 6, 10))
    end

    it "returns a Date it is given unchanged" do
      date = Date.new(2023, 6, 10)
      expect(described_class.parse(date)).to be(date)
    end

    it "returns nil for a malformed string" do
      expect(described_class.parse("garbage")).to be_nil
    end

    it "returns nil for a date that does not exist" do
      expect(described_class.parse("2026-02-30")).to be_nil
    end

    # A nested or repeated param arrives as ActionController::Parameters or Array, which
    # `Date.parse` answers with a TypeError rather than a Date::Error.
    it "returns nil for a nested param instead of raising TypeError" do
      expect(described_class.parse(ActionController::Parameters.new(a: "1"))).to be_nil
    end

    it "returns nil for an array param instead of raising TypeError" do
      expect(described_class.parse(["2023-06-10"])).to be_nil
    end

    it "returns nil for nil and for a blank string" do
      expect(described_class.parse(nil)).to be_nil
      expect(described_class.parse("")).to be_nil
    end
  end

  describe ".parse!" do
    it "parses a well-formed date string" do
      expect(described_class.parse!("2023-06-10")).to eq(Date.new(2023, 6, 10))
    end

    it "returns nil for an absent value, so an unset filter stays unset" do
      expect(described_class.parse!(nil)).to be_nil
      expect(described_class.parse!("")).to be_nil
    end

    # The callers of this method validate first, so a value that will not parse is a bug:
    # a nil here would silently drop the filter and answer a request for one week with
    # every row there is.
    it "raises for a malformed string" do
      expect { described_class.parse!("garbage") }.to raise_error(ArgumentError, /Invalid date/)
      expect { described_class.parse!("2026-02-30") }.to raise_error(ArgumentError, /Invalid date/)
    end

    it "raises for a nested param" do
      expect { described_class.parse!(ActionController::Parameters.new(a: "1")) }.to raise_error(ArgumentError, /Invalid date/)
    end
  end
end
