# frozen_string_literal: true

module PdfStampingService::StampForPurchase
  extend self

  def perform!(purchase)
    product = purchase.link
    return unless product.has_stampable_pdfs?

    url_redirect = UrlRedirect.find(purchase.url_redirect.id)
    product_files_to_stamp = find_products_to_stamp(product, url_redirect)

    results = Set.new
    product_files_to_stamp.each do |product_file|
      results << process_product_file(url_redirect:, product_file:, watermark_text: purchase.email)
    end

    failed_results = results.reject(&:success?)
    if failed_results.none?
      # The row was loaded before the stamp. A click during the stamp sets the notify bit
      # on the current row; writing this object's flags back would clear it.
      mark_stamping_done!(url_redirect)
      true
    else
      debug_info = failed_results.map do |result|
        "File #{result.product_file_id}: #{result.error[:class]}: #{result.error[:message]}"
      end.join("\n")
      raise PdfStampingService::Error, "Failed to stamp #{failed_results.size} file(s) for purchase #{purchase.id} - #{debug_info}"
    end
  end

  private
    def mark_stamping_done!(url_redirect)
      bit = UrlRedirect.flag_mapping.fetch("flags").fetch(:is_done_pdf_stamping).to_i
      UrlRedirect.where(id: url_redirect.id).update_all(
        ["flags = COALESCE(flags, 0) | ?, updated_at = ?", bit, Time.current]
      )
    end

    # stampable_pdf is a nullable column: nil means the stamping check has not reached this file
    # yet, so both true and nil have to stay. `where.not(stampable_pdf: false)` cannot say that:
    # MySQL compares NULL to FALSE as NULL, so it drops every unchecked file and a stamp-enabled
    # PDF would never get its copy.
    def find_products_to_stamp(product, url_redirect)
      product.product_files
        .alive
        .pdf
        .pdf_stamp_enabled
        .where(stampable_pdf: [true, nil])
        .where.not(id: url_redirect.alive_stamped_pdfs.select(:product_file_id))
    end

    def process_product_file(url_redirect:, product_file:, watermark_text:)
      stamped_pdf_url = stamp_and_upload!(product_file:, watermark_text:)
      # A file the stamping check flagged unstampable has no copy to make, and stamp_and_upload!
      # says so with nil. Creating a StampedPdf for that nil raised RecordInvalid, which no rescue
      # here covers: it burned the job's retries, so is_done_pdf_stamping was never written and the
      # purchase waited on a stamp that could never happen. The file is done, not failed.
      return OpenStruct.new(success?: true) if stamped_pdf_url.blank?

      url_redirect.stamped_pdfs.create!(product_file:, url: stamped_pdf_url)
      OpenStruct.new(success?: true)
    rescue *PdfStampingService::ERRORS_TO_RESCUE => error
      OpenStruct.new(
        success?: false,
        product_file_id: product_file.id,
        error: {
          class: error.class.name,
          message: error.message
        }
      )
    end

    def stamp_and_upload!(product_file:, watermark_text:)
      return if product_file.cannot_be_stamped?

      stamped_pdf_path = PdfStampingService::Stamp.perform!(product_file:, watermark_text:)
      PdfStampingService::UploadToS3.perform!(product_file:, stamped_pdf_path:)
    ensure
      File.unlink(stamped_pdf_path) if File.exist?(stamped_pdf_path.to_s)
    end
end
