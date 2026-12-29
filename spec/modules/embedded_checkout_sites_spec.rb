# frozen_string_literal: true

require "spec_helper"

describe EmbeddedCheckoutSites do
  describe ".parse" do
    it "keeps one origin for each website and drops the path" do
      origins, unusable = described_class.parse("https://Example.com/shop?a=1\nexample.com\n shop.example.com:8443, https://*.example.org")

      expect(origins).to eq(%w[https://example.com https://shop.example.com:8443 https://*.example.org])
      expect(unusable).to be_empty
    end

    it "accepts localhost, so a seller can try the checkout before going live" do
      expect(described_class.parse("http://localhost:3000").first).to eq(["http://localhost:3000"])
    end

    it "returns nothing for a blank list" do
      expect(described_class.parse(" \n")).to eq([[], []])
      expect(described_class.parse(nil)).to eq([[], []])
    end

    it "refuses entries that name no website, many owners or an insecure page" do
      [
        "*", "https:", "https://", "https://*", "*.com", "co.uk", "*.github.io", "http://example.com", "ftp://example.com",
        "javascript:alert(1)", "data:text/html", "192.168.0.1", "example.com;script-src", "https://exa'mple.com", "a.*.example.com",
        "https://example.com:port",
      ].each do |entry|
        origins, unusable = described_class.parse(entry)
        expect(origins).to be_empty, entry
        expect(unusable).to eq([entry])
      end
    end
  end

  describe ".frame_ancestors" do
    def seller_with(*sites) = build(:user, embedded_checkout_sites: sites)

    it "allows only Gumroad itself when the seller lists no website" do
      expect(described_class.frame_ancestors([seller_with])).to eq(["'self'"])
    end

    it "covers a site with and without www" do
      expect(described_class.frame_ancestors([seller_with("https://example.com")])).to eq(%w['self' https://example.com https://www.example.com])
      expect(described_class.frame_ancestors([seller_with("https://www.example.com:8443")])).to eq(%w['self' https://www.example.com:8443 https://example.com:8443])
    end

    it "adds no www to a subdomain, a wildcard or localhost" do
      sites = %w[https://shop.example.com https://*.example.com http://localhost:3000]

      expect(described_class.frame_ancestors([seller_with(*sites)])).to eq(["'self'", *sites])
    end

    it "allows only the sites that every seller of the link lists" do
      sellers = [seller_with("https://example.com", "https://a.example.org"), seller_with("https://example.com", "https://b.example.org")]

      expect(described_class.frame_ancestors(sellers)).to eq(%w['self' https://example.com https://www.example.com])
    end
  end
end
