# frozen_string_literal: true

require "spec_helper"

describe SignedUrlHelper do
  let(:pdf_path) { "attachments/23b2d41ac63a40b5afa1a99bf38a0982/original/nyt.pdf" }
  let(:pdf_uri) { URI.parse("#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/#{pdf_path}").to_s }
  let(:s3_object_double) { double(:s3_object) }
  let!(:file) { create(:product_file, url: pdf_uri.to_s) }

  before do
    s3_double = double(:s3_client)
    s3_res_double = double(:s3_resource)
    response_double = double(:response)
    bucket_double = double(:bucket)

    allow(Aws::S3::Client).to receive(:new).times.and_return(s3_double)
    allow(s3_double).to receive(:list_objects).times.and_return([response_double])
    allow(response_double).to receive_message_chain(:contents, :map).and_return([pdf_path])
    allow(Aws::S3::Resource).to receive(:new).times.and_return(s3_res_double)
    allow(s3_res_double).to receive(:bucket).times.and_return(bucket_double)
    allow(bucket_double).to receive(:object).times.and_return(s3_object_double)
    allow(s3_object_double).to receive(:public_url).times.and_return(pdf_uri)
  end

  context "when using minio" do
    it "returns a minio presigned url" do
      presigned_url = "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/#{pdf_path}?X-Amz-Signature=test"
      allow(s3_object_double).to receive(:content_length).and_return(1000)
      expect(s3_object_double).to receive(:presigned_url).with(
        :get,
        expires_in: 10.minutes.to_i,
        response_content_disposition: "attachment; filename=\"#{file.s3_filename}\""
      ).and_return(presigned_url)
      expect(signed_download_url_for_s3_key_and_filename(file.s3_key, file.s3_filename)).to eq(presigned_url)
    end
  end

  context "when not using minio" do
    before do
      stub_const("USING_MINIO", false)
      stub_const("CLOUDFRONT_DOWNLOAD_DISTRIBUTION_URL", "https://cloudfront.net")
      stub_const("FILE_DOWNLOAD_DISTRIBUTION_URL", "https://staging-files.gumroad.com")
    end

    it "returns the correct validation duration" do
      expect(signed_url_validity_time_for_file_size(10)).to eq SignedUrlHelper::SIGNED_S3_URL_VALID_FOR_MINIMUM
      expect(signed_url_validity_time_for_file_size(1_000_000_000)).to eq SignedUrlHelper::SIGNED_S3_URL_VALID_FOR_MAXIMUM
      expect(signed_url_validity_time_for_file_size(200_000_000)).to eq((200_000_000 / 1_024 / 50).seconds)
    end

    it "returns a CloudFront read url with the proper cache_group paramter if file size >= 8GB" do
      allow(s3_object_double).to receive(:content_length).and_return(8_000_000_000)

      expect(signed_download_url_for_s3_key_and_filename(file.s3_key, file.s3_filename, cache_group: "read"))
        .to match(/cloudfront\.net.*cache_group=read.*&verify=\d+-/)
    end

    describe "#signed_cloudfront_url" do
      it "appends an HMAC-SHA256 token over the path and expiry instead of a CloudFront key pair signature" do
        travel_to(Time.utc(2026, 1, 1)) do
          url = "https://d111111abcdef8.cloudfront.net/attachments/abc/original/My%20Video.mp4?response-content-disposition=attachment"

          expect(signed_cloudfront_url(url)).to eq("#{url}&verify=1767226200-DK8ZHIpB%2FfAmJO7gRnSrrZhYZi4u960%2BMuV%2B4QIqd6w%3D")
        end
      end

      it "starts the query string when the url has none" do
        travel_to(Time.utc(2026, 1, 1)) do
          expect(signed_cloudfront_url("https://d111111abcdef8.cloudfront.net/attachments/abc/original/clip.mp4", is_video: true))
            .to eq("https://d111111abcdef8.cloudfront.net/attachments/abc/original/clip.mp4?verify=1767268800-DMSLmei%2BMWH4g71YmwnjLw8nOWdfHkR0HHA5Nouu%2F4c%3D")
        end
      end
    end

    describe "#signed_cloudfront_url_for_s3_key" do
      it "escapes the key onto the CloudFront download distribution" do
        stub_const("CLOUDFRONT_DOWNLOAD_DISTRIBUTION_URL", "https://d111111abcdef8.cloudfront.net/")

        travel_to(Time.utc(2026, 1, 1)) do
          expect(signed_cloudfront_url_for_s3_key("attachments/abc/original/My Video (1).mp4", expires_in: 1.hour))
            .to start_with("https://d111111abcdef8.cloudfront.net/attachments/abc/original/My%20Video%20%281%29.mp4?verify=#{Time.utc(2026, 1, 1, 1).to_i}-")
        end
      end
    end

    it "returns a Cloudflare read url with the proper cache_group paramter if file size < 8GB" do
      allow(s3_object_double).to receive(:content_length).and_return(1_000_000_000)

      expect(signed_download_url_for_s3_key_and_filename(file.s3_key, file.s3_filename, cache_group: "read"))
        .to match(/staging-files\.gumroad\.com.*cache_group=read.*verify=/)
    end

    it "contains the cache_key parameter in the query string for files with specific extensions" do
      allow(s3_object_double).to receive(:content_length).and_return(1_000_000_000)

      expect(signed_download_url_for_s3_key_and_filename(file.s3_key, file.s3_filename))
        .to_not include("cache_key=caIWHGT4Qhqo6KoxDMNXwQ")

      %w(jpg jpeg png epub brushset scrivtemplate zip).each do |extension|
        file_path = "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/23b2d41ac63a40b5afa1a99bf38a0982/original/nyt.#{extension}"
        file = create(:product_file, url: URI.parse(file_path).to_s)

        expect(signed_download_url_for_s3_key_and_filename(file.s3_key, file.s3_filename))
            .to match(/staging-files\.gumroad\.com.*cache_key=caIWHGT4Qhqo6KoxDMNXwQ.*/)
      end
    end

    it "names the download only when the name has an extension its key lacks" do
      allow(s3_object_double).to receive(:content_length).and_return(1_000)
      disposition = ->(url) { CGI.parse(URI(url).query)["response-content-disposition"] }

      expect(disposition.(signed_download_url_for_s3_key_and_filename(file.s3_key, file.s3_filename))).to eq(["attachment"])
      expect(disposition.(signed_download_url_for_s3_key_and_filename("attachments/#{SecureRandom.hex}/original/Book", "Book.pdf")))
        .to eq([%(attachment; filename="Book.pdf"; filename*=UTF-8''Book.pdf)])
    end

    it "raises a descriptive exception if the S3 object doesn't exist" do
      RSpec::Mocks.space.proxy_for(Aws::S3::Client).reset
      RSpec::Mocks.space.proxy_for(Aws::S3::Resource).reset

      expect do
        signed_download_url_for_s3_key_and_filename("attachments/missing.txt", "filename")
      end.to raise_error(Aws::S3::Errors::NotFound, /Key = attachments\/missing.txt/)
    end

    it "falls back to the Unicode normalization form under which the S3 object actually exists" do
      # The DB-derived key uses the precomposed (NFC) "ú", but the object was uploaded under
      # the decomposed (NFD) form — the mismatch macOS uploaders produce in production.
      # Real S3 compares keys byte-for-byte; the local test S3 normalizes Unicode keys and
      # would find the object under either form, so we stub the boundary to reproduce
      # production behavior.
      nfc_key = "attachments/#{SecureRandom.hex}/original/m\u00FAsica.pdf"
      nfd_key = nfc_key.unicode_normalize(:nfd)

      RSpec::Mocks.space.proxy_for(Aws::S3::Resource).reset
      missing_object = double(:s3_object)
      allow(missing_object).to receive(:content_length).and_raise(Aws::S3::Errors::NotFound.new(nil, "missing"))
      # The real SDK percent-encodes the key in public_url; mirror that in the stub.
      encoded_nfd_key = nfd_key.split("/").map { CGI.escape(_1) }.join("/")
      existing_object = double(
        :s3_object,
        exists?: true,
        content_length: 1_000,
        public_url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/#{encoded_nfd_key}"
      )
      bucket = double(:bucket)
      allow(bucket).to receive(:object).with(nfc_key).and_return(missing_object)
      allow(bucket).to receive(:object).with(nfd_key).and_return(existing_object)
      allow(Aws::S3::Resource).to receive(:new).and_return(double(:resource, bucket: bucket))

      url = signed_download_url_for_s3_key_and_filename(nfc_key, "m\u00FAsica.pdf")
      # The URL must point at the object that exists (NFD: "u" + combining acute accent,
      # percent-encoded as u%CC%81), not at the missing precomposed form (NFC "ú" = %C3%BA).
      expect(url).to include("u%CC%81")
      expect(url).not_to include("%C3%BA")
    end

    it "still raises when no Unicode normalization variant of the key exists" do
      RSpec::Mocks.space.proxy_for(Aws::S3::Client).reset
      RSpec::Mocks.space.proxy_for(Aws::S3::Resource).reset

      nfc_key = "attachments/#{SecureRandom.hex}/original/m\u00FAsica.pdf"
      nfd_key = nfc_key.unicode_normalize(:nfd)

      missing_object = double(:s3_object)
      allow(missing_object).to receive(:content_length).and_raise(Aws::S3::Errors::NotFound.new(nil, "missing"))
      absent_variant = double(:s3_object, exists?: false)
      bucket = double(:bucket)
      allow(bucket).to receive(:object).with(nfc_key).and_return(missing_object)
      allow(bucket).to receive(:object).with(nfd_key).and_return(absent_variant)
      allow(Aws::S3::Resource).to receive(:new).and_return(double(:resource, bucket: bucket))

      expect do
        signed_download_url_for_s3_key_and_filename(nfc_key, "m\u00FAsica.pdf")
      end.to raise_error(Aws::S3::Errors::NotFound, /Key = /)
    end

    describe "#file_needs_cache_key?" do
      context "when cache key is needed" do
        it "returns true" do
          expect(file_needs_cache_key?("file.jpg")).to be_truthy
        end
      end

      context "when cache key is not needed" do
        it "returns false" do
          expect(file_needs_cache_key?("file.mp3")).to be_falsey
        end
      end
    end

    describe "#cf_worker_cache_extensions_and_keys" do
      it "returns a hash with extensions and cache keys" do
        expect(cf_worker_cache_extensions_and_keys).to be_a(Hash)
        expect(cf_worker_cache_extensions_and_keys[".jpg"]).to eq "caIWHGT4Qhqo6KoxDMNXwQ"
      end
    end

    describe "#cf_cache_key" do
      context "when cache key is configured for the extension" do
        it "returns the cache key" do
          expect(cf_cache_key("filename.zip")).to eq "caIWHGT4Qhqo6KoxDMNXwQ"
        end
      end

      context "when cache key is not configured for the extension" do
        it "returns nil" do
          expect(cf_cache_key("filename.mp3")).to be_nil
        end
      end

      describe "set keys from Redis" do
        before do
          Rails.cache.clear
        end

        it "Overrides cache key with the key from Redis" do
          expect(cf_worker_cache_extensions_and_keys[".jpg"]).to eq "caIWHGT4Qhqo6KoxDMNXwQ"

          $redis.hset(RedisKey.cf_cache_invalidated_extensions_and_cache_keys, ".jpg", Digest::SHA1.hexdigest("2020-10-09"))
          Rails.cache.delete("set_cf_worker_cache_keys_from_redis")

          expect(cf_worker_cache_extensions_and_keys[".jpg"]).to eq Digest::SHA1.hexdigest("2020-10-09")
        end

        it "uses Rails.cache to read the value from Redis only once as long as the Rails cache is present" do
          expect(cf_worker_cache_extensions_and_keys[".mp3"]).to be_nil

          $redis.hset(RedisKey.cf_cache_invalidated_extensions_and_cache_keys, ".mp4", Digest::SHA1.hexdigest("2020-10-09"))

          expect(cf_worker_cache_extensions_and_keys[".mp3"]).to be_nil
        end
      end
    end
  end
end
