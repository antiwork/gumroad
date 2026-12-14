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

    context "when a buyer opens the page or a seller deletes the file during the batch" do
      self.use_transactional_tests = false

      it "holds both the product file and the stream while it expires the stream" do
        video = create(:transcoded_video, last_accessed_at: 9.months.ago)
        file = video.streamable
        product = file.link
        seller = product.user
        allow_any_instance_of(TranscodedVideo).to receive(:mark_deleted!).and_wrap_original do |original|
          # Use a second connection so the probe cannot take a lock that the expiry job already holds.
          available = Thread.new do
            ApplicationRecord.connection_pool.with_connection do
              [
                TranscodedVideo.alive.lock("FOR UPDATE SKIP LOCKED").find_by(id: video.id),
                ProductFile.lock("FOR UPDATE SKIP LOCKED").find_by(id: file.id),
              ]
            end
          end.value
          expect(available).to eq([nil, nil])
          original.call
        end

        described_class.new.perform
        expect(video.reload).to be_deleted
      ensure
        video&.delete
        file&.delete
        Price.where(link_id: product.id).delete_all if product
        product&.delete
        if seller
          RefundPolicy.where(seller_id: seller.id).delete_all
          UserComplianceInfo.where(user_id: seller.id).delete_all
          GlobalAffiliate.where(affiliate_user_id: seller.id).delete_all
          seller.delete
        end
      end
    end

    it "expires nothing while no limit is set" do
      $redis.del(RedisKey.transcoded_videos_recentness_limit_in_months)
      record_1 = create_transcoded_video_without_access_date
      record_2 = create(:transcoded_video, last_accessed_at: 10.years.ago)

      described_class.new.perform
      expect(record_1.reload.deleted?).to be(false)
      expect(record_2.reload.deleted?).to be(false)
    end

    %w[invalid 0 -1].each do |limit|
      it "leaves streams alone when the limit is #{limit}" do
        $redis.set(RedisKey.transcoded_videos_recentness_limit_in_months, limit)
        legacy = create_transcoded_video_without_access_date
        recent = create(:transcoded_video, last_accessed_at: 1.day.ago)

        described_class.new.perform

        expect(legacy.reload).to be_alive
        expect(recent.reload).to be_alive
      end
    end

    context "when the cap allows only one expiry for a file with two attempts" do
      let(:file) { create(:streamable_video, :analyze, is_transcoded_for_hls: true) }
      let(:redirect) { create(:url_redirect, link: file.link) }
      let(:completed) { create(:transcoded_video, streamable: file, original_video_key: file.s3_key, is_hls: true) }

      before do
        stub_const("#{described_class}::MAX_EXPIRATIONS_PER_RUN", 1)
        completed.update_column(:last_accessed_at, nil)
      end

      def open_after_expiry(state:, created_at:)
        other = create(:transcoded_video, streamable: file, original_video_key: file.s3_key, is_hls: true,
                                          transcoded_video_key: completed.transcoded_video_key.delete_suffix("index.m3u8"),
                                          state:, job_id: nil, created_at:, last_accessed_at: created_at)

        described_class.new.perform
        expect(completed.reload).to be_deleted
        expect(other.reload).to be_alive
        expect(redirect.hls_rendition_available?(file.reload)).to be(false)

        redirect.update_transcoded_videos_last_accessed_at
        redirect.enqueue_job_to_regenerate_deleted_transcoded_videos
      end

      %w[error processing].each do |state|
        it "regenerates the stream after an abandoned #{state} attempt" do
          open_after_expiry(state:, created_at: 1.day.ago)
          expect(TranscodeVideoForStreamingWorker).to have_enqueued_sidekiq_job(file.id, ProductFile.name)
        end
      end

      %w[processing waiting_for_grmc].each do |state|
        it "does not duplicate a recent #{state} attempt" do
          open_after_expiry(state:, created_at: 1.minute.ago)
          expect(TranscodeVideoForStreamingWorker.jobs).to be_empty
        end
      end

      %w[processing waiting_for_grmc].each do |state|
        it "expires a stalled #{state} attempt before the only playable stream" do
          stalled = create(:transcoded_video, streamable: file, original_video_key: file.s3_key, state:,
                                              job_id: state == "processing" ? "submitted" : nil, created_at: 6.months.ago, last_accessed_at: 6.months.ago)

          described_class.new.perform
          expect(stalled.reload).to be_deleted
          expect(completed.reload).to be_alive

          redirect.update_transcoded_videos_last_accessed_at
          redirect.enqueue_job_to_regenerate_deleted_transcoded_videos
          expect(redirect.hls_rendition_available?(file.reload)).to be(true)
          expect(TranscodeVideoForStreamingWorker.jobs).to be_empty
          described_class.new.perform
          expect(completed.reload).to be_alive
        end
      end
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
