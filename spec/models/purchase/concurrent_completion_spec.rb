# frozen_string_literal: true

require "spec_helper"
require "timeout"

describe "Finishing one purchase from two processes at the same time" do
  self.use_transactional_tests = false

  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller, price_cents: 10_00) }

  before do
    MerchantAccount.find_or_create_by!(charge_processor_id: StripeChargeProcessor.charge_processor_id, user_id: nil)
    # The suite runs this job inline, where two runs collide on its unique index.
    allow(RefreshAudienceMemberJob).to receive(:enqueue)
    @users_before = User.maximum(:id).to_i
  end

  after do
    users = User.where("id > ?", @users_before)
    products = Link.where(user_id: users.select(:id))
    purchases = Purchase.where(link_id: products.select(:id))
    subscriptions = Subscription.where(link_id: products.select(:id))
    AffiliateCredit.where(purchase_id: purchases.select(:id)).delete_all
    BalanceTransaction.where(purchase_id: purchases.select(:id)).delete_all
    Balance.where(user_id: users.select(:id)).delete_all
    Event.where(purchase_id: purchases.select(:id)).delete_all
    UrlRedirect.where(purchase_id: purchases.select(:id)).delete_all
    PaymentOption.where(subscription_id: subscriptions.select(:id)).delete_all
    subscriptions.delete_all
    purchases.delete_all
    affiliates = Affiliate.where(seller_id: users.select(:id))
    ProductAffiliate.where(affiliate_id: affiliates.select(:id)).delete_all
    affiliates.delete_all
    RefundPolicy.where(seller_id: users.select(:id)).delete_all
    UserComplianceInfo.where(user_id: users.select(:id)).delete_all
    delete_leftovers(user_ids: users.ids, product_ids: products.ids)
    variant_categories = VariantCategory.where(link_id: products.select(:id))
    variants = Variant.where(variant_category_id: variant_categories.select(:id))
    BaseVariantsPurchase.where(base_variant_id: variants.select(:id)).delete_all
    ActiveRecord::Base.connection.execute("DELETE FROM skus_variants WHERE variant_id IN (#{variants.select(:id).to_sql})")
    VariantPrice.where(variant_id: variants.select(:id)).delete_all
    variants.delete_all
    variant_categories.delete_all
    products.delete_all
    users.delete_all
  end

  # Returns a callable that holds the first caller until the second one arrives. When a lock keeps
  # the second one away, the first goes on after a short wait.
  def meeting_point
    mutex = Mutex.new
    condition = ConditionVariable.new
    arrived = 0
    lambda do
      mutex.synchronize do
        arrived += 1
        condition.broadcast
        condition.wait(mutex, 2) if arrived == 1
      end
    end
  end

  def run_twice_at_once
    connections = Queue.new
    threads = Array.new(2) do
      Thread.new do
        ApplicationRecord.connection_pool.with_connection do |connection|
          connections << connection.object_id
          yield
        end
      end
    end
    results = Timeout.timeout(60) { threads.map(&:value) }
    expect(Array.new(2) { connections.pop }.uniq.size).to eq(2)
    results
  ensure
    threads&.each { _1.kill if _1.alive? }
    threads&.each(&:join)
  end

  def finish(purchase_id)
    purchase = Purchase.find(purchase_id)
    purchase.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, purchase.total_transaction_cents)
    purchase.update_balance_and_mark_successful!
  end

  # Both callers reach the point between "is it credited yet?" and the insert.
  def meet_before_credit_insert(amount_method)
    meet = meeting_point
    allow(BalanceTransaction::Amount).to receive(amount_method).and_wrap_original do |original, **kwargs|
      meet.call
      original.call(**kwargs)
    end
  end

  def count_receipts
    receipts = Queue.new
    allow_any_instance_of(Purchase).to receive(:create_artifacts_and_send_receipt!) { receipts << true }
    receipts
  end

  it "credits the seller once and runs the success hooks once" do
    purchase = create(:purchase_in_progress, link: product, seller:)
    receipts = count_receipts
    meet_before_credit_insert(:create_issued_amount_for_seller)

    results = run_twice_at_once { finish(purchase.id) }

    credit = BalanceTransaction.where(purchase_id: purchase.id, user: seller).sole
    expect(Balance.where(user: seller).sum(:amount_cents)).to eq(credit.issued_amount_net_cents)
    expect(purchase.reload).to be_successful
    expect(purchase.purchase_success_balance_id).to eq(credit.balance_id)
    expect(results).to contain_exactly(true, false)
    expect(receipts.size).to eq(1)
  end

  it "credits the affiliate once" do
    affiliate = create(:direct_affiliate, seller:, affiliate_basis_points: 1000, products: [product])
    purchase = create(:purchase_in_progress, link: product, seller:, affiliate:, affiliate_credit_cents: 1_00)
    count_receipts
    meet_before_credit_insert(:create_issued_amount_for_affiliate)

    run_twice_at_once { finish(purchase.id) }

    credit = AffiliateCredit.where(purchase_id: purchase.id).sole
    balance_transaction = BalanceTransaction.where(purchase_id: purchase.id, user: affiliate.affiliate_user).sole
    expect(credit.affiliate_credit_success_balance_id).to eq(balance_transaction.balance_id)
    expect(Balance.where(user: affiliate.affiliate_user).sum(:amount_cents)).to eq(balance_transaction.issued_amount_net_cents)
    expect(BalanceTransaction.where(purchase_id: purchase.id, user: seller).count).to eq(1)
  end

  it "completes a membership upgrade once when the browser confirms it twice" do
    product = create(:membership_product, user: seller)
    original_purchase = create(:membership_purchase, link: product, seller:)
    create(:event, event_name: Event::NAME_PURCHASE, purchase_id: original_purchase.id, link_id: product.id)
    upgrade = create(:purchase_in_progress, link: product, seller:, price_cents: 10_00, subscription: original_purchase.subscription, is_upgrade_purchase: true)
    receipts = count_receipts
    meet = meeting_point
    stripe_confirms = Queue.new
    allow_any_instance_of(Purchase).to receive(:confirm_charge_intent!) do |purchase|
      stripe_confirms << true
      meet.call
      purchase.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, purchase.total_transaction_cents)
    end

    results = run_twice_at_once do
      Purchase::ConfirmService.new(purchase: Purchase.find(upgrade.id), params: {}).perform
    end

    expect(results).to eq([nil, nil])
    expect(BalanceTransaction.where(purchase_id: upgrade.id, user: seller).count).to eq(1)
    expect(stripe_confirms.size).to eq(1)
    expect(receipts.size).to eq(1)
    expect(Event.where(purchase_id: upgrade.id).count).to eq(1)
  end
end
