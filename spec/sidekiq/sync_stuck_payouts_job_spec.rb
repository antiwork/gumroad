# frozen_string_literal: true

describe SyncStuckPayoutsJob do
  describe "#perform" do
    context "when processor type is PayPal" do
      before do
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "completed", txn_id: "12345", processor_fee_cents: 0)
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "completed", txn_id: "67890", processor_fee_cents: 0)

        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "failed")
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "failed")

        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "cancelled")
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "cancelled")

        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "returned")
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "returned")

        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "reversed")
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "reversed")
      end

      it "syncs all stuck PayPal payouts" do
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "creating")
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "creating")

        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "processing")
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "processing")
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "processing")

        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "unclaimed")
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "unclaimed")

        expect(PaypalPayoutProcessor).to receive(:search_payment_on_paypal).exactly(7).times

        described_class.new.perform(PayoutProcessorType::PAYPAL)
      end

      it "does not sync those payments that are not either in 'creating', 'processing', or 'unclaimed' state" do
        expect(PaypalPayoutProcessor).not_to receive(:get_latest_payment_state_from_paypal)
        expect(PaypalPayoutProcessor).not_to receive(:search_payment_on_paypal)

        described_class.new.perform(PayoutProcessorType::PAYPAL)
      end

      it "does not try to sync Stripe payouts" do
        create(:payment, processor: PayoutProcessorType::STRIPE, state: "creating",
                         stripe_transfer_id: "tr_123", stripe_connect_account_id: "acct_123",
                         created_at: 3.days.ago)
        create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                         stripe_transfer_id: "tr_456", stripe_connect_account_id: "acct_456",
                         created_at: 5.days.ago)
        create(:payment, processor: PayoutProcessorType::STRIPE, state: "unclaimed",
                         stripe_transfer_id: "tr_789", stripe_connect_account_id: "acct_789",
                         created_at: 5.days.ago)

        expect(PaypalPayoutProcessor).not_to receive(:get_latest_payment_state_from_paypal)
        expect(PaypalPayoutProcessor).not_to receive(:search_payment_on_paypal)

        described_class.new.perform(PayoutProcessorType::PAYPAL)
      end

      it "processes all stuck payouts even if any of them raises an error" do
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "creating")
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "creating")

        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "processing")
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "processing")
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "processing")

        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "unclaimed")
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "unclaimed")

        allow(PaypalPayoutProcessor).to receive(:search_payment_on_paypal).and_raise ActiveRecord::RecordInvalid
        expect(PaypalPayoutProcessor).to receive(:search_payment_on_paypal).exactly(7).times
        allow(Rails.logger).to receive(:error)
        expect(Rails.logger).to receive(:error).with(/Error syncing PayPal payout/).exactly(7).times
        allow(ErrorNotifier).to receive(:notify)

        described_class.new.perform(PayoutProcessorType::PAYPAL)
        expect(ErrorNotifier).to have_received(:notify).exactly(7).times
      end

      it "notifies when a sync attempt is rejected onto the payment without raising" do
        payment = create(:payment, processor: PayoutProcessorType::PAYPAL, state: "processing")
        allow_any_instance_of(Payment).to receive(:sync_with_payout_processor) do |p|
          p.errors.add(:base, "Correlation can't be blank")
        end
        allow(ErrorNotifier).to receive(:notify)

        described_class.new.perform(PayoutProcessorType::PAYPAL)

        expect(ErrorNotifier).to have_received(:notify).with(/rejected:.*Correlation can't be blank/)
        expect(payment.reload.state).to eq("processing")
      end

      it "does not search for a PayPal payout older than PayPal's transaction-search horizon" do
        stale = create(:payment, processor: PayoutProcessorType::PAYPAL, state: "unclaimed",
                                 txn_id: "5TL42211DF7694405", correlation_id: "45de75215a693",
                                 created_at: 8.years.ago)

        expect(PaypalPayoutProcessor).not_to receive(:search_payment_on_paypal)

        described_class.new.perform(PayoutProcessorType::PAYPAL)

        expect(stale.reload.state).to eq("unclaimed")
      end

      it "still searches for a PayPal payout inside the transaction-search horizon" do
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "unclaimed",
                         txn_id: "3GT833818E300932E", correlation_id: "5279c6d905795",
                         created_at: 1.month.ago)

        expect(PaypalPayoutProcessor).to receive(:search_payment_on_paypal).once
          .and_return({ state: Payment::UNCLAIMED })

        described_class.new.perform(PayoutProcessorType::PAYPAL)
      end
    end

    context "when processor type is Stripe" do
      it "syncs stuck Stripe payouts past the stored arrival date" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_12", stripe_connect_account_id: "acct_12",
                                   created_at: 2.days.ago)
        payment.update!(arrival_date: 1.day.ago.to_i)

        stripe_payout = { "status" => "paid", "arrival_date" => 1.day.ago.to_i }
        allow(Stripe::Payout).to receive(:retrieve).with("po_12", { stripe_account: "acct_12" }).and_return(stripe_payout)

        described_class.new.perform(PayoutProcessorType::STRIPE)

        expect(payment.reload.state).to eq("completed")
      end

      it "syncs stuck Stripe payouts without arrival_date using created_at fallback" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_fallback", stripe_connect_account_id: "acct_fallback",
                                   created_at: 5.days.ago)

        stripe_payout = { "status" => "paid", "arrival_date" => 2.days.ago.to_i }
        allow(Stripe::Payout).to receive(:retrieve).with("po_fallback", { stripe_account: "acct_fallback" }).and_return(stripe_payout)

        described_class.new.perform(PayoutProcessorType::STRIPE)

        expect(payment.reload.state).to eq("completed")
      end

      it "fails Stripe payouts stuck in creating for over 24 hours" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "creating",
                                   stripe_transfer_id: nil, stripe_connect_account_id: nil,
                                   created_at: 3.days.ago)

        allow(StripePayoutProcessor).to receive(:reverse_internal_transfer!)
        allow_any_instance_of(Payment).to receive(:send_payout_failure_email)

        described_class.new.perform(PayoutProcessorType::STRIPE)

        expect(payment.reload.state).to eq("failed")
        expect(payment.failure_reason).to be_nil
        expect(StripePayoutProcessor).to have_received(:reverse_internal_transfer!).with(payment)
      end

      it "syncs Stripe payouts stuck in creating with Stripe IDs to their actual status" do
        arrival_timestamp = 1.day.ago.to_i
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "creating",
                                   stripe_transfer_id: "po_creating", stripe_connect_account_id: "acct_creating",
                                   created_at: 3.days.ago)

        stripe_payout = { "status" => "paid", "arrival_date" => arrival_timestamp }
        allow(Stripe::Payout).to receive(:retrieve).with("po_creating", { stripe_account: "acct_creating" }).and_return(stripe_payout)

        described_class.new.perform(PayoutProcessorType::STRIPE)

        expect(payment.reload.state).to eq("completed")
        expect(payment.arrival_date).to eq(arrival_timestamp)
      end

      it "does not sync Stripe payouts still in creating under 24 hours" do
        create(:payment, processor: PayoutProcessorType::STRIPE, state: "creating",
                         stripe_transfer_id: nil, stripe_connect_account_id: nil,
                         created_at: 1.hour.ago)

        expect(Stripe::Payout).not_to receive(:retrieve)

        described_class.new.perform(PayoutProcessorType::STRIPE)
      end

      it "does not sync recent Stripe payouts still legitimately in transit" do
        create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                         stripe_transfer_id: "po_recent", stripe_connect_account_id: "acct_recent",
                         created_at: 1.hour.ago)

        expect(Stripe::Payout).not_to receive(:retrieve)

        described_class.new.perform(PayoutProcessorType::STRIPE)
      end

      it "does not sync Stripe payouts whose arrival date is still in the future" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_future", stripe_connect_account_id: "acct_future",
                                   created_at: 1.day.ago)
        payment.update!(arrival_date: 1.day.from_now.to_i)

        expect(Stripe::Payout).not_to receive(:retrieve)

        described_class.new.perform(PayoutProcessorType::STRIPE)
      end

      it "handles failed Stripe payouts" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_fail", stripe_connect_account_id: "acct_fail",
                                   created_at: 5.days.ago)

        stripe_payout = { "currency" => payment.currency, "status" => "failed", "failure_code" => "account_closed" }
        allow(Stripe::Payout).to receive(:retrieve).with("po_fail", { stripe_account: "acct_fail" }).and_return(stripe_payout)
        allow(StripePayoutProcessor).to receive(:reverse_internal_transfer!)
        allow_any_instance_of(Payment).to receive(:send_payout_failure_email)

        described_class.new.perform(PayoutProcessorType::STRIPE)

        expect(payment.reload.state).to eq("failed")
      end

      it "handles cancelled Stripe payouts" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_cancel", stripe_connect_account_id: "acct_cancel",
                                   created_at: 5.days.ago)

        stripe_payout = { "currency" => payment.currency, "status" => "canceled" }
        allow(Stripe::Payout).to receive(:retrieve).with("po_cancel", { stripe_account: "acct_cancel" }).and_return(stripe_payout)
        allow(StripePayoutProcessor).to receive(:reverse_internal_transfer!)

        described_class.new.perform(PayoutProcessorType::STRIPE)

        expect(payment.reload.state).to eq("cancelled")
      end

      it "does not sync payments in terminal states" do
        create(:payment, processor: PayoutProcessorType::STRIPE, state: "completed", txn_id: "12345", processor_fee_cents: 0,
                         stripe_transfer_id: "tr_12", stripe_connect_account_id: "acct_12")
        create(:payment, processor: PayoutProcessorType::STRIPE, state: "failed",
                         stripe_transfer_id: "tr_34", stripe_connect_account_id: "acct_34")
        create(:payment, processor: PayoutProcessorType::STRIPE, state: "cancelled",
                         stripe_transfer_id: "tr_56", stripe_connect_account_id: "acct_56")
        create(:payment, processor: PayoutProcessorType::STRIPE, state: "returned",
                         stripe_transfer_id: "tr_78", stripe_connect_account_id: "acct_78")
        create(:payment, processor: PayoutProcessorType::STRIPE, state: "reversed",
                         stripe_transfer_id: "tr_90", stripe_connect_account_id: "acct_90")

        expect(Stripe::Payout).not_to receive(:retrieve)

        described_class.new.perform(PayoutProcessorType::STRIPE)
      end

      it "does not include unclaimed Stripe payments in the scope" do
        create(:payment, processor: PayoutProcessorType::STRIPE, state: "unclaimed",
                         stripe_transfer_id: "tr_unc", stripe_connect_account_id: "acct_unc",
                         created_at: 5.days.ago)

        expect(Stripe::Payout).not_to receive(:retrieve)

        described_class.new.perform(PayoutProcessorType::STRIPE)
      end

      it "does not sync Stripe payouts whose arrival date is today" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_today", stripe_connect_account_id: "acct_today",
                                   created_at: 2.days.ago)
        payment.update!(arrival_date: Time.current.middle_of_day.to_i)

        expect(Stripe::Payout).not_to receive(:retrieve)

        described_class.new.perform(PayoutProcessorType::STRIPE)
      end

      it "does not try to sync PayPal payouts" do
        create(:payment, processor: PayoutProcessorType::PAYPAL, state: "processing")

        expect(Stripe::Payout).not_to receive(:retrieve)

        described_class.new.perform(PayoutProcessorType::STRIPE)
      end

      it "logs a Stripe reverse failure once without a second rejected-sync Sentry alert" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_rev_dup", stripe_connect_account_id: "acct_rev_dup",
                                   stripe_internal_transfer_id: "tr_rev_dup", created_at: 5.days.ago)
        payment.update!(arrival_date: 1.day.ago.to_i)

        stripe_payout = { "currency" => payment.currency, "status" => "failed", "failure_code" => "account_closed" }
        allow(Stripe::Payout).to receive(:retrieve)
          .with("po_rev_dup", { stripe_account: "acct_rev_dup" }).and_return(stripe_payout)
        allow(StripePayoutProcessor).to receive(:reverse_internal_transfer!)
          .and_raise(Stripe::APIConnectionError.new("Connection refused"))
        allow_any_instance_of(Payment).to receive(:send_payout_failure_email)
        allow(Rails.logger).to receive(:error)
        allow(ErrorNotifier).to receive(:notify)

        described_class.new.perform(PayoutProcessorType::STRIPE)

        expect(ErrorNotifier).to have_received(:notify).once
        expect(ErrorNotifier).not_to have_received(:notify).with(/rejected:/)
        expect(Rails.logger).to have_received(:error).with(/rejected:.*Connection refused/)
        expect(payment.user.reload.payouts_paused_internally?).to be(true)
      end

      it "still notifies rejected sync when Stripe errors without a prior reverse alert" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_plain_err", stripe_connect_account_id: "acct_plain_err",
                                   created_at: 5.days.ago)

        allow(Stripe::Payout).to receive(:retrieve).and_raise(Stripe::StripeError.new("API error"))
        allow(Rails.logger).to receive(:error)
        allow(ErrorNotifier).to receive(:notify)

        described_class.new.perform(PayoutProcessorType::STRIPE)

        expect(ErrorNotifier).to have_received(:notify).with(/rejected:.*API error/).once
        expect(payment.reload.state).to eq("processing")
      end

      it "notifies once when hold setup fails after a reverse failure (still visible)" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_hold_fail", stripe_connect_account_id: "acct_hold_fail",
                                   stripe_internal_transfer_id: "tr_hold_fail", created_at: 5.days.ago)
        payment.update!(arrival_date: 1.day.ago.to_i)

        stripe_payout = { "currency" => payment.currency, "status" => "failed", "failure_code" => "account_closed" }
        allow(Stripe::Payout).to receive(:retrieve)
          .with("po_hold_fail", { stripe_account: "acct_hold_fail" }).and_return(stripe_payout)
        allow(StripePayoutProcessor).to receive(:reverse_internal_transfer!)
          .and_raise(Stripe::APIConnectionError.new("Connection refused"))
        allow(StripePayoutProcessor).to receive(:hold_payouts_for_unaccounted_money!)
          .and_raise(ActiveRecord::Deadlocked.new("Deadlock found when trying to get lock"))
        allow_any_instance_of(Payment).to receive(:send_payout_failure_email)
        allow(Rails.logger).to receive(:error)
        allow(ErrorNotifier).to receive(:notify)

        described_class.new.perform(PayoutProcessorType::STRIPE)

        expect(ErrorNotifier).to have_received(:notify).once
        expect(ErrorNotifier).to have_received(:notify).with(
          an_instance_of(ActiveRecord::Deadlocked),
          hash_including(hold_setup_failed: true, reverse_error: "Connection refused")
        )
        expect(ErrorNotifier).not_to have_received(:notify).with(/rejected:/)
      end

      it "processes all stuck payouts even if any of them raises an error" do
        create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                         stripe_transfer_id: "po_err1", stripe_connect_account_id: "acct_err1",
                         created_at: 5.days.ago)
        create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                         stripe_transfer_id: "po_err2", stripe_connect_account_id: "acct_err2",
                         created_at: 5.days.ago)

        allow(Stripe::Payout).to receive(:retrieve).and_raise(Stripe::StripeError.new("API error"))
        allow(Rails.logger).to receive(:error)
        allow(ErrorNotifier).to receive(:notify)

        described_class.new.perform(PayoutProcessorType::STRIPE)

        expect(Rails.logger).to have_received(:error).with(/rejected:.*API error/).exactly(2).times
      end
    end
  end
end
