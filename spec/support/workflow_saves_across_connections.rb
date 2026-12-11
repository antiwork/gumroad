# frozen_string_literal: true

# A never-published workflow with one email, on a seller who may publish it, for examples that
# save it from more than one database connection. No fixture transaction, so rows are removed by hand.
RSpec.shared_context "with workflow saves across connections" do
  self.use_transactional_tests = false

  let!(:seller) { create(:user) }
  let!(:product) { create(:product, user: seller) }
  let!(:workflow) { create(:workflow, seller:, link: product, workflow_type: Workflow::PRODUCT_TYPE) }
  let!(:installment) { create(:workflow_installment, workflow:, seller:, link: product, name: "Welcome") }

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
end
