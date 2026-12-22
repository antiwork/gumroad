# frozen_string_literal: true

require "temporalio/workflow"

# Sends a post's email blast: loads its recipients into a send list once, waits for the seller's
# daily large-blast slot, sends the list in chunks, then stamps the blast complete. The workflow is
# the blast's only sender, so the Sidekiq path's claims, partition locks and completion sets have no
# counterpart here; retries, crash recovery and the quota wait are Temporal's.
class SendPostBlastWorkflow < Temporalio::Workflow::Definition
  # Named rather than referenced: a constant would be autoloaded inside the workflow sandbox,
  # which rejects it, wherever the app isn't eager-loaded.
  LOAD_AUDIENCE_ACTIVITY = "LoadPostBlastAudienceActivity"
  ADMIT_ACTIVITY = "AdmitPostBlastActivity"
  SEND_CHUNK_ACTIVITY = "SendPostBlastChunkActivity"
  FINISH_ACTIVITY = "FinishPostBlastActivity"

  # Chunk slots across every worker are the primary database's budget for blast sends, so only chunks
  # run on CHUNK_TASK_QUEUE. Audience loads read the replica for up to an hour and get their own queue;
  # admitting and finishing are quick and stay on the workflow's queue.
  CHUNK_TASK_QUEUE = "post-blasts"
  AUDIENCE_TASK_QUEUE = "post-blast-audiences"

  # The server hands out a lower priority key first, so a small blast doesn't wait behind a large
  # blast's backlog. Large blasts share what's left in the order their chunks were scheduled.
  SMALL_BLAST_RECIPIENTS = 50_000
  SMALL_BLAST_PRIORITY = 2
  LARGE_BLAST_PRIORITY = 4

  # Raised by an activity once the blast has ended without this workflow: its post was removed, the
  # newsletter retired, or the quota expired it. The workflow stops without retrying.
  ENDED_ERROR_TYPE = "PostBlastEnded"

  # Raised by a chunk whose worker is shutting down, with the position it reached.
  HANDED_BACK_ERROR_TYPE = "PostBlastChunkHandedBack"

  # All of a run's chunks are scheduled together, as the Sidekiq path enqueues every slice, so worker
  # slots set the pace. Below the server's limit of 2,000 pending activities per workflow, and small
  # enough that a run's history stays well inside its limits; a larger blast continues as new. Runs in
  # flight replay with it, so changing it needs Temporalio::Workflow.patched.
  CHUNKS_PER_RUN = 1_000

  RETRY_POLICY = Temporalio::RetryPolicy.new(initial_interval: 30, backoff_coefficient: 2.0, max_interval: 3_600, max_attempts: 10)
  # The audience load alone may run for an hour (`audience_load_timeout_seconds`).
  LOAD_AUDIENCE_OPTIONS = { start_to_close_timeout: 3 * 3_600, heartbeat_timeout: 120, retry_policy: RETRY_POLICY }.freeze
  QUICK_OPTIONS = { start_to_close_timeout: 300, retry_policy: RETRY_POLICY }.freeze
  # Waits for a canceled chunk to stop, so a closed workflow never leaves a send in flight. A held chunk
  # keeps heartbeating, so the heartbeat timeout finds a dead worker; the long start-to-close keeps a
  # pause from timing out attempts.
  SEND_CHUNK_OPTIONS = {
    start_to_close_timeout: 24 * 3_600, heartbeat_timeout: 120, retry_policy: RETRY_POLICY,
    cancellation_type: Temporalio::Workflow::ActivityCancellationType::WAIT_CANCELLATION_COMPLETED
  }.freeze

  def self.workflow_id(blast_id) = "post-email-blast-#{blast_id}"

  def initialize
    @wakes = 0
    @chunks_sent = 0
    @failed_chunks = []
    @phase = "loading"
  end

  # Every start or resume signals this. It ends a quota wait early, so a staff override that
  # recorded the decision doesn't wait for tomorrow's slot.
  workflow_signal
  def wake
    @wakes += 1
  end

  workflow_query
  def progress
    {
      "phase" => @phase, "recipient_count" => @recipient_count, "chunk_count" => @chunk_count,
      "chunks_sent" => @chunks_sent, "chunks_failed" => @failed_chunks.size, "deferred_until" => @deferred_until
    }
  end

  def execute(blast_id, carried = nil)
    @blast_id = blast_id
    carried ? restore(carried) : prepare
    send_chunks
    return end_blast if @ended
    raise Temporalio::Workflow::ContinueAsNewError.new(blast_id, carry) if @next_chunk < @chunk_count
    raise_for_failed_chunks

    Temporalio::Workflow.execute_activity(FINISH_ACTIVITY, blast_id, **QUICK_OPTIONS)
    @phase = "sent"
    progress
  rescue Temporalio::Error::ActivityError => e
    raise unless ended?(e)

    end_blast
  end

  private
    def prepare
      plan = Temporalio::Workflow.execute_activity(LOAD_AUDIENCE_ACTIVITY, @blast_id, task_queue: AUDIENCE_TASK_QUEUE, **LOAD_AUDIENCE_OPTIONS)
      @recipient_count = plan.fetch("recipient_count")
      @chunk_size = plan.fetch("chunk_size")
      @chunk_count = @recipient_count.ceildiv(@chunk_size)
      @next_chunk = 0
      wait_for_quota if @recipient_count.positive?
    end

    def wait_for_quota
      @phase = "waiting"
      loop do
        wakes = @wakes
        deferred_until = Temporalio::Workflow.execute_activity(ADMIT_ACTIVITY, @blast_id, @recipient_count, **QUICK_OPTIONS)
        break if deferred_until.nil?

        @deferred_until = deferred_until
        sleep_until(Time.iso8601(deferred_until)) { @wakes > wakes }
      end
      @deferred_until = nil
    end

    def sleep_until(time, &woken)
      duration = time - Temporalio::Workflow.now
      return unless duration.positive?

      Temporalio::Workflow.timeout(duration) { Temporalio::Workflow.wait_condition(&woken) }
    rescue Timeout::Error
      nil
    end

    def send_chunks
      @phase = "sending"
      last_chunk = [@chunk_count, @next_chunk + CHUNKS_PER_RUN].min
      @chunk_cancellation, @cancel_chunks = Temporalio::Cancellation.new(Temporalio::Workflow.cancellation)
      chunks = (@next_chunk...last_chunk).map { |index| Temporalio::Workflow::Future.new { send_chunk(index) } }
      Temporalio::Workflow::Future.all_of(*chunks).wait
      Temporalio::Workflow.cancellation.check!
      @next_chunk = last_chunk
    end

    # A chunk that fails after its retries leaves the others sending; the run fails at the end.
    def send_chunk(index, resume_at = nil)
      offset = index * @chunk_size
      Temporalio::Workflow.execute_activity(
        SEND_CHUNK_ACTIVITY, @blast_id, offset, [@chunk_size, @recipient_count - offset].min, resume_at,
        summary: "Chunk #{index + 1} of #{@chunk_count}", cancellation: @chunk_cancellation, task_queue: CHUNK_TASK_QUEUE,
        priority: Temporalio::Priority.new(priority_key: chunk_priority), **SEND_CHUNK_OPTIONS
      )
      @chunks_sent += 1
    rescue Temporalio::Error::ActivityError, Temporalio::Error::CanceledError => e
      if failed_as?(e, HANDED_BACK_ERROR_TYPE) && !@chunk_cancellation.canceled?
        resume_at = e.cause.details.first
        retry
      elsif ended?(e)
        @ended = true
        @cancel_chunks.call(reason: "the blast ended")
      elsif !@chunk_cancellation.canceled?
        @failed_chunks << index
      end
    end

    def chunk_priority
      @recipient_count < SMALL_BLAST_RECIPIENTS ? SMALL_BLAST_PRIORITY : LARGE_BLAST_PRIORITY
    end

    def ended?(error) = failed_as?(error, ENDED_ERROR_TYPE)

    def failed_as?(error, type)
      cause = error.cause
      cause.is_a?(Temporalio::Error::ApplicationError) && cause.type == type
    end

    def end_blast
      @phase = "ended"
      progress
    end

    def raise_for_failed_chunks
      return if @failed_chunks.empty?

      raise Temporalio::Error::ApplicationError.new(
        "#{@failed_chunks.size} of #{@chunk_count} chunks failed after their retries (first: #{@failed_chunks.min})",
        type: "PostBlastChunksFailed"
      )
    end

    def carry
      {
        "recipient_count" => @recipient_count, "chunk_size" => @chunk_size, "next_chunk" => @next_chunk,
        "chunks_sent" => @chunks_sent, "failed_chunks" => @failed_chunks
      }
    end

    def restore(carried)
      @recipient_count = carried.fetch("recipient_count")
      @chunk_size = carried.fetch("chunk_size")
      @chunk_count = @recipient_count.ceildiv(@chunk_size)
      @next_chunk = carried.fetch("next_chunk")
      @chunks_sent = carried.fetch("chunks_sent")
      @failed_chunks = carried.fetch("failed_chunks")
    end
end
