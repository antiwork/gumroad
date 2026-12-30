# frozen_string_literal: true

# A dispute that lives in a seller's own PayPal account, which Gumroad answers for the seller.
#
# Two things decide whether we may: the seller granted us dispute updates when they connected
# PayPal, and PayPal lists the action on the live case. We only ever send evidence. Accepting a
# claim, offering money and refunding stay with the seller.
#
# PayPal opens a case under review and asks the seller for evidence minutes or days later. The
# seller's window opens with the case, and our response waits for both: the end of that window and
# PayPal's request.
class PaypalDisputeCase
  FEATURE_FLAG = :submit_paypal_dispute_evidence
  UPDATE_SCOPE = "https://uri.paypal.com/services/disputes/update-seller"
  PROVIDE_EVIDENCE = "provide_evidence"
  PROVIDE_SUPPORTING_INFO = "provide_supporting_info"
  PROOF_OF_FULFILLMENT = "PROOF_OF_FULFILLMENT"
  # The types that fit our evidence, best first. PayPal refuses a type it did not ask for.
  EVIDENCE_TYPES = ["OTHER", PROOF_OF_FULFILLMENT].freeze
  TYPE_REFUSED = "EVIDENCE_TYPE_IS_NOT_ALLOWED"
  UNDER_REVIEW = "UNDER_REVIEW"
  # In these, PayPal waits for nothing from the seller. It may still ask later.
  SELLER_NOT_ASKED_STATUSES = [UNDER_REVIEW, "OPEN", "WAITING_FOR_BUYER_RESPONSE"].freeze
  # PayPal gives the seller at least this long, counted from the start of the case.
  RESPONSE_PERIOD = 10.days
  # Room between the end of the seller's window and PayPal's own deadline, for retries.
  DEADLINE_BUFFER = 2.days
  # A response that still fails this close to PayPal's deadline goes back to the seller.
  SELLER_TAKES_OVER = 1.day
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

  # PayPal has not asked for our evidence yet. The same call can succeed later.
  class NotAskedError < StandardError; end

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

    live = response.result
    # They are already handling it in PayPal.
    return false if seller_responded?(live)

    deadline = response_deadline(live)
    deadline.present? && DisputeEvidence.seller_response_due_at(Time.current) <= deadline - DEADLINE_BUFFER
  rescue => e
    ErrorNotifier.notify(e, context: { dispute_id: dispute.id })
    false
  end

  # True when waiting for the end of the seller's window would risk PayPal's deadline.
  def deadline_close?
    return false unless Feature.active?(FEATURE_FLAG) && connected?

    live = read_case!
    return false if evidence_types(live).empty?

    due_at = time(live, "seller_response_due_date")
    due_at.present? && due_at <= DEADLINE_BUFFER.from_now
  end

  def submit!(dispute_evidence)
    raise NotAcceptedError, "Responding to PayPal disputes is switched off." unless Feature.active?(FEATURE_FLAG)
    raise NotAcceptedError, "The PayPal account or dispute ID is missing." unless connected?

    live = read_case!
    # A lost response looks like a failure, so the case itself says whether an earlier attempt landed.
    return if already_sent?(live)

    status = value(live, "status")
    if evidence_types(live).any?
      send_evidence!(live, dispute_evidence)
    elsif SELLER_NOT_ASKED_STATUSES.include?(status)
      raise NotAskedError, "PayPal has not asked for evidence (status: #{status})." unless seller_responded?(live)

      send_supporting_info!(live, dispute_evidence)
    else
      raise NotAcceptedError.new("PayPal does not accept our response on this case (status: #{status}).", seller_must_respond: status != "RESOLVED")
    end
  rescue NotAcceptedError, NotAskedError
    raise
  rescue => e
    # Retry while there is time. After that, only the seller can still respond.
    raise unless live && deadline_near?(live)

    raise NotAcceptedError, "Our response still failed close to PayPal's deadline: #{e.message}"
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

    # PayPal's deadline for our response, or nil when we cannot respond. A case under review shows
    # none, before PayPal's request and also after a missed deadline. The earliest one it can have
    # then counts, which leaves out a case whose deadline has passed.
    def response_deadline(live)
      if evidence_types(live).any?
        time(live, "seller_response_due_date")
      elsif value(live, "status") == UNDER_REVIEW
        time(live, "create_time")&.+(RESPONSE_PERIOD)
      end
    end

    def deadline_near?(live)
      due_at = time(live, "seller_response_due_date")
      due_at.present? && due_at < SELLER_TAKES_OVER.from_now
    end

    def read_case!
      response = api.fetch_dispute(dispute_id:, merchant_account:)
      check!(response)
      response.result
    end

    def check!(response, seller_must_respond: true)
      return if api.successful_response?(response)

      status = response.status_code.to_i
      raise ChargeProcessorUnavailableError, "PayPal returned #{status} for dispute #{dispute.id}" if SubmitPaypalDisputeEvidenceJob.transient_status?(status)

      reason = [status, PaypalChargeProcessor.paypal_rejection_issue(response)].compact.join(" ")
      raise NotAcceptedError.new("PayPal refused the response (#{reason}).", seller_must_respond:)
    end

    # The SDK parses a body into a Hash or an OpenStruct, depending on the endpoint.
    def value(object, key)
      object.is_a?(Hash) ? object[key] : object&.[](key.to_sym)
    end

    def time(live, key) = value(live, key).presence&.in_time_zone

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

    # The types PayPal asks for that fit our evidence, best first.
    def evidence_types(live, tracked: false)
      return [] unless offered?(live, PROVIDE_EVIDENCE)

      requested = Array.wrap(value(live, "evidences")).filter_map do |entry|
        value(entry, "evidence_type") if value(entry, "source") == "REQUESTED_FROM_SELLER"
      end
      # Only proof of fulfillment takes a tracking number.
      types = tracked ? EVIDENCE_TYPES.reverse : EVIDENCE_TYPES
      types & requested
    end

    def send_evidence!(live, dispute_evidence)
      Dir.mktmpdir("paypal_dispute") do |dir|
        paths = write_documents(dispute_evidence, dir)
        notes = notes(dispute_evidence)
        tracking = tracking(dispute_evidence)
        response = nil
        evidence_types(live, tracked: tracking.present?).each do |evidence_type|
          response = provide_evidence(evidence_type, notes:, tracking:, paths:)
          # PayPal can refuse a type that the case asks for. It may still take the next one.
          break unless PaypalChargeProcessor.paypal_rejection_issue(response) == TYPE_REFUSED
        end
        check!(response)
      end
    end

    # The seller responded in PayPal themselves. PayPal may still take our record, and a refusal asks
    # nothing more of them.
    def send_supporting_info!(live, dispute_evidence)
      unless offered?(live, PROVIDE_SUPPORTING_INFO)
        raise NotAcceptedError.new("PayPal needs no response on this case.", seller_must_respond: false)
      end

      Dir.mktmpdir("paypal_dispute") do |dir|
        response = open_files(write_documents(dispute_evidence, dir)) do |files|
          api.provide_dispute_supporting_info(dispute_id:, merchant_account:, notes: notes(dispute_evidence), files:)
        end
        check!(response, seller_must_respond: false)
      end
    end

    def provide_evidence(evidence_type, notes:, tracking:, paths:)
      # One entry with everything: PayPal wants an item ID on each entry when there are several.
      evidence = {
        evidence_type:,
        evidence_info: (tracking if evidence_type == PROOF_OF_FULFILLMENT),
        notes:,
        documents: paths.map { |path| { name: File.basename(path) } },
      }.compact
      open_files(paths) do |files|
        api.provide_dispute_evidence(dispute_id:, merchant_account:, evidences: [evidence], files:)
      end
    end

    def open_files(paths)
      files = paths.map { |path| File.open(path) }
      yield files
    ensure
      files&.each(&:close)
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
      { tracking_info: [info.merge(tracking_number: number)] }
    end

    def notes(dispute_evidence)
      statement = statements(dispute_evidence).values.join(" ").squish
      lines = ["#{NOTES_HEADER} The attached response.pdf has the full details."]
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
