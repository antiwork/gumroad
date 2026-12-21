# frozen_string_literal: true

class StampProductPdfsJob
  include Sidekiq::Job
  sidekiq_options queue: :long, retry: 5

  sidekiq_retries_exhausted do |job, _exception|
    seller_id, product_id, _, run_id = job.fetch("args")
    Product::PdfStampingRun.new(seller_id, run_id).finish(product_id, failed: true)
  end

  def perform(seller_id, product_id, through_file_id, run_id)
    product = Link.visible.not_archived.find_by(id: product_id, user_id: seller_id)
    result = Product::StampAllPdfs.new(product).perform(run_id:, through_file_id:) if product
    run = Product::PdfStampingRun.new(seller_id, run_id)
    run.record_failure(product_id) if result&.unstampable_count&.positive?
    # Changed products stay pending until their file checks finish.
    run.finish(product_id) unless result&.stamped_count&.positive?
  end
end
