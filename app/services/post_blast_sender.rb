# frozen_string_literal: true

# Hands a blast to the engine that sends it. A new blast goes to Temporal when its seller has
# :temporal_post_blasts and the server accepts the start; otherwise it goes to SendPostBlastEmailsJob.
# The blast's `sender` records the engine, and a resume follows it.
module PostBlastSender
  extend self

  START_TIMEOUT = 2.seconds
  # After a failed start, new blasts skip Temporal for this long, so publishing doesn't wait on a
  # server that is down.
  TEMPORAL_DOWN_FOR = 1.minute

  def start(blast)
    # Inside the caller's transaction, so a failed enqueue rolls back the publish with it.
    return start_on_sidekiq(blast) unless temporal?(blast.seller)

    # A workflow must not see the blast before its row commits; it claims the row first.
    ActiveRecord.after_all_transactions_commit do
      start_on_sidekiq(blast) unless start_workflow(blast)
    end
  end

  # A blast that never recorded a sender started on Sidekiq, before this existed.
  def resume(blast)
    if PostEmailBlast.claim_sender(blast.id, PostEmailBlast::SIDEKIQ) == PostEmailBlast::TEMPORAL
      wake_workflow(blast)
    else
      SendPostBlastEmailsJob.perform_async(blast.id)
    end
  end

  # Raises one of TemporalClient::ERRORS when the server doesn't answer.
  def workflow_running?(blast_id)
    TemporalClient.call(timeout: START_TIMEOUT) do |client|
      client.workflow_handle(SendPostBlastWorkflow.workflow_id(blast_id)).describe(rpc_options:).status == Temporalio::Client::WorkflowExecutionStatus::RUNNING
    end
  rescue Temporalio::Error::RPCError => e
    raise unless e.code == Temporalio::Error::RPCError::Code::NOT_FOUND

    false
  end

  private
    def temporal?(seller)
      Feature.active?(:temporal_post_blasts, seller) && !$redis.exists?(RedisKey.temporal_down)
    end

    # A failed enqueue gives the claim back, so a blast with a sender always reached it and one
    # without can be started again.
    def start_on_sidekiq(blast)
      return unless PostEmailBlast.claim_sender(blast.id, PostEmailBlast::SIDEKIQ) == PostEmailBlast::SIDEKIQ

      begin
        SendPostBlastEmailsJob.perform_async(blast.id)
      rescue StandardError
        PostEmailBlast.release_sender(blast.id, PostEmailBlast::SIDEKIQ)
        raise
      end
    end

    # Any failure here falls back to Sidekiq, and the sender claim keeps a workflow that the server
    # did create from sending too.
    def start_workflow(blast)
      TemporalClient.call(timeout: START_TIMEOUT) do |client|
        client.start_workflow(SendPostBlastWorkflow, blast.id, **workflow_options(blast), rpc_options:)
      end
      true
    rescue Temporalio::Error::WorkflowAlreadyStartedError
      false
    rescue *TemporalClient::ERRORS => e
      $redis.set(RedisKey.temporal_down, "1", ex: TEMPORAL_DOWN_FOR.to_i)
      Rails.logger.warn("[PostBlastSender] blast_id=#{blast.id} sent by Sidekiq: Temporal did not take the start (#{e.class}: #{e.message})")
      false
    rescue StandardError => e
      ErrorNotifier.notify(e, blast_id: blast.id)
      false
    end

    # Starts a new run if the last one failed, and ends a quota wait early. A run that completed while
    # the blast is still open raises WorkflowAlreadyStartedError, which needs a human.
    def wake_workflow(blast)
      TemporalClient.call(timeout: START_TIMEOUT) do |client|
        client.signal_with_start_workflow(
          :wake,
          start_workflow_operation: Temporalio::Client::WithStartWorkflowOperation.new(SendPostBlastWorkflow, blast.id, **workflow_options(blast)),
          rpc_options:
        )
      end
    end

    def workflow_options(blast)
      {
        id: SendPostBlastWorkflow.workflow_id(blast.id),
        task_queue: TemporalClient.task_queue,
        # A run that completed ended the blast; one that failed or was canceled may be started again.
        id_reuse_policy: Temporalio::WorkflowIDReusePolicy::ALLOW_DUPLICATE_FAILED_ONLY,
        static_summary: "Post #{blast.post_id} to #{blast.recipient_filter || "its audience"}",
        memo: { "seller_id" => blast.seller_id, "post_id" => blast.post_id }
      }
    end

    def rpc_options = Temporalio::Client::RPCOptions.new(timeout: START_TIMEOUT.to_f)
end
