# frozen_string_literal: true

require "spec_helper"

describe Purchase::ChargeEventsHandler, :vcr do
  include CurrencyHelper
  include ProductsHelper

  describe "charge event looked up by external ID" do
    let(:purchase) { create(:purchase, price_cents: 100, total_transaction_cents: 100, fee_cents: 30) }
    let(:event) { build(:charge_event_dispute_formalized, charge_reference: purchase.external_id) }

    before do
      allow_any_instance_of(Purchase).to receive(:create_dispute_evidence_if_needed!).and_return(nil)
    end

    it "uses charge_reference which is expected to be the purchase external ID" do
      Purchase.handle_charge_event(event)
      purchase.reload
      expect(purchase.stripe_status).to eq(event.comment)
      expect(purchase.chargeback_date.to_i).to eq(event.created_at.to_i)
    end
  end

  describe "charge event with no matching chargeable" do
    context "when the event requires action" do
      it "notifies for a dispute formalized event" do
        expect(ErrorNotifier).to receive(:notify).with(/Could not find a Chargeable/)
        Purchase.handle_charge_event(build(:charge_event_dispute_formalized, charge_id: "py_nonexistent", charge_reference: nil))
      end

      it "notifies for a settlement declined event" do
        expect(ErrorNotifier).to receive(:notify).with(/Could not find a Chargeable/)
        Purchase.handle_charge_event(build(:charge_event_settlement_declined, charge_id: "py_nonexistent", charge_reference: nil))
      end

      it "notifies for a refund failed event on the platform endpoint" do
        expect(ErrorNotifier).to receive(:notify).with(/Could not find a Chargeable/)
        Purchase.handle_charge_event(build(:charge_event_refund_failed, charge_id: "py_nonexistent", charge_reference: nil))
      end

      it "notifies for a refund updated event on the platform endpoint" do
        expect(ErrorNotifier).to receive(:notify).with(/Could not find a Chargeable/)
        event = build(:charge_event, type: ChargeEvent::TYPE_CHARGE_REFUND_UPDATED, comment: "refund.updated",
                                     charge_id: "py_nonexistent", charge_reference: nil, extras: { refund_status: "pending" })
        Purchase.handle_charge_event(event)
      end
    end

    context "when the event does not require action" do
      it "ignores an informational event from an unrelated connected account charge" do
        expect(ErrorNotifier).not_to receive(:notify)
        Purchase.handle_charge_event(build(:charge_event_informational, charge_id: "py_nonexistent", charge_reference: nil))
      end

      it "ignores a charge succeeded event from an unrelated connected account charge" do
        expect(ErrorNotifier).not_to receive(:notify)
        Purchase.handle_charge_event(build(:charge_event_charge_succeeded, charge_id: "py_nonexistent", charge_reference: nil))
      end

      it "ignores a payment failed event from an unrelated connected account charge" do
        expect(ErrorNotifier).not_to receive(:notify)
        Purchase.handle_charge_event(build(:charge_event_payment_failed, charge_id: "py_nonexistent", charge_reference: nil))
      end

      it "ignores a refund failed event for a connected account's own refund" do
        expect(ErrorNotifier).not_to receive(:notify)
        event = build(:charge_event_refund_failed, charge_id: "py_nonexistent", charge_reference: nil,
                                                   extras: { refund_status: "failed", stripe_connect_account_id: "acct_1MExampleConnect" })
        Purchase.handle_charge_event(event)
      end

      it "ignores a refund updated event for a connected account's own refund" do
        expect(ErrorNotifier).not_to receive(:notify)
        event = build(:charge_event, type: ChargeEvent::TYPE_CHARGE_REFUND_UPDATED, comment: "refund.updated",
                                     charge_id: "py_nonexistent", charge_reference: nil,
                                     extras: { refund_status: "pending", stripe_connect_account_id: "acct_1MExampleConnect" })
        Purchase.handle_charge_event(event)
      end

      it "ignores a dispute formalized event for a connected account's own charge" do
        expect(ErrorNotifier).not_to receive(:notify)
        event = build(:charge_event_dispute_formalized, charge_id: "py_nonexistent", charge_reference: nil,
                                                        extras: { charge_processor_dispute_id: "dp_1", reason: "fraudulent",
                                                                  stripe_connect_account_id: "acct_1MExampleConnect" })
        Purchase.handle_charge_event(event)
      end

      it "ignores dispute won/lost events for a connected account's own charge" do
        expect(ErrorNotifier).not_to receive(:notify)
        [ChargeEvent::TYPE_DISPUTE_WON, ChargeEvent::TYPE_DISPUTE_LOST].each do |type|
          event = build(:charge_event, type:, comment: "charge.dispute.closed",
                                       charge_id: "py_nonexistent", charge_reference: nil,
                                       extras: { charge_processor_dispute_id: "dp_1", stripe_connect_account_id: "acct_1MExampleConnect" })
          Purchase.handle_charge_event(event)
        end
      end
    end
  end

  describe "setting the purchase fee from a charge event" do
    before do
      @l = create(:product)
      @p = create(:purchase, link: @l, seller: @l.user, price_cents: 100,
                             total_transaction_cents: 100)
      @p.processor_fee_cents = 0
      @p.save!

      @e = build(:charge_event_informational, charge_reference: @p.external_id, extras: { "fee_cents" => 30_00 })
    end

    it "set the fee on the purchase if the information charge event has the info" do
      expect(@p.processor_fee_cents).to eq(0)

      Purchase.handle_charge_event(@e)
      @p.reload

      expect(@p.stripe_status).to eq(@e.comment)
      expect(@p.processor_fee_cents).to eq(@e.extras["fee_cents"])
    end
  end

  describe "informational charge event for purchase" do
    before do
      @initial_balance = 200
      @u = create(:user, unpaid_balance_cents: @initial_balance)
      @l = create(:product, user: @u)
      @p = create(:purchase, link: @l, seller: @l.user, stripe_transaction_id: "ch_zitkxbhds3zqlt", price_cents: 100,
                             total_transaction_cents: 100, fee_cents: 30)
      @e = build(:charge_event_informational, charge_id: "ch_zitkxbhds3zqlt")
      allow_any_instance_of(Purchase).to receive(:fight_chargeback).and_return(true)
    end

    it "does not affect seller balance" do
      Purchase.handle_charge_event(@e)
      @p.reload
      @u.reload
      verify_balance(@u, @initial_balance)
    end

    it "updates purchase current status" do
      Purchase.handle_charge_event(@e)
      @p.reload
      expect(@p.stripe_status).to eq @e.comment
    end
  end

  describe "charge succeeded event for purchase" do
    let(:initial_balance) { 200 }
    let(:seller) { create(:user, unpaid_balance_cents: initial_balance) }
    let!(:recurring_purchase) do
      create(
        :recurring_membership_purchase,
        stripe_transaction_id: "ch_2ORDpK9e1RjUNIyY0eJyh91P",
        price_cents: 100,
        total_transaction_cents: 100,
        fee_cents: 30,
        purchase_state: "in_progress",
        card_country: Compliance::Countries::IND.alpha2
      )
    end
    let(:event) { build(:charge_event_charge_succeeded, charge_id: "ch_2ORDpK9e1RjUNIyY0eJyh91P") }

    before do
      expect_any_instance_of(Purchase).to receive(:handle_event_informational!).and_call_original
      expect_any_instance_of(Purchase).to receive(:save_charge_data)
      expect_any_instance_of(Purchase).to receive(:update_balance_and_mark_successful!)
    end

    it "does not affect seller balance" do
      Purchase.handle_charge_event(event)
      recurring_purchase.reload
      seller.reload
      verify_balance(seller, initial_balance)
    end

    it "updates purchase current status" do
      Purchase.handle_charge_event(event)
      recurring_purchase.reload
      expect(recurring_purchase.stripe_status).to eq event.comment
    end
  end

  describe "serializing an Indian off-session success event" do
    let(:purchase) do
      create(
        :recurring_membership_purchase,
        stripe_transaction_id: "ch_2ORDpK9e1RjUNIyY0eJyh91P",
        purchase_state: "in_progress",
        card_country: Compliance::Countries::IND.alpha2
      )
    end
    let(:event) { build(:charge_event_charge_succeeded, charge_id: purchase.stripe_transaction_id) }

    it "does not finalize after another caller succeeds while the processor lookup is in flight" do
      allow(ChargeProcessor).to receive(:get_charge).and_return(nil)
      allow(purchase).to receive(:with_lock).and_wrap_original do |original, &block|
        Purchase.where(id: purchase.id).update_all(purchase_state: "successful")
        original.call(&block)
      end
      expect(purchase).to_not receive(:save_charge_data)
      expect(purchase).to_not receive(:update_balance_and_mark_successful!)

      purchase.handle_event_succeeded!(event)

      expect(purchase.reload).to be_successful
    end
  end

  describe "UPI Autopay off-session events" do
    let(:credit_card) do
      CreditCard.create!(
        charge_processor_id: StripeChargeProcessor.charge_processor_id,
        payment_method_type: "upi",
        stripe_customer_id: "cus_upi_renewal",
        processor_payment_method_id: "pm_upi_renewal",
        stripe_fingerprint: "pm_upi_renewal",
        visual: "UPI",
        card_type: CardType::UPI,
        card_country: Compliance::Countries::IND.alpha2,
        recurring_authorization_verified_at: Time.current,
        recurring_authorization_currency: Currency::INR,
        recurring_authorization_max_amount_cents: 100_000
      )
    end
    let(:purchase) do
      create(
        :recurring_membership_purchase,
        credit_card:,
        stripe_transaction_id: "ch_upi_renewal",
        purchase_state: "in_progress"
      )
    end
    it "keeps the billing date for an update that finishes a day later" do
      purchase.update!(previous_original_purchase_id: purchase.subscription.original_purchase.id, created_at: 1.day.ago)
      event = build(:charge_event, type: ChargeEvent::TYPE_PAYMENT_INTENT_SUCCEEDED, charge_id: purchase.stripe_transaction_id)
      processor_charge = double
      allow(ChargeProcessor).to receive(:get_charge).and_return(processor_charge)
      expect(purchase).to receive(:save_charge_data).with(processor_charge)
      expect_any_instance_of(Subscription).to receive(:handle_purchase_success).with(purchase, succeeded_at: purchase.created_at)

      purchase.handle_event_succeeded!(event)
    end

    it "retains mandate failure handling for an update without a card prompt" do
      purchase.update!(previous_original_purchase_id: purchase.subscription.original_purchase.id)
      event = build(:charge_event_payment_failed, charge_id: purchase.stripe_transaction_id)
      expect_any_instance_of(Subscription).to receive(:handle_purchase_failure).with(purchase)

      purchase.handle_event_failed!(event)
    end

    it "finalizes a successful renewal" do
      processor_charge = double
      event = build(:charge_event_charge_succeeded, charge_id: purchase.stripe_transaction_id)
      allow(ChargeProcessor).to receive(:get_charge).and_return(processor_charge)
      expect(purchase).to receive(:save_charge_data).with(processor_charge)
      expect_any_instance_of(Subscription).to receive(:handle_purchase_success).with(purchase, succeeded_at: nil)

      purchase.handle_event_succeeded!(event)
    end

    it "finalizes a failed renewal" do
      event = build(
        :charge_event_payment_failed,
        charge_id: purchase.stripe_transaction_id,
        extras: { "stripe_error_code" => "india_recurring_payment_mandate_canceled" }
      )
      expect_any_instance_of(Subscription).to receive(:handle_purchase_failure)
        .with(have_attributes(stripe_error_code: "india_recurring_payment_mandate_canceled"))

      purchase.handle_event_failed!(event)
    end
  end

  describe "payment failed event for a client-confirmed gift charge" do
    it "fails the gift and the giftee purchase along with the gifter purchase" do
      gift = create(:gift)
      charge = create(:charge, order: create(:order), client_confirmed: true, stripe_payment_intent_id: "pi_gift_declined")
      gifter_purchase = create(:purchase_in_progress, link: gift.link, gift_given: gift, is_gift_sender_purchase: true)
      giftee_purchase = create(:free_purchase, link: gift.link, gift_received: gift, is_gift_receiver_purchase: true, purchase_state: "in_progress")
      charge.purchases << gifter_purchase

      charge.handle_event_failed!(build(:charge_event_payment_failed, extras: { "stripe_error_code" => "card_declined_generic_decline" }))

      expect(gifter_purchase.reload).to be_failed
      expect(gift.reload).to be_failed
      expect(giftee_purchase.reload).to be_gift_receiver_purchase_failed
    end
  end

  describe "payment failed event for purchase" do
    before do
      @initial_balance = 200
      @u = create(:user, unpaid_balance_cents: @initial_balance)
      @l = create(:product, user: @u)
      subscription = create(:subscription)
      create(:membership_purchase, subscription:)
      purchase_external_id = "q3jUBQrrGrIId3SjC4VJ0g=="
      @p = create(:purchase, id: ObfuscateIds.decrypt(purchase_external_id), link: @l, seller: @l.user, price_cents: 100,
                             total_transaction_cents: 100, fee_cents: 30, purchase_state: "in_progress", card_country: "IN",
                             subscription:)
      @e = build(:charge_event_payment_failed, charge_reference: purchase_external_id)

      allow(Purchase).to receive(:find_by_external_id).with(purchase_external_id).and_return(@p)
      expect_any_instance_of(Purchase).to receive(:handle_event_informational!).and_call_original
      expect_any_instance_of(Subscription).to receive(:handle_purchase_failure)
    end

    it "does not affect seller balance" do
      Purchase.handle_charge_event(@e)
      @p.reload
      @u.reload
      verify_balance(@u, @initial_balance)
    end

    it "updates purchase current status" do
      Purchase.handle_charge_event(@e)
      @p.reload
      expect(@p.stripe_status).to eq @e.comment
    end

    it "finds the purchase using processor_payment_intent and marks it as failed" do
      processor_payment_intent_id = "pi_123456"
      @p.create_processor_payment_intent!(intent_id: processor_payment_intent_id)

      event = build(:charge_event_payment_failed, charge_id: nil, processor_payment_intent_id:)
      expect(event.charge_reference).to be nil
      expect(event.charge_id).to be nil
      expect(event.processor_payment_intent_id).to eq processor_payment_intent_id
      expect_any_instance_of(Purchase).to receive(:handle_event_failed!).and_call_original

      Purchase.handle_charge_event(event)
    end
  end

  describe "handles charge event notification" do
    let(:charge_event) { build(:charge_event_informational) }

    it "calls purchase's handle_charge_event" do
      expect(Purchase).to receive(:handle_charge_event).with(charge_event).once
      expect(ServiceCharge).to_not receive(:handle_charge_processor_event)
      ActiveSupport::Notifications.instrument(ChargeProcessor::NOTIFICATION_CHARGE_EVENT, charge_event:)
    end
  end

  describe "#handle charge event" do
    let(:transaction_id) { "ch_zitkxbhds3zqlt" }
    let(:initial_balance) { 10_000 }
    let(:seller) { create(:user, unpaid_balance_cents: initial_balance) }
    let(:product) { create(:product, user: seller) }
    let(:balance) { seller.balances.reload.last }
    let(:purchase) { create(:purchase, stripe_transaction_id: transaction_id, link: product) }
    let!(:purchase_event) { create(:event, event_name: "purchase", purchase_id: purchase.id, link_id: product.id) }
    let(:calculated_fingerprint) { "3dfakl93klfdjsa09rn" }

    it "handles stripe events correctly - type informational" do
      charge_event = build(:charge_event, charge_id: transaction_id, comment: "charge.succeeded")

      Purchase.handle_charge_event(charge_event)

      purchase.reload
      expect(purchase.stripe_status).to eq "charge.succeeded"
    end

    it "sets the purchase chargeback_date flag and email us" do
      charge_event = build(:charge_event_dispute_formalized, charge_id: transaction_id)
      mail = double("mail")
      expect(mail).to receive(:deliver_later)
      allow(AdminMailer).to receive(:chargeback_notify).and_return(mail)

      Purchase.handle_charge_event(charge_event)
      expect(FightDisputeJob).to have_enqueued_sidekiq_job(purchase.dispute.id)
      expect(AdminMailer).to have_received(:chargeback_notify).with(purchase.dispute.id)

      purchase.reload
      seller.reload
      verify_balance(seller, initial_balance - purchase.payment_cents)
      expect(purchase.purchase_chargeback_balance).to eq balance
      expect(purchase.chargeback_date.to_i).to eq charge_event.created_at.to_i
      expect(Event.last.event_name).to eq "chargeback"
      expect(Event.last.purchase_id).to eq purchase.id
    end

    it "enqueues LowBalanceFraudCheckWorker" do
      charge_event = build(:charge_event_dispute_formalized, charge_id: transaction_id)
      Purchase.handle_charge_event(charge_event)

      expect(FightDisputeJob).to have_enqueued_sidekiq_job(purchase.dispute.id)
      expect(LowBalanceFraudCheckWorker).to have_enqueued_sidekiq_job(purchase.id)
    end

    it "enqueues UpdateSalesRelatedProductsInfosJob" do
      UpdateSalesRelatedProductsInfosJob.jobs.clear
      Purchase.handle_charge_event(build(:charge_event_dispute_formalized, charge_id: transaction_id))

      expect(FightDisputeJob).to have_enqueued_sidekiq_job(purchase.dispute.id)
      expect(UpdateSalesRelatedProductsInfosJob).to have_enqueued_sidekiq_job(purchase.id, false)
    end

    it "updates dispute evidence as seller contacted" do
      charge_event = build(:charge_event_dispute_formalized, charge_id: transaction_id)
      Purchase.handle_charge_event(charge_event)

      expect(purchase.dispute.dispute_evidence.seller_contacted?).to eq(true)
    end

    context "when the purchase is not eligible for a dispute evidence" do
      before do
        allow_any_instance_of(Purchase).to receive(:eligible_for_dispute_evidence?).and_return(false)
      end

      it "doesn't enqueue FightDisputeJob job" do
        charge_event = build(:charge_event_dispute_formalized, charge_id: transaction_id)
        Purchase.handle_charge_event(charge_event)
        expect(FightDisputeJob).not_to have_enqueued_sidekiq_job(purchase.dispute.id)
      end
    end

    context "when a chargeback is reversed" do
      it "enqueues UpdateSalesRelatedProductsInfosJob" do
        purchase.update!(chargeback_date: 1.day.ago)
        UpdateSalesRelatedProductsInfosJob.jobs.clear
        Purchase.handle_charge_event(build(:charge_event_dispute_won, charge_id: transaction_id))

        expect(UpdateSalesRelatedProductsInfosJob).to have_enqueued_sidekiq_job(purchase.id, true)
      end
    end

    it "handles dispute formalized event properly for partially refunded purchase" do
      partially_refunded_cents = 50
      create(:refund, purchase:, amount_cents: 50, fee_cents: 15)
      purchase.stripe_partially_refunded = true
      purchase.save!
      amount_refundable_cents = purchase.amount_refundable_cents
      expect(amount_refundable_cents).to eq(purchase.price_cents - partially_refunded_cents)

      charge_event = build(:charge_event_dispute_formalized, charge_id: transaction_id)
      mail = double("mail")
      expect(mail).to receive(:deliver_later)
      expect(AdminMailer).to receive(:chargeback_notify).and_return(mail)
      Purchase.handle_charge_event(charge_event) # This will decrement 31c from seller balance
      purchase.reload
      seller.reload
      verify_balance(seller, initial_balance - (amount_refundable_cents * (1 - (purchase.fee_cents.to_f / purchase.price_cents.to_f))).ceil) # 10000 - (50 * (1 - (39 / 100))) = 9969
      expect(purchase.purchase_chargeback_balance).to eq balance
      expect(purchase.chargeback_date.to_i).to eq charge_event.created_at.to_i
      expect(Event.last.event_name).to eq "chargeback"
      expect(Event.last.purchase_id).to eq purchase.id
    end

    describe "dispute formalized event for free trial subscriptions" do
      let(:charge_event) { build(:charge_event_dispute_formalized, charge_id: transaction_id) }
      let(:original_purchase) { create(:free_trial_membership_purchase, price_cents: 100, should_exclude_product_review: false) }
      let(:subscription) { original_purchase.subscription }
      let!(:purchase) do create(:purchase, stripe_transaction_id: transaction_id, subscription:,
                                           link: original_purchase.link, price_cents: 100, chargeback_date: Date.today - 10.days,
                                           url_redirect: create(:url_redirect)) end

      before do
        allow_any_instance_of(Purchase).to receive(:create_dispute_evidence_if_needed!).and_return(nil)
      end

      it "prevents the subscriber's review from being counted" do
        expect do
          Purchase.handle_charge_event(charge_event)
        end.to change { original_purchase.reload.should_exclude_product_review? }.from(false).to(true)
      end
    end

    # Can happen due to charge processor (Braintree) bugs
    describe "chargeback events for unsuccessful purchases" do
      let!(:purchase) do
        p = create(:purchase_with_balance)
        p.update!(purchase_state: "failed")
        p
      end

      describe "chargeback notification received" do
        it "does not process the message" do
          expect(purchase).to_not receive(:process_refund_or_chargeback_for_purchase_balance)
          expect(purchase).to_not receive(:process_refund_or_chargeback_for_affiliate_credit_balance)
          expect(ErrorNotifier).to receive(:notify)

          Purchase.handle_charge_event(build(:charge_event_dispute_formalized, charge_id: purchase.stripe_transaction_id))
        end
      end

      describe "chargeback reversed notification received" do
        it "does not process the message" do
          expect(Credit).to_not receive(:create)
          expect(ErrorNotifier).to receive(:notify)

          Purchase.handle_charge_event(build(:charge_event_dispute_won, charge_id: purchase.stripe_transaction_id))
        end
      end
    end

    describe "refunded purchase" do
      it "enqueues UpdateSalesRelatedProductsInfosJob" do
        purchase.refund_purchase!(FlowOfFunds.build_simple_flow_of_funds(Currency::USD, 100), purchase.seller_id)

        expect(UpdateSalesRelatedProductsInfosJob).to have_enqueued_sidekiq_job(purchase.id, true)
      end
    end

    describe "settlement declined event" do
      let(:settlement_decline_flow_of_funds) { FlowOfFunds.build_simple_flow_of_funds(Currency::USD, -100) }

      describe "for a unsuccessful purchase" do
        before do
          purchase.purchase_state = "failed"
          purchase.save!
        end

        it "notifies error tracker" do
          expect(ErrorNotifier).to receive(:notify)
          Purchase.handle_charge_event(build(:charge_event_dispute_formalized, charge_id: purchase.stripe_transaction_id))
        end
      end

      describe "for a successful purchase" do
        it "marks the purchased as refunded, updates balances" do
          expect_any_instance_of(Purchase).to receive(:refund_purchase!).and_call_original
          expect_any_instance_of(Purchase).to receive(:process_refund_or_chargeback_for_purchase_balance)
          expect_any_instance_of(Purchase).to receive(:process_refund_or_chargeback_for_affiliate_credit_balance)
          expect_any_instance_of(ErrorNotifier).to_not receive(:notify)

          Purchase.handle_charge_event(build(:charge_event_settlement_declined, charge_id: purchase.stripe_transaction_id, flow_of_funds: settlement_decline_flow_of_funds))
        end
      end

      describe "for a subscription purchase" do
        let(:event) { build(:charge_event_settlement_declined, charge_id: transaction_id, flow_of_funds: settlement_decline_flow_of_funds) }
        let(:product) { create(:subscription_product, user: seller) }
        let(:subscription) { create(:subscription, link: product, cancelled_at: nil) }
        let!(:purchase) do
          create(:purchase, stripe_transaction_id: transaction_id, link: product,
                            is_original_subscription_purchase: true, subscription:)
        end

        it "cancels the subscription" do
          Purchase.handle_charge_event(event)

          expect(subscription.reload.cancelled_at).to be_present
        end

        context "when the seller has since converted the product away from a membership" do
          before do
            product.is_recurring_billing = false
            product.native_type = Link::NATIVE_TYPE_COURSE
            product.save!(validate: false)
          end

          it "still cancels the subscription" do
            Purchase.handle_charge_event(event)

            expect(subscription.reload.cancelled_at).to be_present
          end
        end

        context "when the subscription is already deactivated" do
          before do
            subscription.update!(cancelled_at: 2.days.ago, deactivated_at: 2.days.ago)
          end

          it "does not cancel it again" do
            expect_any_instance_of(Subscription).to_not receive(:cancel_effective_immediately!)

            Purchase.handle_charge_event(event)
          end
        end

        context "when the purchase is an installment plan" do
          let(:product) { create(:product, :with_installment_plan, user: seller) }
          let(:subscription) { create(:subscription, link: product, is_installment_plan: true, cancelled_at: nil) }

          # The model rejects a by_buyer cancel on an installment plan, so cancelling here would
          # raise before the giftee and product-purchase bookkeeping below it.
          it "leaves the plan alone and still refunds the purchase" do
            expect { Purchase.handle_charge_event(event) }.to_not raise_error

            expect(subscription.reload.cancelled_at).to be_nil
            expect(purchase.reload.refunds.count).to eq(1)
          end
        end
      end
    end
  end

  def verify_balance(user, expected_balance)
    expect(user.unpaid_balance_cents).to eq expected_balance
  end
end
