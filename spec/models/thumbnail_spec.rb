# frozen_string_literal: true

require "spec_helper"

describe Thumbnail do
  before do
    @product = create(:product)
  end

  # Built from an existing fixture so the branch carries no binary file.
  def square_webp_path
    @square_webp_path ||= begin
      path = Rails.root.join("tmp", "thumbnail_spec_square.webp")
      image = MiniMagick::Image.open(Rails.root.join("spec/support/fixtures/smilie.png"))
      image.format("webp")
      image.write(path.to_s)
      path
    end
  end

  def webp_upload
    Rack::Test::UploadedFile.new(square_webp_path, "image/webp")
  end

  describe "#validate_file" do
    it "does not save if no file attached" do
      thumbnail = Thumbnail.new(product: @product)
      expect(thumbnail.save).to eq(false)
      expect(thumbnail.errors.full_messages).to eq(["Could not process your thumbnail, please try again."])
    end

    it "saves with a valid file attached" do
      thumbnail = Thumbnail.new(product: @product)
      blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("smilie.png"), filename: "smilie.png")
      blob.analyze
      thumbnail.file.attach(blob)
      expect(thumbnail.save).to eq(true)
      expect(thumbnail.errors.full_messages).to be_empty
    end

    it "saves with a webp file attached" do
      thumbnail = Thumbnail.new(product: @product)
      blob = ActiveStorage::Blob.create_and_upload!(io: webp_upload, filename: "smilie.webp")
      blob.analyze
      thumbnail.file.attach(blob)
      expect(thumbnail.save).to eq(true)
      expect(thumbnail.errors.full_messages).to be_empty
    end

    it "errors with invalid file attached" do
      thumbnail = Thumbnail.new(product: @product)
      thumbnail.file.attach(fixture_file_upload("blah.txt"))
      expect(thumbnail.save).to eq(false)
      expect(thumbnail.errors.full_messages).to eq(["Could not process your thumbnail, please try again."])
    end

    it "errors with svg file attached" do
      thumbnail = Thumbnail.new(product: @product)
      thumbnail.file.attach(fixture_file_upload("test-svg.svg"))
      expect(thumbnail.save).to eq(false)
      expect(thumbnail.errors.full_messages).to eq(["Could not process your thumbnail, please try again."])
    end

    it "errors with a large file attached" do
      thumbnail = Thumbnail.new(product: @product)
      blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("error_file.jpeg"), filename: "error_file.jpeg")
      blob.analyze
      thumbnail.file.attach(blob)
      expect(thumbnail.save).to eq(false)
      expect(thumbnail.errors.full_messages).to eq(["Could not process your thumbnail, please upload an image with size smaller than 5 MB."])
    end

    it "errors with wrong dimensions" do
      thumbnail = Thumbnail.new(product: @product)
      blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("kFDzu.png"), filename: "kFDzu.png")
      blob.analyze
      thumbnail.file.attach(blob)
      expect(thumbnail.save).to eq(false)
      expect(thumbnail.errors.full_messages).to eq(["Please upload a square thumbnail."])
    end

    context "marked deleted" do
      it "does not validate file" do
        thumbnail = Thumbnail.new(product: @product)
        thumbnail.deleted_at = Time.current
        expect(thumbnail.save).to eq(true)
        expect(thumbnail.errors.full_messages).to be_empty
      end
    end
  end

  describe "touching the product" do
    # Caches such as the seller's profile payload key on the product's updated_at, so every
    # thumbnail write has to move it. See the comment on Thumbnail#product.
    def attached_thumbnail
      thumbnail = Thumbnail.new(product: @product)
      blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("smilie.png"), filename: "smilie.png")
      blob.analyze
      thumbnail.file.attach(blob)
      thumbnail
    end

    it "bumps the product's updated_at when a thumbnail is created" do
      @product.update_columns(updated_at: 1.week.ago)
      original_updated_at = @product.reload.updated_at

      attached_thumbnail.save!

      expect(@product.reload.updated_at).to be > original_updated_at
    end

    it "bumps the product's updated_at when a thumbnail is soft-deleted" do
      thumbnail = attached_thumbnail
      thumbnail.save!
      @product.update_columns(updated_at: 1.week.ago)
      original_updated_at = @product.reload.updated_at

      thumbnail.mark_deleted!

      expect(@product.reload.updated_at).to be > original_updated_at
    end
  end

  describe "#alive" do
    it "returns nil if deleted" do
      thumbnail = Thumbnail.new(product: @product)
      thumbnail.deleted_at = Time.current
      expect(thumbnail.alive).to eq(nil)
    end

    it "returns self if alive?" do
      thumbnail = Thumbnail.new(product: @product)
      expect(thumbnail.alive).to eq(thumbnail)
    end
  end

  describe "#url" do
    it "returns url if file is attached" do
      thumbnail = Thumbnail.new(product: @product)
      blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("smilie.png"), filename: "smilie.png")
      blob.analyze
      thumbnail.file.attach(blob)
      thumbnail.save!
      expect(thumbnail.url).to match(PUBLIC_STORAGE_S3_BUCKET)
      # `url` falls back to the original file's URL when processing fails, and that URL shares
      # the bucket, so the bucket match alone cannot tell a variant from the fallback.
      expect(thumbnail.url).to_not eq(thumbnail.url(variant: :original))
    end

    it "returns a processed variant url for a webp file" do
      thumbnail = Thumbnail.new(product: @product)
      blob = ActiveStorage::Blob.create_and_upload!(io: webp_upload, filename: "smilie.webp")
      blob.analyze
      thumbnail.file.attach(blob)
      thumbnail.save!
      expect(thumbnail.url).to match(PUBLIC_STORAGE_S3_BUCKET)
      expect(thumbnail.url).to_not eq(thumbnail.url(variant: :original))
    end

    it "returns original file instead of variant for gifs" do
      thumbnail = Thumbnail.new(product: @product)
      blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("test.gif"), filename: "test.gif")
      blob.analyze
      thumbnail.file.attach(blob)
      thumbnail.save!
      expect(thumbnail.url).to eq(thumbnail.file.url)
    end

    it "returns empty if no file attached" do
      thumbnail = Thumbnail.new(product: @product)
      expect(thumbnail.url).to eq(nil)
    end

    it "falls back to original file URL when MiniMagick::Error is raised" do
      thumbnail = Thumbnail.new(product: @product)
      blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("smilie.png"), filename: "smilie.png")
      blob.analyze
      thumbnail.file.attach(blob)
      thumbnail.save!

      allow(thumbnail).to receive(:thumbnail_variant).and_raise(MiniMagick::Error, "corrupt image")
      expect(thumbnail.url).to match(PUBLIC_STORAGE_S3_BUCKET)
    end

    it "falls back to original file URL when ActiveStorage::Error is raised" do
      thumbnail = Thumbnail.new(product: @product)
      blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("smilie.png"), filename: "smilie.png")
      blob.analyze
      thumbnail.file.attach(blob)
      thumbnail.save!

      allow(thumbnail).to receive(:thumbnail_variant).and_raise(ActiveStorage::Error, "processing failed")
      expect(thumbnail.url).to match(PUBLIC_STORAGE_S3_BUCKET)
    end

    it "falls back to original file URL when Errno::ENOENT is raised" do
      thumbnail = Thumbnail.new(product: @product)
      blob = ActiveStorage::Blob.create_and_upload!(io: fixture_file_upload("smilie.png"), filename: "smilie.png")
      blob.analyze
      thumbnail.file.attach(blob)
      thumbnail.save!

      allow(thumbnail).to receive(:thumbnail_variant).and_raise(Errno::ENOENT, "/tmp/image_processing.png")
      expect(thumbnail.url).to match(PUBLIC_STORAGE_S3_BUCKET)
    end
  end

  describe "#url=" do
    # The URL thumbnail fetch runs on the request thread like the cover fetch, so it carries the same
    # request-budget bound; a stub without those options no longer matches the real call.
    it "bounds the outbound fetch to the request budget" do
      response = Net::HTTPOK.new("1.1", "200", "OK")
      response["content-type"] = "image/png"
      allow(response).to receive(:body).and_return(File.binread(Rails.root.join("spec/support/fixtures/smilie.png")))
      allow(SsrfFilter).to receive(:get).and_return(response)
      thumbnail = Thumbnail.new(product: @product)

      thumbnail.url = "https://example.com/thumbnail.png"

      expect(SsrfFilter).to have_received(:get).with(
        "https://example.com/thumbnail.png",
        max_redirects: Thumbnail::FETCH_MAX_REDIRECTS,
        http_options: {
          open_timeout: Thumbnail::FETCH_OPEN_TIMEOUT_SECONDS,
          read_timeout: Thumbnail::FETCH_READ_TIMEOUT_SECONDS,
        }
      )
      expect(thumbnail.file).to be_attached
    end

    it "refuses a host whose DNS label is longer than the wire format allows, without fetching it" do
      allow(SsrfFilter).to receive(:get)
      thumbnail = Thumbnail.new(product: @product)

      expect { thumbnail.url = "https://#{"uc59f7" * 11}.example.com/thumbnail.png" }
        .to raise_error(URI::InvalidURIError, "URL host is not a valid DNS name")
      expect(SsrfFilter).not_to have_received(:get)
    end
  end
end
