# frozen_string_literal: true

require "spec_helper"

describe Lulu::CheckEditionService do
  let(:files) { "https://files.example.com/" }
  let(:edition) { create(:lulu_edition) }
  let(:product) { edition.base_variant.owning_product }
  let(:contents) { "a pdf" }

  before do
    Feature.activate_user(:printed_editions, product.user)
    Feature.activate_user(:lulu_printing, product.user)

    object = instance_double(Aws::S3::Object, content_length: contents.length)
    allow(object).to receive(:get).and_yield(contents)
    allow(Aws::S3::Resource).to receive(:new).and_return(double(bucket: double(object:)))
    allow_any_instance_of(described_class).to receive(:signed_download_url_for_s3_key_and_filename) { |_, _key, filename, **| "#{files}#{filename}" }
  end

  def upload(name) = "#{S3_BASE_URL}attachments/seller/guid/original/#{name}"

  def step = described_class.new(edition.reload, edition.revision).perform

  describe "with Lulu", vcr: { match_requests_on: %i[method uri body] } do
    let(:rates) { { "cost_cents_by_country" => { "US" => 855 }, "shipping_cents_by_destination" => { "US" => [629, 767] } } }

    before { allow(Lulu::ShippingRates).to receive(:new).and_return(instance_double(Lulu::ShippingRates, quote: rates)) }

    def check_all
      sleep 4 while step && VCR.current_cassette.recording?
      nil while step
      edition.reload
    end

    it "passes two files that fit, and saves the page count, the size of the cover and the costs" do
      edition.change!(interior_url: upload("int200.pdf"), cover_url: upload("coverok.pdf"))

      expect(check_all).to have_attributes(
        interior_status: "passed", interior_error: nil, interior_md5: Digest::MD5.hexdigest(contents), page_count: 200,
        cover_status: "passed", cover_error: nil, cover_md5: Digest::MD5.hexdigest(contents),
        cover_width_points: 919, cover_height_points: 666, **rates.symbolize_keys
      )
      expect(Lulu::ShippingRates).to have_received(:new).with(edition, page_count: 200)
    end

    it "saves Lulu's reason for a cover that does not fit" do
      edition.change!(interior_url: upload("int200.pdf"), cover_url: upload("coverbad.pdf"))

      expect(check_all).to have_attributes(interior_status: "passed", cover_status: "failed", cover_error: /\ABook Size: Your PDF dimensions are/)
    end

    it "saves Lulu's reason for pages that do not fit, and does not send the cover" do
      edition.change!(interior_url: upload("int10.pdf"), cover_url: upload("coverok.pdf"))

      expect(check_all).to have_attributes(interior_status: "failed", interior_error: /\APage Count: We found 10 pages/, page_count: nil, cover_status: nil)
      expect(a_request(:post, "#{Lulu::Api::BASE_URL}/validate-cover/")).not_to have_been_made
    end

    it "does not show our URL when Lulu could not get the file" do
      edition.change!(interior_url: upload("missing.pdf"))

      expect(check_all).to have_attributes(interior_status: "failed", interior_error: described_class::FILE_NOT_FOUND)
    end
  end

  it "tells the seller when Lulu can't mail the book to a buyer" do
    edition.change!(interior_url: upload("int200.pdf"))
    edition.update_columns(interior_validation_id: "1")
    allow(Lulu::Api).to receive(:new).and_return(instance_double(
      Lulu::Api, interior_validation: { "status" => "NORMALIZED", "page_count" => 200 }, cover_dimensions: { "width" => "919", "height" => "666", "unit" => "pt" }
    ))
    rates = instance_double(Lulu::ShippingRates)
    allow(rates).to receive(:quote).and_raise(Lulu::Api::InvalidRequest, "No shipping option found")
    allow(Lulu::ShippingRates).to receive(:new).and_return(rates)

    expect(step).to eq(false)
    expect(edition.reload).to have_attributes(interior_status: "failed", interior_error: described_class::FORMAT_REFUSED, shipping_cents_by_destination: nil)
  end

  describe "without asking Lulu" do
    after { expect(a_request(:any, /lulu\.com/)).not_to have_been_made }

    before { edition.change!(interior_url: upload("int200.pdf")) }

    it "refuses a file that is too large" do
      allow(Aws::S3::Resource).to receive(:new).and_return(double(bucket: double(object: double(content_length: 1.gigabyte + 1))))

      expect(step).to eq(false)
      expect(edition.reload).to have_attributes(interior_status: "failed", interior_error: described_class::FILE_TOO_LARGE)
    end

    it "says so when the file is not there" do
      object = double
      allow(object).to receive(:content_length).and_raise(Aws::S3::Errors::NotFound.new(nil, nil))
      allow(Aws::S3::Resource).to receive(:new).and_return(double(bucket: double(object:)))

      expect(step).to eq(false)
      expect(edition.reload).to have_attributes(interior_status: "failed", interior_error: described_class::FILE_NOT_FOUND)
    end

    it "stops for a revision that is not the current one" do
      expect(described_class.new(edition, "old").perform).to eq(false)
    end

    it "stops when the check took too long" do
      edition.update_column(:check_started_at, 21.minutes.ago)

      expect(step).to eq(false)
    end

    it "stops when printing with Lulu is turned off" do
      Feature.deactivate_user(:lulu_printing, product.user)

      expect(step).to eq(false)
    end
  end

  it "saves nothing when the seller changed the edition during the call" do
    edition.change!(interior_url: upload("int200.pdf"))
    api = instance_double(Lulu::Api)
    allow(Lulu::Api).to receive(:new).and_return(api)
    allow(api).to receive(:validate_interior) do
      LuluEdition.find(edition.id).change!(interior_url: upload("newer.pdf"))
      { "id" => "of the old file" }
    end

    expect(step).to eq(false)
    expect(edition.reload).to have_attributes(interior_url: upload("newer.pdf"), interior_status: "checking", interior_validation_id: nil, interior_md5: nil)
  end
end
