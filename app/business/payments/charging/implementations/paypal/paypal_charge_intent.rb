# frozen_string_literal: true

class PaypalChargeIntent < ChargeIntent
  def initialize(charge: nil, pending_review: false)
    self.charge = charge
    @pending_review = pending_review
  end

  def succeeded? = !processing?
  def processing? = @pending_review
end
