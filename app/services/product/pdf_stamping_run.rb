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

  def record_failure(product_id)
    $redis.multi do |redis|
      redis.sadd("#{@key}:failed", product_id)
      redis.expire("#{@key}:failed", RETENTION.to_i)
    end
    schedule_summary
  end

  def finish(product_id, failed: false)
    record_failure(product_id) if failed
    $redis.srem("#{@key}:pending", product_id)
  end

  def pending?
    $redis.exists?("#{@key}:open") || $redis.scard("#{@key}:pending").positive?
  end

  def failed_ids = $redis.smembers("#{@key}:failed").map(&:to_i)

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
