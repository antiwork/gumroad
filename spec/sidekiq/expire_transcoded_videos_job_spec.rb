# frozen_string_literal: true

require "spec_helper"

describe ExpireTranscodedVideosJob do
  describe "#perform" do
    before do
      $redis.set(RedisKey.transcoded_videos_recentness_limit_in_months, 3)
    end

    def create_transcoded_video_without_access_date
      create(:transcoded_video).tap { _1.update_column(:last_accessed_at, nil) }
    end

    it "marks transcoded videos not accessed within the limit as deleted" do
      record_1 = create(:transcoded_video)
      record_2 = create(:transcoded_video, last_accessed_at: 10.days.ago)
      record_3 = create(:transcoded_video, last_accessed_at: 9.months.ago)

      described_class.new.perform
      expect(record_1.reload.deleted?).to be(false)
      expect(record_1.product_file.reload.is_transcoded_for_hls?).to be(true)
      expect(record_2.reload.deleted?).to be(false)
      expect(record_2.product_file.reload.is_transcoded_for_hls?).to be(true)
      expect(record_3.reload.deleted?).to be(true)
      expect(record_3.product_file.reload.is_transcoded_for_hls?).to be(false)
    end

    it "treats a transcoded video with no access date as not accessed within the limit" do
      record = create_transcoded_video_without_access_date

      described_class.new.perform
      expect(record.reload.deleted?).to be(true)
    end

    it "keeps a stream whose download page was opened after the run picked it" do
      record = create(:transcoded_video, last_accessed_at: 9.months.ago)
      allow(ReplicaLagWatcher).to receive(:watch) { record.update_column(:last_accessed_at, Time.current) }

      described_class.new.perform
      expect(record.reload.deleted?).to be(false)
    end

    it "expires nothing while no limit is set" do
      $redis.del(RedisKey.transcoded_videos_recentness_limit_in_months)
      record_1 = create_transcoded_video_without_access_date
      record_2 = create(:transcoded_video, last_accessed_at: 10.years.ago)

      described_class.new.perform
      expect(record_1.reload.deleted?).to be(false)
      expect(record_2.reload.deleted?).to be(false)
    end

    it "expires at most MAX_EXPIRATIONS_PER_RUN per run, least recently accessed first" do
      stub_const("#{described_class}::BATCH_SIZE", 1)
      stub_const("#{described_class}::MAX_EXPIRATIONS_PER_RUN", 2)
      accessed_4_months_ago = create(:transcoded_video, last_accessed_at: 4.months.ago)
      accessed_6_months_ago = create(:transcoded_video, last_accessed_at: 6.months.ago)
      never_accessed = create_transcoded_video_without_access_date

      described_class.new.perform
      expect(never_accessed.reload.deleted?).to be(true)
      expect(accessed_6_months_ago.reload.deleted?).to be(true)
      expect(accessed_4_months_ago.reload.deleted?).to be(false)

      described_class.new.perform
      expect(accessed_4_months_ago.reload.deleted?).to be(true)
    end
  end
end
