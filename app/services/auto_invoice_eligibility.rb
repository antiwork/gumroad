# frozen_string_literal: true

module AutoInvoiceEligibility
  # Every invoiceable charge gets the PDF on its receipt. A buyer who saved billing details and
  # switched the preference off in Settings -> Billing is the only opt-out.
  def self.eligible?(chargeable)
    return false if chargeable.nil?
    return false if chargeable.purchaser&.billing_detail&.auto_email_invoice_enabled == false
    return false unless chargeable.has_invoice?

    true
  end
end
