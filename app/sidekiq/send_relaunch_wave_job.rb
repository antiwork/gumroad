# frozen_string_literal: true

class SendRelaunchWaveJob
  include Sidekiq::Job
  include ActionView::Helpers::SanitizeHelper
  include PostBlastSending

  sidekiq_options retry: 10, queue: :default

  def perform(gate_id, batch_number)
    ApplicationRecord.connected_to(role: :writing) do
      @gate = RelaunchBlastGate.find(gate_id)
      return unless @gate.sending?

      @blast = @gate.post_email_blast
      @post = @blast.post
      return if @blast.completed_at? || @blast.expired_at?
      unless @post&.alive? && @post.published? && @post.send_emails?
        PostEmailBlast.stop_for_removed_post(@blast.id)
        return
      end

      batch = @gate.recipients.where(batch_number:, processed: false)
      @recipient_ids = batch.pluck(:audience_member_id, :id).to_h
      return if @recipient_ids.empty?

      @filters = @post.audience_members_filter_params
      @members = AudienceMember.filter(seller_id: @post.seller_id, params: @filters, with_ids: true, ids: @recipient_ids.keys)
        .select(:id, :email, :purchase_id, :follower_id, :affiliate_id).select { _1.email.present? }
      send_members(@members)
      return if @send_stopped

      batch.where(handoff_pending: false).update_all(processed: true)
      @gate.finish_wave!
    end
  rescue ClosedWave
    # The operator's stop or release owns the remaining work.
  end

  private
    class ClosedWave < StandardError; end
    PRE_ACCEPT_ERRORS = [
      *TransientDeliveryRetry::RETRIABLE_ERRORS, Resend::Error::InvalidRequestError, Resend::Error::RateLimitExceededError
    ].freeze

    def prepare_recipients(members)
      recipients = super
      members.zip(recipients) do |member, recipient|
        recipient[:relaunch_recipient_id] = RelaunchBlastRecipient.event_token(@recipient_ids.fetch(member.id), post_id: @post.id, email: member.email)
      end
      recipients
    end

    def hand_off_members(provider:, members:, cache:)
      rows = @gate.recipients.where(id: members.map { @recipient_ids.fetch(_1.id) })
      # Commit the claim before the provider call. After a worker exit, only a receipt can confirm acceptance.
      claimed_ids = ApplicationRecord.transaction do
        require_open_wave!
        available = rows.where(processed: false, handoff_pending: false, accepted: false)
        ids = available.order(:id).lock.pluck(:audience_member_id)
        available.where(audience_member_id: ids).update_all(handoff_pending: true) if ids.any?
        ids.to_set
      end
      members = members.select { claimed_ids.include?(_1.id) }
      return [] if members.empty?

      provider_status = :preparing
      @on_provider_status = ->(status) { provider_status = status }
      ApplicationRecord.transaction do
        require_open_wave!
        withheld = super(provider:, members:, cache:)
        next if withheld.nil?
        accepted = members - withheld
        rows.where(audience_member_id: accepted.map(&:id)).update_all(accepted: true, handoff_pending: false) if accepted.any?
        rows.where(audience_member_id: withheld.map(&:id)).update_all(handoff_pending: false) if withheld.any?
        withheld
      end
    rescue StandardError => e
      if claimed_ids.present? && safe_to_retry?(provider_status, e)
        rows.where(audience_member_id: claimed_ids.to_a, accepted: false).update_all(handoff_pending: false)
      end
      raise
    ensure
      @on_provider_status = nil
    end

    def safe_to_retry?(provider_status, error)
      return true if provider_status.in?([:preparing, :rejected]) || error.is_a?(PostEmailApi::RelaunchOfferEnded)
      provider_status == :started && PRE_ACCEPT_ERRORS.any? { error.is_a?(_1) }
    end

    def require_open_wave!
      raise ClosedWave unless RelaunchBlastGate.where(id: @gate.id).lock("FOR SHARE").pick(:state) == "sending"
    end

    # Only the regular sender owns the remainder's Redis pending count.
    def settle_pending_recipients(_skipped, _owed)
    end
end
