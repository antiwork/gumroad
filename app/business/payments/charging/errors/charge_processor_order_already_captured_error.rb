# frozen_string_literal: true

# PayPal rejected a capture with ORDER_ALREADY_CAPTURED: the money already moved, so the existing
# capture must be read off the order.
class ChargeProcessorOrderAlreadyCapturedError < ChargeProcessorInvalidRequestError
end
