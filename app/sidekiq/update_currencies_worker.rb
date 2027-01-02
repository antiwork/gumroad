# frozen_string_literal: true

class UpdateCurrenciesWorker
  include Sidekiq::Job
  sidekiq_options retry: 5, queue: :default

  def perform
    rates = JSON.parse(URI.open(CURRENCY_SOURCE).read)["rates"]

    rates.each do |currency, rate|
      ExchangeRateGuard.store(currency, rate)
    end
  end
end
