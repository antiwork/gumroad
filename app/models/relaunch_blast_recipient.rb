# frozen_string_literal: true

class RelaunchBlastRecipient < ApplicationRecord
  belongs_to :relaunch_blast_gate

  OUTCOME_COLUMNS = { delivered: :delivered, bounced: :bounced, complained: :complained }.freeze

  def self.record(event)
    column = OUTCOME_COLUMNS[event.type]
    return unless column && event.relaunch_recipient_id.present?

    where(id: event.relaunch_recipient_id, column => false).update_all(column => true)
  end
end
