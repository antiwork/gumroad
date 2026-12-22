# frozen_string_literal: true

# Updates every live PDF on one product, including files outside the editor's current page.
# The normal ProductFile save keeps PaperTrail and cache invalidation, while the shared
# stampability check starts only one historical backfill after the transaction commits.
class Product::StampAllPdfs
  NOTIFIER_DELAY = 30.seconds

  Result = Struct.new(:stamped_file_ids, :already_stamped_file_ids, :unstampable_file_ids, keyword_init: true) do
    def unstampable_count
      unstampable_file_ids.size
    end

    def stamped_count
      stamped_file_ids.size
    end

    def already_stamped_count
      already_stamped_file_ids.size
    end
  end

  def initialize(product)
    @product = product
  end

  def perform(run_id: nil, through_file_id: nil)
    result = nil

    ActiveRecord::Base.transaction do
      @product.with_lock do
        changed_files = []
        already_stamped_files = []
        unstampable_file_ids = []

        files = @product.product_files.alive.pdf.in_order
        files = files.where(id: ..through_file_id) if through_file_id
        files.each do |file|
          if file.pdf_stamp_enabled?
            already_stamped_files << file
          elsif file.cannot_be_stamped?
            unstampable_file_ids << file.id
          else
            file.skip_individual_pdf_stamp_backfill = true
            file.update!(pdf_stamp_enabled: true)
            changed_files << file
          end
        end

        @product.invalidate_stale_product_files_archives!(for_files: changed_files) if changed_files.any?
        result = Result.new(stamped_file_ids: changed_files.map(&:external_id),
                            already_stamped_file_ids: already_stamped_files.map(&:external_id), unstampable_file_ids:)
        if changed_files.any?
          # Enqueue before commit: a Redis failure rolls the flag updates back, so a retry can
          # still request the backfill. The delay lets the committed rows reach replicas.
          args = [@product.id, false, true]
          args.push(@product.user_id, run_id, changed_files.map(&:id)) if run_id
          PdfUnstampableNotifierJob.perform_in(NOTIFIER_DELAY, *args)
        end
      end
    end

    result
  end
end
