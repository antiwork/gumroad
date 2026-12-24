# frozen_string_literal: true

require "spec_helper"

describe ItchIo::Page do
  let(:url) { "https://maker.itch.io/pack" }

  def fetch(html = nil, extra: {}, **options)
    stub_itch_io_pages({ url => html || itch_io_page(1, **options) }.merge(extra))
    described_class.fetch("http://maker.itch.io/pack", game_id: 1)
  end

  it "reads the description, images and currency over https" do
    page = fetch(description: %(<p>Hi <a href="/other">there</a></p><img src="https://img.itch.zone/in.png">), currency: "EUR", screenshots: ["https://img.itch.zone/a.png", "https://img.itch.zone/b.png", "https://img.itch.zone/a.png"])

    expect(page.description.delete("\n")).to eq(%(<p>Hi <a href="https://maker.itch.io/other">there</a></p><img src="https://img.itch.zone/in.png">))
    expect(page.image_urls).to eq(%w[https://img.itch.zone/cover.png https://img.itch.zone/a.png https://img.itch.zone/b.png])
    expect(page.currency).to eq("eur")
  end

  it "reads the price of each file, and the currency from it when the project itself is free" do
    page = fetch(currency: nil, uploads: { "Free.zip" => nil, "Extra.zip" => "$4.99 USD", "Studio.zip" => "$1,204.50 USD" })

    expect(page.file_prices.map(&:to_h)).to eq([{ name: "Extra.zip", cents: 499 }, { name: "Studio.zip", cents: 120_450 }])
    expect(page.currency).to eq("usd")
  end

  it "takes the discount of a sale off the file prices" do
    page = fetch(uploads: { "A" => "$9.75 USD", "B" => "$3.24 USD", "C" => "$3.90 USD" }, extra: { "#{url}/data.json" => { price: "$0.00", sale: { rate: 35 } }.to_json })

    expect(page.file_prices.map(&:cents)).to eq([1500, 499, 600])
    expect(page).not_to be_file_prices_hidden
  end

  # Prices of live projects during a sale: $9.99 shows as $4.99, and $7.95 as $3.97.
  it "knows that itch.io rounds a sale price down" do
    page = fetch(uploads: { "A" => "$4.99 USD", "B" => "$3.97 USD", "C" => "$7.49 USD" }, extra: { "#{url}/data.json" => { sale: { rate: 50 } }.to_json })

    expect(page.file_prices.map(&:cents)).to eq([999, 795, 1499])
  end

  it "says when a sale hides the file prices" do
    expect(fetch(uploads: { "A" => nil }, extra: { "#{url}/data.json" => { sale: { rate: 100 } }.to_json })).to be_file_prices_hidden
    expect(fetch(uploads: { "A" => nil })).not_to be_file_prices_hidden
  end

  it "is nil for a page that a visitor cannot open, or that belongs to another project" do
    stub_itch_io_pages({ url => itch_io_page(2) })

    expect(described_class.fetch(url, game_id: 1)).to be_nil
    expect(described_class.fetch("https://maker.itch.io/draft", game_id: 1)).to be_nil
  end

  it "opens only itch.io project pages" do
    stub_itch_io_pages({})

    ["https://example.com/pack", "https://evilitch.io/pack", "https://user@maker.itch.io/pack", "ftp://maker.itch.io/pack", "not a url", nil].each do |other|
      expect(described_class.fetch(other, game_id: 1)).to be_nil
    end
    expect(SsrfFilter).not_to have_received(:get)
  end

  it "lets a failed lookup through, so the job tries again" do
    allow(SsrfFilter).to receive(:get).and_raise(SsrfFilter::UnresolvedHostname)

    expect { described_class.fetch(url, game_id: 1) }.to raise_error(SsrfFilter::UnresolvedHostname)
  end
end
