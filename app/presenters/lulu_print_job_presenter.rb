# frozen_string_literal: true

# What the seller of a sale sees of a copy that Lulu prints and ships.
class LuluPrintJobPresenter
  include CurrencyHelper

  def initialize(job)
    @job = job
  end

  def props
    {
      id: job.external_id,
      # Which book of the bundle.
      name: job.purchase.is_bundle_purchase? ? job.base_variant.owning_product.name : nil,
      quantity: job.quantity,
      status:,
      # Until then a full refund cancels the copy.
      prints_at: job.submitted_at && (job.submitted_at + LuluPrintJob::PRODUCTION_DELAY).iso8601,
      tracking_url: job.tracking_url,
      cost: formatted_dollar_amount(job.quoted_cost_cents),
    }
  end

  private
    attr_reader :job

    def status
      case job.status
      when *LuluPrintJob::SHIPPED then "shipped"
      when *LuluPrintJob::NOT_PRINTED then "not_printed"
      when *LuluPrintJob::PRINTING then "printing"
      else job.stuck? ? "delayed" : "waiting"
      end
    end
end
