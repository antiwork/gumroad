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

      batch.update_all(processed: true)
      @gate.finish_wave!
    end
  rescue ClosedWave
    # The operator's stop or release owns the remaining work.
  end

  private
    class ClosedWave < StandardError; end

    def prepare_recipients(members)
      recipients = super
      members.zip(recipients) do |member, recipient|
        recipient[:relaunch_recipient_id] = RelaunchBlastRecipient.event_token(@recipient_ids.fetch(member.id), post_id: @post.id, email: member.email)
      end
      recipients
    end

    def hand_off_members(provider:, members:, cache:)
      ApplicationRecord.transaction do
        # A stop waits for an admitted handoff. Duplicate jobs lock the same recipients in ID order.
        raise ClosedWave unless RelaunchBlastGate.where(id: @gate.id).lock("FOR SHARE").pick(:state) == "sending"
        rows = @gate.recipients.where(id: members.map { @recipient_ids.fetch(_1.id) }).order(:id)
        eligible = rows.lock.pluck(:audience_member_id, :accepted).reject(&:last).map(&:first).to_set
        members = members.select { eligible.include?(_1.id) }
        next [] if members.empty?

        withheld = super(provider:, members:, cache:)
        next if withheld.nil?
        accepted = members - withheld
        rows.where(audience_member_id: accepted.map(&:id)).update_all(accepted: true) if accepted.any?
        withheld
      end
    end

    # Only the regular sender owns the remainder's Redis pending count.
    def settle_pending_recipients(_skipped, _owed)
    end
end
