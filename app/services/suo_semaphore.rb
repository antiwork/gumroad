# frozen_string_literal: true

class SuoSemaphore
  class << self
    def recurring_charge(subscription_id)
      Suo::Client::Redis.new("locks:recurring_charge:#{subscription_id}", default_options)
    end

    def subscription_update(subscription_id)
      Suo::Client::Redis.new("locks:subscription:#{subscription_id}:update", default_options.merge(stale_lock_expiration: 60))
    end

    def purchase_confirmation(purchase_id, extra_options = {})
      options = default_options.merge(stale_lock_expiration: 60, acquisition_delay: 0.1).merge(extra_options)
      Suo::Client::Redis.new("locks:purchase:#{purchase_id}:confirmation", options)
    end

    def product_inventory(product_id, extra_options = {})
      options = default_options.merge(stale_lock_expiration: 60).merge(extra_options)
      Suo::Client::Redis.new("locks:product:#{product_id}:inventory", options)
    end

    def seller_call_inventory(seller_id, extra_options = {})
      options = default_options.merge(stale_lock_expiration: 60).merge(extra_options)
      Suo::Client::Redis.new("locks:seller:#{seller_id}:call_inventory", options)
    end

    private
      def default_options
        { client: $redis }
      end
  end
end
