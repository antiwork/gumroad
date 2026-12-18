# frozen_string_literal: true

require "spec_helper"
require "timeout"

RSpec.describe Marketing::LaunchEmail, "concurrent card loads" do
  self.use_transactional_tests = false

  before do
    @seller = create(:user)
    @product = create(:product, user: @seller, name: "Concurrent launch")
    create(:payment_completed, user: @seller)
    @other_post = create(:audience_installment, seller: @seller, name: @product.name)
  end

  after do
    @seller.installments.each(&:destroy!)
    @seller.payments.destroy_all
    @seller.links.each(&:destroy!)
    @seller.destroy!
  end

  it "returns one persisted draft to overlapping loads with independent database connections" do
    ready = Queue.new
    start = Queue.new
    services = 2.times.map do
      seller = User.find(@seller.id)
      allow(seller).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE)
      described_class.new(product: Link.find(@product.id), seller:, utm_link: nil)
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
    Timeout.timeout(10) { 2.times { ready.pop } }
    2.times { start << true }
    drafts = Timeout.timeout(15) { threads.map(&:value) }

    expect(drafts).to all(be_persisted)
    expect(drafts.map(&:id).uniq.size).to eq(1)
    expect(drafts.first.slug).not_to eq(@other_post.slug)
    expect(@seller.installments.where.not(id: @other_post.id).count).to eq(1)
    expect(drafts.first.json_data[described_class::LAUNCH_PRODUCT_KEY]).to eq(@product.id)
    expect(SendPostBlastEmailsJob.jobs).to be_empty
    expect(PublishScheduledPostJob.jobs).to be_empty
  ensure
    2.times { start << true }
    threads&.each { _1.join(15) }
  end
end
