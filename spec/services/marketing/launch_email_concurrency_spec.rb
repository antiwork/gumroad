# frozen_string_literal: true

require "spec_helper"
require "timeout"

# Holds each launch draft's first save until every thread has validated and picked its slug,
# so two same-named products race on installments.index_installments_on_slug the way they do
# in production. Inactive unless a spec sets SaveBarrier.gate.
module SaveBarrier
  class << self
    attr_accessor :gate
  end

  def save!(*args, **kwargs, &block)
    SaveBarrier.gate&.pass(self)
    super
  end

  class Gate
    def initialize(count)
      @count = count
      @arrived = 0
      @seen = {}
      @mutex = Mutex.new
      @cv = ConditionVariable.new
    end

    def pass(record)
      @mutex.synchronize do
        next if @seen[record.object_id]

        @seen[record.object_id] = true
        @arrived += 1
        if @arrived >= @count
          @cv.broadcast
        else
          @cv.wait(@mutex, 15)
        end
      end
    end
  end
end

Installment.prepend(SaveBarrier) unless Installment.ancestors.include?(SaveBarrier)

RSpec.describe Marketing::LaunchEmail, "same-named products loading at once" do
  self.use_transactional_tests = false

  before do
    @seller = create(:user)
    create(:payment_completed, user: @seller)
  end

  after do
    SaveBarrier.gate = nil
    @seller.installments.each(&:destroy!)
    @seller.payments.destroy_all
    @seller.links.each(&:destroy!)
    @seller.destroy!
  end

  def run_concurrently(products)
    ready = Queue.new
    start = Queue.new
    services = products.map do |product|
      seller = User.find(@seller.id)
      allow(seller).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE)
      described_class.new(product: Link.find(product.id), seller:, utm_link: nil)
    end
    threads = services.map do |service|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          Timeout.timeout(10) { start.pop }
          service.installment
        end
      end
    end
    Timeout.timeout(10) { products.size.times { ready.pop } }
    products.size.times { start << true }
    Timeout.timeout(30) { threads.map(&:value) }
  ensure
    threads&.each { _1.join(15) }
  end

  it "creates a draft for each of two same-named products whose cards load at once" do
    products = 2.times.map { create(:product, user: @seller, name: "Concurrent launch") }
    SaveBarrier.gate = SaveBarrier::Gate.new(products.size)

    drafts = run_concurrently(products)

    expect(drafts).to all(be_persisted)
    expect(drafts.map(&:slug).uniq.size).to eq(2)
    expect(drafts.map { _1.json_data[described_class::LAUNCH_PRODUCT_KEY] }.sort).to eq(products.map(&:id).sort)
    expect(@seller.installments.count).to eq(2)
    expect(SendPostBlastEmailsJob.jobs).to be_empty
    expect(PublishScheduledPostJob.jobs).to be_empty
  ensure
    SaveBarrier.gate = nil
  end
end
