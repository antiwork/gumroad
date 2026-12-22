# frozen_string_literal: true

class Api::Internal::Installments::RemainingSendsController < Api::Internal::BaseController
  before_action :authenticate_user!
  before_action :set_installment
  after_action :verify_authorized

  # Resumes an incomplete send, or restarts one that never sent, at the seller's request. The job
  # skips everyone who already received the email, so this cannot double-send; the guards below
  # only keep two senders from running at once.
  def create
    authorize @installment, :send_to_remaining?

    blast = @installment.latest_regular_blast
    return send_again if blast&.ended_unsent?
    # The status snapshot can outlive a queued slice. Check live senders under the claim below.
    unless blast&.delivery_status(include_queue: false) == "incomplete"
      return render json: { success: false, error: "This email is not waiting on any recipients." }, status: :unprocessable_entity
    end
    # One path at a time: while the monitor will retry on its own, the page shows that and no button.
    if AlertOnStalledPostEmailBlastsJob.auto_resume_eligible?(blast)
      return render json: { success: false, error: "We are retrying this automatically." }, status: :unprocessable_entity
    end

    # Claim the monitor's once-per-window marker BEFORE looking for a live sender: the monitor
    # claims the same marker before it enqueues, so holding it first means nothing else can
    # start a sender while the Sidekiq scans run.
    marker = RedisKey.stalled_blast_auto_resumed(blast.id)
    claim = "seller:#{current_seller.id}"
    unless $redis.set(marker, claim, nx: true, ex: AlertOnStalledPostEmailBlastsJob::STALL_THRESHOLD.to_i)
      return render json: { success: false, error: "A send was started recently. Check back in a few hours." }, status: :unprocessable_entity
    end
    if AlertOnStalledPostEmailBlastsJob.sender_visible?(blast)
      $redis.eval(RELEASE_CLAIM_IF_HELD, keys: [marker], argv: [claim])
      return render json: { success: false, error: "This email is already sending. Check back in a few hours." }, status: :unprocessable_entity
    end

    begin
      PostBlastSender.resume(blast)
    rescue *TemporalClient::ERRORS
      $redis.eval(RELEASE_CLAIM_IF_HELD, keys: [marker], argv: [claim])
      return render json: { success: false, error: "We couldn't resume this email right now. Try again in a few minutes." }, status: :service_unavailable
    end
    render json: { success: true }
  end

  private
    # A send that ended before reaching anyone gets a new blast, as publishing does. Reviving the
    # old one would expire it again, because its content window runs from its own requested_at.
    def send_again
      blast = @installment.with_lock do
        # A concurrent submit finds the first request's blast here, already sending.
        next unless @installment.latest_regular_blast&.ended_unsent?

        PostEmailBlast.create!(post: @installment, requested_at: Time.current)
      end
      return render json: { success: false, error: "This email is already sending." }, status: :unprocessable_entity if blast.nil?

      PostBlastSender.start(blast)
      render json: { success: true }
    end

    RELEASE_CLAIM_IF_HELD = <<~LUA
      if redis.call("GET", KEYS[1]) == ARGV[1] then
        return redis.call("DEL", KEYS[1])
      end
      return 0
    LUA

    def set_installment
      @installment = current_seller.installments.alive.published.not_workflow_installment.find_by_external_id(params[:id])
      (skip_authorization and e404_json) if @installment.nil?
    end
end
