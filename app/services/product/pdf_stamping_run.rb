# frozen_string_literal: true

class Product::PdfStampingRun
  RETENTION = 7.days
  PAGE_TIMEOUT = 30.minutes

  def initialize(seller_id, run_id)
    @seller_id = seller_id
    @run_id = run_id
    @key = RedisKey.pdf_stamping_summary(seller_id, run_id)
  end

  # A closed browser may never request the last page.
  def start_page = $redis.set("#{@key}:open", "1", ex: PAGE_TIMEOUT.to_i)
  def finish_pages = $redis.del("#{@key}:open")

  def track(product_id)
    $redis.multi do |redis|
      redis.sadd("#{@key}:pending", product_id)
      redis.expire("#{@key}:pending", RETENTION.to_i)
    end
  end

  def record_failure(checked: [], skipped: [])
    return if checked.empty? && skipped.empty?

    $redis.multi do |redis|
      { checked: checked, skipped: skipped }.each do |kind, ids|
        next if ids.empty?

        redis.sadd("#{@key}:#{kind}", ids)
        redis.expire("#{@key}:#{kind}", RETENTION.to_i)
      end
    end
    schedule_summary
  end

  def finish(product_id, failed: false, through_file_id: nil)
    if failed
      # The transaction rolled back. Only the disabled files in this batch still need an update.
      files = ProductFile.alive.pdf.where(link_id: product_id).where.not(id: ProductFile.pdf_stamp_enabled)
      files = files.where(id: ..through_file_id) if through_file_id
      record_failure(skipped: files.ids)
    end
    $redis.srem("#{@key}:pending", product_id)
  end

  def pending?
    $redis.exists?("#{@key}:open") || $redis.scard("#{@key}:pending").positive?
  end

  # Turning stamping off resolves a failed check. Skipped files never had it turned on.
  def failed_ids
    checked = $redis.smembers("#{@key}:checked").map(&:to_i)
    skipped = $redis.smembers("#{@key}:skipped").map(&:to_i)
    files = ProductFile.alive.pdf
    checks = files.where(id: checked).pdf_stamp_enabled.where(stampable_pdf: [false, nil])
    updates = files.where(id: skipped).where.not(id: ProductFile.pdf_stamp_enabled.where(stampable_pdf: true))
    checks.or(updates).distinct.pluck(:link_id)
  end

  private
    def schedule_summary
      return unless $redis.set(@key, "1", nx: true, ex: RETENTION.to_i)

      begin
        PdfStampingSummaryJob.perform_in(PdfStampingSummaryJob::CHECK_INTERVAL, @seller_id, @run_id)
      rescue StandardError
        $redis.del(@key)
        raise
      end
    end
end
