# frozen_string_literal: true

class StampProductPdfsJob
  include Sidekiq::Job
  sidekiq_options queue: :long, retry: 5

  def perform(seller_id, product_id, through_file_id, run_id)
    product = Link.visible.not_archived.find_by(id: product_id, user_id: seller_id)
    return unless product

    Product::StampAllPdfs.new(product).perform(run_id:, through_file_id:)
  end
end
