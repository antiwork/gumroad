# frozen_string_literal: true

class PaypalPayoutFallback < ApplicationRecord
  # Gumroad uses one PayPal balance for all sellers.
  ACCOUNT_ID = 1

  def self.record(payment_id, blocked_until)
    # A replica can miss the first write. Let the primary skip duplicate inserts.
    insert({ id: ACCOUNT_ID, payment_id:, blocked_until: })
    where(id: ACCOUNT_ID, payment_id: ...payment_id).update_all(payment_id:, blocked_until:)
  rescue ActiveRecord::ActiveRecordError, ConnectionPool::TimeoutError => e
    # PayPal already answered. A failed status write must not retry the payment.
    ErrorNotifier.notify(e)
  end

  def self.latest
    ApplicationRecord.connected_to(role: :writing) do
      where(id: ACCOUNT_ID).pick(:payment_id, :blocked_until)
    end
  end
end
