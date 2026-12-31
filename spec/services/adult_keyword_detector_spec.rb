# frozen_string_literal: true

require "spec_helper"

describe AdultKeywordDetector do
  it "classifies adult text as such" do
    ["nude2screen",
     "PussyStuff",
     "abs punch product",
     "futa123",
     "uncensored",
     "Click here for #HotHentaiComics!",
     "My pin-up art",
     "AB/DL diapers"].each do |text|
      expect(described_class.adult?(text)).to eq(true)
    end
  end

  it "classifies non-adult text as such" do
    ["squirtle is a Pokémon",
     "small fuéta",
     "Yuri Gagarin was a great astronaut",
     "Tentacle Monster Hat",
     "ns fw",
     "Signature Seerie Episode 12 - Saucy",
     "a saucy magic trick",
     "Does not check AHRI matchups or SEER2 ratings",
     "a pin up on the board"].each do |text|
      expect(described_class.adult?(text)).to eq(false)
    end
  end

  describe ".matched_keyword" do
    it "returns the keyword that matched" do
      expect(described_class.matched_keyword("Graphic design, Lingerie Manufacturer/sales, printing")).to eq("lingerie")
      expect(described_class.matched_keyword("My Pin-Up art")).to eq("pin-up")
      expect(described_class.matched_keyword("AB/DL diapers")).to eq("ab/dl")
    end

    it "returns nil when nothing matches or the text is blank" do
      expect(described_class.matched_keyword("Yuri Gagarin was a great astronaut")).to be_nil
      expect(described_class.matched_keyword(nil)).to be_nil
    end
  end
end
