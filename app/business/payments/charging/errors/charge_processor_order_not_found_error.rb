# frozen_string_literal: true

# PayPal answered RESOURCE_NOT_FOUND for an order: the order no longer exists there, so nothing
# can be captured for it. Any other fetch failure (an outage, a 5xx) stays a plain ChargeProcessorError.
class ChargeProcessorOrderNotFoundError < ChargeProcessorError
end
