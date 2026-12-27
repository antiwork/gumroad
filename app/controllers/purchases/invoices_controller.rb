# frozen_string_literal: true

class Purchases::InvoicesController < ApplicationController
  include TransferredPurchaseAccess

  LEGACY_INVOICE_FILE_URL_SESSION_KEY_PREFIX = "invoice_file_url_"

  layout "inertia", only: [:new, :confirm]

  before_action :drop_stale_invoice_file_url_session_keys, only: [:new, :create]
  before_action :set_purchase, except: [:confirm]
  before_action :set_noindex_header, only: [:new, :confirm]
  before_action :require_email_confirmation, except: [:confirm]
  before_action :set_chargeable, only: [:create, :new]

  def confirm
    render inertia: "Purchases/Invoices/Confirm"
  end

  def confirm_email
    redirect_to new_purchase_invoice_path(@purchase.external_id, email: params[:email]), status: :see_other
  end

  def create
    return redirect_to new_purchase_invoice_path(@purchase.external_id, email: invoice_params[:email]), alert: "Your purchase has not been completed by PayPal yet. Please try again soon." if invoice_params["vat_id"].present? && !@purchase.successful?

    address_fields = invoice_params[:address_fields]
    return redirect_to new_purchase_invoice_path(@purchase.external_id, email: invoice_params[:email]), alert: "Address information is required to generate an invoice." if address_fields.blank?

    selected_country_code = invoice_params.dig(:address_fields, :country_code)
    address_fields[:state] = nil if selected_country_code.present? && selected_country_code != Compliance::Countries::USA.alpha2
    address_fields[:country] = ISO3166::Country[selected_country_code]&.common_name

    submitted_vat_id = invoice_params[:vat_id]&.strip.presence
    refundable_vat_id = nil
    refundable_vat_id = submitted_vat_id if @chargeable.taxed_by_gumroad? && is_vat_id_valid?(submitted_vat_id)
    # Zero-rated at checkout with a stored VAT ID: keep the note when that same ID is re-entered, without refunding.
    already_reverse_charged = !@chargeable.taxed_by_gumroad? && stored_vat_id?(submitted_vat_id)
    business_vat_id =
      if refundable_vat_id
        refundable_vat_id
      elsif already_reverse_charged
        @chargeable.purchase_sales_tax_info.business_vat_id
      elsif submitted_vat_id && InvoicePresenter::FormInfo::BUSINESS_ID_COUNTRY_CODES.include?(selected_country_code)
        submitted_vat_id
      end
    business_vat_id_country_code = selected_country_code if business_vat_id.present? && refundable_vat_id.blank? && !already_reverse_charged
    show_reverse_charge_note = (refundable_vat_id.present? || already_reverse_charged) if business_vat_id.present?

    invoice_presenter = InvoicePresenter.new(
      @chargeable,
      address_fields:,
      additional_notes: invoice_params[:additional_notes]&.strip,
      business_vat_id:,
      business_vat_id_country_code:,
      show_reverse_charge_note:,
      business_name: invoice_params[:business_name]&.strip.presence
    )

    begin
      if refundable_vat_id
        tax_refunded = @chargeable.refund_gumroad_taxes!(
          refunding_user_id: logged_in_user&.id,
          note: address_fields.to_json,
          business_vat_id: refundable_vat_id
        )
        if !tax_refunded
          # An already-refunded / nothing-left VAT state is expected here (the buyer may
          # regenerate the invoice after their VAT was refunded) and must not block invoice
          # generation, so filter out that specific message. Any other refund error is real
          # and should stop the flow with a visible explanation.
          blocking_messages = @chargeable.errors.full_messages - [Purchase::Refundable::NO_TAX_TO_REFUND_ERROR_MESSAGE]
          if blocking_messages.any?
            return redirect_to new_purchase_invoice_path(@purchase.external_id, email: invoice_params[:email]), alert: blocking_messages.to_sentence
          end
        end
      end

      invoice_html = render_to_string(locals: { invoice_presenter: }, formats: [:pdf], layout: false)
      pdf = PDFKit.new(invoice_html, page_size: "Letter").to_pdf
      s3_obj = @chargeable.upload_invoice_pdf(pdf)

      message = +"The invoice will be downloaded automatically."
      if refundable_vat_id
        notice =
          if @chargeable.purchase_sales_tax_info.present? &&
             (Compliance::Countries::GST_APPLICABLE_COUNTRY_CODES.include?(@chargeable.purchase_sales_tax_info.country_code) ||
             Compliance::Countries::IND.alpha2 == @chargeable.purchase_sales_tax_info.country_code)
            "GST has also been refunded."
          elsif @chargeable.purchase_sales_tax_info.present? &&
                Compliance::Countries::CAN.alpha2 == @chargeable.purchase_sales_tax_info.country_code
            "QST has also been refunded."
          elsif @chargeable.purchase_sales_tax_info.present? &&
            Compliance::Countries::MYS.alpha2 == @chargeable.purchase_sales_tax_info.country_code
            "Service tax has also been refunded."
          elsif @chargeable.purchase_sales_tax_info.present? &&
            Compliance::Countries::JPN.alpha2 == @chargeable.purchase_sales_tax_info.country_code
            "CT has also been refunded."
          else
            "VAT has also been refunded."
          end
        message << " " << notice
      end
      flash[:invoice_file_url] = s3_obj.presigned_url(:get, expires_in: SignedUrlHelper::SIGNED_S3_URL_VALID_FOR_MAXIMUM.to_i)
      redirect_to new_purchase_invoice_path(@purchase.external_id, email: invoice_params[:email]), notice: message
    rescue StandardError => e
      Rails.logger.error("Chargeable #{@chargeable.class.name} (#{@chargeable.external_id}) invoice generation failed due to: #{e.inspect}")
      Rails.logger.error(e.message)
      Rails.logger.error(e.backtrace.join("\n"))

      redirect_to new_purchase_invoice_path(@purchase.external_id, email: invoice_params[:email]), alert: "Sorry, something went wrong."
    end
  end

  def new
    set_meta_tag(title: "Generate invoice")

    render inertia: "Purchases/Invoices/New", props: {
      form_data: -> { new_invoice_presenter.invoice_generation_form_data_props },
      form_metadata: -> { new_invoice_presenter.invoice_generation_form_metadata_props },
      # Not an optional prop: the redirect from create lands on this render, which consumes the
      # flash, so the URL must go out with it. An optional prop is only sent when the request
      # names it, and a browser does not always repeat the partial-reload headers on the
      # redirected request; a plain render that consumed the flash would then lose the URL and
      # the PDF would never download.
      invoice_file_url: flash[:invoice_file_url],
      payment_id: @purchase.external_id,
      payments: -> { payment_options },
    }
  end

  private
    # Every payment shares the confirmed email byte-for-byte (see Purchase#invoiceable_charges),
    # so switching between them never re-triggers require_email_confirmation.
    def payment_options
      payments = @purchase.invoiceable_charges
      return [] unless payments.size > 1 && payments.include?(@purchase)

      payments.map do |payment|
        charge_info = ReceiptPresenter::ChargeInfo.new(Charge::Chargeable.find_by_purchase_or_charge!(purchase: payment), for_email: false)
        {
          id: payment.external_id,
          label: "#{charge_info.formatted_created_at} · #{charge_info.formatted_total_transaction_amount}",
          url: new_purchase_invoice_path(payment.external_id, email: payment.email),
        }
      end
    end

    # Older builds kept a presigned invoice URL in the session under one key per payment and only
    # deleted it when that payment's page was reopened with the invoice_file_url partial reload.
    # Every generation that was not followed by that reload left another ~424-byte URL in the
    # cookie, and about five of them push past Rails' 4096-byte cookie limit, which raises
    # ActionDispatch::Cookies::CookieOverflow on every request that writes the session afterwards.
    # The URL now travels in the flash and is consumed by the next render, but a buyer whose cookie
    # already holds those keys keeps overflowing until they are dropped, so drop them on the way in.
    def drop_stale_invoice_file_url_session_keys
      session.keys.select { |key| key.start_with?(LEGACY_INVOICE_FILE_URL_SESSION_KEY_PREFIX) }.each { |key| session.delete(key) }
    end

    def new_invoice_presenter
      buyer = logged_in_user if logged_in_user && logged_in_user.id == @chargeable.purchaser&.id
      @_new_invoice_presenter ||= InvoicePresenter.new(@chargeable, buyer:)
    end

    def invoice_params
      params.permit(:email, :vat_id, :business_name, :additional_notes, address_fields: [:full_name, :street_address, :city, :state, :zip_code, :country_code])
    end

    def set_chargeable
      @chargeable = Charge::Chargeable.find_by_purchase_or_charge!(purchase: @purchase)
      # A Charge only exposes buyer details (full_name, address, etc.) through its
      # first purchase in a successful state. If the buyer opens the invoice page in
      # the brief window before their purchase transitions to a successful state (or
      # after every purchase on the charge failed), those delegations raise because
      # there is no successful purchase to delegate to. Fall back to the purchase
      # itself, which carries the same buyer details and predates the Charge model.
      @chargeable = @purchase if @chargeable.is_a?(Charge) && @chargeable.successful_purchases.none?
    end

    def is_vat_id_valid?(raw_vat_id)
      return false unless raw_vat_id.present?
      country_code, state_code = @chargeable.purchase_sales_tax_info&.values_at(:country_code, :state_code) || [nil, nil]
      RegionalVatIdValidationService.new(raw_vat_id, country_code:, state_code:).process
    end

    def stored_vat_id?(raw_vat_id)
      stored_vat_id = @chargeable.purchase_sales_tax_info&.business_vat_id
      return false if raw_vat_id.blank? || stored_vat_id.blank?

      normalize = ->(id) { id.gsub(/[\s.-]/, "").upcase }
      normalize.(raw_vat_id) == normalize.(stored_vat_id)
    end

    def require_email_confirmation
      if ActiveSupport::SecurityUtils.secure_compare(@purchase.email, params[:email].to_s)
        return unless transferred_away?(@purchase)

        return deny_transferred_purchase(
          page_path: new_purchase_invoice_path(@purchase.external_id, email: params[:email]),
          confirm_path: confirm_purchase_invoice_path(@purchase.external_id)
        )
      end

      redirect_to confirm_purchase_invoice_path(@purchase.external_id), **(params[:email].blank? ? { warning: "Please enter the purchase's email address to generate the invoice." } : { alert: "Incorrect email address. Please try again." })
    end
end
