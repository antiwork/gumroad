# frozen_string_literal: true

# Moving a whole Library can touch thousands of purchases, too many for the request that accepts it.
class CompleteLibraryTransferJob
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :default

  def perform(sender_id, recipient_id, requested_at)
    sender = User.find(sender_id)
    recipient = User.find(recipient_id)
    return unless sender.account_active? && recipient.account_active?

    LibraryTransfer.new(
      token: nil,
      sender_id:,
      to_email: recipient.email,
      purchase_id: nil,
      requested_at: Time.zone.at(requested_at)
    ).complete!(recipient)
  end
end
