# frozen_string_literal: true

require "spec_helper"

describe StampPdfForPurchaseJob do
  let(:seller) { create(:named_seller) }
  let(:product) { create(:product, user: seller) }
  let(:purchase) { create(:purchase, link: product, seller: seller) }

  before do
    allow(PdfStampingService).to receive(:stamp_for_purchase!)
  end

  it "performs the job" do
    described_class.new.perform(purchase.id)
    expect(PdfStampingService).to have_received(:stamp_for_purchase!).with(purchase)
  end

  # until_executed holds the lock from enqueue to the end of the stamp. A worker killed in that
  # window (deploy, SIGKILL) never runs the gem's death handler, so without a TTL the lock and its
  # LOCKED hash stay forever and every later enqueue for the purchase returns a nil jid.
  it "pairs until_executed with a positive bounded lock ttl" do
    options = described_class.sidekiq_options

    expect(options["lock"].to_s).to eq("until_executed")
    expect(options["unique_across_queues"]).to be(true)
    expect(options["lock_ttl"]).to eq(described_class::LOCK_TTL.to_i)
    expect(options["lock_ttl"]).to be_positive
  end

  # The initializer disables SidekiqUniqueJobs in test, so this runs the installed client
  # middleware and its Lua scripts against the test Redis for real.
  context "with the unique lock enabled" do
    around do |example|
      SidekiqUniqueJobs.use_config(enabled: true) do
        Sidekiq::Testing.server_middleware { |chain| chain.add SidekiqUniqueJobs::Middleware::Server }
        example.run
      ensure
        Sidekiq::Testing.server_middleware { |chain| chain.remove SidekiqUniqueJobs::Middleware::Server }
      end
    end

    def pttl(redis_key)
      Sidekiq.redis { |conn| conn.pttl(redis_key) }
    end

    def lock_held?(key)
      Sidekiq.redis { |conn| conn.exists(key.digest, key.locked) }.positive?
    end

    it "expires a lock stranded by a worker killed mid-stamp so the purchase can be stamped again" do
      expect(described_class.perform_async(purchase.id)).to be_present
      job = described_class.jobs.last
      key = SidekiqUniqueJobs::Key.new(job["lock_digest"])

      expect(job["lock_ttl"]).to eq(described_class::LOCK_TTL.to_i)
      [key.digest, key.locked].each do |redis_key|
        expect(pttl(redis_key)).to be_between((described_class::LOCK_TTL - 1.minute).in_milliseconds, described_class::LOCK_TTL.in_milliseconds)
      end

      # A killed worker leaves the lock behind and drops the job. Every later enqueue is then
      # rejected: perform_async returns nil and nothing is queued.
      Sidekiq::Queues.delete_for(job["jid"], job["queue"], described_class.name)
      expect(described_class.jobs).to be_empty
      3.times { expect(described_class.perform_async(purchase.id)).to be_nil }

      # Redis expiry is wall-clock; re-issue the PEXPIRE with a 1ms deadline to stand in for it.
      Sidekiq.redis { |conn| [key.digest, key.locked, key.info].each { |redis_key| conn.pexpire(redis_key, 1) } }
      Timeout.timeout(2) { sleep 0.005 while lock_held?(key) }

      expect(described_class.perform_async(purchase.id)).to be_present
      expect(described_class.jobs.size).to eq(1)
    end
  end

  it "locks by purchase id across the long and critical queues" do
    long_job = { "class" => described_class.name, "queue" => "long", "args" => [purchase.id] }
    critical_job = { "class" => described_class.name, "queue" => "critical", "args" => [purchase.id, true] }
    long_job["lock_args"] = SidekiqUniqueJobs::LockArgs.call(long_job)
    critical_job["lock_args"] = SidekiqUniqueJobs::LockArgs.call(critical_job)

    expect(long_job["lock_args"]).to eq([purchase.id])
    expect(critical_job["lock_args"]).to eq([purchase.id])
    expect(SidekiqUniqueJobs::LockDigest.call(long_job)).to eq(SidekiqUniqueJobs::LockDigest.call(critical_job))
    expect(described_class.sidekiq_options["unique_across_queues"]).to be(true)
  end

  it "enqueues files ready email when the buyer asked to be notified while a checkout stamp was already queued" do
    purchase.create_url_redirect!
    PdfStampingService.request_buyer_notification!(purchase.id)

    expect do
      described_class.new.perform(purchase.id)
    end.to have_enqueued_mail(CustomerMailer, :files_ready_for_download).with(purchase.id)

    expect(PdfStampingService.buyer_notification_requested?(purchase.id)).to be(false)
  end

  it "still emails after the old cache window has expired and the cache has been evicted" do
    purchase.create_url_redirect!
    PdfStampingService.request_buyer_notification!(purchase.id)
    PdfStampingService.request_buyer_notification!(purchase.id)

    travel 5.hours do
      Rails.cache.clear

      expect(PdfStampingService.buyer_notification_requested?(purchase.id)).to be(true)
      expect do
        described_class.new.perform(purchase.id)
      end.to have_enqueued_mail(CustomerMailer, :files_ready_for_download).with(purchase.id)
    end

    expect(PdfStampingService.buyer_notification_requested?(purchase.id)).to be(false)
  end

  it "keeps the request when stamping fails so a retry can still email" do
    purchase.create_url_redirect!
    PdfStampingService.request_buyer_notification!(purchase.id)
    allow(PdfStampingService).to receive(:stamp_for_purchase!).and_raise(PdfStampingService::Error)

    expect { described_class.new.perform(purchase.id) }.to raise_error(PdfStampingService::Error)
    expect(PdfStampingService.buyer_notification_requested?(purchase.id)).to be(true)
  end

  it "keeps the request when the files-ready mail cannot be enqueued" do
    purchase.create_url_redirect!
    PdfStampingService.request_buyer_notification!(purchase.id)
    allow(CustomerMailer).to receive(:files_ready_for_download).and_raise(StandardError, "enqueue failed")

    expect { described_class.new.perform(purchase.id) }.to raise_error(StandardError, "enqueue failed")
    expect(PdfStampingService.buyer_notification_requested?(purchase.id)).to be(true)
  end

  it "schedules a follower so a click after the notification check still gets the email" do
    purchase.create_url_redirect!

    described_class.new.perform(purchase.id)

    expect(DeliverFilesReadyNotificationJob).to have_enqueued_sidekiq_job(purchase.id)
  end

  it "sends from the follower when the click lands after the notification check" do
    purchase.create_url_redirect!
    described_class.new.perform(purchase.id)
    purchase.url_redirect.update!(is_done_pdf_stamping: true)
    PdfStampingService.request_buyer_notification!(purchase.id)

    expect do
      DeliverFilesReadyNotificationJob.new.perform(purchase.id)
    end.to have_enqueued_mail(CustomerMailer, :files_ready_for_download).with(purchase.id)

    expect(PdfStampingService.buyer_notification_requested?(purchase.id)).to be(false)
  end

  it "enqueues files ready email when notify flag is true" do
    expect do
      purchase.create_url_redirect!
      described_class.new.perform(purchase.id, true)
    end.to have_enqueued_mail(CustomerMailer, :files_ready_for_download).with(purchase.id)
  end

  context "when stamping the PDFs fails with a known error" do
    before do
      allow(PdfStampingService).to receive(:stamp_for_purchase!).and_raise(PdfStampingService::Error)
    end

    it "logs and re-raises so Sidekiq retries" do
      expect(Rails.logger).to receive(:error).with(/Failed stamping for purchase #{purchase.id}:/)
      expect { described_class.new.perform(purchase.id) }.to raise_error(PdfStampingService::Error)
    end
  end

  context "when stamping the PDFs fails with an unknown error" do
    before do
      allow(PdfStampingService).to receive(:stamp_for_purchase!).and_raise(StandardError)
    end

    it "raise an error" do
      expect { described_class.new.perform(purchase.id) }.to raise_error(StandardError)
    end
  end
end
