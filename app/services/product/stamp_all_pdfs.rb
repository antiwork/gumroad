# frozen_string_literal: true

# Updates every live PDF on one product, including files outside the editor's current page.
# The normal ProductFile save keeps PaperTrail and cache invalidation, while the shared
# stampability check starts only one historical backfill after the transaction commits.
class Product::StampAllPdfs
  Result = Struct.new(:stamped_file_ids, :already_stamped_count, :unstampable_count, keyword_init: true) do
    def stamped_count
      stamped_file_ids.size
    end
  end

  def initialize(product)
    @product = product
  end

  def perform
    result = nil
    known_stampable_changed = false

    ActiveRecord::Base.transaction do
      @product.with_lock do
        changed_files = []
        already_stamped_count = 0
        unstampable_count = 0

        @product.product_files.alive.pdf.in_order.each do |file|
          if file.pdf_stamp_enabled?
            already_stamped_count += 1
          elsif file.cannot_be_stamped?
            unstampable_count += 1
          else
            file.skip_individual_pdf_stamp_backfill = true
            file.update!(pdf_stamp_enabled: true)
            changed_files << file
          end
        end

        @product.invalidate_stale_product_files_archives!(for_files: changed_files) if changed_files.any?
        known_stampable_changed = changed_files.any? { _1.stampable_pdf == true }
        result = Result.new(stamped_file_ids: changed_files.map(&:external_id), already_stamped_count:, unstampable_count:)
      end
    end

    PdfUnstampableNotifierJob.perform_in(5.seconds, @product.id, false, known_stampable_changed) if result.stamped_count.positive?
    result
  end
end
