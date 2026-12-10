# frozen_string_literal: true

require "spec_helper"

describe DeleteUnusedProductFilesArchivesJob do
  let(:product) { create(:product) }

  def folder_archive(updated_at:, last_downloaded_at: nil, state: "ready")
    archive = product.product_files_archives.create!(folder_id: SecureRandom.uuid, product_files_archive_state: state)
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

  it "keeps post and bundle archives, which are not built on request yet" do
    post_archive = create(:installment).product_files_archives.create!(product_files_archive_state: "ready")
    entity_archive = product.product_files_archives.create!(product_files_archive_state: "ready")
    [post_archive, entity_archive].each { _1.update_columns(updated_at: 90.days.ago) }

    described_class.new.perform

    expect(post_archive.reload).to be_alive
    expect(entity_archive.reload).to be_alive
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

  it "is scheduled daily" do
    schedule = YAML.load_file(Rails.root.join("config", "sidekiq_schedule.yml"))

    expect(schedule.values.map { _1["class"] }).to include(described_class.name)
  end
end
