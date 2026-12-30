# frozen_string_literal: true

# Stores Stripe's conversion rate for each currency we can charge, once an hour. The product
# page and the checkout both price with it (see Checkout::PagePrice).
class UpdateCheckoutPageRatesWorker
  include Sidekiq::Job
  sidekiq_options retry: 3, queue: :default

  class NoRatesStored < StandardError; end

  def perform
    stripe_account_id = MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id)&.charge_processor_merchant_id
    stored = currencies.count { store_rate(_1, stripe_account_id) }
    raise NoRatesStored, "Stripe gave no rate for any of #{currencies.size} currencies" if stored.zero?
  end

  private
    def currencies
      @currencies ||= CURRENCY_CHOICES.keys.map(&:to_s).select do |currency|
        currency != Currency::USD && StripeChargeProcessor.charge_minor_units_compatible?(currency)
      end
    end

    # One currency that Stripe refuses must not stop the others. Its stored rate runs out, and
    # that currency goes back to the older prices.
    def store_rate(currency, stripe_account_id)
      quote = StripeFxQuote.create(to_currency: Currency::USD, from_currency: currency, stripe_account_id:)
      Checkout::PagePrice.store_rate(currency, quote.fx_rate)
      true
    rescue StandardError => e
      Rails.logger.warn("No checkout page rate for #{currency}: #{e.class} #{e.message}")
      false
    end
end
