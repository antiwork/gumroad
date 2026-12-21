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

    products = current_seller.products.visible.not_archived
      .joins(:product_files).merge(ProductFile.alive.pdf)
      .where("links.id > ?", cursor&.to_i || 0)
      .group("links.id").order("links.id ASC").limit(BATCH_SIZE + 1)
      .select("links.*, COUNT(*) AS pdf_count").to_a
    remaining = PDF_BUDGET
    page = products.first(BATCH_SIZE).take_while.with_index do |product, index|
      # Keep a product in one transaction, even if it needs a page of its own.
      remaining -= product.pdf_count
      index.zero? || remaining >= 0
    end
    counts = { stamped_count: 0, already_stamped_count: 0, unstampable_count: 0, products_changed: 0, products_failed: 0 }

    page.each do |product|
      result = Product::StampAllPdfs.new(product).perform(account_wide: true)
      counts[:stamped_count] += result.stamped_count
      counts[:already_stamped_count] += result.already_stamped_count
      counts[:unstampable_count] += result.unstampable_count
      counts[:products_changed] += 1 if result.stamped_count.positive?
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotSaved, ActiveRecord::RecordNotFound => e
      ErrorNotifier.notify(e, product_id: product.id)
      counts[:products_failed] += 1
    end

    render json: counts.merge(
      products_scanned: page.size,
      next_cursor: products.size > page.size ? page.last.id : nil,
    )
  end
end
