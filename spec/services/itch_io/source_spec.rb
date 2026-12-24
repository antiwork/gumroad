# frozen_string_literal: true

require "spec_helper"

describe ItchIo::Source do
  subject(:source) { described_class.new("itch-key") }

  let(:game) { itch_io_game(1, min_price: 500) }
  let(:stored) { PartnerMigration.normalize_product(external_product_id: "1", name: "Pack", description: "Short", price: 500, customizable_price: true, covers: [{ url: "https://img.itch.zone/list.png" }]).first }
  let(:page_url) { "https://maker.itch.io/project-1" }

  before do
    allow_any_instance_of(ItchIo::Api).to receive(:sleep)
    stub_itch_io_account(games: [game])
    stub_itch_io_pages({ page_url => itch_io_page(1) })
    stub_uploads({ id: 1, filename: "pack_v1.2.zip" })
  end

  def stub_uploads(*uploads) = stub_itch_io("/games/1/uploads", { uploads: uploads.map { { storage: "hosted", traits: [] }.merge(_1) } })
  def file_url(id) = ItchIo::Api.file_url(id)

  it "adds the full description, the images and the files, and keeps what the seller confirmed" do
    stub_itch_io_pages({ page_url => itch_io_page(1, screenshots: (1..20).map { "https://img.itch.zone/#{_1}.png" }) })

    product = source.complete(stored)

    expect(product).to include("name" => "Pack", "price" => 500, "customizable_price" => true, "description" => "<p>Full text</p>", "variant_categories" => [], "notes" => [])
    expect(product["covers"].size).to eq(Link::MAX_PREVIEW_COUNT)
    expect(product["covers"].first(2)).to eq([{ "url" => "https://img.itch.zone/cover.png" }, { "url" => "https://img.itch.zone/1.png" }])
    expect(product["files"]).to eq([{ "url" => file_url(1), "display_name" => "pack_v1.2" }])
  end

  it "gives the download link with the name of the uploaded file" do
    source.complete(stored)
    stub_itch_io_download(1, "https://storage.example.com/signed")

    expect(source.file(file_url(1))).to eq(url: "https://storage.example.com/signed", filename: "pack_v1.2.zip")
  end

  it "takes the currency of the project's page, and fails a price that Gumroad cannot charge in it" do
    stub_itch_io_pages({ page_url => itch_io_page(1, currency: "EUR") })
    expect(source.complete(stored)["price_currency_type"]).to eq("eur")

    stub_itch_io_pages({ page_url => itch_io_page(1, currency: "XYZ") })
    expect { source.complete(stored) }.to raise_error(PartnerMigration::RemoteFileTransfer::Error, "Gumroad does not support this project's currency. Add the product to Gumroad yourself.")
  end

  it "keeps the short description and the cover when no visitor can open the page" do
    stub_itch_io_pages({})

    product = source.complete(stored)

    expect(product).to include("description" => "Short", "covers" => stored["covers"], "notes" => [described_class::NO_PAGE_NOTE])
    expect(product["files"].size).to eq(1)
  end

  [429, 502].each do |status|
    it "keeps the short description and the cover when the page answers with HTTP #{status}" do
      allow(ItchIo::Page).to receive(:sleep)
      stub_itch_io_pages({ page_url => status })

      product = source.complete(stored)

      expect(product).to include("description" => "Short", "covers" => stored["covers"], "notes" => [described_class::NO_PAGE_NOTE])
      expect(product["files"].size).to eq(1)
      expect(ItchIo::Page).to have_received(:sleep).exactly(ItchIo::Page::TEMPORARY_RETRIES).times
    end
  end

  it "notes a sale that it could not check" do
    allow(ItchIo::Page).to receive(:sleep)
    stub_itch_io_pages({ page_url => itch_io_page(1), "#{page_url}/data.json" => 429 })

    expect(source.complete(stored)["notes"]).to eq([described_class::SALE_UNKNOWN_NOTE])
  end

  it "makes a version for each file price, so no buyer gets a file for less" do
    stub_uploads({ id: 1, filename: "base.zip" }, { id: 2, filename: "extra.zip" }, { id: 3, filename: "src.zip", display_name: "Source files" }, { id: 4, filename: "docs.pdf" })
    stub_itch_io_pages({ page_url => itch_io_page(1, uploads: { "base.zip" => nil, "extra.zip" => "$7.50 USD", "Source files" => "$20.00 USD", "docs.pdf" => "$3.00 USD" }) })

    product = source.complete(stored)

    versions = product["variant_categories"].sole["variants"].map { [_1["name"], _1["price_difference_cents"], _1["files"].map { |file| file["display_name"] }] }
    expect(versions).to eq([
                             ["Standard", 0, ["base", "docs"]],
                             ["With extra", 250, ["base", "extra", "docs"]],
                             ["With Source files", 1500, ["base", "extra", "Source files", "docs"]],
                           ])
    expect(product).to include("files" => [], "notes" => [])
  end

  it "puts file prices above the limit of versions into the highest one" do
    stub_const("#{described_class}::MAX_PAID_VERSIONS", 2)
    stub_uploads(*(1..4).map { { id: _1, filename: "f#{_1}.zip" } })
    stub_itch_io_pages({ page_url => itch_io_page(1, uploads: (1..4).to_h { ["f#{_1}.zip", "$#{5 + _1}.00 USD"] }) })

    versions = source.complete(stored)["variant_categories"].sole["variants"]

    expect(versions.map { [_1["price_difference_cents"], _1["files"].size] }).to eq([[0, 0], [100, 1], [400, 4]])
  end

  it "says when a priced file has no match" do
    stub_itch_io_pages({ page_url => itch_io_page(1, uploads: { "gone.zip" => "$7.50 USD" }) })

    product = source.complete(stored)

    expect(product["variant_categories"]).to eq([])
    expect(product["notes"]).to eq(['We could not set the $7.50 price for "gone.zip". Check the files and prices in the draft.'])
  end

  it "says when a 100% sale hides which files cost extra" do
    stub_itch_io_pages({ page_url => itch_io_page(1, uploads: { "pack_v1.2.zip" => nil }), "#{page_url}/data.json" => { sale: { rate: 100 } }.to_json })

    expect(source.complete(stored)["notes"]).to eq([described_class::HIDDEN_PRICES_NOTE])
  end

  it "leaves out external links and pre-order placeholders, and says so" do
    stub_uploads({ id: 1, storage: "external", display_name: "Mirror" }, { id: 2, filename: "soon.zip", traits: ["preorder"] }, { id: 3, storage: "build", channel_name: "windows" }, { id: 4, filename: "demo.zip", traits: ["demo"] })

    product = source.complete(stored)

    expect(product["files"].map { _1["url"] }).to eq([file_url(3), file_url(4)])
    expect(product["notes"]).to match([/\A"Mirror" is hosted outside itch\.io/, /\A"soon\.zip" is a pre-order placeholder/])
    stub_itch_io_download(3, "https://storage.example.com/build")
    expect(source.file(file_url(3))[:filename]).to eq("windows.zip")
  end

  it "copies the first files of a project with too many, and says when it has none or does not list them" do
    stub_const("#{described_class}::MAX_FILES", 1)
    stub_uploads({ id: 1, filename: "a.zip" }, { id: 2, filename: "b.zip" })
    expect(source.complete(stored)).to include("files" => [include("url" => file_url(1))], "notes" => [described_class::TOO_MANY_FILES_NOTE])

    stub_uploads
    expect(source.complete(stored)).to include("files" => [], "notes" => [described_class::NO_FILES_NOTE])

    stub_itch_io("/games/1/uploads", { errors: ["invalid game"] }, status: 400)
    expect(source.complete(stored)).to include("files" => [], "notes" => [described_class::FILES_NOT_LISTED_NOTE])
  end

  it "reads the project list once" do
    2.times { source.complete(stored) }

    expect(a_request(:get, "#{ItchIo::Api::BASE_URL}/profile/games")).to have_been_made.once
  end

  it "stops when the key is gone, and lets the job retry an error that can pass" do
    expect { described_class.new(nil).complete(stored) }.to raise_error(PartnerMigration::RemoteFileTransfer::SourceKeyError)

    stub_itch_io("/games/1/uploads", { errors: ["invalid key"] }, status: 403)
    expect { source.complete(stored) }.to raise_error(PartnerMigration::RemoteFileTransfer::SourceKeyError)

    stub_itch_io("/games/1/uploads", "", status: 503)
    expect { source.complete(stored) }.to raise_error(PartnerMigration::RemoteFileTransfer::TemporaryError)
  end

  it "fails a project that is no longer in the account" do
    stub_itch_io_account(games: [])

    expect { source.complete(stored) }.to raise_error(PartnerMigration::RemoteFileTransfer::Error, "itch.io no longer has this project.")
  end
end
