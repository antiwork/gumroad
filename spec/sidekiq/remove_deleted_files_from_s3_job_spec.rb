# frozen_string_literal: true

require "spec_helper"

describe RemoveDeletedFilesFromS3Job do
  before do
    allow_any_instance_of(described_class).to receive(:delete_s3_objects!)
  end

  def run_daily_job
    described_class.new.perform
    described_class.drain
  end

  it "enqueues one job per model" do
    freeze_time
    described_class.new.perform

    expect(described_class.jobs.map { _1["args"] }).to eq(described_class::MODEL_NAMES.map { [described_class::MAX_DELETION_AGE_IN_DAYS, _1, Time.current.iso8601(6)] })
  end

  it "removes recently deleted files from S3" do
    product_file = create(:product_file, deleted_at: 26.hours.ago)
    product_file_archive = create(:product_files_archive, deleted_at: 26.hours.ago)
    subtitle_file = create(:subtitle_file, deleted_at: 26.hours.ago)

    run_daily_job
    expect(product_file.reload.deleted_from_cdn_at).to be_present
    expect(product_file_archive.reload.deleted_from_cdn_at).to be_present
    expect(subtitle_file.reload.deleted_from_cdn_at).to be_present
  end

  it "retries a ZIP when S3 returned an error for its key" do
    job = described_class.new
    allow(job).to receive(:delete_s3_objects!).and_call_original
    archive = create(:product_files_archive, deleted_at: 26.hours.ago)
    client = Aws::S3::Client.new(stub_responses: true)
    allow(job).to receive(:s3).and_return(Aws::S3::Resource.new(client:))
    client.stub_responses(:delete_objects, [
                            { errors: [{ key: archive.s3_key, code: "AccessDenied" }] },
                            {},
                          ])
    allow(ErrorNotifier).to receive(:notify)

    job.perform(described_class::MAX_DELETION_AGE_IN_DAYS, "ProductFilesArchive")

    expect(archive.reload.deleted_from_cdn_at).to be_nil
    expect(ErrorNotifier).to have_received(:notify).with(an_object_having_attributes(message: include("AccessDenied")))

    job.perform(described_class::MAX_DELETION_AGE_IN_DAYS, "ProductFilesArchive")

    expect(archive.reload.deleted_from_cdn_at).to be_present
    expect(client.api_requests.map { _1[:params].dig(:delete, :objects) }).to eq([[{ key: archive.s3_key }]] * 2)
  end

  it "removes files deleted earlier in the window that a previous run didn't reach" do
    product_file = create(:product_file, deleted_at: 10.days.ago)

    run_daily_job
    expect(product_file.reload.deleted_from_cdn_at).to be_present
  end

  it "hands the rest of a model's files to a new job after ROWS_PER_JOB rows" do
    freeze_time
    stub_const("#{described_class}::ROWS_PER_JOB", 2)
    archives = create_list(:product_files_archive, 3, deleted_at: 26.hours.ago)

    described_class.new.perform(described_class::MAX_DELETION_AGE_IN_DAYS, "ProductFilesArchive")

    expect(archives.map { _1.reload.deleted_from_cdn_at.present? }).to eq([true, true, false])
    next_start = [archives.last.reload.deleted_at.iso8601(6), archives.last.id]
    expect(described_class.jobs.map { _1["args"] }).to eq([[described_class::MAX_DELETION_AGE_IN_DAYS, "ProductFilesArchive", Time.current.iso8601(6), next_start]])

    described_class.drain
    expect(archives.last.reload.deleted_from_cdn_at).to be_present
  end

  it "keeps both ends of the window when a follow-up job starts late" do
    stub_const("#{described_class}::ROWS_PER_JOB", 1)
    archives = create_list(:product_files_archive, 2, deleted_at: 14.days.ago + 1.minute)
    recent = create(:product_files_archive, deleted_at: 24.hours.ago + 1.minute)

    described_class.new.perform(14, "ProductFilesArchive")
    travel 2.minutes do
      described_class.drain
    end

    expect(archives.map { _1.reload.deleted_from_cdn_at }).to all(be_present)
    expect(recent.reload.deleted_from_cdn_at).to be_nil
  end

  it "keeps the daily window when the first job for a model starts late" do
    archive = create(:product_files_archive, deleted_at: 14.days.ago + 1.minute)

    described_class.new.perform
    travel 2.minutes do
      described_class.drain
    end

    expect(archive.reload.deleted_from_cdn_at).to be_present
  end

  it "moves past files it skips when handing the rest to a new job" do
    stub_const("#{described_class}::ROWS_PER_JOB", 1)
    shared_file = create(:product_file, deleted_at: 26.hours.ago)
    create(:product_file, url: shared_file.url)
    lone_file = create(:product_file, deleted_at: 26.hours.ago)

    described_class.new.perform(described_class::MAX_DELETION_AGE_IN_DAYS, "ProductFile")
    expect(described_class.jobs.map { _1["args"].last }).to eq([[lone_file.reload.deleted_at.iso8601(6), lone_file.id]])

    described_class.drain
    expect(shared_file.reload.deleted_from_cdn_at).to be_nil
    expect(lone_file.reload.deleted_from_cdn_at).to be_present
  end

  it "refuses a model it doesn't know" do
    expect { described_class.new.perform(described_class::MAX_DELETION_AGE_IN_DAYS, "User") }.to raise_error(ArgumentError)
  end

  it "does not remove older deleted files from S3" do
    product_file = create(:product_file, deleted_at: 1.year.ago)
    product_file_archive = create(:product_files_archive, deleted_at: 1.year.ago)
    subtitle_file = create(:subtitle_file, deleted_at: 1.year.ago)

    run_daily_job
    expect(product_file.reload.deleted_from_cdn_at).to be_nil
    expect(product_file_archive.reload.deleted_from_cdn_at).to be_nil
    expect(subtitle_file.reload.deleted_from_cdn_at).to be_nil
  end

  it "does not attempt to delete files already marked as removed from S3" do
    create(:product_file, deleted_at: 26.hours.ago, deleted_from_cdn_at: 26.hours.ago)
    create(:product_files_archive, deleted_at: 26.hours.ago, deleted_from_cdn_at: 26.hours.ago)
    create(:subtitle_file, deleted_at: 26.hours.ago, deleted_from_cdn_at: 26.hours.ago)

    expect_any_instance_of(described_class).not_to receive(:delete_s3_objects!)
    run_daily_job
  end

  it "does not remove files with existing alive duplicate files from S3" do
    product_file_1 = create(:product_file, deleted_at: 26.hours.ago)
    product_file_2 = create(:product_file, url: product_file_1.url)
    subtitle_file_1 = create(:subtitle_file, deleted_at: 26.hours.ago)
    subtitle_file_2 = create(:subtitle_file, url: subtitle_file_1.url)
    # product file archives can't have duplicate urls

    run_daily_job
    expect(product_file_1.reload.deleted_from_cdn_at).to be_nil
    expect(product_file_2.reload.deleted_from_cdn_at).to be_nil
    expect(subtitle_file_1.reload.deleted_from_cdn_at).to be_nil
    expect(subtitle_file_2.reload.deleted_from_cdn_at).to be_nil
  end

  it "removes the HLS renditions of a recently deleted transcoded video" do
    product_file = create(:streamable_video, is_transcoded_for_hls: true)
    transcoded_video = create(:transcoded_video, streamable: product_file, original_video_key: product_file.s3_key)
    hls_dir = transcoded_video.transcoded_video_key.delete_suffix("index.m3u8")
    product_file.mark_deleted
    allow_any_instance_of(described_class).to receive(:gather_transcoded_video_keys).and_return(["#{hls_dir}index.m3u8", "#{hls_dir}index_480p.m3u8"])
    deleted_keys = []
    allow_any_instance_of(described_class).to receive(:delete_s3_objects!) { |_, keys| deleted_keys.concat(keys) }

    travel 26.hours do
      run_daily_job
    end

    expect(deleted_keys).to include("#{hls_dir}index.m3u8", "#{hls_dir}index_480p.m3u8")
    expect(transcoded_video.reload.deleted_from_cdn_at).to be_present
  end

  it "keeps HLS renditions that another file's alive transcoded video still uses" do
    product_file = create(:streamable_video, is_transcoded_for_hls: true)
    transcoded_video = create(:transcoded_video, streamable: product_file, original_video_key: product_file.s3_key)
    create(:transcoded_video, original_video_key: transcoded_video.original_video_key, transcoded_video_key: transcoded_video.transcoded_video_key)
    hls_dir = transcoded_video.transcoded_video_key.delete_suffix("index.m3u8")
    product_file.mark_deleted
    deleted_keys = []
    allow_any_instance_of(described_class).to receive(:delete_s3_objects!) { |_, keys| deleted_keys.concat(keys) }

    expect(transcoded_video.reload).to be_deleted

    travel 26.hours do
      run_daily_job
    end

    expect(deleted_keys).not_to include("#{hls_dir}index.m3u8")
    expect(transcoded_video.reload.deleted_from_cdn_at).to be_nil
  end

  it "keeps the HLS files of an alive stream when a deleted row for the same folder stored only the folder" do
    product_file = create(:streamable_video, is_transcoded_for_hls: true)
    stream = create(:transcoded_video, streamable: product_file, original_video_key: product_file.s3_key, is_hls: true)
    hls_folder = stream.transcoded_video_key.delete_suffix("index.m3u8")
    unfinished = create(:transcoded_video, streamable: product_file, original_video_key: stream.original_video_key, transcoded_video_key: hls_folder, state: "error")
    unfinished.mark_deleted!
    allow_any_instance_of(described_class).to receive(:gather_transcoded_video_keys).and_return(["#{hls_folder}index.m3u8", "#{hls_folder}index_480p.m3u8"])
    deleted_keys = []
    allow_any_instance_of(described_class).to receive(:delete_s3_objects!) { |_, keys| deleted_keys.concat(keys) }

    travel 26.hours do
      run_daily_job
    end

    expect(deleted_keys).to be_empty
    expect(unfinished.reload.deleted_from_cdn_at).to be_nil
    expect(product_file.reload.is_transcoded_for_hls?).to be(true)
  end

  it "deletes a file whose key holds a byte XML forbids one object at a time" do
    product_file = create(:product_file, deleted_at: 26.hours.ago)
    bad_key = "specs/\u0010bad.pdf"
    allow_any_instance_of(ProductFile).to receive(:s3_key).and_return(bad_key)
    job = described_class.new
    allow(job).to receive(:delete_s3_objects!).and_call_original
    client = Aws::S3::Client.new(stub_responses: true)
    allow(job).to receive(:s3).and_return(Aws::S3::Resource.new(client:))

    job.perform(described_class::MAX_DELETION_AGE_IN_DAYS, "ProductFile")

    expect(product_file.reload.deleted_from_cdn_at).to be_present
    expect(client.api_requests.map { _1[:operation_name] }).to eq([:delete_object])
    expect(client.api_requests.first[:params]).to include(bucket: S3_BUCKET, key: bad_key)
  end

  it "removes the HLS files of a deleted video whose folder name holds a byte XML forbids" do
    product_file = create(:streamable_video, is_transcoded_for_hls: true)
    hls_dir = "/attachments/#{SecureRandom.hex}/\u0010A practical example/hls/"
    transcoded_video = create(:transcoded_video, streamable: product_file, original_video_key: product_file.s3_key, transcoded_video_key: "#{hls_dir}index.m3u8")
    product_file.mark_deleted
    job = described_class.new
    allow(job).to receive(:delete_s3_objects!).and_call_original
    client = Aws::S3::Client.new(stub_responses: true)
    allow(job).to receive(:s3).and_return(Aws::S3::Resource.new(client:))
    # S3 answers a url-encoded listing: the XML-invalid byte arrives as %10.
    encoded_hls_dir = hls_dir.gsub("\u0010", "%10")
    client.stub_responses(:list_objects, {
                            is_truncated: false,
                            contents: [
                              { key: "#{encoded_hls_dir}index.m3u8", etag: "e", size: 1 },
                              { key: "#{encoded_hls_dir}index_480p.m3u8", etag: "e", size: 1 },
                            ],
                          })

    travel 26.hours do
      job.perform(described_class::MAX_DELETION_AGE_IN_DAYS, "TranscodedVideo")
    end

    expect(transcoded_video.reload.deleted_from_cdn_at).to be_present
    expect(client.api_requests.map { _1[:operation_name] }).to eq([:list_objects, :delete_object, :delete_object])
    expect(client.api_requests.first[:params]).to include(bucket: S3_BUCKET, prefix: hls_dir, encoding_type: "url")
    expect(client.api_requests.drop(1).map { _1[:params][:key] }).to contain_exactly("#{hls_dir}index.m3u8", "#{hls_dir}index_480p.m3u8")
  end

  it "notifies error tracker and continues when there's an error removing a file" do
    instance = described_class.new
    product_file_1 = create(:product_file, deleted_at: 26.hours.ago)
    product_file_2 = create(:product_file, deleted_at: 26.hours.ago)

    allow(instance).to receive(:remove_record_files).and_call_original
    allow(instance).to receive(:remove_record_files).with(satisfy { _1.id == product_file_1.id }).and_raise(RuntimeError.new)
    expect(ErrorNotifier).to receive(:notify).with(an_instance_of(RuntimeError))

    instance.perform(described_class::MAX_DELETION_AGE_IN_DAYS, "ProductFile")
    expect(product_file_1.deleted_from_cdn_at).to be_nil
    expect(product_file_2.reload.deleted_from_cdn_at).to be_present
  end
end
