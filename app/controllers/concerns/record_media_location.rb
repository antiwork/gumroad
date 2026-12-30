# frozen_string_literal: true

module RecordMediaLocation
  private
    def record_media_location(params)
      return false if params[:url_redirect_id].blank? || params[:product_file_id].blank? || params[:location].blank?
      # platform is client-supplied and only the model's inclusion validation guards it, so an
      # unknown value would reach update! as a 500 instead of a { success: false }.
      return false unless Platform.all.include?(params[:platform])

      url_redirect_id = ObfuscateIds.decrypt(params[:url_redirect_id])
      # A malformed ciphertext decrypts to nil, which reached update! and raised on the
      # presence validation instead of returning { success: false }.
      return false if url_redirect_id.blank?
      purchase_id = params[:purchase_id].present? ? ObfuscateIds.decrypt(params[:purchase_id]) : UrlRedirect.find(url_redirect_id).try(:purchase).try(:id)
      product_id = Purchase.find_by(id: purchase_id).try(:link).try(:id)
      return false if product_id.blank? || purchase_id.blank?

      consumed_at = params[:consumed_at].present? ? parse_consumed_at(params[:consumed_at]) : Time.current
      # An unparseable consumed_at parsed to nil and raised on the `>` comparison below; an
      # out-of-range one raised ArgumentError. Both answer { success: false } instead.
      return false if consumed_at.nil?
      product_file = ProductFile.find(ObfuscateIds.decrypt(params[:product_file_id]))
      return false unless product_file.consumable?
      epub_cfi = product_file.epub? ? params[:epub_cfi].presence : nil
      return false if epub_cfi.present? && !MediaLocation.valid_epub_cfi?(epub_cfi)
      return false if epub_cfi.present? && !MediaLocation.valid_epub_percentage?(params[:location])

      media_location = MediaLocation.find_or_initialize_by(url_redirect_id:,
                                                           purchase_id:,
                                                           product_file_id: product_file.id,
                                                           product_id:,
                                                           platform: params[:platform])
      return false unless media_location.new_record? || consumed_at > media_location.consumed_at

      media_location.update!(
        location: params[:location],
        epub_cfi:,
        consumed_at:
      )

      true
    end

    def parse_consumed_at(value)
      Time.zone.parse(value.to_s)
    rescue ArgumentError
      nil
    end
end
