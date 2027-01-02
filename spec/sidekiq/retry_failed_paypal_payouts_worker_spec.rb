# frozen_string_literal: true

describe RetryFailedPaypalPayoutsWorker do
  describe "perform" do
    it "calls `Payouts.create_payments_for_balances_up_to_date_for_users`" do
      payout_period_end_date = User::PayoutSchedule.manual_payout_end_date
      failed_payment = create(:payment_failed, user: create(:user), payout_period_end_date:)

      expect(Payouts).to receive(:create_payments_for_balances_up_to_date_for_users).with(payout_period_end_date, PayoutProcessorType::PAYPAL, [failed_payment.user], { perform_async: true, retrying: true })
      described_class.new.perform
    end

    it "does nothing if no failed payouts" do
      expect(Payouts).to_not receive(:create_payments_for_balances_up_to_date_for_users)
      described_class.new.perform
    end

    it "retries a PayPal payout that failed because MassPay never reached PayPal" do
      payout_period_end_date = User::PayoutSchedule.manual_payout_end_date
      failed_payment = create(:payment_failed, user: create(:user), payout_period_end_date:,
                                               failure_reason: Payment::FailureReason::PROCESSOR_UNAVAILABLE)

      expect(Payouts).to receive(:create_payments_for_balances_up_to_date_for_users).with(payout_period_end_date, PayoutProcessorType::PAYPAL, [failed_payment.user], { perform_async: true, retrying: true })
      described_class.new.perform
    end

    it "retries a PayPal payout that failed because our own PayPal balance was short" do
      payout_period_end_date = User::PayoutSchedule.manual_payout_end_date
      failed_payment = create(:payment_failed, user: create(:user), payout_period_end_date:,
                                               failure_reason: Payment::FailureReason::GUMROAD_PAYPAL_BALANCE_SHORT)

      expect(Payouts).to receive(:create_payments_for_balances_up_to_date_for_users).with(payout_period_end_date, PayoutProcessorType::PAYPAL, [failed_payment.user], { perform_async: true, retrying: true })
      described_class.new.perform
    end

    it "retries a PayPal payout that failed because PayPal denied the whole batch" do
      payout_period_end_date = User::PayoutSchedule.manual_payout_end_date
      failed_payment = create(:payment_failed, user: create(:user), payout_period_end_date:,
                                               failure_reason: Payment::FailureReason::PAYPAL_BATCH_DENIED)

      expect(Payouts).to receive(:create_payments_for_balances_up_to_date_for_users).with(payout_period_end_date, PayoutProcessorType::PAYPAL, [failed_payment.user], { perform_async: true, retrying: true })
      described_class.new.perform
    end

    it "does not retry a PayPal payout whose MassPay search found nothing" do
      payout_period_end_date = User::PayoutSchedule.manual_payout_end_date
      create(:payment_failed, user: create(:user), payout_period_end_date:,
                              failure_reason: Payment::FailureReason::TRANSACTION_NOT_FOUND)

      expect(Payouts).to_not receive(:create_payments_for_balances_up_to_date_for_users)
      described_class.new.perform
    end
  end
end
