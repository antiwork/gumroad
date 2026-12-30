# frozen_string_literal: true

module CreateConsumptionEvent
  # The other types (downloads, archive downloads, download-page views) are written server-side as
  # they happen. Nothing checks the posted file or purchase against the url_redirect, so accepting
  # them here would let anyone with a file's external id inflate its download counts.
  CLIENT_EVENT_TYPES = [
    ConsumptionEvent::EVENT_TYPE_LISTEN,
    ConsumptionEvent::EVENT_TYPE_READ,
    ConsumptionEvent::EVENT_TYPE_WATCH,
  ].freeze

  private
    def create_consumption_event!(params)
      return false if params[:url_redirect_id].blank? || CLIENT_EVENT_TYPES.exclude?(params[:event_type])
      # platform is client-supplied and only the model's inclusion validation guards it, so an
      # unknown value would reach create! as a 500 instead of a { success: false }.
      return false unless Platform.all.include?(params[:platform])

      url_redirect_id = ObfuscateIds.decrypt(params[:url_redirect_id])
      # A malformed ciphertext decrypts to nil, which fails the model's presence validation the same way.
      return false if url_redirect_id.blank?
      product_file_id = ObfuscateIds.decrypt(params[:product_file_id]) if params[:product_file_id].present?
      # The purchase comes from the redirect itself. Taking a posted purchase_id on trust let anyone
      # write access-log rows (which dispute evidence reads) against a purchase they do not hold.
      url_redirect = UrlRedirect.find_by(id: url_redirect_id)
      return false if url_redirect.blank?
      purchase_id = url_redirect.purchase_id
      return false if params[:purchase_id].present? && ObfuscateIds.decrypt(params[:purchase_id]) != purchase_id
      product_id = Purchase.find_by(id: purchase_id)&.link_id
      consumed_at = params[:consumed_at].present? ? parse_consumed_at(params[:consumed_at]) : Time.current
      # An unparseable consumed_at parsed to nil and an out-of-range one raised ArgumentError;
      # both reached create! as a 500 instead of { success: false }.
      return false if consumed_at.nil?

      ConsumptionEvent.create_event!(
        event_type: params[:event_type],
        platform: params[:platform],
        url_redirect_id:,
        product_file_id:,
        purchase_id:,
        product_id:,
        consumed_at:,
        ip_address: request.remote_ip,
      )
      true
    end

    def parse_consumed_at(value)
      Time.zone.parse(value.to_s)
    rescue ArgumentError
      nil
    end
end
