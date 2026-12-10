# frozen_string_literal: true

class RelaunchBlastRecipient < ApplicationRecord
  belongs_to :relaunch_blast_gate

  OUTCOME_COLUMNS = { delivered: :delivered, bounced: :bounced, failed: :failed, complained: :complained }.freeze

  def self.event_token(id, post_id:, email:)
    verifier.generate(id, purpose: [post_id.to_s, email.downcase])
  end

  def self.record(event)
    column = OUTCOME_COLUMNS[event.type]
    return unless column && event.relaunch_recipient_id.present?

    id = verifier.verified(event.relaunch_recipient_id, purpose: [event.installment_id.to_s, event.email.to_s.downcase])
    where(id:, column => false).update_all(column => true, accepted: true, processed: true, handoff_pending: false) if id
  end

  def self.verifier = Rails.application.message_verifier("relaunch-blast-recipient")
  private_class_method :verifier
end
