# frozen_string_literal: true

class Products::PdfStampingController < Sellers::BaseController
  BATCH_SIZE = 20
  PDF_BUDGET = 100

  def create
    authorize Link, :create?

    cursor = params[:cursor]
    if cursor.present? && !((cursor.is_a?(String) && cursor.match?(/\A[1-9]\d*\z/)) || (cursor.is_a?(Integer) && cursor.positive?))
      return head :bad_request
    end

    run_id = params[:run_id] || SecureRandom.hex(16)
    return head :bad_request unless run_id.is_a?(String) && run_id.match?(/\A[0-9a-f]{32}\z/)

    products = current_seller.products.visible.not_archived
      .joins(:product_files).merge(ProductFile.alive.pdf)
      .where("links.id > ?", cursor&.to_i || 0)
      .group("links.id").order("links.id ASC").limit(BATCH_SIZE + 1)
      .select("links.*, COUNT(*) AS pdf_count, MAX(product_files.id) AS last_pdf_id").to_a
    remaining = PDF_BUDGET
    page = products.first(BATCH_SIZE).take_while.with_index do |product, index|
      # A product must fit on one page or run in the background.
      remaining -= product.pdf_count
      index.zero? || remaining >= 0
    end
    counts = { stamped_count: 0, already_stamped_count: 0, unstampable_count: 0, products_changed: 0, products_failed: 0, products_queued: 0 }

    run = Product::PdfStampingRun.new(current_seller.id, run_id)
    run.start_page
    page.each do |product|
      pending = false
      through_file_id = product.last_pdf_id
      failed = false
      run.track(product.id)
      if product.pdf_count > PDF_BUDGET
        StampProductPdfsJob.perform_async(current_seller.id, product.id, through_file_id, run_id)
        pending = true
        counts[:products_queued] += 1
        next
      end

      result = Product::StampAllPdfs.new(product).perform(run_id:, through_file_id:)
      counts[:stamped_count] += result.stamped_count
      counts[:already_stamped_count] += result.already_stamped_count
      counts[:unstampable_count] += result.unstampable_count
      run.record_failure(skipped: result.unstampable_file_ids)
      pending = result.stamped_count.positive?
      counts[:products_changed] += 1 if pending
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotSaved, ActiveRecord::RecordNotFound => e
      failed = true
      ErrorNotifier.notify(e, product_id: product.id)
      counts[:products_failed] += 1
    ensure
      run.finish(product.id, failed:, through_file_id:) unless pending
    end

    run.finish_pages if products.size == page.size
    render json: counts.merge(
      run_id:, products_scanned: page.size,
      next_cursor: products.size > page.size ? page.last.id : nil,
    )
  end
end
