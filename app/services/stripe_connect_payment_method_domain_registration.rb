# frozen_string_literal: true

# Wallet domains belong to the Stripe account that makes the direct charge. The platform's
# legacy ApplePayDomain registration does not register the same host on a Connect account.
class StripeConnectPaymentMethodDomainRegistration
  # The username callback queues both jobs before commit. Wait for that write, then release the lock before calling Stripe.
  def self.user_after_rename(user_id)
    ApplicationRecord.connected_to(role: :writing) do
      User.transaction { User.lock.find_by(id: user_id) }
    end
  end

  def self.register(user:, domain:)
    # The link job can run before a replica sees the new merchant account.
    account = ApplicationRecord.connected_to(role: :writing) do
      User.find_by(id: user.id)&.stripe_connect_account
    end
    return if account.nil? || domain.blank?

    options = { stripe_account: account.charge_processor_merchant_id }
    [ROOT_DOMAIN, domain].uniq.each do |host|
      existing = Stripe::PaymentMethodDomain.list({ domain_name: host, limit: 1 }, options).data.first
      registered = if existing.nil?
        Stripe::PaymentMethodDomain.create({ domain_name: host }, options)
      elsif existing.enabled
        existing
      else
        Stripe::PaymentMethodDomain.update(existing.id, { enabled: true }, options)
      end
      validated = Stripe::PaymentMethodDomain.validate(registered.id, {}, options)
      if validated.apple_pay.status == "inactive"
        ErrorNotifier.notify("Apple Pay is inactive on a Stripe Connect domain", user_id: user.id, domain_id: registered.id)
      end
    end
  end

  # Stripe does not expose a delete endpoint for payment method domains. Disable only the
  # seller's former subdomain; the shared root remains needed by this connected account.
  def self.disable(user:, domain:)
    account, current_domain = ApplicationRecord.connected_to(role: :writing) do
      current_user = User.find_by(id: user.id)
      [current_user&.stripe_connect_account, current_user&.subdomain]
    end
    return if account.nil? || domain.blank? || domain == ROOT_DOMAIN || domain == current_domain

    options = { stripe_account: account.charge_processor_merchant_id }
    Stripe::PaymentMethodDomain.list({ domain_name: domain, limit: 1 }, options).data.each do |registered|
      Stripe::PaymentMethodDomain.update(registered.id, { enabled: false }, options) if registered.enabled
    end
  end
end
