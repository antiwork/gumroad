# frozen_string_literal: true

# Sends the "We need more information from you." email that the account.updated webhook held because
# Stripe had an individual seller as a company. Requests that closed in the meantime are not emailed.
class SendHeldMoreKycNeededEmailJob
  include Sidekiq::Job
  # Frees the lock when a run starts, so a later flip can schedule its own run.
  sidekiq_options retry: 5, queue: :default, lock: :until_executing

  def perform(user_id, reconciled = false)
    user = User.find(user_id)
    return unless user.account_active?

    held = held_requests(user)
    return if held.empty?

    # The type changed again after this run was scheduled, so give that change its full wait.
    if held.any?(&:email_held?)
      # Same arguments as the webhook's own run, so the lock keeps only one of them.
      return self.class.perform_at(held.map(&:email_held_until).max, user.id, false)
    end

    # A seller who left the hosted form without returning still has the wrong type. Setting it back
    # makes Stripe send a new account.updated, which closes the requests, so check once more after that.
    if !reconciled && user.with_lock { StripeMerchantAccountManager.reconcile_live_business_type(user) }
      return StripeMerchantAccountManager.hold_more_kyc_needed_email(user, held_requests(user), reconciled: true)
    end

    user.with_lock do
      held = held_requests(user)
      # Requests put on hold again while this run waited have a run of their own coming.
      next if held.empty? || held.any?(&:email_held?)

      fields_needed = open_requests(user).map(&:field_needed).uniq
      ContactingCreatorMailer.more_kyc_needed(user.id, fields_needed).deliver_later(queue: "critical")
      email_sent_at = Time.current
      held.each { |request| request.record_email_sent!(email_sent_at) }
    end
  end

  private
    def open_requests(user)
      UserComplianceInfoRequest.requested.where(user_id: user.id).where.not("field_needed like 'interv_%'").to_a
    end

    def held_requests(user)
      open_requests(user).select(&:email_held_until)
    end
end
