# frozen_string_literal: true

require "temporalio/activity"

# Loads the blast's recipients once and stores their ids as its send list, which the chunks read by
# position. A retry or a later run of the workflow reuses the list instead of loading again.
class LoadPostBlastAudienceActivity < Temporalio::Activity::Definition
  include PostBlastActivity

  def execute(blast_id)
    # Before anything else, so a run started behind a start call that fell back to Sidekiq stops here.
    PostEmailBlast.claim_sender(blast_id, PostEmailBlast::TEMPORAL)
    find_blast(blast_id)
    ensure_sendable!
    # Captured before the stamp: a first-run crash and a late resume both arrive without a snapshot.
    @resume_without_snapshot = @blast.started_at.present?
    @blast.update!(started_at: Time.current) if @blast.started_at.nil?

    recipient_count = $redis.llen(send_list_key)
    if recipient_count.zero?
      TemporalHeartbeat.during { raise_ended("its audience fell below the behavior floor") unless load_recipients }
      # Renamed into place whole, like the audience snapshot: a partial list would read as the full one.
      write_audience_snapshot(send_list_key, @members)
      recipient_count = @members.size
    end
    { "recipient_count" => recipient_count, "chunk_size" => chunk_size }
  end

  private
    # The Sidekiq path's slice-size key, so one setting sizes both.
    def chunk_size
      ($redis.get(RedisKey.blast_child_slice_size) || SendPostBlastEmailsJob::CHILD_SLICE_SIZE).to_i.clamp(1..1_000_000)
    end
end
