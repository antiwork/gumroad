# frozen_string_literal: true

require "temporalio/activity"

# Stamps the blast complete once every chunk has sent, and clears its Redis state.
class FinishPostBlastActivity < Temporalio::Activity::Definition
  include PostBlastActivity

  def execute(blast_id)
    find_blast(blast_id)
    raise_ended("Sidekiq sends it") unless @blast.sender == PostEmailBlast::TEMPORAL
    return unless @blast.completed_at.nil? && @blast.expired_at.nil?

    mark_blast_as_completed
  end
end
