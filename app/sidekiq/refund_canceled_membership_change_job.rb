# frozen_string_literal: true

class RefundCanceledMembershipChangeJob
  include Sidekiq::Job
  sidekiq_options retry: 15, queue: :default

  REASON = "The membership change was canceled before bank approval."

  def perform(purchase_id)
    purchase = Purchase.find(purchase_id)
    # The job can reach a worker before the payment transaction commits.
    raise "Membership payment has not settled" if purchase.in_progress?
    return unless purchase.successful? && purchase.membership_change_canceled_before_approval
    return if purchase.refunded? || purchase.chargedback_not_reversed?

    raise "Could not refund the canceled membership change" unless purchase.refund_and_save!(GUMROAD_ADMIN_ID, reason: REASON)
  end
end
