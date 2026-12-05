# frozen_string_literal: true

class InvoicePdfGenerator
  def initialize(chargeable, billing_detail: nil)
    @chargeable = chargeable
    @billing_detail = billing_detail
  end

  def call
    invoice_presenter = @billing_detail ? presenter_from_billing_detail : presenter_from_checkout_details

    invoice_html = ApplicationController.render(
      template: "purchases/invoices/create",
      formats: [:pdf],
      layout: false,
      locals: { invoice_presenter: }
    )
    PDFKit.new(invoice_html, page_size: "Letter").to_pdf
  end

  private
    def presenter_from_billing_detail
      address_fields = @billing_detail.to_invoice_address_fields.merge(
        country: ISO3166::Country[@billing_detail.country_code]&.common_name
      )

      InvoicePresenter.new(
        @chargeable,
        address_fields:,
        additional_notes: @billing_detail.additional_notes.to_s.strip.presence,
        business_vat_id: @billing_detail.business_id.presence,
        business_vat_id_country_code: @billing_detail.country_code,
        business_name: @billing_detail.business_name.presence,
        buyer: @billing_detail.purchaser,
        show_reverse_charge_note: false
      )
    end

    # No saved billing details: use what the buyer typed at checkout and leave out what is missing.
    def presenter_from_checkout_details
      purchase = @chargeable.is_a?(Purchase) ? @chargeable : @chargeable.successful_purchases.first
      address_fields = {
        full_name: purchase.full_name,
        street_address: purchase.street_address,
        city: purchase.city,
        state: purchase.state,
        zip_code: purchase.zip_code,
        country: purchase.country,
      }.transform_values(&:presence)

      InvoicePresenter.new(@chargeable, address_fields:, buyer: @chargeable.purchaser, show_reverse_charge_note: false)
    end
end
