# frozen_string_literal: true

# Queues the "your fee is now 5%" notice for one seller. Its own job rather than a call from the two
# events that can trigger it, because the claim and the mailer read the seller row, and the
# eligibility refresh calls it while holding a transaction of its own.
class HighVolumeFeeEnabledEmailJob
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :low

  def perform(seller_id)
    seller = User.find_by(id: seller_id)
    HighVolumeFeeEnabledNotifier.notify_if_ready(seller)
  end
end
