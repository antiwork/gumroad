# frozen_string_literal: true

require "spec_helper"

describe AssetPreview do
  describe "#url=" do
    it "stores a playable cover from a video host outside the builtin oEmbed list" do
      vcr_turned_on do
        VCR.use_cassette("AssetPreview/framerate_cover_url") do
          preview = build(:asset_preview, link: create(:product), attach: false)

          preview.url = "https://framerate.tv/watch/AB3peBMp"

          expect(preview.oembed).to be_present
          expect(preview.oembed_url).to include("framerate.tv/embed/")
          expect(preview.oembed_width).to be_positive
          expect(preview.oembed_height).to be_positive
          expect(preview.oembed_thumbnail_url).to be_present
        end
      end
    end

    it "raises on a failed response instead of storing the error page as the cover" do
      response = Net::HTTPNotFound.new("1.1", "404", "Not Found")
      allow(response).to receive(:body).and_return("<html>Not found</html>")
      allow(SsrfFilter).to receive(:get).and_return(response)
      preview = build(:asset_preview, link: create(:product), attach: false)

      expect { preview.url = "https://example.com/missing.png" }.to raise_error(OpenURI::HTTPError, "404 Not Found")
        .and not_change { ActiveStorage::Blob.count }
      expect(preview.file).not_to be_attached
    end

    it "names the stored file from the URL path, dropping the query string" do
      response = Net::HTTPOK.new("1.1", "200", "OK")
      response["content-type"] = "image/svg+xml"
      allow(response).to receive(:body).and_return("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>")
      allow(SsrfFilter).to receive(:get).and_return(response)
      preview = build(:asset_preview, link: create(:product), attach: false)

      preview.url = "https://example.com/cover.svg?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Signature=abc123"

      expect(preview.file).to be_attached
      expect(preview.file.filename.to_s).to eq("cover.svg")
    end

    it "falls back to a default name for a root URL" do
      response = Net::HTTPOK.new("1.1", "200", "OK")
      response["content-type"] = "image/svg+xml"
      allow(response).to receive(:body).and_return("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>")
      allow(SsrfFilter).to receive(:get).and_return(response)
      preview = build(:asset_preview, link: create(:product), attach: false)

      preview.url = "https://example.com/"

      expect(preview.file.filename.to_s).to eq("cover")
    end

    it "accepts a fifteenth cover and refuses the sixteenth" do
      product = create(:product)
      Link::MAX_PREVIEW_COUNT.pred.times { create(:asset_preview, link: product) }

      # `valid?` on an unsaved row also trips the analysis check that needs a stored file,
      # so the count is asserted on its own error, not on `be_valid`.
      under = build(:asset_preview, link: product)
      under.valid?
      expect(under.errors[:base].join).not_to include("limit of")

      create(:asset_preview, link: product)
      over = build(:asset_preview, link: product)
      over.valid?
      expect(over.errors[:base].join).to include("limit of #{Link::MAX_PREVIEW_COUNT} previews")
    end

    it "refuses a host whose DNS label is longer than the wire format allows, without fetching it" do
      allow(SsrfFilter).to receive(:get)
      preview = build(:asset_preview, link: create(:product), attach: false)

      expect { preview.url = "https://#{"uc59f7" * 11}.example.com/cover.png" }
        .to raise_error(URI::InvalidURIError, "URL host is not a valid DNS name")
      expect(SsrfFilter).not_to have_received(:get)
    end
  end
  describe "cover file size limits" do
    it "refuses a video cover larger than MAX_VIDEO_FILE_SIZE and names the content tab path" do
      stub_const("AssetPreview::MAX_VIDEO_FILE_SIZE", 10)

      expect { create(:asset_preview_mov, link: create(:product)) }.to raise_error(
        ActiveRecord::RecordInvalid,
        /Cover videos must be smaller than 0 MB\. To share a larger video, add it in the Content tab\./
      )
    end

    it "accepts a video cover within MAX_VIDEO_FILE_SIZE" do
      expect(create(:asset_preview_mov, link: create(:product))).to be_persisted
    end

    it "does not apply the video limit to an image cover" do
      stub_const("AssetPreview::MAX_VIDEO_FILE_SIZE", 10)

      expect(create(:asset_preview, link: create(:product))).to be_persisted
    end
  end
end
