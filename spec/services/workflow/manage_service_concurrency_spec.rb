# frozen_string_literal: true

require "spec_helper"

describe Workflow::ManageService, "across connections" do
  self.use_transactional_tests = false

  let!(:seller) { create(:user) }
  let!(:product) { create(:product, user: seller) }
  let!(:workflow) { create(:workflow, seller:, link: product, workflow_type: Workflow::PRODUCT_TYPE) }
  let!(:installment) { create(:workflow_installment, workflow:, seller:, link: product, name: "Welcome") }
  let(:params) { { name: workflow.name, permalink: product.unique_permalink, workflow_type: Workflow::PRODUCT_TYPE, send_to_past_customers: false } }

  before do
    allow_any_instance_of(User).to receive(:sales_cents_total).and_return(Installment::MINIMUM_SALES_CENTS_VALUE)
    create(:payment_completed, user: seller)
  end

  after do
    WorkflowInstallmentScheduleIntent.where(installment_id: Installment.where(seller_id: seller.id).select(:id)).delete_all
    InstallmentRule.where(installment_id: Installment.where(seller_id: seller.id).select(:id)).delete_all
    Installment.where(seller_id: seller.id).delete_all
    Workflow.where(seller_id: seller.id).delete_all
    Payment.where(user_id: seller.id).delete_all
    product_ids = Link.where(user_id: seller.id).ids
    Price.where(link_id: product_ids).delete_all
    Link.where(id: product_ids).delete_all
    RefundPolicy.where(seller_id: seller.id).delete_all
    UserComplianceInfo.where(user_id: seller.id).delete_all
    GlobalAffiliate.where(affiliate_user_id: seller.id).delete_all
    User.where(id: seller.id).delete_all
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

  def try_lock_workflow_row
    ActiveRecord::Base.transaction do
      ActiveRecord::Base.connection.execute("SET SESSION innodb_lock_wait_timeout = 1")
      Workflow.lock.find(workflow.id)
    end
    :locked
  rescue ActiveRecord::LockWaitTimeout
    :timed_out
  ensure
    ActiveRecord::Base.connection.execute("SET SESSION innodb_lock_wait_timeout = 50")
  end

  it "does not hold the workflow row while the emails are moderated on publish" do
    moderating = gate_class.new
    allow(ContentModeration::ModerateRecordService).to receive(:check) do
      moderating.hit if Thread.current[:publish]
      ContentModeration::ModerateRecordService::CheckResult.new(passed: true, reasons: [])
    end

    publish = in_thread(:publish) do
      described_class.new(seller:, params: params.merge(save_action_name: Workflow::SAVE_AND_PUBLISH_ACTION), product:, workflow: Workflow.find(workflow.id)).process
    end
    moderating.wait
    other_save = in_thread(:other) { try_lock_workflow_row }
    expect(other_save.join(10)).to eq(other_save)
    moderating.open

    expect(other_save.value).to eq(:locked)
    expect(publish.join(10)).to eq(publish)
    expect(publish.value).to eq([true, nil])
    expect(workflow.reload.published_at).to be_present
    expect(installment.reload.published_at).to be_present
  end

  it "still refuses the publish when moderation flags an email" do
    allow(ContentModeration::ModerateRecordService).to receive(:check).and_return(
      ContentModeration::ModerateRecordService::CheckResult.new(passed: false, reasons: ["spam"])
    )

    success, error = described_class.new(seller:, params: params.merge(save_action_name: Workflow::SAVE_AND_PUBLISH_ACTION), product:, workflow: Workflow.find(workflow.id)).process

    expect(success).to be(false)
    expect(error).to include("Welcome")
    expect(workflow.reload.published_at).to be_nil
    expect(installment.reload.published_at).to be_nil
    expect(ContentModeration::ModerateRecordService).to have_received(:check).once
  end

  it "answers an overlapping save with a retry error instead of waiting out the server lock timeout" do
    holding = gate_class.new
    holder = in_thread(:holder) do
      ActiveRecord::Base.transaction do
        Workflow.lock.find(workflow.id)
        holding.hit
      end
    end
    holding.wait

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = described_class.new(seller:, params: params.merge(name: "Renamed"), product:, workflow: Workflow.find(workflow.id)).process
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    holding.open
    expect(holder.join(10)).to eq(holder)

    expect(result).to eq([false, Workflow::SaveLockWait::BUSY_MESSAGE])
    expect(elapsed).to be < 10
    expect(workflow.reload.name).not_to eq("Renamed")
    expect(ActiveRecord::Base.connection.select_value("SELECT @@SESSION.innodb_lock_wait_timeout").to_i).to eq(50)
  end
end
