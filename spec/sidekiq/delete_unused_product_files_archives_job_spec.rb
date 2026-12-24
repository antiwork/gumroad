# frozen_string_literal: true

require "spec_helper"

describe DeleteUnusedProductFilesArchivesJob do
  let(:product) { create(:product) }

  before do
    Feature.activate(described_class::FEATURE_FLAG)
    $redis.set(described_class::TRACKING_STARTED_AT_KEY, 31.days.ago.to_i)
    $redis.set(described_class::POST_TRACKING_STARTED_AT_KEY, 31.days.ago.to_i)
  end

  def folder_archive(updated_at:, last_downloaded_at: nil, state: "ready", files: [])
    archive = product.product_files_archives.new(folder_id: SecureRandom.uuid, product_files_archive_state: state)
    archive.product_files = files
    archive.save!
    archive.update_columns(updated_at:, last_downloaded_at:)
    archive
  end

  it "deletes folder archives nobody has downloaded within 30 days" do
    never_downloaded = folder_archive(updated_at: 40.days.ago)
    downloaded_long_ago = folder_archive(updated_at: 90.days.ago, last_downloaded_at: 31.days.ago)
    failed = folder_archive(updated_at: 40.days.ago, state: "failed")

    described_class.new.perform

    expect([never_downloaded, downloaded_long_ago, failed].map { _1.reload.deleted? }).to eq([true, true, true])
  end

  it "keeps folder archives downloaded or built within 30 days" do
    downloaded_recently = folder_archive(updated_at: 90.days.ago, last_downloaded_at: 2.days.ago)
    built_recently = folder_archive(updated_at: 2.days.ago)

    described_class.new.perform

    expect(downloaded_recently.reload).to be_alive
    expect(built_recently.reload).to be_alive
  end

  it "observes downloads for a full interval before expiring archives with no timestamp" do
    $redis.del(described_class::TRACKING_STARTED_AT_KEY)
    unused = folder_archive(updated_at: 90.days.ago)
    downloaded_during_rollout = folder_archive(updated_at: 90.days.ago)

    described_class.new.perform(true)
    described_class.new.perform
    expect(unused.reload).to be_alive

    travel 29.days do
      downloaded_during_rollout.record_download!
      described_class.new.perform
      expect(unused.reload).to be_alive
    end

    travel 30.days do
      described_class.new.perform
      expect(unused.reload).to be_deleted
      expect(downloaded_during_rollout.reload).to be_alive
    end
  end

  def bundle_archive(updated_at:, last_downloaded_at: nil, state: "ready")
    archive = create(:product, :bundle).product_files_archives.create!(product_files_archive_state: state)
    archive.update_columns(updated_at:, last_downloaded_at:)
    archive
  end

  it "deletes unused bundle archives and keeps those downloaded or built within 30 days" do
    unused = bundle_archive(updated_at: 40.days.ago)
    downloaded_recently = bundle_archive(updated_at: 90.days.ago, last_downloaded_at: 2.days.ago)
    built_recently = bundle_archive(updated_at: 2.days.ago)

    described_class.new.perform

    expect(unused.reload).to be_deleted
    expect(downloaded_recently.reload).to be_alive
    expect(built_recently.reload).to be_alive
  end

  it "keeps bundle archives until their downloads have been observed for a full interval" do
    $redis.set(described_class::POST_TRACKING_STARTED_AT_KEY, 29.days.ago.to_i)
    archive = bundle_archive(updated_at: 90.days.ago)

    described_class.new.perform
    expect(archive.reload).to be_alive

    travel 1.day do
      described_class.new.perform
      expect(archive.reload).to be_deleted
    end
  end

  it "deletes old failed and too_large bundle rows, which count against the bundle's next build" do
    archives = %w[failed too_large].map { |state| bundle_archive(updated_at: 40.days.ago, state:) }

    described_class.new.perform

    expect(archives.map { _1.reload.deleted? }).to eq([true, true])
  end

  it "deletes bundle archives before older folder ones when the cap is reached" do
    stub_const("#{described_class}::MAX_DELETIONS_PER_RUN", 1)
    folder = folder_archive(updated_at: 90.days.ago)
    bundle = bundle_archive(updated_at: 40.days.ago)

    described_class.new.perform
    expect(bundle.reload).to be_deleted
    expect(folder.reload).to be_alive

    described_class.new.perform
    expect(folder.reload).to be_deleted
  end

  it "keeps a bundle archive downloaded between the read and the delete" do
    archive = bundle_archive(updated_at: 40.days.ago)
    allow_any_instance_of(ActiveRecord::Relation).to receive(:pluck).and_wrap_original do |original, *args|
      original.call(*args).tap { archive.record_download! }
    end

    described_class.new.perform

    expect(archive.reload).to be_alive
  end

  it "deletes unused post archives and keeps product ones" do
    post = create(:installment)
    unused_post_archive = post.product_files_archives.create!(product_files_archive_state: "ready")
    downloaded_post_archive = post.product_files_archives.create!(product_files_archive_state: "ready")
    entity_archive = product.product_files_archives.create!(product_files_archive_state: "ready")
    [unused_post_archive, downloaded_post_archive, entity_archive].each { _1.update_columns(updated_at: 90.days.ago) }
    downloaded_post_archive.update_columns(last_downloaded_at: 2.days.ago)

    described_class.new.perform

    expect(unused_post_archive.reload).to be_deleted
    expect(downloaded_post_archive.reload).to be_alive
    expect(entity_archive.reload).to be_alive
  end

  it "keeps post archives until post downloads have been observed for a full interval" do
    $redis.del(described_class::POST_TRACKING_STARTED_AT_KEY)
    post_archive = create(:installment).product_files_archives.create!(product_files_archive_state: "ready")
    post_archive.update_columns(updated_at: 90.days.ago)
    folder = folder_archive(updated_at: 90.days.ago)

    described_class.new.perform
    expect(post_archive.reload).to be_alive
    expect(folder.reload).to be_deleted

    travel 30.days do
      described_class.new.perform
      expect(post_archive.reload).to be_deleted
    end
  end

  it "stops at the per-run cap and picks up the rest on the next run" do
    stub_const("#{described_class}::MAX_DELETIONS_PER_RUN", 2)
    stub_const("#{described_class}::BATCH_SIZE", 1)
    archives = 3.times.map { folder_archive(updated_at: 40.days.ago) }

    described_class.new.perform
    expect(archives.count { _1.reload.deleted? }).to eq(2)

    described_class.new.perform
    expect(archives.count { _1.reload.deleted? }).to eq(3)
  end

  it "keeps an archive downloaded between the read and the delete" do
    archive = folder_archive(updated_at: 40.days.ago)
    allow_any_instance_of(ActiveRecord::Relation).to receive(:pluck).and_wrap_original do |original, *args|
      original.call(*args).tap { archive.record_download! }
    end

    described_class.new.perform

    expect(archive.reload).to be_alive
  end

  it "deletes a ready ZIP that a rebuild would not make again" do
    over_limit = folder_archive(updated_at: 40.days.ago, files: create_list(:product_file, 2, link: product, size: 300.megabytes))
    files = create_list(:product_file, 2, link: product, size: 1.megabyte)
    files.first.update_columns(deleted_from_cdn_at: 1.day.ago)
    missing_source = folder_archive(updated_at: 40.days.ago, files:)

    described_class.new.perform

    expect(over_limit.reload).to be_deleted
    expect(missing_source.reload).to be_deleted
  end

  it "deletes a too_large row, which holds no ZIP and blocks the next build" do
    too_large = folder_archive(updated_at: 40.days.ago, state: "too_large")

    described_class.new.perform

    expect(too_large.reload).to be_deleted
  end

  # failed_rebuild_due? counts a folder's failed rows by updated_at, deleted ones included.
  it "leaves updated_at alone on the rows it deletes" do
    failed = folder_archive(updated_at: 40.days.ago, state: "failed")

    expect { described_class.new.perform }.not_to change { failed.reload.updated_at }
    expect(failed).to be_deleted
  end

  describe "kill switch and dry run" do
    let!(:unused) { folder_archive(updated_at: 40.days.ago) }

    it "deletes nothing while the feature flag is off, and logs what it would have deleted" do
      Feature.deactivate(described_class::FEATURE_FLAG)
      expect(Rails.logger).to receive(:info).with(
        "DeleteUnusedProductFilesArchivesJob dry_run=true never_downloaded=1 would_delete=1 deleted=0 cap_reached=false tracking_window_complete=true post_tracking_window_complete=true"
      )

      described_class.new.perform

      expect(unused.reload).to be_alive
    end

    it "deletes nothing when asked for a dry run with the flag on" do
      described_class.new.perform(true)

      expect(unused.reload).to be_alive
    end

    it "logs the counts of a live run" do
      folder_archive(updated_at: 90.days.ago, last_downloaded_at: 31.days.ago)
      expect(Rails.logger).to receive(:info).with(
        "DeleteUnusedProductFilesArchivesJob dry_run=false never_downloaded=1 would_delete=2 deleted=2 cap_reached=false tracking_window_complete=true post_tracking_window_complete=true"
      )

      described_class.new.perform
    end

    it "stops a dry run at the per-run cap too" do
      stub_const("#{described_class}::MAX_DELETIONS_PER_RUN", 1)
      folder_archive(updated_at: 40.days.ago)
      allow(Rails.logger).to receive(:info)

      described_class.new.perform(true)

      expect(Rails.logger).to have_received(:info).with(a_string_including("would_delete=1 deleted=0 cap_reached=true"))
    end
  end

  it "is scheduled daily" do
    schedule = YAML.load_file(Rails.root.join("config", "sidekiq_schedule.yml"))

    expect(schedule.values.map { _1["class"] }).to include(described_class.name)
  end
end
