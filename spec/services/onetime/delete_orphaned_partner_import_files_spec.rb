# frozen_string_literal: true

require "spec_helper"

describe Onetime::DeleteOrphanedPartnerImportFiles do
  let(:bucket) { Aws::S3::Resource.new.bucket(S3_BUCKET) }
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }
  # Objects uploaded now are a day older than MIN_AGE by this time, and inside a window that ends after it.
  let(:after_min_age) { described_class::MIN_AGE.from_now + 1.day }
  # Two parts, the fewest an upload the script deletes can have.
  let(:import_size) { described_class::IMPORT_PART_SIZE + 1 }

  # S3 takes no part under 5 MiB.
  before { stub_const("#{described_class}::IMPORT_PART_SIZE", 5.megabytes) }

  def create_import(user, claimed_at: 1.hour.ago, completed_at: 1.hour.from_now)
    PartnerMigration.create!(
      oauth_application: create(:oauth_application), external_user_id: "ext-#{SecureRandom.hex}", code_digest: SecureRandom.hex,
      products: [], expires_at: 1.day.from_now, status: completed_at ? PartnerMigration::STATUS_COMPLETED : PartnerMigration::STATUS_CLAIMED,
      user:, claimed_at:, completed_at:
    )
  end

  # Uploads the way PartnerMigration::RemoteFileTransfer does, in parts.
  def upload(user = seller, filename: "pack.zip", guid: SecureRandom.hex, size: import_size, part_size: described_class::IMPORT_PART_SIZE)
    "attachments/#{user.external_id}/#{guid}/original/#{filename}".tap do |key|
      bucket.object(key).upload_stream(part_size:) { _1.write("0" * size) }
    end
  end

  def url(key) = "#{S3_BASE_URL}#{key}"

  def deleted_keys(keys) = keys.reject { bucket.object(_1).exists? }

  # Every key given counts as reviewed, so only the script's own checks decide what is deleted.
  def delete_run(keys, now: after_min_age, **options)
    review = { listed_at: now - described_class::REVIEW_DELAY, sellers: [{ keys: }] }
    described_class.process(dry_run: false, review:, now:, **options)
  end

  it "reports the files an import left behind without deleting them in a dry run" do
    create_import(seller)
    orphan = upload

    result = described_class.process(now: after_min_age)

    expect(result).to include(files: 1, bytes: import_size, skipped_user_ids: [], failed_user_ids: [])
    expect(result[:sellers]).to eq([{ user_id: seller.id, keys: [orphan], bytes: import_size }])
    expect(deleted_keys([orphan])).to be_empty
  end

  it "deletes only the import uploads no record points to" do
    create_import(seller)
    orphan = upload
    referenced = []
    referenced << upload.tap { create(:product_file, link: product, url: url(_1)) }
    referenced << upload.tap { create(:product_file, link: product, url: url(_1), deleted_at: 1.minute.ago) }
    referenced << upload.tap { create(:product_file, link: create(:product), url: url(_1)) }
    referenced << upload.tap { create(:product_file, link: product, url: url(_1)).update_column(:url, "https://cdn.example.com/#{_1}") }
    encoded_guid = SecureRandom.hex
    referenced << upload(filename: "pack%20(1).zip", guid: encoded_guid)
    create(:product_file, link: product, url: url("attachments/#{seller.external_id}/#{encoded_guid}/original/pack (1).zip"))
    referenced << upload(filename: "pack.srt").tap { create(:subtitle_file, product_file: create(:product_file, link: product), url: url(_1)) }
    referenced << upload(filename: "cdn.srt").tap { create(:subtitle_file, product_file: create(:product_file, link: product), url: url(_1)).update_column(:url, "https://cdn.example.com/#{_1}") }
    referenced << upload(filename: "collab.srt").tap { create(:subtitle_file, product_file: create(:product_file, link: create(:product)), url: url(_1)) }
    referenced << upload(filename: "review.mov").tap { create(:video_file, user: seller, url: url(_1)) }
    elsewhere = "attachments/#{seller.external_id}/#{SecureRandom.hex}/original"
    referenced << upload(filename: "movie.mp4").tap { create(:transcoded_video, original_video_key: _1, transcoded_video_key: "#{elsewhere}/movie/hls/index.m3u8") }
    referenced << upload(filename: "clip.mp4").tap { create(:transcoded_video, original_video_key: "#{elsewhere}/clip.mp4", transcoded_video_key: "#{_1.delete_suffix(".mp4")}/hls/index.m3u8") }
    referenced << upload(filename: "game.zip").tap { create(:product_build, product: create(:product), source_url: url(_1)) }
    referenced << upload(filename: "notes.pdf").tap { create(:installment, link: product, url: url(_1)) }
    referenced << upload(filename: "preview.mp4").tap { product.update_column(:preview_url, url(_1)) }
    hls_segment = upload(filename: "movie/hls/index.m3u8")
    # Uploaded the way the product editor and the API do, in bigger parts; and the way MCP does, in one request.
    editor_upload = upload(filename: "notes.zip", part_size: 2 * described_class::IMPORT_PART_SIZE)
    mcp_upload = "attachments/#{seller.external_id}/#{SecureRandom.hex}/original/notes.pdf"
    bucket.object(mcp_upload).put(body: "0" * import_size)
    # One part, which any of them could have made.
    one_part_upload = upload(filename: "small.zip", size: described_class::IMPORT_PART_SIZE)
    deny_s3_deletes_except_by_s3_deleter
    kept = [*referenced, hls_segment, editor_upload, mcp_upload, one_part_upload]

    result = delete_run([orphan, *kept])

    expect(result[:sellers]).to eq([{ user_id: seller.id, keys: [orphan], bytes: import_size }])
    expect(deleted_keys([orphan, *kept])).to eq([orphan])
  end

  it "skips a seller whose import is still running" do
    create_import(seller)
    create_import(seller, completed_at: nil)
    orphan = upload

    result = delete_run([orphan])

    expect(result).to include(sellers: [], skipped_user_ids: [seller.id])
    expect(deleted_keys([orphan])).to be_empty
  end

  it "keeps the files uploaded outside the seller's import runs" do
    create_import(seller, claimed_at: 3.hours.ago, completed_at: 2.hours.ago)
    create_import(seller, claimed_at: 1.hour.from_now, completed_at: 2.hours.from_now)
    upload_between_runs = upload

    expect(delete_run([upload_between_runs])[:sellers]).to be_empty
    expect(deleted_keys([upload_between_runs])).to be_empty
  end

  it "keeps the files uploaded within MIN_AGE" do
    create_import(seller)
    recent_upload = upload

    expect(delete_run([recent_upload], now: described_class::MIN_AGE.from_now - 1.minute)[:sellers]).to be_empty
    expect(deleted_keys([recent_upload])).to be_empty
  end

  it "processes only the given sellers" do
    create_import(seller)
    orphan = upload

    expect(delete_run([orphan], user_ids: [create(:user).id])[:sellers]).to be_empty
    expect(deleted_keys([orphan])).to be_empty
  end

  it "reports a seller whose files cannot be deleted and goes on with the next" do
    other_seller = create(:user)
    [seller, other_seller].each { create_import(_1) }
    orphan = upload
    other_orphan = upload(other_seller)
    allow(S3Deleter).to receive(:delete!).and_call_original
    allow(S3Deleter).to receive(:delete!).with([orphan]).and_raise(S3Deleter::Error, "S3 could not delete 1 of 1 objects")

    result = delete_run([orphan, other_orphan])

    expect(result).to include(failed_user_ids: [seller.id], files: 1)
    expect(deleted_keys([orphan, other_orphan])).to eq([other_orphan])
  end

  it "refuses a real run without an earlier dry run" do
    expect { described_class.process(dry_run: false) }.to raise_error(ArgumentError, /earlier dry run/)
  end

  it "waits for signed video links to expire before a real run" do
    review = { listed_at: Time.current, sellers: [] }
    before_expiry = review[:listed_at] + SignedUrlHelper::SIGNED_VIDEO_URL_VALID_FOR - 1.minute

    expect { described_class.process(dry_run: false, review:, now: before_expiry, user_ids: []) }.to raise_error(ArgumentError, /dry run at least/)
  end

  it "deletes what a dry run listed only once REVIEW_DELAY has passed" do
    create_import(seller)
    orphan = upload
    review = described_class.process(now: after_min_age)

    expect do
      described_class.process(dry_run: false, review:, now: review[:listed_at] + described_class::REVIEW_DELAY - 1.minute)
    end.to raise_error(ArgumentError, /dry run at least/)
    expect(deleted_keys([orphan])).to be_empty

    described_class.process(dry_run: false, review:, now: review[:listed_at] + described_class::REVIEW_DELAY)
    expect(deleted_keys([orphan])).to eq([orphan])
  end

  it "dates a dry run from when it ended, as it judges each seller in turn" do
    create_import(seller)
    upload
    allow_any_instance_of(described_class).to receive(:referenced_guids).and_wrap_original do |original, *args|
      travel(1.hour)
      original.call(*args)
    end

    result = described_class.process(now: after_min_age)
    travel_back

    expect(result[:sellers].size).to eq(1)
    expect(result[:listed_at] - after_min_age).to be_within(1.second).of(1.hour)
  end

  it "deletes only the files the earlier dry run listed" do
    create_import(seller)
    listed = upload
    found_since = upload

    result = delete_run([listed])

    expect(result[:sellers]).to eq([{ user_id: seller.id, keys: [listed], bytes: import_size }])
    expect(deleted_keys([listed, found_since])).to eq([listed])
  end
end
