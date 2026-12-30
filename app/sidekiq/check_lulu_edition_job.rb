# frozen_string_literal: true

# Each run does one step of the check and starts the next, so no worker sleeps while Lulu reads a file.
class CheckLuluEditionJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :default

  INTERVAL = 5.seconds
  # Lulu allows few checks each minute, and a large file takes minutes.
  SLOW_INTERVAL = 20.seconds
  SLOW_AFTER = 1.minute

  def perform(edition_id, revision)
    edition = LuluEdition.find_by(id: edition_id)
    return unless Lulu::CheckEditionService.new(edition, revision).perform

    slow = edition.check_started_at < SLOW_AFTER.ago
    self.class.perform_in(slow ? SLOW_INTERVAL : INTERVAL, edition_id, revision)
  rescue Lulu::Api::TemporaryError
    self.class.perform_in(SLOW_INTERVAL, edition_id, revision)
  end
end
