# frozen_string_literal: false

require "spec_helper"

describe Subscription::UpdaterService, "when the bank asks the buyer at every payment", :vcr do
  include ManageSubscriptionHelpers

  let(:user) { create(:user) }
  let(:bank_did_not_approve) { "Your bank did not approve this payment, so you were not charged. Use a different card and try again." }

  before do
    setup_subscription(is_multiseat_license: true)
    card = create(:credit_card, user:, chargeable: create(:chargeable, card: StripePaymentMethodHelper.success_with_sca_at_every_payment))
    @subscription.update!(credit_card: card)
    travel_to(@originally_subscribed_at + 1.month)
  end

  after do
    Feature.deactivate_user(:membership_card_action, @product.user)
    Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
  end

  def change_plan(quantity: 1, product_price: @quarterly_product_price, tier: @new_tier, tier_price: @new_tier_quarterly_price, upgrade_price: @new_tier_quarterly_upgrade_cost_after_one_month, card: { use_existing_card: true })
    Subscription::UpdaterService.new(
      subscription: Subscription.find(@subscription.id),
      gumroad_guid: "abc123",
      params: {
        price_id: product_price.external_id,
        variants: [tier.external_id],
        quantity:,
        perceived_price_cents: tier_price.price_cents * quantity,
        perceived_upgrade_price_cents: upgrade_price,
        **card,
      },
      logged_in_user: user,
      remote_ip: "11.22.33.44",
    ).perform
  end

  def change_plan_on_new_card(**params)
    change_plan(card: StripePaymentMethodHelper.success_with_sca_at_every_payment.to_stripejs_params.merge(params))
  end

  def pending_purchase
    @subscription.reload.purchases.in_progress.last
  end

  def confirm(params = {})
    Purchase::ConfirmService.new(purchase: pending_purchase, params:).perform
  end

  def refuse_in_browser
    confirm(stripe_error: { type: "invalid_request_error", code: "payment_intent_authentication_failure", message: "We are unable to authenticate your payment method." })
  end

  def plan_change_notifications
    PostToPingEndpointsWorker.jobs.pluck("args").select do |_, _, resource, subscription_id, _|
      resource == ResourceSubscription::SUBSCRIPTION_UPDATED_RESOURCE_NAME && subscription_id == @subscription.id
    end
  end

  def confirm_canceled_payment
    allow_any_instance_of(Purchase).to receive(:confirm_charge_intent!) { |purchase| purchase.update!(stripe_transaction_id: "ch_canceled_change") }
    allow_any_instance_of(Purchase).to receive(:increment_sellers_balance!)
    confirm
  end

  def approve_in_browser
    allow_any_instance_of(Purchase).to receive(:confirm_charge_intent!).and_return(true)
    allow_any_instance_of(Purchase).to receive(:update_balance_and_mark_successful!) { |purchase| purchase.update_column(:purchase_state, "successful") }
    expect(confirm).to be_nil
  end

  context "when the feature is off" do
    it "changes nothing and says that the bank did not approve the payment" do
      result = change_plan

      expect(result).to eq(success: false, error_message: bank_did_not_approve, card_refused: true)
      expect(pending_purchase).to be_nil
      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
    end

    it "keeps the former card when the member types in a new one",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/when_the_member_types_in_a_new_card" } do
      former_card = @subscription.credit_card

      expect(change_plan_on_new_card).to eq(success: false, error_message: bank_did_not_approve, card_refused: true)

      expect(@subscription.reload.credit_card).to eq(former_card)
    end
  end

  context "when the feature is on" do
    before do
      Feature.activate_user(:membership_card_action, @product.user)
      allow(ChargeProcessor).to receive(:cancel_payment_intent!).and_return(true)
    end

    it "keeps quarterly billing until the buyer approves yearly billing",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      seats = @original_tier.reload.sales_count_for_inventory_cache
      result = change_plan(product_price: @yearly_product_price, tier: @original_tier, tier_price: @original_tier_yearly_price, upgrade_price: @original_tier_yearly_upgrade_cost_after_one_month)
      expect(result).to include(requires_card_action: true)
      expect(@subscription.reload.price).to eq(@quarterly_product_price)
      expect(@original_tier.reload.sales_count_for_inventory_cache).to eq(seats)
      approve_in_browser
      expect(@subscription.reload.price).to eq(@yearly_product_price)
      expect(@original_tier.reload.sales_count_for_inventory_cache).to eq(seats)
    end

    it "reserves only the added seat until the buyer approves",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      counts = -> { [@original_tier, @product].map { _1.reload.sales_count_for_inventory_cache } }
      seats = counts.call.map { _1 + 1 }
      result = change_plan(quantity: 2, tier: @original_tier, tier_price: @original_tier_quarterly_price, upgrade_price: 8_03)
      expect(result).to include(requires_card_action: true)
      expect(pending_purchase.quantity).to eq(2)
      expect(@subscription.reload.original_purchase.quantity).to eq(1)
      expect(counts.call).to eq(seats)

      approve_in_browser

      expect(@subscription.reload.original_purchase.quantity).to eq(2)
      expect(counts.call).to eq(seats)
    end

    it "cancels the pending payment when the membership ends during approval",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      change_plan
      charge = pending_purchase
      expect(@product.reload.sales_count_for_inventory_cache).to eq(1)
      expect(ChargeProcessor).to receive(:cancel_payment_intent!).with(charge.merchant_account, charge.processor_payment_intent_id).and_return(true)

      @subscription.reload.cancel_effective_immediately!(by_buyer: true)

      expect(charge.reload).to be_failed
      expect(@subscription.reload).not_to be_alive
      expect(@subscription.original_purchase).to eq(@original_purchase)
      expect(@product.reload.sales_count_for_inventory_cache).to eq(0)
      expect_any_instance_of(Purchase).not_to receive(:confirm_charge_intent!)
      expect(Purchase::ConfirmService.new(purchase: charge, params: {}).perform).to be_present
      expect(plan_change_notifications).to be_empty
    end

    it "keeps the paid quarter when renewal stops during a change to yearly billing",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      change_plan(product_price: @yearly_product_price, tier: @original_tier, tier_price: @original_tier_yearly_price, upgrade_price: @original_tier_yearly_upgrade_cost_after_one_month)
      charge = pending_purchase
      paid_through = @subscription.end_time_of_subscription
      allow(ChargeProcessor).to receive(:cancel_payment_intent!).and_raise(ChargeProcessorError)
      @subscription.reload.cancel!(by_seller: false)
      result = confirm_canceled_payment

      expect(charge.reload).to be_successful
      expect(charge).to be_is_access_revoked
      expect(charge.url_redirect).to be_nil
      expect(SendPurchaseReceiptJob).not_to have_enqueued_sidekiq_job(charge.id)
      expect(@subscription.reload.price).to eq(@quarterly_product_price)
      expect(@subscription).to be_pending_cancellation
      expect(@subscription.cancelled_at).to eq(paid_through)
      expect(@subscription.original_purchase).to eq(@original_purchase)
      expect(result).to include("change was canceled")
      expect(ReconcileMembershipPaymentJob).to have_enqueued_sidekiq_job(charge.id)
      expect(RefundCanceledMembershipChangeJob).to have_enqueued_sidekiq_job(charge.id)
      expect(plan_change_notifications).to be_empty
    end

    it "requests one refund if approval reaches Stripe before cancellation",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      change_plan
      charge = pending_purchase
      allow(ChargeProcessor).to receive(:cancel_payment_intent!).and_raise(ChargeProcessorError)
      @subscription.reload.cancel_effective_immediately!(by_buyer: true)
      expect(ReconcileMembershipPaymentJob).to have_enqueued_sidekiq_job(charge.id)
      allow(ChargeProcessor).to receive(:get_charge_intent).and_return(instance_double(StripeChargeIntent, succeeded?: true))
      allow_any_instance_of(Purchase).to receive(:confirm_charge_intent!).and_return(true)
      allow_any_instance_of(Purchase).to receive(:update_balance_and_mark_successful!) { |purchase| purchase.update_column(:purchase_state, "successful") }

      allow(RefundCanceledMembershipChangeJob).to receive(:perform_in).and_return(nil)
      expect { ReconcileMembershipPaymentJob.new.perform(charge.id) }.to raise_error("Could not queue the membership refund")
      expect(charge.reload).to be_in_progress
      expect(charge.membership_change_canceled_before_approval).to be(true)
      expect { RefundCanceledMembershipChangeJob.new.perform(charge.id) }.to raise_error("Membership payment has not settled")

      allow(RefundCanceledMembershipChangeJob).to receive(:perform_in).and_call_original
      2.times { ReconcileMembershipPaymentJob.new.perform(charge.id) }

      expect(RefundCanceledMembershipChangeJob.jobs.size).to eq(1)
      expect(RefundCanceledMembershipChangeJob).to have_enqueued_sidekiq_job(charge.id)
      expect_any_instance_of(Purchase).to receive(:refund_and_save!).with(GUMROAD_ADMIN_ID, reason: RefundCanceledMembershipChangeJob::REASON).and_return(false)
      expect { RefundCanceledMembershipChangeJob.new.perform(charge.id) }.to raise_error("Could not refund the canceled membership change")
      charge.update_column(:stripe_refunded, true)
      RefundCanceledMembershipChangeJob.new.perform(charge.id)
      expect(Purchase::ConfirmService.new(purchase: charge, params: {}).perform).to include("change was canceled")
      expect(@subscription.reload).not_to be_alive
      expect(@subscription.original_purchase).to eq(@original_purchase)
      expect(@product.reload.sales_count_for_inventory_cache).to eq(0)
      expect(plan_change_notifications).to be_empty
    end

    it "does not charge an overdue member again if renewal finishes before the lock",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      travel_to(@originally_subscribed_at + 4.months)
      expect(@subscription.reload).to be_overdue_for_charge
      allow(Subscription).to receive(:lock).and_wrap_original do |lock, *args|
        @original_purchase.update_column(:succeeded_at, Time.current)
        lock.call(*args)
      end
      expect_any_instance_of(Subscription).not_to receive(:charge!)

      result = change_plan(tier: @original_tier, tier_price: @original_tier_quarterly_price, upgrade_price: @original_tier_quarterly_price.price_cents)

      expect(result).to include(success: false, error_message: "Your membership has changed. Refresh the page and try again.")
    end

    it "waits for an update already in progress before starting another payment",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      lock = SuoSemaphore.subscription_update(@subscription.id)
      token = lock.lock
      expect(token).to be_present
      expect(change_plan).to include(success: false)
      expect(pending_purchase).to be_nil
    ensure
      lock.unlock(token) if token
    end

    it "keeps the reservation when Stripe cannot report whether the payment succeeded",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      change_plan
      allow(ChargeProcessor).to receive(:confirm_payment_intent!).and_raise(ChargeProcessorUnavailableError)
      expect(confirm).to include("still checking")
      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
      expect(@subscription.purchases.is_pending_replacement).to exist
      expect(change_plan).to include(success: false)
      charge = pending_purchase
      allow(charge).to receive(:update_balance_and_mark_successful!) { charge.update_column(:purchase_state, "successful") }
      charge.subscription.handle_purchase_success(charge)
      expect(@subscription.reload.original_purchase.variant_attributes).to eq([@new_tier])
      expect(plan_change_notifications.size).to eq(1)
    end

    it "keeps a browser error recoverable if the bank cannot cancel the payment",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      change_plan
      charge = pending_purchase
      expect(ChargeProcessor).to receive(:cancel_payment_intent!).with(charge.merchant_account, charge.processor_payment_intent_id).and_raise(ChargeProcessorError)
      expect(refuse_in_browser).to include("still checking")
      expect(charge.reload).to be_in_progress
      expect(@subscription.purchases.is_pending_replacement).to exist
      approve_in_browser
      expect(@subscription.reload.original_purchase.variant_attributes).to eq([@new_tier])
    end

    it "does not grant the tier when a refund precedes the bank approval event",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      seats = @new_tier.reload.sales_count_for_inventory_cache
      change_plan
      charge = pending_purchase
      event = {
        id: "evt_refunded_approval", type: "payment_intent.succeeded", created: Time.current.to_i,
        data: { object: { object: "payment_intent", id: charge.processor_payment_intent_id, latest_charge: "ch_refunded", metadata: { purchase: charge.external_id } } }
      }
      intent = instance_double(StripeChargeIntent, succeeded?: true, charge: instance_double(StripeCharge, refunded: true, disputed: false))
      allow(ChargeProcessor).to receive(:confirm_payment_intent!).and_return(intent)
      expect_any_instance_of(Purchase).not_to receive(:save_charge_data)

      StripeEventHandler.new(event).handle_stripe_event
      expect(charge.reload).to be_failed
      expect(@new_tier.reload.sales_count_for_inventory_cache).to eq(seats)
      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
      expect(plan_change_notifications).to be_empty
    end

    it "does not restore a disputed Indian card payment from a late charge success event",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      change_plan
      charge = pending_purchase
      charge.update_column(:card_country, "IN")
      event = build(:charge_event_charge_succeeded, charge_id: "ch_reversed", processor_payment_intent_id: charge.processor_payment_intent_id)
      reversed = instance_double(StripeCharge, refunded: false, disputed: true)
      allow(ChargeProcessor).to receive(:get_charge).and_return(reversed)
      allow(ChargeProcessor).to receive(:confirm_payment_intent!).and_return(instance_double(StripeChargeIntent, succeeded?: true, charge: reversed))
      expect_any_instance_of(Purchase).not_to receive(:save_charge_data)

      charge.handle_event_succeeded!(event)

      expect(charge.reload).to be_failed
      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
      expect(plan_change_notifications).to be_empty
    end

    it "lets Stripe redeliver the approval if the charge lookup fails",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      change_plan
      charge = pending_purchase
      event = {
        id: "evt_approval_retry", type: "payment_intent.succeeded", created: Time.current.to_i,
        data: { object: { object: "payment_intent", id: charge.processor_payment_intent_id, latest_charge: "ch_approved", metadata: { purchase: charge.external_id } } }
      }
      allow(ChargeProcessor).to receive(:confirm_payment_intent!).and_raise(ChargeProcessorUnavailableError)
      expect { StripeEventHandler.new(event).handle_stripe_event }.to raise_error(ChargeProcessorUnavailableError)
      expect(ProcessedStripeEvent.processed?(event[:id])).to be(false)
      expect(charge.reload).to be_in_progress
    end

    it "releases the new tier if the charge was refunded before approval reached Gumroad",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      seats = @new_tier.reload.sales_count_for_inventory_cache
      change_plan
      charge = pending_purchase
      refunded_charge = double(status: "succeeded", refunded: true)
      allow(ChargeProcessor).to receive(:get_or_search_charge).with(charge).and_return(refunded_charge)
      allow(ChargeProcessor).to receive(:get_charge_intent).and_return(instance_double(StripeChargeIntent, canceled?: false, succeeded?: true))
      expect(charge.sync_status_with_charge_processor(mark_as_failed: true)).to be(false)
      expect(charge.reload).to be_failed
      expect(@new_tier.reload.sales_count_for_inventory_cache).to eq(seats)
      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
    end

    it "applies the paid tier when the browser closes after approval",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      change_plan
      charge = pending_purchase
      charge.update_column(:card_country, "IN")
      travel 26.hours
      event = {
        id: "evt_membership_approval", type: "payment_intent.succeeded", created: Time.current.to_i,
        data: { object: { object: "payment_intent", id: charge.processor_payment_intent_id, latest_charge: "ch_approved", metadata: { purchase: charge.external_id } } }
      }
      allow_any_instance_of(Purchase).to receive(:confirm_charge_intent!).and_return(true)
      allow_any_instance_of(Purchase).to receive(:update_balance_and_mark_successful!) do |purchase|
        purchase.update!(purchase_state: "successful", stripe_transaction_id: "ch_approved", stripe_fingerprint: "fp_approved")
      end
      unrelated = event.deep_dup
      unrelated[:data][:object][:id] = "pi_another_payment"
      StripeEventHandler.new(unrelated).handle_stripe_event
      expect(charge.reload).to be_in_progress
      2.times { StripeEventHandler.new(event).handle_stripe_event }

      expect(charge.reload).to be_successful
      expect(charge.succeeded_at).to eq(charge.created_at)
      expect(@subscription.reload.original_purchase.variant_attributes).to eq([@new_tier])
      expect(plan_change_notifications.size).to eq(1)
    end

    it "releases the seat on a confirmed failure and ignores an earlier failure while approval is pending",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      seats = @new_tier.reload.sales_count_for_inventory_cache
      scheduled_change = create(:subscription_plan_change, subscription: @subscription, tier: @lower_tier)
      change_plan
      charge = pending_purchase
      charge.update_column(:card_country, "IN")
      event = {
        id: "evt_membership_refusal", type: "payment_intent.payment_failed", created: Time.current.to_i,
        data: { object: { object: "payment_intent", id: charge.processor_payment_intent_id, metadata: { purchase: charge.external_id } } }
      }
      waiting = Stripe::PaymentIntent.construct_from(status: "requires_action", next_action: { type: "use_stripe_sdk" })
      declined = Stripe::PaymentIntent.construct_from(status: "requires_payment_method")
      allow(ChargeProcessor).to receive(:get_charge_intent).and_return(StripeChargeIntent.new(payment_intent: waiting), StripeChargeIntent.new(payment_intent: declined))

      StripeEventHandler.new(event).handle_stripe_event
      expect(charge.reload).to be_in_progress
      expect(@new_tier.reload.sales_count_for_inventory_cache).to eq(seats + 1)

      StripeEventHandler.new(event).handle_stripe_event
      expect(charge.reload).to be_failed
      params = { stripe_error: { code: "payment_intent_authentication_failure", message: "Authentication failed" } }
      expect(Purchase::ConfirmService.new(purchase: charge, params:).perform).to eq(bank_did_not_approve)
      expect(@new_tier.reload.sales_count_for_inventory_cache).to eq(seats)
      expect(@subscription.reload.scheduled_plan_change).to eq(scheduled_change)
    end

    it "hands the bank's question to the browser" do
      expect(CustomerLowPriorityMailer).not_to receive(:subscription_card_declined)

      result = change_plan

      expect(result).to include(success: true, requires_card_action: true, client_secret: a_string_starting_with("pi_"))
      expect(pending_purchase.previous_original_purchase_id).to eq(@original_purchase.id)
      expect(pending_purchase.displayed_price_cents).to eq(@new_tier_quarterly_upgrade_cost_after_one_month)
      expect(FailAbandonedPurchaseWorker).to have_enqueued_sidekiq_job(pending_purchase.id)
    end

    it "keeps the payment ID for recovery if Stripe loses the confirmation response",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      intent_id = nil
      allow(Stripe::PaymentIntent).to receive(:confirm) do |id, *_|
        intent_id = id
        raise Stripe::APIConnectionError, "Lost response"
      end

      expect(change_plan).to eq(success: false, error_message: Purchase::ConfirmService::PAYMENT_PENDING_MESSAGE)
      expect(intent_id).to be_present
      expect(pending_purchase.processor_payment_intent_id).to eq(intent_id)
      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
      expect(change_plan).to include(success: false)
      expect(FailAbandonedPurchaseWorker).to have_enqueued_sidekiq_job(pending_purchase.id)
      charge = pending_purchase
      expect(ReconcileMembershipPaymentJob).to have_enqueued_sidekiq_job(charge.id)
      allow(ChargeProcessor).to receive(:get_charge_intent).with(charge.merchant_account, intent_id).and_return(
        StripeChargeIntent.new(payment_intent: Stripe::PaymentIntent.construct_from(status: "processing")), instance_double(StripeChargeIntent, succeeded?: true)
      )
      ReconcileMembershipPaymentJob.new.perform(charge.id)
      expect(@subscription.reload.original_purchase).to eq(@original_purchase)

      allow_any_instance_of(Purchase).to receive(:confirm_charge_intent!).and_return(true)
      allow_any_instance_of(Purchase).to receive(:update_balance_and_mark_successful!) { |purchase| purchase.update_column(:purchase_state, "successful") }
      2.times { ReconcileMembershipPaymentJob.new.perform(charge.id) }
      expect(plan_change_notifications.size).to eq(1)
      expect(@subscription.reload.original_purchase.tier).to eq(@new_tier)
    end

    %w[requires_action requires_payment_method canceled].each do |status|
      it "releases an unpaid change after a lost #{status} response",
         vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
        allow(Stripe::PaymentIntent).to receive(:confirm).and_raise(Stripe::APIConnectionError, "Lost response")
        expect(change_plan).to include(success: false)
        charge = pending_purchase
        payment_intent = Stripe::PaymentIntent.construct_from(status:, next_action: { type: "use_stripe_sdk" })
        allow(ChargeProcessor).to receive(:get_charge_intent).and_return(StripeChargeIntent.new(payment_intent:))
        if status == "canceled"
          expect(ChargeProcessor).not_to receive(:cancel_payment_intent!)
        else
          expect(ChargeProcessor).to receive(:cancel_payment_intent!).with(charge.merchant_account, charge.processor_payment_intent_id).and_return(true)
        end

        ReconcileMembershipPaymentJob.new.perform(charge.id)

        expect(charge.reload).to be_failed
        expect(@subscription.reload.original_purchase).to eq(@original_purchase)
        expect(@subscription.purchases.is_pending_replacement).to be_empty
      end
    end

    it "asks for approval and blocks a second change when the seller holds the funds",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      allow_any_instance_of(Purchase).to receive(:funds_held_by_gumroad?).and_return(false)

      expect(change_plan).to include(requires_card_action: true, client_secret: a_string_starting_with("pi_"))
      expect(FailAbandonedPurchaseWorker).to have_enqueued_sidekiq_job(pending_purchase.id)
      expect(plan_change_notifications).to be_empty
      expect(change_plan).to include(success: false, error_message: Subscription::UpdaterService::BANK_STILL_ASKING_MESSAGE)
    end

    it "keeps a processing payment when the seller holds the funds and Stripe has no charge ID yet",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      allow_any_instance_of(Purchase).to receive(:funds_held_by_gumroad?).and_return(false)
      allow_any_instance_of(StripeChargeIntent).to receive(:requires_action?).and_return(false)
      allow_any_instance_of(StripeChargeIntent).to receive(:processing?).and_return(true)

      scheduled_change = create(:subscription_plan_change, subscription: @subscription, tier: @lower_tier)
      expect(change_plan).to include(success: true)
      expect(pending_purchase).to be_pending_processor_settlement
      plan = @subscription.reload.original_purchase
      expect(@subscription.scheduled_plan_change).to be_nil

      allow(ChargeProcessor).to receive(:get_or_search_charge).and_return(double(status: "succeeded", refunded: true))
      expect(pending_purchase.sync_status_with_charge_processor(mark_as_failed: true)).to be(false)
      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
      expect(@subscription.scheduled_plan_change).to eq(scheduled_change)
      expect(plan.reload.url_redirect).to be_nil
      expect(plan).to be_is_access_revoked
    end

    it "announces a confirmed change only once while settlement is pending",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      counts = -> { [@original_tier, @new_tier].map { _1.reload.sales_count_for_inventory_cache } }
      before_change = counts.call
      change_plan
      retry_purchase = pending_purchase
      allow_any_instance_of(Purchase).to receive(:funds_held_by_gumroad?).and_return(false)
      allow_any_instance_of(Purchase).to receive(:confirm_charge_intent!) { |purchase| purchase.update!(stripe_transaction_id: "ch_awaiting_settlement") }

      expect(confirm).to be_nil
      expect(plan_change_notifications.size).to eq(1)
      expect(Purchase::ConfirmService.new(purchase: retry_purchase, params: {}).perform).to be_nil
      expect(plan_change_notifications.size).to eq(1)
      expect(pending_purchase).to eq(retry_purchase)
      expect(change_plan(tier: @original_tier, tier_price: @original_tier_quarterly_price, upgrade_price: 0)).to eq(
        success: false, error_message: "Your last payment is still processing. Wait for it to finish before changing your membership again."
      )
      expect(@subscription.reload.subscription_plan_changes.alive).to be_empty
      plan = @subscription.reload.original_purchase
      expect(plan.url_redirect).to be_present
      UpdateIntegrationsOnTierChangeWorker.clear
      allow(ChargeProcessor).to receive(:get_or_search_charge).and_return(double(status: "succeeded", refunded: true))
      expect(pending_purchase.sync_status_with_charge_processor(mark_as_failed: true)).to be(false)
      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
      expect(plan.reload).to be_is_access_revoked
      expect(plan.url_redirect).to be_nil
      expect(plan_change_notifications.size).to eq(2)
      expect(plan_change_notifications.last.last).to include(
        "type" => "downgrade",
        "old_plan" => plan_change_notifications.first.last.fetch("new_plan"),
        "new_plan" => plan_change_notifications.first.last.fetch("old_plan")
      )
      expect(counts.call).to eq(before_change)
      expect(UpdateIntegrationsOnTierChangeWorker).to have_enqueued_sidekiq_job(@subscription.id, plan.id)
    end

    it "completes the change once when status sync finishes before the browser",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      change_plan
      charge = pending_purchase
      stale = Purchase.find(charge.id)
      allow(charge).to receive(:update_balance_and_mark_successful!) { charge.update_column(:purchase_state, "successful") }
      expect_any_instance_of(Purchase).to receive(:schedule_workflows_for_variants).once.with(excluded_variants: [@original_tier])

      charge.subscription.handle_purchase_success(charge)
      expect(Purchase::ConfirmService.new(purchase: stale, params: {}).perform).to be_nil

      expect(plan_change_notifications.size).to eq(1)
      expect(UpdateIntegrationsOnTierChangeWorker).to have_enqueued_sidekiq_job(@subscription.id, @original_purchase.id)
      expect(@subscription.purchases.for_library).to contain_exactly(@subscription.reload.original_purchase)
    end

    it "restores the paid plan when background sync finds a canceled payment",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      change_plan
      charge = pending_purchase
      allow(ChargeProcessor).to receive(:get_or_search_charge).with(charge).and_return(nil)
      allow(ChargeProcessor).to receive(:get_charge_intent).and_return(instance_double(StripeChargeIntent, canceled?: true))

      expect(charge.sync_status_with_charge_processor(mark_as_failed: true)).to be(false)

      expect(charge.reload).to be_failed
      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
      expect(@subscription.purchases.is_pending_replacement).to be_empty
      expect(plan_change_notifications).to be_empty
    end

    it "keeps the change pending when status sync cannot establish the payment outcome",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      change_plan
      charge = pending_purchase
      allow(ChargeProcessor).to receive(:get_or_search_charge).with(charge).and_raise(ChargeProcessorError)

      expect(charge.sync_status_with_charge_processor(mark_as_failed: true)).to be(false)
      expect(charge.reload).to be_in_progress
      expect(change_plan).to include(success: false, error_message: Subscription::UpdaterService::BANK_STILL_ASKING_MESSAGE)
    end

    it "puts the member and the license back on the old plan when the bank refuses" do
      license = @original_purchase.reload.license
      comment = create(:comment, purchase: @original_purchase, commentable: @original_purchase)
      scheduled_change = create(:subscription_plan_change, subscription: @subscription, tier: @lower_tier)
      change_plan
      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
      unpaid_plan = @subscription.purchases.is_pending_replacement.sole
      expect(unpaid_plan).not_to eq(@original_purchase)
      expect(@subscription.purchases.for_library).to contain_exactly(@original_purchase)
      expect(@subscription.purchases.for_mobile_listing).to contain_exactly(@original_purchase)
      expect(@original_purchase.reload.should_be_audience_member?).to be(true)
      expect(unpaid_plan.should_be_audience_member?).to be(false)
      expect(@original_purchase.as_indexed_json["not_subscription_or_original_subscription_purchase"]).to be(true)
      expect(unpaid_plan.as_indexed_json["not_subscription_or_original_subscription_purchase"]).to be(false)
      expect(unpaid_plan.url_redirect).to be_nil
      expect(license.reload.purchase).to eq(@original_purchase)

      expect(refuse_in_browser).to eq(bank_did_not_approve)

      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
      expect(license.reload.purchase).to eq(@original_purchase)
      expect(comment.reload.purchase).to eq(@original_purchase)
      expect(@subscription.scheduled_plan_change).to eq(scheduled_change)
      expect(unpaid_plan.reload.url_redirect).to be_nil
      expect(unpaid_plan).to be_is_access_revoked
      expect(@subscription.price).to eq(@quarterly_product_price)
    end

    it "goes back to the paid plan after a second refusal" do
      2.times do
        expect(change_plan[:requires_card_action]).to eq(true)
        refuse_in_browser
      end

      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
      expect(@subscription.purchases.is_original_subscription_purchase.not_is_archived_original_subscription_purchase).to eq([@original_purchase])
    end

    it "refuses another change while the bank is still asking" do
      change_plan

      retry_change = -> { change_plan(tier: @original_tier, tier_price: @original_tier_quarterly_price, upgrade_price: 0) }
      refusal = { success: false, error_message: Subscription::UpdaterService::BANK_STILL_ASKING_MESSAGE }
      expect(retry_change.call).to eq(refusal)

      Feature.deactivate_user(:membership_card_action, @product.user)
      travel 2.hours do
        expect(retry_change.call).to eq(refusal)
      end
      expect(@subscription.reload.subscription_plan_changes.alive).to be_empty
      expect(@subscription.purchases.in_progress.count).to eq(1)

      Feature.activate_user(:membership_card_action, @product.user)
      refuse_in_browser
      expect(change_plan[:requires_card_action]).to eq(true)
      approve_in_browser

      expect(UpdateIntegrationsOnTierChangeWorker).to have_enqueued_sidekiq_job(@subscription.id, @original_purchase.id)
    end

    it "finishes the change after the bank approves" do
      license = @original_purchase.reload.license
      create(:subscription_plan_change, subscription: @subscription, tier: @lower_tier)
      posts = [@original_tier, @new_tier].map do |tier|
        create(:variant_installment, link: @product, base_variant: tier, shown_on_profile: true, send_emails: false, published_at: 1.day.ago)
      end
      counts = -> { [@original_tier, @new_tier].map { _1.reload.sales_count_for_inventory_cache } }
      original_counts = counts.call
      change_plan
      expect(@subscription.reload.updates_mobile_json_data.pluck(:external_id)).to eq([posts.first.external_id])
      expect(@subscription.subscription_mobile_json_data[:purchase_id]).to eq(@original_purchase.external_id)
      expect(counts.call).to eq([original_counts.first, original_counts.last + 1])
      travel 5.minutes
      expect_any_instance_of(Subscription).to receive(:send_updated_notifification_webhook).once.with(
        hash_including(plan_change_type: "upgrade", effective_as_of: Time.current, old_tier: @original_tier, new_tier: @new_tier,
                       old_price: @original_tier_quarterly_price.price_cents, new_price: @new_tier_quarterly_price.price_cents)
      )

      approve_in_browser

      expect(@subscription.reload.original_purchase.variant_attributes).to eq([@new_tier])
      expect(@subscription.updates_mobile_json_data.pluck(:external_id)).to eq([posts.last.external_id])
      expect(@subscription.scheduled_plan_change).to be_nil
      expect(counts.call).to eq([original_counts.first - @original_purchase.quantity, original_counts.last + 1])
      expect(@subscription.original_purchase.url_redirect).to be_present
      expect(@subscription.original_purchase).not_to be_is_access_revoked
      expect(license.reload.purchase).to eq(@subscription.original_purchase)
      expect(@original_purchase.reload.should_be_audience_member?).to be(false)
      expect(@subscription.original_purchase.should_be_audience_member?).to be(true)
      expect(@original_purchase.as_indexed_json["not_subscription_or_original_subscription_purchase"]).to be(false)
      expect(@subscription.original_purchase.as_indexed_json["not_subscription_or_original_subscription_purchase"]).to be(true)
      expect(@subscription.purchases.for_library).to contain_exactly(@subscription.original_purchase)
      expect(UpdateIntegrationsOnTierChangeWorker).to have_enqueued_sidekiq_job(@subscription.id, @original_purchase.id)
    end

    it "takes back an overdue change to a lower tier that the bank refuses" do
      travel_to(@originally_subscribed_at + 4.months)

      counts = -> { [@original_tier, @lower_tier].map { _1.reload.sales_count_for_inventory_cache } }
      original_counts = counts.call
      result = change_plan(tier: @lower_tier, tier_price: @lower_tier_quarterly_price, upgrade_price: @lower_tier_quarterly_price.price_cents)
      expect(result[:requires_card_action]).to eq(true)
      expect(pending_purchase).not_to be_is_upgrade_purchase
      expect(counts.call).to eq([original_counts.first, original_counts.last + 1])
      expect(@subscription.purchases.counts_towards_inventory.size).to eq(2)
      expect(@product.reload.sales_count_for_inventory_cache).to eq(1)
      Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
      @subscription.reload.update!(renewal_disabled_due_to_indian_card_mandate: true, indian_card_mandate_requires_reauthorization: true)
      refuse_in_browser
      expect(@subscription.reload.renewal_disabled_due_to_indian_card_mandate?).to be(false)
      expect(@subscription.indian_card_mandate_requires_reauthorization?).to be(false)
      expect(counts.call).to eq(original_counts)
      expect(@product.reload.sales_count_for_inventory_cache).to eq(1)

      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
      expect(plan_change_notifications).to be_empty
    end

    it "announces an overdue downgrade once after the bank approves",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/takes_back_an_overdue_change_to_a_lower_tier_that_the_bank_refuses" } do
      travel_to(@originally_subscribed_at + 4.months)

      result = change_plan(tier: @lower_tier, tier_price: @lower_tier_quarterly_price, upgrade_price: @lower_tier_quarterly_price.price_cents)
      expect(result[:requires_card_action]).to eq(true)
      expect(plan_change_notifications).to be_empty

      UnsubscribeAndFailWorker.new.perform(@subscription.id)
      expect(@subscription.reload).to be_alive
      expect(UnsubscribeAndFailWorker).to have_enqueued_sidekiq_job(@subscription.id)

      approve_in_browser
      expect(@subscription.reload).to be_alive

      expect(plan_change_notifications.size).to eq(1)
      expect(plan_change_notifications.first.last).to include("type" => "downgrade")
    end

    context "when the member types in a new card",
            vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/when_the_member_types_in_a_new_card" } do
      before do
        Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
        @former_card = @subscription.credit_card
      end

      it "changes the card and drops the former mandate as soon as the buyer approves" do
        @subscription.update!(stripe_mandate_id: "mandate_former", renewal_disabled_due_to_indian_card_mandate: true, indian_card_mandate_requires_reauthorization: true)
        expect(change_plan_on_new_card).to include(requires_card_action: true)
        new_card = pending_purchase.credit_card
        expect(new_card).not_to eq(@former_card)
        expect(@subscription).to have_attributes(credit_card: @former_card, stripe_mandate_id: "mandate_former", indian_card_mandate_requires_reauthorization: true)

        allow_any_instance_of(Purchase).to receive(:funds_held_by_gumroad?).and_return(false)
        allow_any_instance_of(Purchase).to receive(:confirm_charge_intent!) { |purchase| purchase.update!(stripe_transaction_id: "ch_awaiting_settlement") }
        expect(confirm).to be_nil

        expect(pending_purchase).to be_present
        expect(@subscription).to have_attributes(
          credit_card: new_card, stripe_mandate_id: nil, renewal_disabled_due_to_indian_card_mandate: false, indian_card_mandate_requires_reauthorization: false
        )
      end

      it "keeps the former card and its paused mandate when the buyer does not approve" do
        mandate = { stripe_mandate_id: "mandate_former", renewal_disabled_due_to_indian_card_mandate: true, indian_card_mandate_hold_pending: true }
        @subscription.update!(mandate)
        change_plan_on_new_card

        expect(refuse_in_browser).to eq(bank_did_not_approve)

        expect(@subscription.reload).to have_attributes(credit_card: @former_card, **mandate)
      end

      it "keeps the former card when the membership was canceled before the buyer approved" do
        change_plan_on_new_card
        allow(ChargeProcessor).to receive(:cancel_payment_intent!).and_raise(ChargeProcessorError)
        @subscription.reload.cancel_effective_immediately!(by_buyer: true)

        expect(confirm_canceled_payment).to include("change was canceled")

        expect(@subscription.reload.credit_card).to eq(@former_card)
      end

      it "mails the recipient of a gift about the new card only after they approve" do
        create(:gift, giftee_email: @user.email, gifter_purchase: @original_purchase, link: @product)
        @original_purchase.update!(is_gift_sender_purchase: true)
        @subscription.update!(credit_card: nil, user: nil)

        expect { change_plan_on_new_card }.not_to have_enqueued_mail(CustomerLowPriorityMailer, :subscription_giftee_added_card)
        expect(@subscription.reload.credit_card).to be_nil

        expect { approve_in_browser }.to have_enqueued_mail(CustomerLowPriorityMailer, :subscription_giftee_added_card).with(@subscription.id)
      end

      it "keeps a card another checkout saves while the bank processes this payment",
         vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/when_the_member_pays_from_the_card_declined_email" } do
        other_card = @former_card
        allow_any_instance_of(described_class).to receive(:charge_user!).and_wrap_original do |method, *args|
          method.call(*args).tap { @user.update!(credit_card: other_card) }
        end
        change_plan_on_new_card(declined: true)
        expect(@user.reload.credit_card).to eq(other_card)
        approve_in_browser
        expect(@user.reload.credit_card).to eq(other_card)
      end

      it "keeps a card another checkout saves while the member approves",
         vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/when_the_member_pays_from_the_card_declined_email" } do
        change_plan_on_new_card(declined: true)
        new_card = pending_purchase.credit_card
        other_card = @former_card
        @user.update!(credit_card: other_card)

        approve_in_browser

        expect(@subscription.reload.credit_card).to eq(new_card)
        expect(@user.reload.credit_card).to eq(other_card)
      end

      it "changes the card of the account only after approval when the member pays from the \"card declined\" email",
         vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/when_the_member_pays_from_the_card_declined_email" } do
        change_plan_on_new_card(declined: true)
        new_card = pending_purchase.credit_card
        expect(@subscription.credit_card).to eq(@former_card)
        expect(@user.reload.credit_card).to eq(@credit_card)

        approve_in_browser

        expect(@subscription.reload.credit_card).to eq(new_card)
        expect(@user.reload.credit_card).to eq(new_card)
      end
    end

    context "when the member has already stopped renewal",
            vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/hands_the_bank_s_question_to_the_browser" } do
      before do
        @subscription.cancel!(by_seller: false)
        @paid_through = @subscription.cancelled_at
        @requested_at = @subscription.user_requested_cancellation_at
        expect(change_plan).to include(requires_card_action: true)
      end

      it "does not restart after a later cancellation ends the membership" do
        charge = pending_purchase
        expect(@subscription.reload).to be_is_resubscription_pending_confirmation
        allow(ChargeProcessor).to receive(:cancel_payment_intent!).and_raise(ChargeProcessorError)
        @subscription.cancel_effective_immediately!(by_buyer: true)
        result = confirm_canceled_payment

        expect(@subscription.reload).not_to be_alive
        expect(@subscription).not_to be_is_resubscription_pending_confirmation
        expect(@subscription.original_purchase).to eq(@original_purchase)
        expect(charge.reload).to be_is_access_revoked
        expect(charge.url_redirect).to be_nil
        expect(result).to include("change was canceled")
        expect(RefundCanceledMembershipChangeJob).to have_enqueued_sidekiq_job(charge.id)
        expect(plan_change_notifications).to be_empty
      end

      it "keeps the paid term on refusal" do
        refuse_in_browser

        expect(@subscription.reload).to be_pending_cancellation
        expect(@subscription.cancelled_at).to eq(@paid_through)
        expect(@subscription).not_to be_deactivated
        expect(@subscription).not_to be_is_resubscription_pending_confirmation
      end

      def approve_and_reverse_payment(after_expiry: false)
        allow_any_instance_of(Purchase).to receive(:funds_held_by_gumroad?).and_return(false)
        allow_any_instance_of(Purchase).to receive(:confirm_charge_intent!) { |purchase| purchase.update!(stripe_transaction_id: "ch_scheduled_restart") }

        expect(confirm).to be_nil
        expect(@subscription.reload.cancelled_at).to be_nil
        travel_to(@paid_through + 1.minute) if after_expiry
        allow(ChargeProcessor).to receive(:get_or_search_charge).and_return(double(status: "succeeded", refunded: true))
        expect(pending_purchase.sync_status_with_charge_processor(mark_as_failed: true)).to be(false)
      end

      it "ends access when the paid term expires before the reversal" do
        approve_and_reverse_payment(after_expiry: true)

        expect(@subscription.reload).to be_deactivated
        expect(@subscription.cancelled_at).to eq(@paid_through)
        expect(@subscription.purchases.counts_towards_inventory).to be_empty
      end

      it "restores the cancellation when Stripe reverses the payment" do
        approve_and_reverse_payment

        expect(@subscription.reload).to be_pending_cancellation
        expect(@subscription.cancelled_at).to eq(@paid_through)
        expect(@subscription.user_requested_cancellation_at).to eq(@requested_at)
        expect(@subscription).to be_cancelled_by_buyer
        expect(@subscription).not_to be_deactivated
      end
    end

    it "finishes an approved restart once when settlement is late",
       vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/takes_back_the_plan_of_a_refused_restart_and_ends_the_membership_again" } do
      travel_to(@originally_subscribed_at + 4.months)
      @subscription.cancel_effective_immediately!(by_buyer: true)
      seats = @new_tier.reload.sales_count_for_inventory_cache
      change_plan(upgrade_price: @new_tier_quarterly_price.price_cents)
      expect(@subscription.reload).to be_is_resubscription_pending_confirmation
      expect(@new_tier.reload.sales_count_for_inventory_cache).to eq(seats + 1)
      expect(@subscription.purchases.counts_towards_inventory).to contain_exactly(@subscription.purchases.is_pending_replacement.sole)
      expect(@subscription).not_to be_alive
      expect(@subscription.subscription_mobile_json_data).to be_nil
      expect(ActivateIntegrationsWorker.jobs).to be_empty
      allow_any_instance_of(Purchase).to receive(:funds_held_by_gumroad?).and_return(false)
      allow_any_instance_of(Purchase).to receive(:confirm_charge_intent!) { |purchase| purchase.update!(stripe_transaction_id: "ch_late_restart") }
      expect_any_instance_of(Subscription).to receive(:send_restart_notifications!).once
      expect_any_instance_of(Subscription).to receive(:log_indian_card_mandate_restart).once

      expect(confirm).to be_nil
      expect(@subscription.reload).not_to be_is_resubscription_pending_confirmation
      expect(confirm).to be_nil
      expect(@subscription.reload).to be_alive
      expect(@new_tier.reload.sales_count_for_inventory_cache).to eq(seats + 1)

      allow(ChargeProcessor).to receive(:get_or_search_charge).and_return(double(status: "succeeded", disputed: true))
      expect(pending_purchase.sync_status_with_charge_processor(mark_as_failed: true)).to be(false)
      expect(@subscription.reload).not_to be_alive
      expect(@subscription.original_purchase).to eq(@original_purchase)
      expect(@subscription.purchases.counts_towards_inventory).to be_empty
      expect(@new_tier.reload.sales_count_for_inventory_cache).to eq(seats)
    end

    it "takes back the plan of a refused restart and ends the membership again" do
      travel_to(@originally_subscribed_at + 4.months)
      @subscription.cancel_effective_immediately!(by_buyer: true)
      seats = @new_tier.reload.sales_count_for_inventory_cache

      result = change_plan(upgrade_price: @new_tier_quarterly_price.price_cents)
      expect(result[:requires_card_action]).to eq(true)
      expect(@subscription.reload).not_to be_alive
      ended_at = @subscription.deactivated_at
      expect(@new_tier.reload.sales_count_for_inventory_cache).to eq(seats + 1)
      travel 2.minutes do
        refuse_in_browser
      end
      expect(@subscription.reload.deactivated_at).to eq(ended_at)
      expect(@subscription.failed_at).to be_nil
      expect(@new_tier.reload.sales_count_for_inventory_cache).to eq(seats)

      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
      expect(@subscription).not_to be_alive
    end

    context "when a restart pays with the card of the buyer's account",
            vcr: { cassette_name: "Subscription_UpdaterService_when_the_bank_asks_the_buyer_at_every_payment/when_the_feature_is_on/takes_back_the_plan_of_a_refused_restart_and_ends_the_membership_again" } do
      let(:former_card) { create(:indian_stripe_credit_card, card_country: "US") }
      let!(:account_card) { @subscription.credit_card }

      before do
        @subscription.update!(credit_card: former_card)
        travel_to(@originally_subscribed_at + 4.months)
        @subscription.cancel_effective_immediately!(by_buyer: true)
      end

      def restart_on_account_card
        result = change_plan(upgrade_price: @new_tier_quarterly_price.price_cents, card: { use_existing_card: true, account_card: })

        expect(result).to include(requires_card_action: true)
        expect(pending_purchase.credit_card).to eq(account_card)
        expect(@subscription.credit_card).to eq(former_card)
      end

      it "moves the membership to that card when the bank approves" do
        restart_on_account_card

        approve_in_browser

        expect(@subscription.reload.credit_card).to eq(account_card)
      end

      context "when the saved card needs a mandate and the bank asks for confirmation" do
        before do
          account_card.update_column(:card_country, "IN")
          Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @product.user)
          mandate = Stripe::Mandate.construct_from(id: "mandate_selected", status: "active", payment_method: account_card.processor_payment_method_id)
          allow_any_instance_of(Subscription).to receive(:indian_card_mandate_for).with(account_card.id).and_return([mandate, "active", nil])
          intent = Stripe::PaymentIntent.construct_from(id: "pi_restart", status: "requires_action", client_secret: "pi_restart_secret",
                                                        next_action: { type: "use_stripe_sdk" }, payment_method: account_card.processor_payment_method_id)
          allow(Stripe::PaymentIntent).to receive(:create).and_return(intent)
        end

        it "keeps the selected card's verified mandate when the bank approves" do
          restart_on_account_card
          approve_in_browser

          expect(@subscription.reload).to have_attributes(credit_card: account_card, stripe_mandate_id: "mandate_selected", alive?: true)
        end

        it "keeps the former card and mandate when the bank refuses" do
          @subscription.update!(stripe_mandate_id: "mandate_previous")
          restart_on_account_card
          refuse_in_browser

          expect(@subscription.reload).to have_attributes(credit_card: former_card, stripe_mandate_id: "mandate_previous", alive?: false)
        end
      end

      it "keeps the former card when the bank refuses" do
        restart_on_account_card

        refuse_in_browser

        expect(@subscription.reload).to have_attributes(credit_card: former_card, alive?: false)
      end
    end
  end
end
