# frozen_string_literal: true

require "spec_helper"

describe Payment do
  describe "mark" do
    it "sets the appropriate state" do
      payment = create(:payment)
      payment.mark("failed")
      expect(payment.reload.state).to eq "failed"

      payment = create(:payment)
      payment.mark("cancelled")
      expect(payment.reload.state).to eq "cancelled"

      payment = create(:payment)
      payment.mark("reversed")
      expect(payment.reload.state).to eq "reversed"

      payment = create(:payment)
      payment.mark("returned")
      expect(payment.reload.state).to eq "returned"

      payment = create(:payment)
      payment.mark("unclaimed")
      expect(payment.reload.state).to eq "unclaimed"

      payment = create(:payment)
      payment.txn_id = "something"
      payment.processor_fee_cents = 2
      payment.mark("completed")
      expect(payment.reload.state).to eq "completed"
    end

    it "raises an error on invalid state" do
      payment = create(:payment)
      expect do
        payment.mark("badstate")
      end.to raise_error(NoMethodError)
    end

    context "when the processor is PAYPAL" do
      it "allows a transition from processing to unclaimed" do
        payment = create(:payment, processor: PayoutProcessorType::PAYPAL)
        payment.mark("unclaimed")
        expect(payment.reload.state).to eq "unclaimed"
      end

      it "allows a transition from unclaimed to cancelled and marks balances as paid" do
        creator = create(:user)
        merchant_account = create(:merchant_account_paypal, user: creator)
        balance = create(:balance, user: creator, state: "processing", merchant_account:)
        payment = create(:payment_unclaimed, balances: [balance], processor: PayoutProcessorType::PAYPAL)
        payment.mark("cancelled")
        expect(payment.reload.state).to eq "cancelled"
        expect(balance.reload.state).to eq "unpaid"
      end

      it "marks balances as unpaid when a processing payment transitions directly to reversed" do
        creator = create(:user)
        merchant_account = create(:merchant_account_paypal, user: creator)
        balance = create(:balance, user: creator, state: "processing", merchant_account:)
        payment = create(:payment, state: "processing", balances: [balance], processor: PayoutProcessorType::PAYPAL)
        payment.mark!("reversed")
        expect(payment.reload.state).to eq "reversed"
        expect(balance.reload.state).to eq "unpaid"
      end

      it "marks balances as unpaid when a processing payment transitions directly to returned" do
        creator = create(:user)
        merchant_account = create(:merchant_account_paypal, user: creator)
        balance = create(:balance, user: creator, state: "processing", merchant_account:)
        payment = create(:payment, state: "processing", balances: [balance], processor: PayoutProcessorType::PAYPAL)
        payment.mark!("returned")
        expect(payment.reload.state).to eq "returned"
        expect(balance.reload.state).to eq "unpaid"
      end
    end

    context "when the processor is STRIPE" do
      it "prevents a transition from processing to unclaimed" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, stripe_connect_account_id: "acct_1234", stripe_transfer_id: "tr_1234")
        payment.mark("unclaimed")
        expect(payment.errors.full_messages.length).to eq(1)
        expect(payment.errors.full_messages.first).to eq("State cannot transition via \"mark unclaimed\"")
        expect(payment.reload.state).to eq "processing"
      end
    end

    describe "when transitioning to completed" do
      let(:payment) { create(:payment, processor: PayoutProcessorType::STRIPE, stripe_connect_account_id: "acct_1234", stripe_transfer_id: "tr_1234", processor_fee_cents: 100) }

      it "generates default abandoned cart workflow for the user" do
        expect(DefaultAbandonedCartWorkflowGeneratorService).to receive(:new).with(seller: payment.user).and_call_original
        expect_any_instance_of(DefaultAbandonedCartWorkflowGeneratorService).to receive(:generate)
        payment.mark_completed!
      end

      it "does not generate workflow if user is nil" do
        payment.user = nil
        expect(DefaultAbandonedCartWorkflowGeneratorService).not_to receive(:new)
        payment.mark_completed!
      end
    end
  end

  describe "send_cannot_pay_email" do
    let(:compliant_creator) { create(:user, user_risk_state: "compliant") }
    let(:payment) { create(:payment, state: "processing", processor: PayoutProcessorType::PAYPAL, processor_fee_cents: 0, user: compliant_creator) }

    it "sends the cannot pay email to the creator and sets the payout_date_of_last_payment_failure_email for user" do
      expect do
        payment.send_cannot_pay_email
      end.to have_enqueued_mail(ContactingCreatorMailer, :cannot_pay).with(payment.id)
      expect(compliant_creator.reload.payout_date_of_last_payment_failure_email.to_s).to eq(payment.payout_period_end_date.to_s)
    end

    it "does not send the cannot pay email if payout_date_of_last_payment_failure_email is same or newer than current payout date" do
      compliant_creator.payout_date_of_last_payment_failure_email = payment.payout_period_end_date
      compliant_creator.save!

      expect do
        payment.reload.send_cannot_pay_email
      end.to_not have_enqueued_mail(ContactingCreatorMailer, :cannot_pay).with(payment.id)

      expect(compliant_creator.reload.payout_date_of_last_payment_failure_email.to_s).to eq(payment.payout_period_end_date.to_s)
    end
  end

  describe "a terminal PayPal rejection" do
    let(:compliant_creator) { create(:user, user_risk_state: "compliant") }
    let(:payment) do
      create(:payment, state: "processing", processor: PayoutProcessorType::PAYPAL,
                       processor_fee_cents: 0, user: compliant_creator, payment_address: "seller@example.com")
    end

    it "emails the seller the reason and the fix" do
      expect do
        payment.mark_failed!("PAYPAL 3148")
      end.to have_enqueued_mail(ContactingCreatorMailer, :paypal_payout_permanently_failed).with(payment.id)
    end

    it "emails only once per payout period" do
      compliant_creator.update!(payout_date_of_last_paypal_terminal_failure_email: payment.payout_period_end_date)

      expect do
        payment.reload.mark_failed!("PAYPAL 3148")
      end.to_not have_enqueued_mail(ContactingCreatorMailer, :paypal_payout_permanently_failed)
    end

    it "still emails when an unrelated payout-failure email already went out this period" do
      compliant_creator.update!(payout_date_of_last_payment_failure_email: payment.payout_period_end_date)

      expect do
        payment.reload.mark_failed!("PAYPAL 3148")
      end.to have_enqueued_mail(ContactingCreatorMailer, :paypal_payout_permanently_failed).with(payment.id)
    end

    it "records the failure even when the seller's record is invalid for unrelated reasons" do
      compliant_creator.update_columns(name: "x" * 1_000)

      expect do
        payment.mark_failed!("PAYPAL 3148")
      end.to have_enqueued_mail(ContactingCreatorMailer, :paypal_payout_permanently_failed).with(payment.id)
      expect(payment.reload.state).to eq("failed")
    end

    it "does not pause the whole account, so adding a bank account is enough to get paid" do
      2.times do
        create(:payment_failed, user: compliant_creator, payment_address: payment.payment_address,
                                failure_reason: "PAYPAL 3148", txn_id: nil, processor_fee_cents: nil)
      end

      payment.mark_failed!("PAYPAL 3148")

      expect(compliant_creator.reload.payouts_paused?).to eq(false)
    end

    it "still pauses the account after repeated retryable failures" do
      2.times do
        create(:payment_failed, user: compliant_creator, payment_address: payment.payment_address,
                                failure_reason: "PAYPAL 3015", txn_id: nil, processor_fee_cents: nil)
      end

      payment.mark_failed!("PAYPAL 3015")

      expect(compliant_creator.reload.payouts_paused?).to eq(true)
    end

    it "does not let a terminal rejection push later returned payouts over the pause threshold" do
      payment.mark_failed!("PAYPAL 3148")
      # PayPal payouts to an address with no account behind it sit unclaimed and are returned about
      # 30 days later, so these rows can land well after the rejection that stopped the retries.
      returned_payouts = 2.times.map do
        create(:payment_unclaimed, user: compliant_creator, payment_address: payment.payment_address,
                                   created_at: 1.day.from_now)
      end

      returned_payouts.each(&:mark_returned!)

      expect(compliant_creator.reload.payouts_paused?).to eq(false)
    end

    # 3015 stays retryable, but it is explained as of gumroad-private#1661, so the seller now
    # hears about it. 9302 is the remaining support-only shape this case was written to cover.
    it "does not email for a rejection the seller is not told about" do
      expect do
        payment.mark_failed!("PAYPAL 9302")
      end.to_not have_enqueued_mail(ContactingCreatorMailer, :paypal_payout_permanently_failed)
    end

    it "emails for a locked account even though its payouts keep retrying" do
      expect do
        payment.mark_failed!("PAYPAL 3015")
      end.to have_enqueued_mail(ContactingCreatorMailer, :paypal_payout_permanently_failed).with(payment.id)

      expect(payment.reload.locked_account_paypal_failure?).to eq(true)
      expect(Payment::FailureReason::RETRY_BLOCKING_PAYPAL_FAILURE_REASONS).not_to include("PAYPAL 3015")
    end

    describe "invalidating the payout address" do
      before { compliant_creator.update!(payment_address: "seller@example.com") }

      it "removes the refused address so the settings page stops offering it" do
        payment.mark_failed!("PAYPAL 3148")

        expect(compliant_creator.reload.payment_address).to be_blank
        expect(compliant_creator.invalidated_paypal_payout_address).to eq("seller@example.com")
      end

      # The copy we send tells these sellers to add a PayPal account, and in a native-payout country
      # `payment_address` being present was the only thing qualifying them for the PayPal form —
      # so clearing it would hide the form and refuse the submit, making that copy a dead end.
      it "leaves the seller able to add a different PayPal account" do
        allow(compliant_creator).to receive(:native_payouts_supported?).and_return(true)
        # Precondition: the only thing qualifying them is the address about to be removed.
        expect(compliant_creator.can_setup_paypal_payouts?).to eq(true)

        payment.mark_failed!("PAYPAL 3148")

        expect(compliant_creator.reload.payment_address).to be_blank
        expect(compliant_creator.can_setup_paypal_payouts?).to eq(true)
      end

      # The rejection lookups are all keyed on the address, so removing it without keeping a record
      # would release the block and erase the seller's explanation at the same time.
      it "keeps the seller blocked and explained afterwards" do
        payment.mark_failed!("PAYPAL 3148")
        compliant_creator.reload

        expect(PaypalPayoutProcessor.terminal_failure_blocking_payouts?(compliant_creator)).to eq(true)
        expect(PaypalPayoutProcessor.rejection_to_explain(compliant_creator)).to eq(payment)
        expect(PaypalPayoutProcessor.is_user_payable(compliant_creator, 10_00)).to eq(false)
      end

      it "records the removal for support" do
        payment.mark_failed!("PAYPAL 3148")

        note = compliant_creator.reload.comments.with_type_payout_note
                                .find { |comment| comment.content.include?("removed because PayPal permanently refused") }
        expect(note).to be_present
        expect(note.content).to include("seller@example.com")
        expect(PayoutNoteVisibility.seller_visible?(note)).to eq(false)
      end

      # The seller reads that we removed it, so the removal has to precede the copy — otherwise the
      # first note and the first email deny what just happened.
      it "writes a note that matches the state it just left the account in" do
        create(:user_compliance_info, user: compliant_creator, country: "United States")

        payment.mark_failed!("PAYPAL 3148")

        expect(compliant_creator.reload.latest_seller_visible_payout_note.content)
          .to include("We've removed that PayPal account from your payout settings")
      end

      # A currency rejection is repairable on the same account and we keep retrying it, so removing
      # the address would take away a payout method that is about to start working.
      it "leaves the address in place for a currency rejection" do
        payment.mark_failed!("PAYPAL 14159")

        expect(compliant_creator.reload.payment_address).to eq("seller@example.com")
        expect(compliant_creator.invalidated_paypal_payout_address).to be_blank
      end

      it "leaves the address in place for a retryable rejection" do
        payment.mark_failed!("PAYPAL 3015")

        expect(compliant_creator.reload.payment_address).to eq("seller@example.com")
      end

      # A rejection older than a payout that later succeeded is history, not this account's
      # situation — the retry block ignores it for the same reason.
      it "does not remove an address a later payout succeeded to" do
        payment.update!(created_at: 4.weeks.ago)
        create(:payment_completed, user: compliant_creator, payment_address: "seller@example.com",
                                   created_at: 1.week.ago)

        payment.mark_failed!("PAYPAL 3148")

        expect(compliant_creator.reload.payment_address).to eq("seller@example.com")
      end

      # A failure row can be transitioned after the seller has already moved on. Removing whatever
      # is on the account now would take away an address PayPal never refused.
      it "does not remove an address this payout was never sent to" do
        compliant_creator.update!(payment_address: "new@example.com")

        payment.mark_failed!("PAYPAL 3148")

        expect(compliant_creator.reload.payment_address).to eq("new@example.com")
        expect(compliant_creator.invalidated_paypal_payout_address).to be_blank
      end

      # There is nothing of ours to remove, and the copy must not claim otherwise. The address-keyed
      # block still holds them.
      it "claims no removal for a seller paid through a connected PayPal account" do
        create(:user_compliance_info, user: compliant_creator, country: "United States")
        compliant_creator.update!(payment_address: "")
        create(:merchant_account_paypal, user: compliant_creator)
        allow_any_instance_of(MerchantAccount).to receive(:paypal_account_details)
          .and_return("primary_email" => "seller@example.com")

        payment.mark_failed!("PAYPAL 3148")
        compliant_creator.reload

        expect(compliant_creator.invalidated_paypal_payout_address).to be_blank
        expect(compliant_creator.latest_seller_visible_payout_note.content).to_not include("We've removed")
        expect(PaypalPayoutProcessor.terminal_failure_blocking_payouts?(compliant_creator)).to eq(true)
      end

      it "records the failure even when the seller's record is invalid for unrelated reasons" do
        compliant_creator.update_columns(name: "x" * 1_000)

        payment.mark_failed!("PAYPAL 3148")

        expect(payment.reload.state).to eq("failed")
        expect(compliant_creator.reload.payment_address).to be_blank
      end
    end
  end

  describe "send_payout_failure_email" do
    let(:compliant_creator) { create(:user, user_risk_state: "compliant") }
    let(:payment) { create(:payment, state: "processing", processor: PayoutProcessorType::PAYPAL, processor_fee_cents: 0, failure_reason: "account_closed", user: compliant_creator) }

    it "sends the payout failure email to the creator and sets the payout_date_of_last_payment_failure_email for user" do
      expect do
        payment.send_payout_failure_email
      end.to have_enqueued_mail(ContactingCreatorMailer, :cannot_pay).with(payment.id)

      expect(compliant_creator.reload.payout_date_of_last_payment_failure_email.to_s).to eq(payment.payout_period_end_date.to_s)
    end

    it "does not send the payout failure email if failure_reason is cannot_pay" do
      payment.failure_reason = Payment::FailureReason::CANNOT_PAY
      payment.save!

      expect do
        payment.reload.send_payout_failure_email
      end.to_not have_enqueued_mail(ContactingCreatorMailer, :cannot_pay).with(payment.id)
    end

    it "does not send the payout failure email if failure_reason is debit_card_limit" do
      # Both skipped reasons are mailed by the `processing => failed` callbacks, which see the reason
      # now that the transition itself writes it. Without this arm the seller is mailed twice.
      payment.failure_reason = Payment::FailureReason::DEBIT_CARD_LIMIT
      payment.save!

      expect do
        payment.reload.send_payout_failure_email
      end.to_not have_enqueued_mail(ContactingCreatorMailer, :cannot_pay).with(payment.id)
    end
  end

  describe "send_payout_failure_email_best_effort" do
    let(:compliant_creator) { create(:user, user_risk_state: "compliant") }
    let(:payment) { create(:payment, state: "processing", processor: PayoutProcessorType::STRIPE, processor_fee_cents: 0, failure_reason: "account_closed", user: compliant_creator) }

    it "leaves the user lockable after a real save failure so the reversal can still run" do
      # A genuine validation failure, not a stubbed raise: `send_payout_failure_email` assigns
      # `payout_date_of_last_payment_failure_email` and then calls `user.save!`, so the record is
      # left dirty when the save is what raised.
      allow(compliant_creator).to receive(:save!).and_raise(ActiveRecord::RecordInvalid.new(compliant_creator))
      allow(payment).to receive(:user).and_return(compliant_creator)
      expect(ErrorNotifier).to receive(:notify)

      expect { payment.send_payout_failure_email_best_effort }.to_not raise_error

      expect(compliant_creator.has_changes_to_save?).to be(false)
      expect { compliant_creator.with_lock { nil } }.to_not raise_error
    end
  end

  describe ".failed scope" do
    it "responds" do
      expect(Payment).to respond_to(:failed)
    end

    it "only returns failed payments" do
      create(:payment)
      create(:payment, state: :failed)
      expect(Payment.failed.length).to be(1)
      expect(Payment.failed.first.state).to eq("failed")
    end

    it "returns failed payments sorted descending by id" do
      failed_payments = (1..5).map { create(:payment, state: :failed) }
      sorted_ids = failed_payments.map(&:id).sort
      expect(Payment.failed.map(&:id)).to eq(sorted_ids.reverse)
    end
  end

  describe "emails" do
    describe "mark returned" do
      describe "if already completed" do
        let(:payment) { create(:payment, state: "completed", processor: PayoutProcessorType::ACH, processor_fee_cents: 0) }

        it "sends an email to the creator" do
          expect do
            payment.mark_returned!
          end.to have_enqueued_mail(ContactingCreatorMailer, :payment_returned).with(payment.id)
        end
      end

      describe "if not yet completed" do
        let(:payment) { create(:payment, state: "processing", processor: PayoutProcessorType::ACH, processor_fee_cents: 0) }

        it "does not send an email to the creator" do
          expect do
            payment.mark_returned!
          end.to_not have_enqueued_mail(ContactingCreatorMailer, :payment_returned).with(payment.id)
        end
      end
    end

    describe "mark failed with no reason" do
      let(:payment) { create(:payment, state: "processing", processor: PayoutProcessorType::ACH, processor_fee_cents: 0) }

      it "does not send an email to the creator" do
        expect do
          payment.mark_failed!
        end.to_not have_enqueued_mail(ContactingCreatorMailer, :cannot_pay).with(payment.id)
      end
    end

    describe "mark failed with reason cannot pay" do
      let(:creator) { create(:user) }
      let(:payment) { create(:payment, state: "processing", processor: PayoutProcessorType::ACH, processor_fee_cents: 0, user: creator) }

      it "sends an email to the creator" do
        creator.mark_compliant!(author_id: creator.id)
        expect do
          payment.mark_failed!(Payment::FailureReason::CANNOT_PAY)
        end.to have_enqueued_mail(ContactingCreatorMailer, :cannot_pay).with(payment.id)
      end
    end
  end

  describe "#humanized_failure_reason" do
    context "when the processor is STRIPE" do
      it "returns the value from failure_reason" do
        payment = create(:payment_failed, processor: "STRIPE", failure_reason: "cannot_pay")

        expect(payment.humanized_failure_reason).to eq("cannot_pay")
      end
    end

    context "when the processor is PAYPAL" do
      it "returns the full failure message" do
        payment = create(:payment_failed, processor: "PAYPAL", failure_reason: "PAYPAL 9302")

        expect(payment.humanized_failure_reason).to eq("PAYPAL 9302: Transaction was declined")
      end

      it "says that Gumroad's own PayPal balance was too low" do
        payment = create(:payment_failed, processor: "PAYPAL",
                                          failure_reason: Payment::FailureReason::GUMROAD_PAYPAL_BALANCE_SHORT)

        expect(payment.humanized_failure_reason)
          .to eq("gumroad_paypal_balance_short: Gumroad's own PayPal balance was too low. The seller has nothing to fix")
      end

      it "returns `nil` when the failure_reason value is absent" do
        payment = create(:payment_failed, processor: "PAYPAL", failure_reason: "")

        expect(payment.humanized_failure_reason).to eq(nil)
      end

      it "returns the reason alone when it has no PAYPAL_MASS_PAY description" do
        payment = create(:payment_failed, processor: "PAYPAL",
                                          failure_reason: Payment::FailureReason::TRANSACTION_NOT_FOUND)

        expect(payment.humanized_failure_reason).to eq(Payment::FailureReason::TRANSACTION_NOT_FOUND)
      end
    end
  end

  describe "#displayed_amount" do
    it "formats a USD payout in cents" do
      payment = build(:payment, amount_cents: 16_613, currency: Currency::USD)

      expect(payment.displayed_amount(no_cents_if_whole: false)).to eq("$166.13")
    end

    it "formats an MGA payout from the whole ariary Stripe pays out, not the Money gem's 1/5 subunit" do
      payment = build(:payment, processor: PayoutProcessorType::STRIPE, amount_cents: 500_001, currency: Currency::MGA)

      expect(payment.displayed_amount(no_cents_if_whole: false)).to include("500,001")
      expect(payment.amount_money.fractional).to eq(500_001 * 5)
    end

    it "keeps KRW payouts, stored as 1/100 won, at their stored scale" do
      payment = build(:payment, processor: PayoutProcessorType::STRIPE, amount_cents: 15_000_000, currency: Currency::KRW)

      expect(payment.displayed_amount).to include("150,000")
    end

    it "keeps other zero-decimal payouts as stored" do
      payment = build(:payment, processor: PayoutProcessorType::STRIPE, amount_cents: 20_000, currency: Currency::JPY)

      expect(payment.displayed_amount).to include("20,000")
    end
  end

  describe "#credit_amount_cents" do
    it "does not include credits created for refund fee retention" do
      creator = create(:user)
      balance = create(:balance, user: creator)
      purchase = create(:purchase, succeeded_at: 10.days.ago, link: create(:product, user: creator))
      refund = create(:refund, purchase:, fee_cents: 100)
      credit = create(:credit, user: creator, amount_cents: -100, fee_retention_refund: refund, balance:)
      payment = create(:payment, balances: [balance])

      expect(credit.fee_retention_refund).to eq(refund)
      expect(credit.balance).to eq(balance)
      expect(payment.credit_amount_cents).to eq(0)
    end
  end

  describe "#sync_with_payout_processor" do
    describe "when processor is PayPal" do
      before do
        @payment = create(:payment, processor: PayoutProcessorType::PAYPAL)
      end

      it "calls #sync_with_paypal if state is non-terminal" do
        %w(creating processing unclaimed completed failed cancelled returned reversed).each do |payment_state|
          if payment_state == "completed"
            @payment.txn_id = "12345"
            @payment.processor_fee_cents = 10
          end
          @payment.update!(state: payment_state)

          if Payment::NON_TERMINAL_STATES.include?(payment_state)
            expect_any_instance_of(Payment).to receive(:sync_with_paypal)
          else
            expect_any_instance_of(Payment).not_to receive(:sync_with_paypal)
          end

          @payment.sync_with_payout_processor
        end
      end
    end

    describe "when processor is Stripe" do
      before do
        @payment = create(:payment, processor: PayoutProcessorType::STRIPE, stripe_transfer_id: "po_12345", stripe_connect_account_id: "acct_12345")
      end

      it "calls #sync_with_stripe if state is non-terminal" do
        %w(creating processing unclaimed completed failed cancelled returned reversed).each do |payment_state|
          if payment_state == "completed"
            @payment.txn_id = "12345"
            @payment.processor_fee_cents = 10
          end
          @payment.update!(state: payment_state)

          if Payment::NON_TERMINAL_STATES.include?(payment_state)
            expect_any_instance_of(Payment).to receive(:sync_with_stripe)
          else
            expect_any_instance_of(Payment).not_to receive(:sync_with_stripe)
          end
          expect_any_instance_of(Payment).not_to receive(:sync_with_paypal)

          @payment.sync_with_payout_processor
        end
      end
    end
  end

  describe "#sync_with_stripe" do
    context "when payment is stuck in creating for over 24 hours without Stripe IDs" do
      it "fails the payment and reverses internal transfer without sending failure email" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "creating",
                                   created_at: 3.days.ago)

        allow(StripePayoutProcessor).to receive(:reverse_internal_transfer!)
        allow(payment).to receive(:send_payout_failure_email)

        payment.send(:sync_with_stripe)

        expect(payment.state).to eq("failed")
        expect(payment.failure_reason).to be_nil
        expect(StripePayoutProcessor).to have_received(:reverse_internal_transfer!).with(payment)
        expect(payment).not_to have_received(:send_payout_failure_email)
      end
    end

    context "when payment is stuck in creating for over 24 hours with Stripe IDs" do
      it "retrieves Stripe payout status and transitions accordingly" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "creating",
                                   stripe_transfer_id: "po_creating", stripe_connect_account_id: "acct_creating",
                                   created_at: 3.days.ago)

        arrival_timestamp = 1.day.ago.to_i
        stripe_payout = { "currency" => payment.currency, "status" => "paid", "arrival_date" => arrival_timestamp }
        allow(Stripe::Payout).to receive(:retrieve).with("po_creating", { stripe_account: "acct_creating" }).and_return(stripe_payout)

        payment.send(:sync_with_stripe)

        expect(payment.state).to eq("completed")
        expect(payment.arrival_date).to eq(arrival_timestamp)
      end
    end

    context "when Stripe payout status is paid" do
      it "marks the payment as completed with arrival date" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_123", stripe_connect_account_id: "acct_123",
                                   created_at: 3.days.ago)

        arrival_timestamp = 2.days.ago.to_i
        stripe_payout = { "currency" => payment.currency, "status" => "paid", "arrival_date" => arrival_timestamp }
        allow(Stripe::Payout).to receive(:retrieve).with("po_123", { stripe_account: "acct_123" }).and_return(stripe_payout)
        allow(StripePayoutProcessor).to receive(:reverse_internal_transfer!)

        payment.send(:sync_with_stripe)

        expect(payment.state).to eq("completed")
        expect(payment.arrival_date).to eq(arrival_timestamp)
        expect(StripePayoutProcessor).not_to have_received(:reverse_internal_transfer!)
      end
    end

    context "when Stripe payout status is failed" do
      it "marks the payment as failed with failure code, reverses transfer, and sends failure email" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_456", stripe_connect_account_id: "acct_456",
                                   created_at: 3.days.ago)

        stripe_payout = { "currency" => payment.currency, "status" => "failed", "failure_code" => "account_closed" }
        allow(Stripe::Payout).to receive(:retrieve).with("po_456", { stripe_account: "acct_456" }).and_return(stripe_payout)
        allow(StripePayoutProcessor).to receive(:reverse_internal_transfer!)
        allow(payment).to receive(:send_payout_failure_email)

        payment.send(:sync_with_stripe)

        expect(payment.state).to eq("failed")
        expect(payment.failure_reason).to eq("account_closed")
        expect(StripePayoutProcessor).to have_received(:reverse_internal_transfer!).with(payment)
        expect(payment).to have_received(:send_payout_failure_email)
      end

      it "pauses payouts when the reversal fails, so nothing re-pays the returned balances" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_rev_fail", stripe_connect_account_id: "acct_rev_fail",
                                   stripe_internal_transfer_id: "tr_rev_fail", created_at: 3.days.ago)

        stripe_payout = { "currency" => payment.currency, "status" => "failed", "failure_code" => "account_closed" }
        allow(Stripe::Payout).to receive(:retrieve).with("po_rev_fail", { stripe_account: "acct_rev_fail" }).and_return(stripe_payout)
        allow(StripePayoutProcessor).to receive(:reverse_internal_transfer!).and_raise(Stripe::APIConnectionError.new("Connection refused"))
        allow(payment).to receive(:send_payout_failure_email)
        allow(ErrorNotifier).to receive(:notify)

        payment.send(:sync_with_stripe)

        # SyncStuckPayoutsJob discards these errors, so the hold is the only thing standing between
        # the seller's next scheduled batch and a second transfer of the same balances.
        expect(payment.errors[:base]).to include("Connection refused")
        expect(payment.user.reload.payouts_paused_internally?).to be(true)
        expect(payment.user.payouts_paused_by).to eq(User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        expect(ErrorNotifier).to have_received(:notify).once
        expect(payment.instance_variable_get(:@payout_reversal_failure_notified)).to be(true)
      end

      it "still pauses payouts end to end when the failure email's real save raises" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_save_fail", stripe_connect_account_id: "acct_save_fail",
                                   stripe_internal_transfer_id: "tr_save_fail", created_at: 3.days.ago)
        # Fail only the notification's own `save!` — the one persisting
        # `payout_date_of_last_payment_failure_email` — and let the hold's writes run for real.
        # Stubbed on the class because `payment.with_lock` above clears the association cache, so the
        # `User` object the notification dirties, and the hold then locks, does not exist yet here.
        notified_key = "payout_date_of_last_payment_failure_email"
        allow_any_instance_of(User).to receive(:save!).and_wrap_original do |original, *args|
          before, after = original.receiver.json_data_change || []
          if after&.key?(notified_key) && before&.dig(notified_key) != after[notified_key]
            raise ActiveRecord::Deadlocked, "Deadlock found when trying to get lock"
          end

          original.call(*args)
        end

        stripe_payout = { "currency" => payment.currency, "status" => "failed", "failure_code" => "account_closed" }
        allow(Stripe::Payout).to receive(:retrieve).with("po_save_fail", { stripe_account: "acct_save_fail" }).and_return(stripe_payout)
        allow(StripePayoutProcessor).to receive(:reverse_internal_transfer!).and_raise(Stripe::APIConnectionError.new("Connection refused"))
        allow(ErrorNotifier).to receive(:notify)

        payment.send(:sync_with_stripe)

        # A dirty seller used to crash the hold itself, which is the part that matters: the balances
        # are already back to `unpaid`, so an unpaused seller gets paid the same money again.
        seller = payment.user.reload
        expect(seller.payouts_paused_internally?).to be(true)
        expect(seller.payouts_paused_by).to eq(User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        expect(seller.comments.with_type_on_probation.last.content).to include("could not be accounted for")
        expect(payment.errors[:base]).to include("Connection refused")
      end

      it "uses a default failure reason when no failure_code is present" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_no_code", stripe_connect_account_id: "acct_no_code",
                                   created_at: 3.days.ago)

        stripe_payout = { "currency" => payment.currency, "status" => "failed" }
        allow(Stripe::Payout).to receive(:retrieve).with("po_no_code", { stripe_account: "acct_no_code" }).and_return(stripe_payout)
        allow(StripePayoutProcessor).to receive(:reverse_internal_transfer!)
        allow(payment).to receive(:send_payout_failure_email)

        payment.send(:sync_with_stripe)

        expect(payment.state).to eq("failed")
        expect(payment.failure_reason).to be_nil
        expect(StripePayoutProcessor).to have_received(:reverse_internal_transfer!).with(payment)
        expect(payment).to have_received(:send_payout_failure_email)
      end
    end

    context "when Stripe payout status is canceled" do
      it "marks the payment as cancelled and reverses transfer without sending failure email" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_789", stripe_connect_account_id: "acct_789",
                                   created_at: 3.days.ago)

        stripe_payout = { "currency" => payment.currency, "status" => "canceled" }
        allow(Stripe::Payout).to receive(:retrieve).with("po_789", { stripe_account: "acct_789" }).and_return(stripe_payout)
        allow(StripePayoutProcessor).to receive(:reverse_internal_transfer!)
        allow(payment).to receive(:send_payout_failure_email)

        payment.send(:sync_with_stripe)

        expect(payment.state).to eq("cancelled")
        expect(StripePayoutProcessor).to have_received(:reverse_internal_transfer!).with(payment)
        expect(payment).not_to have_received(:send_payout_failure_email)
      end
    end

    context "when Stripe payout is still in transit" do
      it "does not change the payment state" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_transit", stripe_connect_account_id: "acct_transit",
                                   created_at: 3.days.ago)

        stripe_payout = { "currency" => payment.currency, "status" => "in_transit" }
        allow(Stripe::Payout).to receive(:retrieve).with("po_transit", { stripe_account: "acct_transit" }).and_return(stripe_payout)

        payment.send(:sync_with_stripe)

        expect(payment.state).to eq("processing")
      end
    end

    context "when Stripe API raises an error" do
      it "logs the error and adds it to payment errors" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_transfer_id: "po_err", stripe_connect_account_id: "acct_err",
                                   created_at: 3.days.ago)

        allow(Stripe::Payout).to receive(:retrieve).and_raise(Stripe::StripeError.new("API error"))

        payment.send(:sync_with_stripe)

        expect(payment.state).to eq("processing")
        expect(payment.errors[:base]).to include("API error")
      end
    end

    context "when processor is not Stripe" do
      it "does nothing" do
        payment = create(:payment, processor: PayoutProcessorType::PAYPAL, state: "processing",
                                   created_at: 3.days.ago)

        payment.send(:sync_with_stripe)

        expect(payment.state).to eq("processing")
      end
    end

    context "when payment is in a terminal state" do
      it "does nothing for failed payments" do
        payment = create(:payment, processor: PayoutProcessorType::STRIPE, state: "failed",
                                   created_at: 3.days.ago)

        payment.send(:sync_with_stripe)

        expect(payment.state).to eq("failed")
      end
    end
  end

  describe "#sync_with_paypal" do
    describe "when the payout is not created in the split mode" do
      it "fetches and sets the new payment state, txn_id, correlation_id, and fee from PayPal" do
        payment = create(:payment, processor: PayoutProcessorType::PAYPAL, txn_id: "txn_12345", correlation_id: nil)

        expected_response = { state: "completed", transaction_id: "txn_12345", correlation_id: "correlation_id_12345", paypal_fee: "-1.15" }
        expect(PaypalPayoutProcessor).to(
          receive(:search_payment_on_paypal).with(amount_cents: payment.amount_cents, transaction_id: payment.txn_id,
                                                  payment_address: payment.payment_address,
                                                  start_date: payment.created_at.beginning_of_day - 1.day,
                                                  end_date: payment.created_at.end_of_day + 1.day).and_return(expected_response))

        expect do
          payment.send(:sync_with_paypal)
        end.to change { payment.reload.state }.from("processing").to("completed")
        expect(payment.txn_id).to eq("txn_12345")
        expect(payment.correlation_id).to eq("correlation_id_12345")
        expect(payment.processor_fee_cents).to eq(115)
      end

      it "marks the payment as failed if no corresponding txn is found on PayPal" do
        payment = create(:payment, processor_fee_cents: 10, txn_id: nil)

        expect(PaypalPayoutProcessor).to(
          receive(:search_payment_on_paypal).with(amount_cents: payment.amount_cents, transaction_id: payment.txn_id,
                                                  payment_address: payment.payment_address,
                                                  start_date: payment.created_at.beginning_of_day - 1.day,
                                                  end_date: payment.created_at.end_of_day + 1.day).and_return(nil))

        expect do
          expect do
            payment.send(:sync_with_paypal)
          end.to change { payment.reload.state }.from("processing").to("failed")
        end.to change { payment.reload.failure_reason }.from(nil).to(Payment::FailureReason::TRANSACTION_NOT_FOUND)
      end

      it "marks a never-dispatched PayPal payout failed even when correlation_id is blank" do
        payment = create(:payment, processor_fee_cents: 10, txn_id: nil, correlation_id: nil)

        expect(PaypalPayoutProcessor).to(
          receive(:search_payment_on_paypal).with(amount_cents: payment.amount_cents, transaction_id: payment.txn_id,
                                                  payment_address: payment.payment_address,
                                                  start_date: payment.created_at.beginning_of_day - 1.day,
                                                  end_date: payment.created_at.end_of_day + 1.day).and_return(nil))

        expect do
          payment.send(:sync_with_paypal)
        end.to change { payment.reload.state }.from("processing").to("failed")
        expect(payment.failure_reason).to eq(Payment::FailureReason::TRANSACTION_NOT_FOUND)
        expect(payment.correlation_id).to be_nil
      end

      it "still requires correlation_id when failing a PayPal payout for any other reason" do
        payment = create(:payment, correlation_id: nil)

        expect do
          payment.mark_failed!(Payment::FailureReason::CANNOT_PAY)
        end.to raise_error(StateMachines::InvalidTransition, /Correlation can't be blank/)
        expect(payment.reload.state).to eq("processing")
      end

      it "does not change the payment if multiple txns are found on PayPal" do
        payment = create(:payment, processor_fee_cents: 10, txn_id: nil, correlation_id: nil)

        expect(PaypalPayoutProcessor).to(
          receive(:search_payment_on_paypal).with(amount_cents: payment.amount_cents, transaction_id: payment.txn_id,
                                                  payment_address: payment.payment_address,
                                                  start_date: payment.created_at.beginning_of_day - 1.day,
                                                  end_date: payment.created_at.end_of_day + 1.day).and_raise(RuntimeError))

        expect do
          payment.send(:sync_with_paypal)
        end.not_to change { payment.reload.state }
      end

      it "does not mark the payment failed when TransactionSearch raises (failed ACK)" do
        payment = create(:payment, processor_fee_cents: 10, txn_id: nil, correlation_id: nil)

        expect(PaypalPayoutProcessor).to(
          receive(:search_payment_on_paypal).and_raise(RuntimeError, 'PayPal TransactionSearch failed (ACK="Failure")'))

        expect do
          payment.send(:sync_with_paypal)
        end.not_to change { payment.reload.state }
        expect(payment.errors.full_messages.join).to include("PayPal TransactionSearch failed")
      end
    end

    describe "when the payout is created in the split mode" do
      let(:payment) do
        # Payout was sent out
        payment = create(:payment, processor_fee_cents: 10)

        # IPN was received and one of the split parts was in the pending state
        payment.was_created_in_split_mode = true
        payment.split_payments_info = [
          { "unique_id" => "SPLIT_1-1", "state" => "completed", "correlation_id" => "fcf", "amount_cents" => 100, "errors" => [], "txn_id" => "02P" },
          { "unique_id" => "SPLIT_1-2", "state" => "pending", "correlation_id" => "6db", "amount_cents" => 50, "errors" => [], "txn_id" => "4LR" }
        ]
        payment.save!
        payment
      end

      it "fetches and sets the new payment status from PayPal for all split parts" do
        expect(PaypalPayoutProcessor).to(
          receive(:get_latest_payment_state_from_paypal).with(100,
                                                              "02P",
                                                              payment.created_at.beginning_of_day - 1.day,
                                                              "completed").and_return("completed"))

        expect(PaypalPayoutProcessor).to(
          receive(:get_latest_payment_state_from_paypal).with(50,
                                                              "4LR",
                                                              payment.created_at.beginning_of_day - 1.day,
                                                              "pending").and_return("completed"))

        expect(PaypalPayoutProcessor).to receive(:update_split_payment_state).and_call_original

        expect do
          payment.send(:sync_with_paypal)
        end.to change { payment.reload.state }.from("processing").to("completed")
      end

      it "adds an error if not all split parts statuses are same" do
        expect(PaypalPayoutProcessor).to(
          receive(:get_latest_payment_state_from_paypal).with(100,
                                                              "02P",
                                                              payment.created_at.beginning_of_day - 1.day,
                                                              "completed").and_return("completed"))

        expect(PaypalPayoutProcessor).to(
          receive(:get_latest_payment_state_from_paypal).with(50,
                                                              "4LR",
                                                              payment.created_at.beginning_of_day - 1.day,
                                                              "pending").and_return("pending"))

        expect(PaypalPayoutProcessor).not_to receive(:update_split_payment_state)

        payment.send(:sync_with_paypal)
        expect(payment.errors.first.message).to eq("Not all split payout parts are in the same state for payout #{payment.id}. This needs to be handled manually.")
      end
    end
  end

  describe "#successful_sales" do
    let(:user) { create(:user) }
    let(:product) { create(:product, user: user) }
    let(:balance) { create(:balance, user: user) }
    let(:payment) { create(:payment, user: user, balances: [balance], payout_period_end_date: 3.days.ago) }

    it "includes all successful sales" do
      successful_sale = create(:purchase, seller: user, link: product, purchase_success_balance: balance)
      refunded_sale = create(:purchase, :refunded, seller: user, link: product, purchase_success_balance: balance)
      chargedback_sale = create(:purchase, seller: user, link: product, purchase_success_balance: balance, chargeback_date: 1.day.ago)

      sales = payment.successful_sales

      expect(sales).to include(successful_sale)
      expect(sales).to include(refunded_sale)
      expect(sales).to include(chargedback_sale)
      expect(sales.length).to eq(3)
    end

    it "returns sales sorted by created_at desc" do
      older_sale = create(:purchase, seller: user, link: product, purchase_success_balance: balance, created_at: 3.days.ago)
      newer_sale = create(:purchase, seller: user, link: product, purchase_success_balance: balance, created_at: 1.day.ago)
      middle_sale = create(:purchase, seller: user, link: product, purchase_success_balance: balance, created_at: 2.days.ago)

      sales = payment.successful_sales

      expect(sales).to eq([newer_sale, middle_sale, older_sale])
    end

    it "returns empty array when no successful sales" do
      sales = payment.successful_sales
      expect(sales).to be_empty
    end
  end

  describe "#refunded_sales" do
    let(:user) { create(:user) }
    let(:product) { create(:product, user: user) }
    let(:balance) { create(:balance, user: user) }
    let(:payment) { create(:payment, user: user, balances: [balance], payout_period_end_date: 3.days.ago) }

    it "includes only refunded sales from associated balances" do
      successful_sale = create(:purchase, seller: user, link: product, purchase_success_balance: balance)
      refunded_sale = create(:purchase, :refunded, seller: user, link: product, purchase_refund_balance: balance)

      sales = payment.refunded_sales

      expect(sales).to include(refunded_sale)
      expect(sales).not_to include(successful_sale)
      expect(sales.length).to eq(1)
    end

    it "returns sales sorted by created_at desc" do
      older_refunded = create(:purchase, :refunded, seller: user, link: product, purchase_refund_balance: balance, created_at: 3.days.ago)
      newer_refunded = create(:purchase, :refunded, seller: user, link: product, purchase_refund_balance: balance, created_at: 1.day.ago)

      sales = payment.refunded_sales

      expect(sales).to eq([newer_refunded, older_refunded])
    end

    it "returns empty array when no refunded sales" do
      sales = payment.refunded_sales
      expect(sales).to be_empty
    end
  end

  describe "#disputed_sales" do
    let(:user) { create(:user) }
    let(:product) { create(:product, user: user) }
    let(:balance) { create(:balance, user: user) }
    let(:payment) { create(:payment, user: user, balances: [balance], payout_period_end_date: 3.days.ago) }

    it "includes only chargedback sales from associated balances" do
      successful_sale = create(:purchase, seller: user, link: product, purchase_success_balance: balance)
      chargedback_sale = create(:purchase, seller: user, link: product, purchase_chargeback_balance: balance, chargeback_date: 1.day.ago)

      sales = payment.disputed_sales

      expect(sales).to include(chargedback_sale)
      expect(sales).not_to include(successful_sale)
      expect(sales.length).to eq(1)
    end

    it "returns sales sorted by created_at desc" do
      older_chargeback = create(:purchase, seller: user, link: product, purchase_chargeback_balance: balance, chargeback_date: 3.days.ago, created_at: 3.days.ago)
      newer_chargeback = create(:purchase, seller: user, link: product, purchase_chargeback_balance: balance, chargeback_date: 1.day.ago, created_at: 1.day.ago)

      sales = payment.disputed_sales

      expect(sales).to eq([newer_chargeback, older_chargeback])
    end

    it "returns empty array when no chargedback sales" do
      sales = payment.disputed_sales
      expect(sales).to be_empty
    end
  end

  describe "sales list queries" do
    let(:user) { create(:user) }
    let(:product) { create(:product, user: user) }
    let(:balance) { create(:balance, user: user) }
    let(:other_balance) { create(:balance, user: user) }
    let(:payment) { create(:payment, user: user, balances: [balance, other_balance], payout_period_end_date: 3.days.ago) }

    it "reads the sales by the balance index, with the balance ids as a subquery" do
      {
        successful_sales: "index_purchase_success_balance_id",
        refunded_sales: "index_purchase_refund_balance_id",
        disputed_sales: "index_purchase_chargeback_balance_id",
      }.each do |method, index|
        sql = payment.public_send(method).to_sql

        expect(sql).to include("FROM `purchases` FORCE INDEX (`#{index}`)")
        expect(sql).to include("SELECT `balances`.`id` FROM `balances` INNER JOIN `payments_balances` ON `balances`.`id` = `payments_balances`.`balance_id` WHERE `payments_balances`.`payment_id` = #{payment.id}")
        expect(sql).not_to match(/ IN \(\d+/)
        expect(sql).not_to include("DISTINCT")
      end
    end

    it "returns each sale once across several balances of the payment" do
      sale_on_first = create(:purchase, seller: user, link: product, purchase_success_balance: balance)
      sale_on_second = create(:purchase, seller: user, link: product, purchase_success_balance: other_balance)
      sale_outside = create(:purchase, seller: user, link: product)

      sales = payment.successful_sales

      expect(sales).to contain_exactly(sale_on_first, sale_on_second)
      expect(sales).not_to include(sale_outside)
    end
  end

  describe "#as_json" do
    before do
      allow(ObfuscateIds).to receive(:encrypt).and_return("mocked_external_id")

      @payment = create(:payment,
                        amount_cents: 2500,
                        currency: "USD",
                        processor: PayoutProcessorType::STRIPE,
                        processor_fee_cents: 25)
    end

    it "has the right keys" do
      %i[id amount currency status created_at processed_at payment_processor bank_account_visual paypal_email].each do |key|
        expect(@payment.as_json.key?(key)).to be(true)
      end
    end

    it "returns external_id for the id field" do
      json = @payment.as_json
      expect(json[:id]).to eq("mocked_external_id")
    end

    it "returns the correct values for basic fields" do
      json = @payment.as_json

      expect(json[:amount]).to eq("25.00")
      expect(json[:currency]).to eq("USD")
      expect(json[:status]).to eq(@payment.state)
      expect(json[:created_at]).to eq(@payment.created_at)
      expect(json[:payment_processor]).to eq(PayoutProcessorType::STRIPE)
    end

    it "returns correct formatted amount" do
      @payment.update!(amount_cents: 12345)
      expect(@payment.as_json[:amount]).to eq("123.45")

      @payment.update!(amount_cents: 100)
      expect(@payment.as_json[:amount]).to eq("1.00")

      @payment.update!(amount_cents: 99)
      expect(@payment.as_json[:amount]).to eq("0.99")
    end

    context "when payment is not completed" do
      it "returns nil for processed_at in processing state" do
        @payment.update!(state: Payment::PROCESSING)
        expect(@payment.as_json[:processed_at]).to be_nil
      end

      it "returns nil for processed_at in failed state" do
        @payment.update!(state: Payment::FAILED)
        expect(@payment.as_json[:processed_at]).to be_nil
      end

      it "returns nil for processed_at in creating state" do
        @payment.update!(state: Payment::CREATING)
        expect(@payment.as_json[:processed_at]).to be_nil
      end
    end

    context "when payment is completed" do
      it "returns correct processed_at timestamp" do
        # Set required fields for state transition
        @payment.update!(
          txn_id: "test_txn_123",
          processor_fee_cents: 25,
          stripe_transfer_id: "tr_123",
          stripe_connect_account_id: "acct_123"
        )
        @payment.mark_completed!

        json = @payment.as_json
        expect(json[:processed_at]).to eq(@payment.updated_at)
        expect(json[:status]).to eq(Payment::COMPLETED)
      end
    end

    it "works with different payment processors" do
      paypal_payment = create(:payment, processor: PayoutProcessorType::PAYPAL)
      expect(paypal_payment.as_json[:payment_processor]).to eq(PayoutProcessorType::PAYPAL)

      stripe_payment = create(:payment, processor: PayoutProcessorType::STRIPE)
      expect(stripe_payment.as_json[:payment_processor]).to eq(PayoutProcessorType::STRIPE)
    end

    it "works with different currencies" do
      eur_payment = create(:payment, currency: "EUR", amount_cents: 5000)

      expect(eur_payment.as_json[:currency]).to eq("EUR")
      expect(eur_payment.as_json[:amount]).to eq("50.00")
    end

    it "handles zero amount correctly" do
      @payment.update!(amount_cents: 0)
      expect(@payment.as_json[:amount]).to eq("0.00")
    end

    context "bank_account_visual field" do
      it "includes bank_account_visual when payment has bank account" do
        bank_account = create(:ach_account, user: @payment.user)
        bank_account.update!(account_number_last_four: "1234")
        @payment.update!(bank_account: bank_account)

        json = @payment.as_json
        expect(json[:bank_account_visual]).to eq("******1234")
      end

      it "returns nil when payment has no bank account" do
        json = @payment.as_json
        expect(json[:bank_account_visual]).to be_nil
      end
    end

    context "paypal_email field" do
      it "includes paypal_email when payment has payment_address" do
        @payment.update!(payment_address: "seller@example.com")

        json = @payment.as_json
        expect(json[:paypal_email]).to eq("seller@example.com")
      end

      it "returns nil when payment has no payment_address" do
        json = @payment.as_json
        expect(json[:paypal_email]).to be_nil
      end
    end

    context "with include_sales option" do
      let(:user) { create(:user) }
      let(:product) { create(:product, user: user) }
      let(:balance) { create(:balance, user: user) }
      let(:payment) { create(:payment, user: user, balances: [balance]) }

      before do
        allow(ObfuscateIds).to receive(:encrypt).and_return("mocked_external_id")
      end

      context "when include_sales is true" do
        it "includes sales, refunded_sales, and disputed_sales ids" do
          successful_sale = create(:purchase, seller: user, link: product, purchase_success_balance: balance)
          refunded_sale = create(:purchase, :refunded, seller: user, link: product, purchase_refund_balance: balance)
          chargedback_sale = create(:purchase, seller: user, link: product, purchase_chargeback_balance: balance, chargeback_date: 1.day.ago)

          json = payment.as_json(include_sales: true)

          expect(json[:sales]).to be_an(Array)
          expect(json[:refunded_sales]).to be_an(Array)
          expect(json[:disputed_sales]).to be_an(Array)

          expect(json[:sales].length).to eq(1)
          expect(json[:refunded_sales].length).to eq(1)
          expect(json[:disputed_sales].length).to eq(1)

          expect(json[:sales].first).to be_a(String)
          expect(json[:sales].first).to eq(successful_sale.external_id)

          expect(json[:refunded_sales].first).to be_a(String)
          expect(json[:refunded_sales].first).to eq(refunded_sale.external_id)

          expect(json[:disputed_sales].first).to be_a(String)
          expect(json[:disputed_sales].first).to eq(chargedback_sale.external_id)
        end

        it "includes empty arrays when no sales of each type exist" do
          json = payment.as_json(include_sales: true)

          expect(json[:sales]).to eq([])
          expect(json[:refunded_sales]).to eq([])
          expect(json[:disputed_sales]).to eq([])
        end
      end

      context "when include_sales is false" do
        it "does not include sales keys in the response" do
          json = payment.as_json(include_sales: false)

          expect(json).not_to have_key(:sales)
          expect(json).not_to have_key(:refunded_sales)
          expect(json).not_to have_key(:disputed_sales)
        end
      end

      context "when include_sales option is not provided" do
        it "does not include sales keys in the response" do
          json = payment.as_json

          expect(json).not_to have_key(:sales)
          expect(json).not_to have_key(:refunded_sales)
          expect(json).not_to have_key(:disputed_sales)
        end
      end
    end
  end

  describe "pausing payouts after repeated failures" do
    let(:user) { create(:user) }
    let(:bank_account) { create(:ach_account, user:) }

    def failed_payout
      payment = create(:payment, user:, bank_account:, processor: PayoutProcessorType::STRIPE, state: "processing")
      payment.mark_failed!
      payment
    end

    def failed_paypal_payout(payment_address: "seller@example.com")
      payment = create(:payment, user:, processor: PayoutProcessorType::PAYPAL, payment_address:, state: "processing")
      payment.mark_failed!
      payment
    end

    def failed_payout_with_reason(reason)
      payment = create(:payment, user:, bank_account:, processor: PayoutProcessorType::STRIPE, state: "processing")
      payment.mark_failed!(reason)
      payment
    end

    it "pauses payouts and flags the account once the consecutive failure limit is reached" do
      (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS - 1).times { failed_payout }
      expect(user.reload.payouts_paused?).to be(false)

      failed_payout

      expect(user.reload.payouts_paused_internally).to be(true)
      expect(user.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_SYSTEM)
      comment = user.comments.with_type_on_probation.last
      expect(comment.content).to include("#{Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS} consecutive failed payouts")
    end

    it "pauses when a previously completed payout to the bank account is later returned" do
      (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS - 1).times { failed_payout }

      returned = create(:payment_completed, user:, bank_account:, processor: PayoutProcessorType::STRIPE,
                                            stripe_transfer_id: "po_1", stripe_connect_account_id: "acct_1")
      returned.mark_returned!

      expect(user.reload.payouts_paused_internally).to be(true)
    end

    it "does not pause before the limit is reached" do
      (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS - 1).times { failed_payout }

      expect(user.reload.payouts_paused?).to be(false)
      expect(user.comments.with_type_on_probation).to be_empty
    end

    it "does not count a payout we failed ourselves via a processor rate limit" do
      (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS - 1).times { failed_payout }

      failed_payout_with_reason(Payment::FailureReason::PROCESSOR_RATE_LIMITED)

      expect(user.reload.payouts_paused?).to be(false)
      expect(user.comments.with_type_on_probation).to be_empty
    end

    it "does not count a payout that failed because Stripe was unreachable" do
      (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS - 1).times { failed_payout }

      failed_payout_with_reason(Payment::FailureReason::PROCESSOR_UNAVAILABLE)

      expect(user.reload.payouts_paused?).to be(false)
      expect(user.comments.with_type_on_probation).to be_empty
    end

    [Payment::FailureReason::GUMROAD_PAYPAL_BALANCE_SHORT, Payment::FailureReason::PAYPAL_SENDER_INSUFFICIENT_FUNDS,
     Payment::FailureReason::PAYPAL_BATCH_DENIED].each do |reason|
      it "does not count a PayPal payout that failed with #{reason}, because the seller did not cause it" do
        (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS - 1).times { failed_paypal_payout }

        payment = create(:payment, user:, processor: PayoutProcessorType::PAYPAL, payment_address: "seller@example.com",
                                   state: "processing", correlation_id: "abc")
        payment.mark_failed!(reason)
        expect(user.reload.payouts_paused?).to be(false)

        failed_paypal_payout
        expect(user.reload.payouts_paused?).to be(true)
      end
    end

    it "does not pause on our own failure when older failures already reach the limit" do
      Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS.times { failed_payout }
      user.update!(payouts_paused_internally: false, payouts_paused_by: nil)

      failed_payout_with_reason(Payment::FailureReason::DESTINATION_LEDGER_NEGATIVE)

      expect(user.reload.payouts_paused?).to be(false)
    end

    it "does not count a PayPal payout that sync marked Transaction not found" do
      (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS - 1).times { failed_paypal_payout }

      payment = create(:payment, user:, processor: PayoutProcessorType::PAYPAL, payment_address: "seller@example.com",
                                 state: "processing", correlation_id: nil)
      payment.mark_failed!(Payment::FailureReason::TRANSACTION_NOT_FOUND)

      expect(user.reload.payouts_paused?).to be(false)
      expect(user.comments.with_type_on_probation).to be_empty
    end

    it "does not count a payout we refused because our own destination ledger was negative" do
      # The seller's bank account is fine and they can change nothing, so pausing them would point
      # support at the wrong component and hold a seller who did nothing wrong.
      (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS - 1).times { failed_payout }

      failed_payout_with_reason(Payment::FailureReason::DESTINATION_LEDGER_NEGATIVE)

      expect(user.reload.payouts_paused?).to be(false)
      expect(user.comments.with_type_on_probation).to be_empty
    end

    it "does not count a payout we refused because its destination account was retired" do
      (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS - 1).times { failed_payout }

      failed_payout_with_reason(Payment::FailureReason::DESTINATION_ACCOUNT_RETIRED)

      expect(user.reload.payouts_paused?).to be(false)
      expect(user.comments.with_type_on_probation).to be_empty
    end

    context "when a payout is a drain of a retired Gumroad-managed account" do
      let(:retired_account_id) { "acct_retired_hold" }

      def drain_payout(state:, reason: nil)
        payment = create(:payment, user:, bank_account:, processor: PayoutProcessorType::STRIPE, state: "processing",
                                   stripe_connect_account_id: retired_account_id, retired_account_drain: true)
        if state == :completed
          payment.update!(stripe_transfer_id: "po_drain", processor_fee_cents: 0)
          payment.mark_completed!
        else
          payment.mark_failed!(reason)
        end
        payment
      end

      it "does not pause the seller after repeated failed drains" do
        (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS + 1).times { drain_payout(state: :failed, reason: Payment::FailureReason::BANK_ACCOUNT_NOT_FOUND_AT_STRIPE) }

        expect(user.reload.payouts_paused?).to be(false)
        expect(user.comments.with_type_on_probation).to be_empty
      end

      it "keeps a completed drain on a shared bank row from resetting the live failure count" do
        (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS - 1).times { failed_payout }
        drain_payout(state: :completed)
        expect(user.reload.payouts_paused?).to be(false)

        failed_payout

        expect(user.reload.payouts_paused_internally).to be(true)
      end

      it "keeps failed drains from counting toward the live failure count, however the account is classified later" do
        (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS - 1).times { failed_payout }
        create(:merchant_account, user:, charge_processor_merchant_id: retired_account_id).tap(&:delete_charge_processor_account!)
        drain_payout(state: :failed, reason: Payment::FailureReason::BANK_ACCOUNT_NOT_FOUND_AT_STRIPE)
        expect(user.reload.payouts_paused?).to be(false)

        failed_payout

        expect(user.reload.payouts_paused_internally).to be(true)
        expect(user.comments.with_type_on_probation.last.content).to include("after #{Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS} consecutive failed payouts")
      end

      it "still counts a live payout that names the same Stripe account id as a drain" do
        Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS.times do
          create(:payment, user:, bank_account:, processor: PayoutProcessorType::STRIPE, state: "processing",
                           stripe_connect_account_id: retired_account_id).mark_failed!
        end

        expect(user.reload.payouts_paused_internally).to be(true)
      end

      it "leaves drains out of the failures counted toward the hold" do
        Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS.times { drain_payout(state: :failed, reason: Payment::FailureReason::BANK_ACCOUNT_NOT_FOUND_AT_STRIPE) }
        live = failed_payout

        expect(live.failed_payouts_counted_toward_hold.last).to contain_exactly(live)
      end
    end

    it "still pauses when the threshold is reached by non-transient failures alone" do
      # The nil-reason rows are the point: most failures store nothing in failure_reason, and a
      # `NOT IN` filter without the IS NULL arm drops them and disables this check entirely.
      failed_payout_with_reason(Payment::FailureReason::PROCESSOR_RATE_LIMITED)
      Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS.times { failed_payout }

      expect(user.reload.payouts_paused_internally).to be(true)
    end

    it "keeps counting failures whose reason is set but not transient" do
      # The IS NULL arm covers reason-less rows; this covers the other side of the OR, so the
      # filter cannot be widened into excluding every reasoned failure without reddening here.
      Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS.times do
        failed_payout_with_reason(Payment::FailureReason::BANK_ACCOUNT_NOT_FOUND_AT_STRIPE)
      end

      expect(user.reload.payouts_paused_internally).to be(true)
    end

    it "counts only failures after the most recent completed payout to the bank account" do
      (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS - 1).times { failed_payout }
      create(:payment_completed, user:, bank_account:, processor: PayoutProcessorType::STRIPE,
                                 stripe_transfer_id: "po_done", stripe_connect_account_id: "acct_1")

      failed_payout

      expect(user.reload.payouts_paused?).to be(false)
    end

    it "scopes the count to a single bank account so a new bank account starts fresh" do
      (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS - 1).times { failed_payout }

      other_bank_account = create(:ach_account_2, user:)
      payment = create(:payment, user:, bank_account: other_bank_account, processor: PayoutProcessorType::STRIPE, state: "processing")
      payment.mark_failed!

      expect(user.reload.payouts_paused?).to be(false)
    end

    it "pauses PayPal payouts after repeated failures to the same PayPal account" do
      (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS - 1).times { failed_paypal_payout }
      expect(user.reload.payouts_paused?).to be(false)

      failed_paypal_payout

      expect(user.reload.payouts_paused_internally).to be(true)
      expect(user.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_SYSTEM)
      comment = user.comments.with_type_on_probation.last
      expect(comment.content).to include("#{Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS} consecutive failed payouts to the same PayPal account")
    end

    it "scopes the count to a single PayPal address so a new address starts fresh" do
      (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS - 1).times { failed_paypal_payout(payment_address: "old@example.com") }

      failed_paypal_payout(payment_address: "new@example.com")

      expect(user.reload.payouts_paused?).to be(false)
    end

    it "ignores PayPal payouts that have no payment address on record" do
      (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS + 1).times do
        payment = create(:payment, user:, processor: PayoutProcessorType::PAYPAL, payment_address: nil, state: "processing")
        payment.mark_failed!
      end

      expect(user.reload.payouts_paused?).to be(false)
    end

    it "does not re-pause or duplicate notes when payouts are already paused" do
      user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_ADMIN)

      (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS + 1).times { failed_payout }

      expect(user.reload.payouts_paused_by_source).to eq(User::PAYOUT_PAUSE_SOURCE_ADMIN)
      expect(user.comments.with_type_on_probation).to be_empty
    end
  end
end
