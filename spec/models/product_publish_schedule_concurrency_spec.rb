# frozen_string_literal: true

require "spec_helper"

describe ProductPublishSchedule, "across connections" do
  self.use_transactional_tests = false

  let!(:seller) { create(:user, timezone: "Pacific Time (US & Canada)") }
  let!(:product) { create(:product, user: seller, draft: true) }
  let!(:schedule) { create(:product_publish_schedule, product:, scheduled_by: seller, publish_at: 1.minute.ago) }

  after do
    product_ids = Link.where(user_id: seller.id).ids
    ProductPublishSchedule.where(product_id: product_ids).delete_all
    Price.where(link_id: product_ids).delete_all
    Link.where(id: product_ids).delete_all
    RefundPolicy.where(seller_id: seller.id).delete_all
    UserComplianceInfo.where(user_id: seller.id).delete_all
    GlobalAffiliate.where(affiliate_user_id: seller.id).delete_all
    User.where(id: seller.id).delete_all
  end

  describe "two sellers scheduling different products at the same time" do
    let!(:first_seller) { create(:user, timezone: "Pacific Time (US & Canada)") }
    let!(:first_product) { create(:product, user: first_seller, draft: true) }
    let!(:second_seller) { create(:user, timezone: "Pacific Time (US & Canada)") }
    let!(:second_product) { create(:product, user: second_seller, draft: true) }

    after do
      other_seller_ids = [first_seller.id, second_seller.id] - [seller.id]
      other_product_ids = Link.where(user_id: other_seller_ids).ids
      ProductPublishSchedule.where(product_id: other_product_ids).delete_all
      Price.where(link_id: other_product_ids).delete_all
      Link.where(id: other_product_ids).delete_all
      RefundPolicy.where(seller_id: other_seller_ids).delete_all
      UserComplianceInfo.where(user_id: other_seller_ids).delete_all
      GlobalAffiliate.where(affiliate_user_id: other_seller_ids).delete_all
      User.where(id: other_seller_ids).delete_all
    end

    # Both transactions delete before either inserts, the order that turns the DELETE's
    # gap lock on product_publish_schedules into a deadlock on the two INSERTs.
    def schedule_concurrently(pairs)
      barrier = Concurrent::CyclicBarrier.new(pairs.size)
      allow(described_class).to receive(:exists?).and_wrap_original do |original, *args, **kwargs|
        barrier.wait(10) || raise("the other schedule never reached its insert")
        original.call(*args, **kwargs)
      end

      threads = pairs.map do |target, by|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            described_class.schedule!(product: target, scheduled_by: by, local_time: "2026-12-02T09:30", now: Time.utc(2026, 12, 1, 12, 0))
          end
        rescue StandardError => e
          e
        end
      end
      threads.map { _1.join(20)&.value }
    end

    it "does not deadlock when neither product has a schedule yet" do
      [first_seller, second_seller].each { Feature.activate_user(:scheduled_product_publishing, _1) }

      results = schedule_concurrently([[first_product, first_seller], [second_product, second_seller]])

      expect(results).to all(be_a(described_class))
      expect(described_class.where(product: [first_product, second_product]).count).to eq(2)
    end

    it "does not deadlock when both products had a failed schedule" do
      [first_seller, second_seller].each { Feature.activate_user(:scheduled_product_publishing, _1) }
      create(:product_publish_schedule, product: first_product, scheduled_by: first_seller, status: "failed", failure_message: "x", notice_sent_at: Time.current)
      create(:product_publish_schedule, product: second_product, scheduled_by: second_seller, status: "failed", failure_message: "x", notice_sent_at: Time.current)

      results = schedule_concurrently([[first_product, first_seller], [second_product, second_seller]])

      expect(results).to all(be_a(described_class))
      expect(described_class.where(product: [first_product, second_product]).pluck(:status)).to eq(%w[scheduled scheduled])
    end

    # Cancel is the other DELETE a seller's request runs: publishing, deleting or taking a
    # product down while its schedule is pending goes through cancel_pending!.
    it "does not deadlock when two products cancel their schedules at the same time" do
      first_schedule = create(:product_publish_schedule, product: first_product, scheduled_by: first_seller)
      second_schedule = create(:product_publish_schedule, product: second_product, scheduled_by: second_seller)
      barrier = Concurrent::CyclicBarrier.new(2)
      allow(described_class).to receive(:cancel_pending!).and_wrap_original do |original, *args|
        barrier.wait(10) || raise("the other cancel never started")
        original.call(*args)
      end

      results = [first_product, second_product].map do |target|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection { described_class.cancel_pending!(target.id) }
        rescue StandardError => e
          e
        end
      end.map { _1.join(20)&.value }

      expect(results).to all(be_a(Integer))
      expect(described_class.exists?(first_schedule.id)).to eq(false)
      expect(described_class.exists?(second_schedule.id)).to eq(false)
    end
  end

  # The tagged thread stops at `hit` until the test calls `open`.
  let(:gate_class) do
    Class.new do
      def initialize = (@reached, @released = Queue.new, Queue.new)
      def hit = (@reached << true) && @released.pop
      def wait = @reached.pop(timeout: 10) || raise("gate never reached")
      def open = @released << true
    end
  end

  def in_thread(tag, &block)
    Thread.new do
      Thread.current[tag] = true
      ActiveRecord::Base.connection_pool.with_connection(&block)
    rescue StandardError => e
      e
    end
  end

  def run_job = PublishScheduledProductJob.new.perform(schedule.id)

  def pause_job_before_publish(gate)
    allow_any_instance_of(Link).to receive(:publish!).and_wrap_original do |original, *args, **kwargs, &block|
      gate.hit if Thread.current[:job]
      original.call(*args, **kwargs, &block)
    end
  end

  it "does not publish a draft that another connection archives after the job's checks" do
    publishing = gate_class.new
    pause_job_before_publish(publishing)

    job = in_thread(:job) { run_job }
    publishing.wait
    Link.find(product.id).update!(archived: true, purchase_disabled_at: Time.current)
    publishing.open
    expect(job.join(10)).to eq(job)
    expect(job.value).not_to be_a(Exception)

    expect(product.reload).to have_attributes(draft: true, archived?: true, purchase_disabled_at: be_present)
    expect(described_class.exists?(schedule.id)).to eq(false)
    expect(SendProductPublishScheduleNoticeJob.jobs.size).to eq(0)
  end

  it "does not resurrect a draft that another connection deletes after the job's checks" do
    publishing = gate_class.new
    pause_job_before_publish(publishing)

    job = in_thread(:job) { run_job }
    publishing.wait
    Link.find(product.id).delete!
    publishing.open
    expect(job.join(10)).to eq(job)
    expect(job.value).not_to be_a(Exception)

    expect(product.reload).to have_attributes(draft: true, deleted_at: be_present)
    expect(described_class.exists?(schedule.id)).to eq(false)
  end

  it "makes an archive that arrives while the job holds the product lock wait, then apply to the published product" do
    fenced = gate_class.new
    allow(described_class).to receive(:withdrawn?).and_wrap_original do |original, *args|
      original.call(*args).tap { fenced.hit if Thread.current[:job] && Link.connection.transaction_open? }
    end

    job = in_thread(:job) { run_job }
    fenced.wait
    archive = in_thread(:archive) { Link.find(product.id).update!(archived: true) }
    sleep 0.3
    expect(archive).to be_alive
    fenced.open
    [job, archive].each { expect(_1.join(10)).to eq(_1) }
    expect([job.value, archive.value]).to all(satisfy { !_1.is_a?(Exception) })

    expect(schedule.reload.status).to eq("published")
    expect(product.reload).to have_attributes(draft: false, archived?: true)
  end

  it "keeps the product row unlocked while content moderation runs" do
    moderating = gate_class.new
    allow(ContentModeration::ModerateRecordService).to receive(:check).and_wrap_original do |original, *args, **kwargs|
      moderating.hit if Thread.current[:job]
      original.call(*args, **kwargs)
    end

    job = in_thread(:job) { run_job }
    moderating.wait
    expect { Link.transaction { Link.where(id: product.id).lock("FOR UPDATE NOWAIT").pick(:id) } }.not_to raise_error
    moderating.open
    expect(job.join(10)).to eq(job)
    expect(schedule.reload.status).to eq("published")
  end
end
