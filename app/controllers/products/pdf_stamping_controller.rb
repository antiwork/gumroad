# frozen_string_literal: true

# A confirmed account-wide action processes a bounded page per request. The client follows the
# cursor until all live products with PDFs have been visited, so a large catalog cannot time out
# one request. Each product uses the same checked, one-backfill service as its Content tab action.
class Products::PdfStampingController < Sellers::BaseController
  BATCH_SIZE = 20

  def create
    authorize Link, :create?

    cursor = params[:cursor]
    if cursor.present? && !((cursor.is_a?(String) && cursor.match?(/\A[1-9]\d*\z/)) || (cursor.is_a?(Integer) && cursor.positive?))
      return head :bad_request
    end

    candidates = current_seller.links.alive.not_archived
      .joins(:product_files).merge(ProductFile.alive.pdf)
      .where("links.id > ?", cursor&.to_i || 0)
      .distinct.order("links.id ASC").limit(BATCH_SIZE + 1).to_a
    products = candidates.first(BATCH_SIZE)
    counts = { stamped_count: 0, already_stamped_count: 0, unstampable_count: 0, products_changed: 0 }

    products.each do |product|
      result = Product::StampAllPdfs.new(product).perform
      counts[:stamped_count] += result.stamped_count
      counts[:already_stamped_count] += result.already_stamped_count
      counts[:unstampable_count] += result.unstampable_count
      counts[:products_changed] += 1 if result.stamped_count.positive?
    end

    render json: counts.merge(
      products_scanned: products.size,
      next_cursor: candidates.size > BATCH_SIZE ? products.last.id : nil,
    )
  end
end
