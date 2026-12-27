# frozen_string_literal: true

# A dispute that lives in a seller's own PayPal account, which Gumroad answers for the seller.
#
# Two things decide whether we may: the seller granted us dispute updates when they connected
# PayPal, and PayPal lists the action on the live case. We only ever send evidence. Accepting a
# claim, offering money and refunding stay with the seller.
class PaypalDisputeCase
  FEATURE_FLAG = :submit_paypal_dispute_evidence
  UPDATE_SCOPE = "https://uri.paypal.com/services/disputes/update-seller"
  PROVIDE_EVIDENCE = "provide_evidence"
  PROVIDE_SUPPORTING_INFO = "provide_supporting_info"
  # Room between the end of the seller's window and PayPal's own deadline, for retries.
  DEADLINE_BUFFER = 2.days
  # PayPal rejects longer notes whole.
  MAX_NOTES_LENGTH = 2_000
  MAX_STATEMENT_LENGTH = 700
  NOTES_HEADER = "Gumroad, the seller's checkout platform, sends this response for the seller."
  FILE_EXTENSIONS = { "image/jpeg" => "jpg", "image/png" => "png", "application/pdf" => "pdf" }.freeze
  # PayPal's carrier codes; any other carrier goes as OTHER with its name.
  CARRIERS = %w[USPS UPS FEDEX DHL].freeze

  # PayPal will not take our response. Retrying cannot change that, so the seller has to know.
  class NotAcceptedError < ChargeProcessorInvalidRequestError
    def initialize(message, seller_must_respond: true)
      @seller_must_respond = seller_must_respond
      super(message)
    end

    def seller_must_respond? = @seller_must_respond
  end

  # Scopes the seller granted us, from PayPal's merchant-integration response. Empty when unreadable.
  def self.granted_scopes(details)
    return [] unless details.is_a?(Hash)

    Array.wrap(details["oauth_integrations"]).grep(Hash)
         .flat_map { |integration| Array.wrap(integration["oauth_third_party"]).grep(Hash) }
         .select { |grant| grant["partner_client_id"] == PAYPAL_PARTNER_CLIENT_ID }
         .flat_map { |grant| Array.wrap(grant["scopes"]) }
  end

  def initialize(dispute)
    @dispute = dispute
    @purchases = dispute.purchases.compact
    @merchant_account = purchases.first&.merchant_account
  end

  # Asked before we open the seller's evidence window, because that window promises a response.
  # Anything we cannot confirm is a no: the seller then gets the notice that tells them to respond.
  def can_respond?
    return false unless Feature.active?(FEATURE_FLAG)
    return false unless connected? && update_granted?

    response = api.fetch_dispute(dispute_id:, merchant_account:)
    return false unless api.successful_response?(response)

    offered?(response.result, PROVIDE_EVIDENCE) && time_for_seller_window?(response.result)
  rescue => e
    ErrorNotifier.notify(e, context: { dispute_id: dispute.id })
    false
  end

  def submit!(dispute_evidence)
    raise NotAcceptedError, "Responding to PayPal disputes is switched off." unless Feature.active?(FEATURE_FLAG)
    raise NotAcceptedError, "The PayPal account or dispute ID is missing." unless connected?

    live = read_case!
    # A lost response looks like a failure, so the case itself says whether an earlier attempt landed.
    return if already_sent?(live)

    if offered?(live, PROVIDE_EVIDENCE)
      send_evidence!(dispute_evidence)
    elsif offered?(live, PROVIDE_SUPPORTING_INFO)
      # The case moved to review during the seller's window. PayPal still takes a note.
      check!(api.provide_dispute_supporting_info(dispute_id:, merchant_account:, notes: notes(dispute_evidence, attachment: false)))
    else
      raise NotAcceptedError.new(
        "PayPal does not accept a response on this case (status: #{value(live, "status")}).",
        seller_must_respond: !(value(live, "status") == "RESOLVED" || seller_responded?(live))
      )
    end
  end

  private
    attr_reader :dispute, :purchases, :merchant_account

    def dispute_id = dispute.charge_processor_dispute_id

    def api
      @_api ||= PaypalRestApi.new
    end

    def connected?
      dispute_id.present? &&
        merchant_account.present? &&
        merchant_account.is_a_paypal_connect_account? &&
        merchant_account.charge_processor_merchant_id.present?
    end

    def update_granted?
      response = PaypalIntegrationRestApi
        .new(dispute.seller, authorization_header: PaypalPartnerRestCredentials.new.auth_token)
        .get_merchant_account_by_merchant_id(merchant_account.charge_processor_merchant_id)
      response.success? && self.class.granted_scopes(response.parsed_response).include?(UPDATE_SCOPE)
    end

    def time_for_seller_window?(live)
      due_at = value(live, "seller_response_due_date")
      due_at.present? && DisputeEvidence.seller_response_due_at(Time.current) <= Time.zone.parse(due_at) - DEADLINE_BUFFER
    end

    def read_case!
      response = api.fetch_dispute(dispute_id:, merchant_account:)
      check!(response)
      response.result
    end

    def check!(response)
      return if api.successful_response?(response)

      status = response.status_code.to_i
      raise ChargeProcessorUnavailableError, "PayPal returned #{status} for dispute #{dispute.id}" if SubmitPaypalDisputeEvidenceJob.transient_status?(status)

      raise NotAcceptedError, "PayPal refused the response (#{status})."
    end

    # The SDK parses a body into a Hash or an OpenStruct, depending on the endpoint.
    def value(object, key)
      object.is_a?(Hash) ? object[key] : object&.[](key.to_sym)
    end

    def offered?(live, action)
      Array.wrap(value(live, "links")).any? { |link| value(link, "rel") == action }
    end

    def already_sent?(live)
      entries = Array.wrap(value(live, "evidences")) + Array.wrap(value(live, "supporting_info"))
      entries.any? { |entry| value(entry, "notes").to_s.start_with?(NOTES_HEADER) }
    end

    def seller_responded?(live)
      Array.wrap(value(live, "evidences")).any? { |entry| value(entry, "source") == "SUBMITTED_BY_SELLER" }
    end

    def send_evidence!(dispute_evidence)
      Dir.mktmpdir("paypal_dispute") do |dir|
        paths = write_documents(dispute_evidence, dir)
        files = paths.map { |path| File.open(path) }
        evidences = [
          {
            evidence_type: "OTHER",
            notes: notes(dispute_evidence, attachment: true),
            documents: paths.map { |path| { name: File.basename(path) } },
          },
          tracking(dispute_evidence),
        ].compact
        check!(api.provide_dispute_evidence(dispute_id:, merchant_account:, evidences:, files:))
      ensure
        files&.each(&:close)
      end
    end

    def write_documents(dispute_evidence, dir)
      response_path = File.join(dir, "response.pdf")
      File.binwrite(response_path, response_pdf(dispute_evidence))

      attachments = {
        "receipt" => dispute_evidence.receipt_image,
        "refund-policy" => dispute_evidence.policy_image,
        "customer-communication" => dispute_evidence.customer_communication_file,
      }.select { |_, attachment| attachment.attached? }
      [response_path] + attachments.map do |name, attachment|
        File.join(dir, "#{name}.#{FILE_EXTENSIONS.fetch(attachment.content_type)}").tap do |path|
          File.binwrite(path, attachment.download)
        end
      end
    end

    def tracking(dispute_evidence)
      number = dispute_evidence.shipping_tracking_number
      carrier = dispute_evidence.shipping_carrier
      return if number.blank? || carrier.blank?

      code = carrier.upcase
      info = CARRIERS.include?(code) ? { carrier_name: code } : { carrier_name: "OTHER", carrier_name_other: carrier }
      { evidence_type: "PROOF_OF_FULFILLMENT", evidence_info: { tracking_info: [info.merge(tracking_number: number)] } }
    end

    def notes(dispute_evidence, attachment:)
      header = attachment ? "#{NOTES_HEADER} The attached response.pdf has the full details." : NOTES_HEADER
      statement = statements(dispute_evidence).values.join(" ").squish
      lines = [header]
      lines << "Seller's statement: #{statement.truncate(MAX_STATEMENT_LENGTH)}" if statement.present?
      room = MAX_NOTES_LENGTH - lines.join("\n").length - 1
      lines << SubmitPaypalDisputeEvidenceJob.evidence_notes(purchases, max_length: room)
      lines.compact.join("\n")
    end

    def statements(dispute_evidence)
      {
        "Why the seller should win" => dispute_evidence.reason_for_winning,
        "Cancellation" => dispute_evidence.cancellation_rebuttal,
        "Why the seller did not refund" => dispute_evidence.refund_refusal_explanation,
      }.compact_blank
    end

    def response_pdf(dispute_evidence)
      facts = {
        "Buyer" => [dispute_evidence.customer_name, dispute_evidence.customer_email].compact_blank.join(", "),
        "Buyer's IP address at purchase" => dispute_evidence.customer_purchase_ip,
        "Purchased" => dispute_evidence.purchased_at&.utc&.strftime("%Y-%m-%d %H:%M:%S UTC"),
        "Product" => dispute_evidence.product_description,
        **statements(dispute_evidence),
        "Access to the product" => dispute_evidence.access_activity_log,
        "Refund policy" => dispute_evidence.refund_policy_disclosure,
        "Cancellation policy" => dispute_evidence.cancellation_policy_disclosure,
        "Shipping address" => dispute_evidence.shipping_address,
        "Shipped" => dispute_evidence.shipped_at&.utc&.strftime("%Y-%m-%d"),
        "Tracking" => [dispute_evidence.shipping_carrier, dispute_evidence.shipping_tracking_number].compact_blank.join(" "),
        "Other records" => dispute_evidence.uncategorized_text,
      }.compact_blank
      # Without break-word, one long link runs off the page and shrinks the text of the whole document.
      sections = facts.map do |title, text|
        "<h2>#{ERB::Util.html_escape(title)}</h2><p style=\"white-space: pre-wrap; word-wrap: break-word\">#{ERB::Util.html_escape(text)}</p>"
      end
      html = <<~HTML
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"></head>
        <body style="font-family: sans-serif; font-size: 14px">
        <h1>Response to PayPal dispute #{ERB::Util.html_escape(dispute_id)}</h1>
        <p>#{ERB::Util.html_escape(NOTES_HEADER)}</p>
        #{sections.join("\n")}
        </body></html>
      HTML
      PDFKit.new(html, page_size: "Letter").to_pdf
    end
end
