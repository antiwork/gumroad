# frozen_string_literal: true

class RelaunchBlastRecipient < ApplicationRecord
  belongs_to :relaunch_blast_gate

  RESEND_TAG = "gumroad_relaunch"
  OUTCOME_COLUMNS = { delivered: :delivered, bounced: :bounced, failed: :failed, complained: :complained }.freeze

  def self.event_token(id, post_id:, email:)
    verifier.generate([id, post_id.to_s, Digest::SHA256.hexdigest(email.downcase)])
  end

  def self.record(event)
    column = OUTCOME_COLUMNS[event.type]
    return unless column && event.relaunch_recipient_id.present?

    id, post_id, email_digest = verifier.verified(event.relaunch_recipient_id)
    return unless id && email_digest == Digest::SHA256.hexdigest(event.email.to_s.downcase)
    return if event.installment_id.present? && post_id != event.installment_id.to_s

    where(id:, column => false).update_all(column => true, accepted: true, processed: true, handoff_pending: false)
  end

  def self.verifier
    # Resend tags accept up to 256 URL-safe characters for both single and batch sends.
    @verifier ||= ActiveSupport::MessageVerifier.new(Rails.application.key_generator.generate_key("relaunch-blast-recipient"),
                                                     digest: "SHA256", serializer: JSON, url_safe: true)
  end
  private_class_method :verifier
end
