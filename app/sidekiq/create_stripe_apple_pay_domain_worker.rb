# frozen_string_literal: true

class CreateStripeApplePayDomainWorker
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :low

  # sentry-sidekiq is not in the bundle, so without this an exhausted job only reaches the log and
  # the dead set.
  sidekiq_retries_exhausted do |msg, _exception|
    user_id, domain = msg["args"]
    ErrorNotifier.notify(
      "CreateStripeApplePayDomainWorker exhausted Sidekiq retries for user #{user_id} " \
      "(domain #{domain || "unknown"}). Inspect the dead job for the error and the registration " \
      "state before retrying."
    )
  end

  def perform(user_id, domain = nil)
    return if Rails.env.test?

    user = StripeConnectPaymentMethodDomainRegistration.user_after_rename(user_id)
    return unless user

    domain ||= user.subdomain
    return if domain.blank?

    register_platform_domain(user_id, domain)
    StripeConnectPaymentMethodDomainRegistration.register(user:, domain:)
  end

  private
    # Keep the existing platform registration independent of the connected account's API call.
    # If that call fails, Sidekiq retries and this platform step is idempotent.
    def register_platform_domain(user_id, domain)
      return if claim_existing_registration(user_id, domain)

      response = Stripe::ApplePayDomain.create(domain_name: domain)
      return unless response

      StripeApplePayDomain.create(
        user_id:,
        domain:,
        stripe_id: response.id
      )
    rescue ActiveRecord::RecordNotUnique
      # A concurrent create inserted first. Claim its row, or retry if it is gone here or on Stripe.
      raise unless claim_existing_registration(user_id, domain)
    end

    # The row lock serializes with a delete queued or running for the username's previous holder.
    # Commits before returning false: two creates holding an empty lookup's gap lock across the
    # Stripe call would deadlock on their inserts.
    def claim_existing_registration(user_id, domain)
      StripeApplePayDomain.transaction do
        existing = StripeApplePayDomain.lock.find_by(domain:)
        next false if existing.nil?

        # A timed-out delete can succeed on Stripe, even when the same seller reclaims the name.
        if registration_missing_on_stripe?(existing.stripe_id)
          existing.destroy!
          next false
        end
        existing.update!(user_id:) unless existing.user_id == user_id
        true
      end
    end

    def registration_missing_on_stripe?(stripe_id)
      Stripe::ApplePayDomain.retrieve(stripe_id)
      false
    rescue Stripe::InvalidRequestError => e
      raise unless e.code == "resource_missing"
      true
    end
end
