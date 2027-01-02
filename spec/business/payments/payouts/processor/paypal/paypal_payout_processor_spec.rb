# frozen_string_literal: true

require "spec_helper"

describe PaypalPayoutProcessor do
  describe "is_user_payable" do
    let(:user) { create(:singaporean_user_with_compliance_info, payment_address: "seller@gr.co") }

    describe "creator has not set a payment address" do
      before do
        user.update!(payment_address: "")
      end

      it "returns false" do
        expect(described_class.is_user_payable(user, 10_01)).to eq(false)
      end

      it "adds a payout skipped note if the flag is set" do
        expect do
          described_class.is_user_payable(user, 10_01)
        end.not_to change { user.comments.with_type_payout_note.count }

        expect do
          described_class.is_user_payable(user, 10_01, add_comment: true)
        end.to change { user.comments.with_type_payout_note.count }.by(1)

        content = "Payout via PayPal on #{Time.current.to_fs(:formatted_date_full_month)} skipped because the account does not have a valid PayPal payment address"
        expect(user.comments.with_type_payout_note.last.content).to eq(content)
      end

      it "returns true if creator has a paypal account connected", :vcr do
        create(:merchant_account_paypal, user:, charge_processor_merchant_id: "B66YJBBNCRW6L")
        expect(described_class.is_user_payable(user, 10_01)).to eq(true)
      end
    end

    describe "creator has set a payment address" do
      it "returns true" do
        expect(described_class.is_user_payable(user, 10_01)).to eq(true)
      end

      describe "when the user has a previous payout in processing state" do
        before do
          @payout1 = create(:payment, user:, txn_id: "dummy", processor_fee_cents: 10)
          @payout2 = create(:payment, user:, txn_id: "dummy2", processor_fee_cents: 20)
        end

        it "returns false " do
          expect(described_class.is_user_payable(user, 10_01)).to eq(false)

          user.payments.processing.each { |payment| payment.mark_completed! }
          expect(described_class.is_user_payable(user, 10_01)).to eq(true)
        end

        it "adds a payout skipped note if the flag is set" do
          expect do
            described_class.is_user_payable(user, 10_01)
          end.not_to change { user.comments.with_type_payout_note.count }

          expect do
            described_class.is_user_payable(user, 10_01, add_comment: true)
          end.to change { user.comments.with_type_payout_note.count }.by(1)

          date = Time.current.to_fs(:formatted_date_full_month)
          content = "Payout via PayPal on #{date} skipped because there are already payouts (ID #{@payout1.id}, #{@payout2.id}) in processing"
          expect(user.comments.with_type_payout_note.last.content).to eq(content)
        end
      end

      describe "when PayPal permanently refused a payout to this address" do
        before do
          @refused = create(:payment_failed, user:, payment_address: user.payment_address,
                                             failure_reason: "PAYPAL 3148", txn_id: nil, processor_fee_cents: nil)
          # The failing payout wrote the seller their explanation, which is the ordinary state of an
          # account that has hit one of these rejections.
          user.add_payout_note(content: @refused.terminal_paypal_failure_seller_note, seller_visible: true)
        end

        it "returns false instead of re-attempting the same doomed payout" do
          expect(described_class.is_user_payable(user, 10_01)).to eq(false)
        end

        it "does not record another payout note, so the seller-facing one stays the newest" do
          expect do
            described_class.is_user_payable(user, 10_01, add_comment: true)
          end.not_to change { user.comments.with_type_payout_note.count }
        end

        # The seller-facing explanation is the only thing telling this seller what to do, and other
        # blockers legitimately write over it: a flagged account gets a seller-visible "the account
        # was under review" note every week. Once that clears, staying silent would leave them
        # reading about a finished review with no idea PayPal is what is holding the money now.
        it "writes the explanation again when the seller can no longer see one" do
          user.add_payout_note(content: "Payout on July 1st, 2026 was skipped because the account was under review.",
                               seller_visible: true)

          expect do
            described_class.is_user_payable(user, 10_01, add_comment: true)
          end.to change { user.comments.with_type_payout_note.count }.by(1)

          note = user.comments.with_type_payout_note.last
          expect(note.content).to eq(@refused.terminal_paypal_failure_seller_note)
          expect(PayoutNoteVisibility.seller_visible?(note)).to eq(true)
        end

        it "does not write the explanation again when notes are not being recorded" do
          user.add_payout_note(content: "Payout on July 1st, 2026 was skipped because the account was under review.",
                               seller_visible: true)

          expect do
            described_class.is_user_payable(user, 10_01)
          end.not_to change { user.comments.with_type_payout_note.count }
        end

        # A seller can be rejected on one PayPal address, switch to another, and be rejected there
        # too. The note they are already reading names the address they left: it quotes a date that
        # is not the one that stopped their money, and here also the other of the two PayPal
        # restrictions. Treating it as "already explained" would leave them acting on the wrong
        # information with no way to find the right one.
        it "explains the current rejection even when the seller is reading one about an older address" do
          # The note the seller is already reading is about a currency rejection (14159) on the
          # address they have since left. Deliberately the other code from the current one, so this
          # covers the half of the predicate where the restriction sentence itself differs — the
          # sibling example below covers the same-code case where only the date separates them.
          older = create(:payment_failed, user:, payment_address: user.payment_address,
                                          failure_reason: "PAYPAL 14159", txn_id: nil, processor_fee_cents: nil)
          user.add_payout_note(content: older.terminal_paypal_failure_seller_note, seller_visible: true)

          user.update!(payment_address: "second@gr.co")
          current = create(:payment_failed, user:, payment_address: "second@gr.co",
                                            failure_reason: "PAYPAL 3148", txn_id: nil, processor_fee_cents: nil)

          expect do
            described_class.is_user_payable(user, 10_01, add_comment: true)
          end.to change { user.comments.with_type_payout_note.count }.by(1)

          note = user.comments.with_type_payout_note.last
          expect(note.content).to eq(current.terminal_paypal_failure_seller_note)
          expect(note.content).to include("payments cannot be received in the country on that account's address")
          expect(PayoutNoteVisibility.seller_visible?(note)).to eq(true)
        end

        # A currency rejection is explained to the seller but must NOT stop the retries, because
        # PayPal lets a recipient add receive currencies on the same account and the block is keyed
        # on the payout address — which does not change when they do that. Blocking would freeze the
        # whole balance of a seller who had already fixed the problem, clearable only by an
        # admin-issued payout. Reviewer finding on #6526; see
        # Payment::FailureReason::RETRY_BLOCKING_PAYPAL_FAILURE_REASONS.
        it "keeps retrying a currency rejection the seller can repair in place" do
          currency_refused_user = create(:user, payment_address: "currency@gr.co", user_risk_state: "compliant")
          create(:user_compliance_info, user: currency_refused_user)
          create(:payment_failed, user: currency_refused_user, payment_address: "currency@gr.co",
                                  failure_reason: "PAYPAL 14159", txn_id: nil, processor_fee_cents: nil)

          expect(described_class.is_user_payable(currency_refused_user, 10_01)).to eq(true)
        end

        # Same shape, but both rejections carry the SAME PayPal code, so the restriction sentence is
        # identical and the payout date is the only thing separating the two notes. This is the more
        # common real case — a seller moving between accounts in one country hits 3148 both times —
        # and it is the half of the predicate that a same-day fixture cannot exercise.
        it "explains the current rejection when only the payout date tells the two notes apart" do
          older = user.comments.with_type_payout_note.last
          expect(older.content).to eq(@refused.terminal_paypal_failure_seller_note)

          user.update!(payment_address: "third@gr.co")
          current = create(:payment_failed, user:, payment_address: "third@gr.co",
                                            failure_reason: "PAYPAL 3148", txn_id: nil,
                                            processor_fee_cents: nil, created_at: 3.weeks.ago)

          expect do
            described_class.is_user_payable(user, 10_01, add_comment: true)
          end.to change { user.comments.with_type_payout_note.count }.by(1)

          note = user.comments.with_type_payout_note.last
          expect(note.content).to eq(current.terminal_paypal_failure_seller_note)
          expect(note.content).to include(current.created_at.to_fs(:formatted_date_full_month))
          expect(note.content).not_to eq(older.content)
        end

        # The two rejections disagree about whether retries continue, so on an address carrying both
        # the 3148 is what still stops the money even when the 14159 came later. Quoting the newer
        # one would send the seller to add US dollars to an account in a country PayPal will not pay
        # into at all, and the payout would keep being refused after they had done it. Reviewer
        # finding on #6526.
        it "explains the rejection that is still blocking, not merely the newest one" do
          currency = create(:payment_failed, user:, payment_address: user.payment_address,
                                             failure_reason: "PAYPAL 14159", txn_id: nil,
                                             processor_fee_cents: nil, created_at: 1.day.from_now)
          user.add_payout_note(content: "Payout on July 1st, 2026 was skipped because the account was under review.",
                               seller_visible: true)

          expect do
            described_class.is_user_payable(user, 10_01, add_comment: true)
          end.to change { user.comments.with_type_payout_note.count }.by(1)

          note = user.comments.with_type_payout_note.last
          expect(note.content).to eq(@refused.terminal_paypal_failure_seller_note)
          expect(note.content).not_to eq(currency.terminal_paypal_failure_seller_note)
          expect(note.content).to include("payments cannot be received in the country on that account's address")
        end

        # Nothing outranks a rejection that does not block retries when that is all there is, so the
        # seller still gets told about a currency rejection rather than nothing.
        it "explains a currency rejection when no retry-blocking one stands against the address" do
          currency_user = create(:user, payment_address: "solo-currency@gr.co", user_risk_state: "compliant")
          create(:user_compliance_info, user: currency_user)
          currency = create(:payment_failed, user: currency_user, payment_address: "solo-currency@gr.co",
                                             failure_reason: "PAYPAL 14159", txn_id: nil, processor_fee_cents: nil)

          expect(described_class.rejection_to_explain(currency_user)).to eq(currency)
          expect(described_class.ensure_terminal_failure_explanation_visible(currency_user)).to eq(true)
          expect(currency_user.comments.with_type_payout_note.last.content)
            .to eq(currency.terminal_paypal_failure_seller_note)
        end

        # A rejection from before a payout that later succeeded is history, not the seller's
        # situation, so it must not be what the note quotes.
        it "ignores rejections from before a payout that later completed" do
          create(:payment_completed, user:, payment_address: user.payment_address, created_at: 1.hour.from_now)
          current = create(:payment_failed, user:, payment_address: user.payment_address,
                                            failure_reason: "PAYPAL 3148", txn_id: nil,
                                            processor_fee_cents: nil, created_at: 2.hours.from_now)

          expect(described_class.rejection_to_explain(user.reload)).to eq(current)
        end

        it "returns true again once the seller switches to a different PayPal address" do
          user.update!(payment_address: "another@gr.co")

          expect(described_class.is_user_payable(user, 10_01)).to eq(true)
        end

        it "returns true again once a later payout to the same address completed" do
          create(:payment_completed, user:, payment_address: user.payment_address)

          expect(described_class.is_user_payable(user, 10_01)).to eq(true)
        end

        it "still allows a payout issued from admin, which is how support pays a fixed account" do
          expect(described_class.is_user_payable(user, 10_01, from_admin: true)).to eq(true)
        end

        it "keeps retrying failures that are not terminal" do
          user.payments.failed.each { |payment| payment.update!(failure_reason: "PAYPAL 3015") }

          expect(described_class.is_user_payable(user, 10_01)).to eq(true)
        end

        # Stripe payouts carry no payment_address, so they never clear this address-keyed rejection.
        # A seller since moved to Stripe Connect is being paid every week, and must not be counted
        # as stopped by PayPal — the note would tell an actively-paid seller their money had stopped.
        describe "and the seller has since moved to Stripe Connect" do
          it "is not considered blocked by the rejection" do
            create(:merchant_account_stripe_connect, user:)
            user.update!(check_merchant_account_is_linked: true)

            expect(described_class.terminal_failure_blocking_payouts?(user.reload)).to eq(false)
          end

          # This has to agree with the gate that actually pays them, not merely happen to match it
          # today: the two conditions used to be written out twice, and a change to one would have
          # left us telling a seller Stripe pays every week that their payouts had stopped.
          it "asks the same question the Stripe gate asks" do
            create(:merchant_account_stripe_connect, user:)
            user.update!(check_merchant_account_is_linked: true)

            expect(StripePayoutProcessor).to receive(:pays_user_via_stripe_connect?).with(user).and_return(true)

            expect(described_class.terminal_failure_blocking_payouts?(user)).to eq(false)
          end
        end

        it "is considered blocked while PayPal is still the only payout method on file" do
          expect(described_class.terminal_failure_blocking_payouts?(user)).to eq(true)
        end

        it "is not considered blocked once a bank account is on file" do
          create(:ach_account, user:)

          expect(described_class.terminal_failure_blocking_payouts?(user)).to eq(false)
        end

        # After the address is invalidated the account has no PayPal payout email at all, so every
        # address-keyed lookup has to fall back to the address we removed or the block, the note and
        # the explanation all quietly disappear (gumroad-private#1478).
        describe "and the refused address has been removed from the account" do
          before do
            user.update!(payment_address: "", invalidated_paypal_payout_address: "seller@gr.co")
          end

          it "stays blocked" do
            expect(described_class.terminal_failure_blocking_payouts?(user.reload)).to eq(true)
            expect(described_class.is_user_payable(user, 10_01)).to eq(false)
          end

          it "still knows which rejection to explain" do
            expect(described_class.rejection_to_explain(user.reload)).to eq(@refused)
          end

          # These sellers stay in this state indefinitely, so a weekly note would push the
          # explanation out of the window the banner scans and leave them reading nothing again.
          it "writes no weekly note about a missing payment address" do
            expect do
              described_class.is_user_payable(user.reload, 10_01, add_comment: true)
            end.to_not change { user.comments.with_type_payout_note.count }
          end

          it "restores the explanation when the seller can no longer see it" do
            user.add_payout_note(content: "Payout on July 3, 2026 was skipped because the account was under review.",
                                 seller_visible: true)

            described_class.is_user_payable(user.reload, 10_01, add_comment: true)

            expect(user.reload.latest_seller_visible_payout_note.content)
              .to eq(@refused.terminal_paypal_failure_seller_note)
          end

          # A seller who never had a saved address (paid through a connected PayPal account) is a
          # different case, and must still get the plain "no valid payment address" handling.
          it "does not swallow the missing-address note for a seller we never invalidated" do
            user.update!(invalidated_paypal_payout_address: nil)

            expect do
              described_class.is_user_payable(user.reload, 10_01, add_comment: true)
            end.to change { user.comments.with_type_payout_note.count }.by(1)

            expect(user.comments.with_type_payout_note.last.content)
              .to include("does not have a valid PayPal payment address")
          end
        end
      end

      describe "payment address contains non-ascii characters" do
        before do
          user.payment_address = "sebastian.ripenås@example.com"
        end

        it "returns false" do
          expect(described_class.is_user_payable(user, 10_01)).to eq(false)
        end

        it "adds a payout skipped note if the flag is set" do
          expect do
            described_class.is_user_payable(user, 10_01)
          end.not_to change { user.comments.with_type_payout_note.count }

          expect do
            described_class.is_user_payable(user, 10_01, add_comment: true)
          end.to change { user.comments.with_type_payout_note.count }.by(1)

          date = Time.current.to_fs(:formatted_date_full_month)
          content = "Payout via PayPal on #{date} skipped because the PayPal payment address contains invalid characters"
          expect(user.comments.with_type_payout_note.last.content).to eq(content)
        end
      end

      describe "creator has an active bank account" do
        before do
          create(:ach_account, user:)
        end

        it "returns false" do
          expect(described_class.is_user_payable(user, 10_01)).to eq(false)
        end

        it "does not add a payout skipped note" do
          expect do
            described_class.is_user_payable(user, 10_01)
          end.not_to change { user.comments.with_type_payout_note.count }

          expect do
            described_class.is_user_payable(user, 10_01, add_comment: true)
          end.not_to change { user.comments.with_type_payout_note.count }
        end
      end

      describe "creator is payable via Stripe" do
        before do
          allow(StripePayoutProcessor).to receive(:is_user_payable).and_return true
        end

        it "returns false" do
          expect(described_class.is_user_payable(user, 10_01)).to eq(false)
        end

        it "does not add a payout skipped note" do
          expect do
            described_class.is_user_payable(user, 10_01)
          end.not_to change { user.comments.with_type_payout_note.count }

          expect do
            described_class.is_user_payable(user, 10_01, add_comment: true)
          end.not_to change { user.comments.with_type_payout_note.count }
        end
      end
    end

    describe "instant payouts" do
      it "returns false" do
        expect(described_class.is_user_payable(user, 10_01, payout_type: Payouts::PAYOUT_TYPE_INSTANT)).to be(false)
      end
    end
  end

  describe "has_valid_payout_info?" do
    let(:user) { create(:user_with_compliance_info, payment_address: "user@example.com") }

    it "returns true if the user has valid payout info" do
      expect(user.has_valid_payout_info?).to eq true
    end

    it "returns false if the user is missing a payment address" do
      user.payment_address = ""
      expect(user.has_valid_payout_info?).to eq false
    end

    it "returns false if the user has an invalid payment address" do
      user.payment_address = "foo"
      expect(user.has_valid_payout_info?).to eq false
      user.payment_address = "user&nbsp;@example.co,m"
      expect(user.has_valid_payout_info?).to eq false
    end

    it "returns false if the user hasn't provided their compliance info" do
      user.alive_user_compliance_info.destroy!
      expect(user.has_valid_payout_info?).to eq false
    end

    it "returns true if the user has a PayPal account connected", :vcr do
      user.update!(payment_address: "")
      expect(user.reload.has_valid_payout_info?).to eq false

      create(:merchant_account_paypal, user:, charge_processor_merchant_id: "B66YJBBNCRW6L")
      expect(user.reload.has_valid_payout_info?).to eq true
    end
  end

  describe "is_balance_payable" do
    describe "balance is associated with a Gumroad merchant account" do
      let(:balance) { create(:balance) }

      it "returns true" do
        expect(described_class.is_balance_payable(balance)).to eq(true)
      end
    end

    describe "balance is associated with a Creators' merchant account" do
      let(:merchant_account) { create(:merchant_account) }
      let(:balance) { create(:balance, merchant_account:) }

      it "returns false" do
        expect(described_class.is_balance_payable(balance)).to eq(false)
      end
    end
  end

  describe "prepare_payment_and_set_amount" do
    let(:user) { create(:singaporean_user_with_compliance_info) }
    let(:balance_1) { create(:balance, user:, date: Date.today - 1, currency: Currency::USD, amount_cents: 10_00) }
    let(:balance_2) { create(:balance, user:, date: Date.today - 2, currency: Currency::USD, amount_cents: 20_00) }
    let(:payment) do
      payment = create(:payment, user:, currency: nil, amount_cents: nil)
      payment.balances << balance_1
      payment.balances << balance_2
      payment
    end

    before do
      described_class.prepare_payment_and_set_amount(payment, [balance_1, balance_2])
    end

    it "sets the currency" do
      expect(payment.currency).to eq(Currency::USD)
    end

    it "sets the amount as the sum of the balances" do
      expect(payment.amount_cents).to eq(29_40)
      expect(payment.gumroad_fee_cents).to eq(60)
    end
  end

  describe ".enqueue_payments" do
    let!(:yesterday) { Date.yesterday.to_s }
    let!(:user_ids) { (1..5000).to_a }

    it "enqueues PayoutUsersWorker jobs for the supplied payments" do
      # Assert that a fake delay is supplied to get around rate-limits
      user_ids.each_slice(240).with_index do |ids, index|
        expect(PayoutUsersWorker).to receive(:perform_in)
                                       .with(index.minutes, yesterday, PayoutProcessorType::PAYPAL, ids)
                                       .once.and_call_original
      end

      described_class.enqueue_payments(user_ids, yesterday)

      # Assert that the jobs are enqueued
      expect(PayoutUsersWorker.jobs.size).to eq(user_ids.size / 240 + 1)
      sidekiq_job_args = user_ids.each_slice(240).each_with_object([]) do |ids, accumulator|
        accumulator << [yesterday, PayoutProcessorType::PAYPAL, ids]
      end
      expect(PayoutUsersWorker.jobs.map { _1["args"] }).to match_array(sidekiq_job_args)
    end
  end

  describe ".process_payments" do
    # Will not be split because the user does not have the `should_paypal_payout_be_split` flag set
    let(:payment1) { create(:payment, amount_cents: described_class::MAX_SPLIT_PAYMENT_BY_CENTS + 1) }
    # Will be split
    let(:payment2) do create(:payment, user: create(:user, should_paypal_payout_be_split: true),
                                       amount_cents: described_class::MAX_SPLIT_PAYMENT_BY_CENTS + 1) end
    # Will be split
    let(:payment3) do create(:payment, user: create(:user, should_paypal_payout_be_split: true),
                                       amount_cents: described_class::MAX_SPLIT_PAYMENT_BY_CENTS * 2) end
    # Will not be split because the amount can be sent in 1 request
    let(:payment4) do create(:payment, user: create(:user, should_paypal_payout_be_split: true),
                                       amount_cents: described_class::MAX_SPLIT_PAYMENT_BY_CENTS) end
    # Regular payments
    let(:payment5) { create(:payment) }
    let(:payment6) { create(:payment) }
    # US creator payments
    let(:payment7) do
      user = create(:user)
      create(:user_compliance_info, user:)
      expect(user.signed_up_from_united_states?).to eq(true)
      create(:payment, user:)
    end
    let(:payment8) do
      user = create(:user)
      create(:user_compliance_info, user:)
      expect(user.signed_up_from_united_states?).to eq(true)
      create(:payment, user:)
    end
    # Will be split because the amount is greater than the split payout size set for the user
    let(:payment9) do
      create(:payment, amount_cents: 19_000_00,
                       user: create(:user, should_paypal_payout_be_split: true, split_payment_by_cents: 10_000_00))
    end
    # Will be split because the payout amount is greater than the maximum split payout size
    let(:payment10) do
      create(:payment, amount_cents: 21_000_00,
                       user: create(:user, should_paypal_payout_be_split: true, split_payment_by_cents: 30_000_00))
    end

    let(:payments) { [payment1, payment2, payment3, payment4, payment5, payment6, payment7, payment8, payment9, payment10] }

    it "checks for Stripe debt holds that start while another seller receives a split payout" do
      payment3.update!(correlation_id: nil)
      payment5.update!(correlation_id: nil)
      expect(described_class).to receive(:perform_split_payment).once.with(payment2) do
        [payment3, payment5].each do |blocked|
          create(:payment, user: blocked.user, processor: PayoutProcessorType::STRIPE, state: "creating", stripe_debt_unresolved: true)
        end
      end
      expect(described_class).to receive(:perform_payments).with([payment6])

      described_class.process_payments([payment2, payment3, payment5, payment6])

      expect(payment3.reload.failure_reason).to eq(Payment::FailureReason::STRIPE_DEBT_PENDING)
      expect(payment5.reload.failure_reason).to eq(Payment::FailureReason::STRIPE_DEBT_PENDING)
    end

    it "calls payout methods with the correct payments" do
      allow(described_class).to receive(:perform_payments).with(anything)
      allow(described_class).to receive(:perform_split_payment).with(anything)

      expect(described_class).to receive(:perform_split_payment).with(payment2)
      expect(described_class).to receive(:perform_split_payment).with(payment3)
      expect(described_class).to receive(:perform_split_payment).with(payment9)
      expect(described_class).to receive(:perform_split_payment).with(payment10)
      expect(described_class).to receive(:perform_payments).with([payment1, payment4, payment5, payment6, payment7, payment8])

      described_class.process_payments(payments)
    end

    it "calls the correct methods for every payment even if exceptions are raised" do
      allow(described_class).to receive(:perform_payments).with(anything)
      allow(described_class).to receive(:perform_split_payment).with(payment3)

      # Make processing the first split payment raise an error
      allow(described_class).to receive(:perform_split_payment).with(payment2).and_raise(StandardError)

      # Assert that all methods are called as expected
      expect(described_class).to receive(:perform_split_payment).with(payment2)
      expect(described_class).to receive(:perform_split_payment).with(payment3)
      expect(described_class).to receive(:perform_split_payment).with(payment9)
      expect(described_class).to receive(:perform_split_payment).with(payment10)
      expect(described_class).to receive(:perform_payments).with([payment1, payment4, payment5, payment6, payment7, payment8])

      described_class.process_payments(payments)

      # Assert that processing the US payouts worked
      expect(payment7.reload.state).to eq("processing")
      expect(payment8.reload.state).to eq("processing")
    end
  end

  describe ".note_for_paypal_payment" do
    let(:user) { create(:user, name: "Test User", username: "testuser") }
    let(:payment) { create(:payment, user:) }

    context "when user has compliance info with a legal entity name" do
      let!(:compliance_info) { create(:user_compliance_info, user:, is_business: true, business_name: "Test Legal Entity") }

      it "returns the note with the legal entity name" do
        expected_note = "Test Legal Entity, selling digital products / memberships"
        expect(described_class.note_for_paypal_payment(payment)).to eq(expected_note)
      end
    end

    context "when user has compliance info but legal entity name is blank" do
      let!(:compliance_info) { create(:user_compliance_info, user:, first_name: "", last_name: "") }

      it "returns the note with the user's name" do
        expected_note = "Test User, selling digital products / memberships"
        expect(described_class.note_for_paypal_payment(payment)).to eq(expected_note)
      end
    end

    context "when user does not have compliance info" do
      it "returns the note with the user's name" do
        user.update!(name: nil) # Use username in this case
        expected_note = "testuser, selling digital products / memberships"
        expect(described_class.note_for_paypal_payment(payment)).to eq(expected_note)
      end
    end
  end

  describe "pay via paypal and handle IPNs", :vcr do
    before do
      @u1 = create(:singaporean_user_with_compliance_info, payment_address: "amir_1351103838_biz@gumroad.com")
      @balance1_1 = create(:balance, user: @u1, amount_cents: 50_01, date: Date.today - 8)
      @balance1_2 = create(:balance, user: @u1, amount_cents: 50_00, date: Date.today - 9)

      @u2 = create(:singaporean_user_with_compliance_info, payment_address: "amir2_1351103838_biz@gumroad.com")
      @balance2 = create(:balance, user: @u2, amount_cents: 100_02, date: Date.today - 8)

      @u3 = create(:singaporean_user_with_compliance_info, payment_address: "")
      create(:merchant_account_paypal, user: @u3, charge_processor_merchant_id: "B66YJBBNCRW6L")
      @balance3 = create(:balance, user: @u3, amount_cents: 100_03, date: Date.today - 8)

      @u4 = create(:singaporean_user_with_compliance_info, payment_address: "amir4_1351103838_biz@gumroad.com")
      create(:merchant_account_paypal, user: @u4, charge_processor_merchant_id: "B66YJBBNCRW6L")
      @balance4 = create(:balance, user: @u4, amount_cents: 100_04, date: Date.today - 8)

      WebMock.stub_request(:post, PAYPAL_ENDPOINT)
             .to_return(body: "TIMESTAMP=2012%2d10%2d26T20%3a29%3a14Z&CORRELATIONID=c51c5e0cecbce&ACK=Success&VERSION=90%2e0&BUILD=4072860")
    end

    it "creates the correct payment objects and update them once the IPN comes in" do
      Payouts.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, User.holding_balance)

      p1 = @u1.payments.last
      p2 = @u2.payments.last
      p3 = @u3.payments.last
      p4 = @u4.payments.last

      expect(p1.state).to eq "processing"
      expect(p2.state).to eq "processing"
      expect(p3.state).to eq "processing"
      expect(p4.state).to eq "processing"

      expect(@balance1_1.reload.state).to eq "processing"
      expect(@balance1_2.reload.state).to eq "processing"
      expect(@balance2.reload.state).to eq "processing"
      expect(@balance3.reload.state).to eq "processing"
      expect(@balance4.reload.state).to eq "processing"

      expect(p1.balances.size).to eq 2
      expect(p1.balances).to include(@balance1_1)
      expect(p1.balances).to include(@balance1_2)
      expect(p2.balances).to eq [@balance2]
      expect(p3.balances).to eq [@balance3]
      expect(p4.balances).to eq [@balance4]

      expect(p1.gumroad_fee_cents).to eq (@u1.balances.processing.sum(:amount_cents) * PaypalPayoutProcessor::PAYPAL_PAYOUT_FEE_PERCENT / 100.0).ceil
      expect(p1.amount_cents).to eq @u1.balances.processing.sum(:amount_cents) - p1.gumroad_fee_cents
      expect(p2.gumroad_fee_cents).to eq (@u2.balances.processing.sum(:amount_cents) * PaypalPayoutProcessor::PAYPAL_PAYOUT_FEE_PERCENT / 100.0).ceil
      expect(p2.amount_cents).to eq @u2.balances.processing.sum(:amount_cents) - p2.gumroad_fee_cents
      expect(p3.gumroad_fee_cents).to eq (@u3.balances.processing.sum(:amount_cents) * PaypalPayoutProcessor::PAYPAL_PAYOUT_FEE_PERCENT / 100.0).ceil
      expect(p3.amount_cents).to eq @u3.balances.processing.sum(:amount_cents) - p3.gumroad_fee_cents
      expect(p4.gumroad_fee_cents).to eq (@u4.balances.processing.sum(:amount_cents) * PaypalPayoutProcessor::PAYPAL_PAYOUT_FEE_PERCENT / 100.0).ceil
      expect(p4.amount_cents).to eq @u4.balances.processing.sum(:amount_cents) - p4.gumroad_fee_cents

      expect(p1.payment_address).to eq @u1.payment_address
      expect(p2.payment_address).to eq @u2.payment_address
      expect(p3.payment_address).to eq @u3.paypal_connect_account.paypal_account_details["primary_email"]
      expect(p4.payment_address).to eq @u4.payment_address

      described_class.handle_paypal_event("payment_date" => p1.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_0" => p1.user.payment_address,
                                          "masspay_txn_id_0" => "sometxn1",
                                          "status_0" => "Completed",
                                          "unique_id_0" => p1.id,
                                          "mc_fee_0" => "2.99",
                                          "receiver_email_1" => p2.user.payment_address,
                                          "masspay_txn_id_1" => "sometxn2",
                                          "status_1" => "Failed",
                                          "reason_code_1" => "1002",
                                          "unique_id_1" => p2.id,
                                          "mc_fee_1" => "3.99",
                                          "receiver_email_2" => p3.user.paypal_connect_account.paypal_account_details["primary_email"],
                                          "masspay_txn_id_2" => "sometxn3",
                                          "status_2" => "Unclaimed",
                                          "unique_id_2" => p3.id,
                                          "mc_fee_2" => "3.59",
                                          "receiver_email_3" => p4.user.payment_address,
                                          "masspay_txn_id_3" => "sometxn3",
                                          "status_3" => "Unclaimed",
                                          "unique_id_3" => p4.id,
                                          "mc_fee_3" => "3.59")

      expect(p1.reload.state).to eq "completed"
      expect(p2.reload.state).to eq "failed"
      expect(p3.reload.state).to eq "unclaimed"
      expect(p4.reload.state).to eq "unclaimed"

      expect(@balance1_1.reload.state).to eq "paid"
      expect(@balance1_2.reload.state).to eq "paid"
      expect(@balance2.reload.state).to eq "unpaid"
      expect(@balance3.reload.state).to eq "processing"
      expect(@balance4.reload.state).to eq "processing"

      expect(p1.txn_id).to eq "sometxn1"
      expect(p2.txn_id).to eq "sometxn2"
      expect(p3.txn_id).to eq "sometxn3"

      expect(p1.processor_fee_cents).to eq 299
      expect(p2.processor_fee_cents).to eq 399
      expect(p3.processor_fee_cents).to eq 359

      expect(@u1.reload.unpaid_balance_cents).to eq 0
      expect(@u2.reload.unpaid_balance_cents).to eq 100_02
      expect(@u3.reload.unpaid_balance_cents).to eq 0
      expect(@u4.reload.unpaid_balance_cents).to eq 0

      expect(p2.failure_reason).to eq("PAYPAL 1002")

      described_class.handle_paypal_event("payment_date" => p3.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_0" => p3.user.paypal_connect_account.paypal_account_details["primary_email"],
                                          "masspay_txn_id_0" => "sometxn3",
                                          "status_0" => "Completed",
                                          "unique_id_0" => p3.id,
                                          "mc_fee_0" => "3.59",
                                          "receiver_email_1" => p4.user.payment_address,
                                          "masspay_txn_id_1" => "sometxn3",
                                          "status_1" => "Returned",
                                          "unique_id_1" => p4.id,
                                          "mc_fee_1" => "3.59")
      p3 = p3.reload
      p4 = p4.reload
      expect(p3.state).to eq "completed"
      expect(p4.state).to eq "returned"

      expect(@balance3.reload.state).to eq "paid"
      expect(@balance4.reload.state).to eq "unpaid"

      expect(@u3.reload.unpaid_balance_cents).to eq 0
      expect(@u4.reload.unpaid_balance_cents).to eq 100_04
    end

    it "decreases the user's balance by the amount of the payment and not down to 0" do
      Payouts.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, User.holding_balance)

      @u1.reload
      create(:balance, user: @u1, amount_cents: 99)

      p1 = @u1.payments.last
      p2 = @u2.payments.last
      described_class.handle_paypal_event("payment_date" => p1.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_10" => p1.user.payment_address,
                                          "masspay_txn_id_10" => "sometxn1",
                                          "status_10" => "Completed",
                                          "unique_id_10" => p1.id,
                                          "mc_fee_10" => "2.99",
                                          "receiver_email_11" => p2.user.payment_address,
                                          "masspay_txn_id_11" => "sometxn2",
                                          "status_11" => "Failed",
                                          "unique_id_11" => p2.id,
                                          "mc_fee_11" => "3.99")

      @u1.reload
      p2.reload

      expect(@u1.unpaid_balance_cents).to eq 99
      expect(p2.state).to eq "failed"
      expect(p2.failure_reason).to eq(Payment::FailureReason::PAYPAL_PAYOUT_FAILED)
    end

    it "behaves idempotently" do
      Payouts.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, User.holding_balance)

      @u1.reload
      create(:balance, user: @u1, amount_cents: 99)

      p1 = @u1.payments.last
      p2 = @u2.payments.last
      described_class.handle_paypal_event("payment_date" => p1.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_10" => p1.user.payment_address,
                                          "masspay_txn_id_10" => "sometxn1",
                                          "status_10" => "Completed",
                                          "unique_id_10" => p1.id,
                                          "mc_fee_10" => "2.99",
                                          "receiver_email_11" => p2.user.payment_address,
                                          "masspay_txn_id_11" => "sometxn2",
                                          "status_11" => "Failed",
                                          "unique_id_11" => p2.id,
                                          "mc_fee_11" => "3.99")
      @u1.reload
      expect(@u1.unpaid_balance_cents).to eq 99

      described_class.handle_paypal_event("payment_date" => p1.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_10" => p1.user.payment_address,
                                          "masspay_txn_id_10" => "sometxn1",
                                          "status_10" => "Completed",
                                          "unique_id_10" => p1.id,
                                          "mc_fee_10" => "2.99",
                                          "receiver_email_11" => p2.user.payment_address,
                                          "masspay_txn_id_11" => "sometxn2",
                                          "status_11" => "Failed",
                                          "unique_id_11" => p2.id,
                                          "mc_fee_11" => "3.99")
      @u1.reload
      expect(@u1.unpaid_balance_cents).to eq 99
    end

    describe "more" do
      before do
        @u1 = create(:singaporean_user_with_compliance_info, payment_address: "bob1@example.com")
        @balance1_1 = create(:balance, user: @u1, amount_cents: 4_000, date: Date.today - 10)
        @balance1_2 = create(:balance, user: @u1, amount_cents: 4_000, date: Date.today - 9)
        @balance1_3 = create(:balance, user: @u1, amount_cents: 4_000, date: Date.today - 8)
        @balance1_4 = create(:balance, user: @u1, amount_cents: 4_000, date: Date.today)

        @u2 = create(:singaporean_user_with_compliance_info, payment_address: "bob1@example.com")
        @balance2_1 = create(:balance, user: @u2, amount_cents: 10_000, date: Date.today - 10)
        @balance2_2 = create(:balance, user: @u2, amount_cents: 20_000, date: Date.today - 9)
        @balance2_3 = create(:balance, user: @u2, amount_cents: 30_000, date: Date.today - 8)
        @balance2_4 = create(:balance, user: @u2, amount_cents: 40_000, date: Date.today)

        @u3 = create(:singaporean_user_with_compliance_info)
        @balance3 = create(:balance, user: @u3, amount_cents: 4_000)
      end

      it "creates the proper payments and mark the balances and make the association between those" do
        WebMock.stub_request(:post, PAYPAL_ENDPOINT)
          .to_return(body: "TIMESTAMP=2012%2d10%2d26T20%3a29%3a14Z&CORRELATIONID=c51c5e0cecbce&ACK=Success&VERSION=90%2e0&BUILD=4072860")
        Payouts.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, User.holding_balance)

        expect(@balance1_1.reload.state).to eq "processing"
        expect(@balance1_2.reload.state).to eq "processing"
        expect(@balance1_3.reload.state).to eq "processing"
        expect(@balance1_4.reload.state).to eq "unpaid"
        expect(@balance2_1.reload.state).to eq "processing"
        expect(@balance2_2.reload.state).to eq "processing"
        expect(@balance2_3.reload.state).to eq "processing"
        expect(@balance2_4.reload.state).to eq "unpaid"
        expect(@balance3.reload.state).to eq "unpaid"

        expect(@u1.reload.unpaid_balance_cents).to eq 4_000
        expect(@u2.reload.unpaid_balance_cents).to eq 40_000
        expect(@u3.reload.unpaid_balance_cents).to eq 4_000

        p1 = @u1.payments.last
        p2 = @u2.payments.last

        expect(@balance1_1.payments).to eq [p1]
        expect(@balance1_2.payments).to eq [p1]
        expect(@balance1_3.payments).to eq [p1]
        expect(@balance1_4.payments).to eq []
        expect(@balance2_1.payments).to eq [p2]
        expect(@balance2_2.payments).to eq [p2]
        expect(@balance2_3.payments).to eq [p2]
        expect(@balance2_4.payments).to eq []
        expect(@balance3.payments).to eq []

        described_class.handle_paypal_event("payment_date" => p1.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                            "receiver_email_0" => p1.user.payment_address,
                                            "masspay_txn_id_0" => "sometxn1",
                                            "status_0" => "Completed",
                                            "unique_id_0" => p1.id,
                                            "mc_fee_0" => "2.99",
                                            "receiver_email_1" => p2.user.payment_address,
                                            "masspay_txn_id_1" => "sometxn2",
                                            "status_1" => "Failed",
                                            "unique_id_1" => p2.id,
                                            "mc_fee_1" => "3.99                            ")

        expect(@u1.reload.unpaid_balance_cents).to eq 4000
        expect(@u2.reload.unpaid_balance_cents).to eq 100_000

        expect(@balance1_1.reload.state).to eq "paid"
        expect(@balance1_2.reload.state).to eq "paid"
        expect(@balance1_3.reload.state).to eq "paid"
        expect(@balance1_4.reload.state).to eq "unpaid"
        expect(@balance2_1.reload.state).to eq "unpaid"
        expect(@balance2_2.reload.state).to eq "unpaid"
        expect(@balance2_3.reload.state).to eq "unpaid"
        expect(@balance2_4.reload.state).to eq "unpaid"
        expect(@balance3.reload.state).to eq "unpaid"
      end

      it "marks the balances as unpaid if the paypal call fails" do
        WebMock.stub_request(:post, PAYPAL_ENDPOINT)
          .to_return(body: "TIMESTAMP=2012%2d10%2d26T20%3a29%3a14Z&CORRELATIONID=c51c5e0cecbce&ACK=Fail&VERSION=90%2e0&BUILD=4072860")
        Payouts.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, User.holding_balance)

        expect(@balance1_1.reload.state).to eq "unpaid"
        expect(@balance1_2.reload.state).to eq "unpaid"
        expect(@balance1_3.reload.state).to eq "unpaid"
        expect(@balance1_4.reload.state).to eq "unpaid"
        expect(@balance2_1.reload.state).to eq "unpaid"
        expect(@balance2_2.reload.state).to eq "unpaid"
        expect(@balance2_3.reload.state).to eq "unpaid"
        expect(@balance2_4.reload.state).to eq "unpaid"
        expect(@balance3.reload.state).to eq "unpaid"

        expect(@u1.unpaid_balance_cents).to eq 16_000
        expect(@u2.unpaid_balance_cents).to eq 100_000
        expect(@u3.unpaid_balance_cents).to eq 4000

        p1 = @u1.payments.last
        p2 = @u2.payments.last

        expect(p1.state).to eq "failed"
        expect(p2.state).to eq "failed"
      end

      it "handles unclaimed payments properly" do
        WebMock.stub_request(:post, PAYPAL_ENDPOINT)
          .to_return(body: "TIMESTAMP=2012%2d10%2d26T20%3a29%3a14Z&CORRELATIONID=c51c5e0cecbce&ACK=Success&VERSION=90%2e0&BUILD=4072860")
        Payouts.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, User.holding_balance)

        p1 = @u1.payments.last
        p2 = @u2.payments.last
        described_class.handle_paypal_event("payment_date" => p1.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                            "receiver_email_0" => p1.user.payment_address,
                                            "masspay_txn_id_0" => "sometxn1",
                                            "status_0" => "Unclaimed",
                                            "unique_id_0" => p1.id,
                                            "mc_fee_0" => "2.99",
                                            "receiver_email_1" => p2.user.payment_address,
                                            "masspay_txn_id_1" => "sometxn2",
                                            "status_1" => "Unclaimed",
                                            "unique_id_1" => p2.id,
                                            "mc_fee_1" => "3.99                            ")

        expect(@balance1_1.reload.state).to eq "processing"
        expect(@balance1_2.reload.state).to eq "processing"
        expect(@balance1_3.reload.state).to eq "processing"
        expect(@balance1_4.reload.state).to eq "unpaid"
        expect(@balance2_1.reload.state).to eq "processing"
        expect(@balance2_2.reload.state).to eq "processing"
        expect(@balance2_3.reload.state).to eq "processing"
        expect(@balance2_4.reload.state).to eq "unpaid"

        described_class.handle_paypal_event("payment_date" => p1.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                            "receiver_email_0" => p1.user.payment_address,
                                            "masspay_txn_id_0" => "sometxn1",
                                            "status_0" => "Returned",
                                            "unique_id_0" => p1.id,
                                            "mc_fee_0" => "2.99",
                                            "receiver_email_1" => p2.user.payment_address,
                                            "masspay_txn_id_1" => "sometxn2",
                                            "status_1" => "Completed",
                                            "unique_id_1" => p2.id,
                                            "mc_fee_1" => "3.99                            ")

        expect(@balance1_1.reload.state).to eq "unpaid"
        expect(@balance1_2.reload.state).to eq "unpaid"
        expect(@balance1_3.reload.state).to eq "unpaid"
        expect(@balance1_4.reload.state).to eq "unpaid"
        expect(@balance2_1.reload.state).to eq "paid"
        expect(@balance2_2.reload.state).to eq "paid"
        expect(@balance2_3.reload.state).to eq "paid"
        expect(@balance2_4.reload.state).to eq "unpaid"

        expect(@u1.reload.unpaid_balance_cents).to eq 16_000
        expect(@u2.reload.unpaid_balance_cents).to eq 40_000
        expect(@u3.reload.unpaid_balance_cents).to eq 4000
      end

      it "gets correct latest status from paypal for payments with pending status" do
        paypal_response_stub = { "L_TIMESTAMP0" => "2018-08-16T06:56:13Z", "L_TIMEZONE0" => "GMT", "L_TYPE0" => "Payment", "L_EMAIL0" => "gumbot@gumroad.com",
                                 "L_NAME0" => "Gumbot", "L_TRANSACTIONID0" => "8KC32848U35842026", "L_STATUS0" => "Completed", "L_AMT0" => "-1066.80",
                                 "L_CURRENCYCODE0" => "USD", "L_FEEAMT0" => "-2.99", "L_NETAMT0" => "-1069.79", "TIMESTAMP" => "2018-08-16T08:07:09Z",
                                 "CORRELATIONID" => "357a5b454bd3d", "ACK" => "Success", "VERSION" => "90.0", "BUILD" => "46457558" }
        WebMock.stub_request(:post, PAYPAL_ENDPOINT).to_return(body: paypal_response_stub.to_query)
        Payouts.create_payments_for_balances_up_to_date_for_users(Date.yesterday, PayoutProcessorType::PAYPAL, User.holding_balance)
        p1 = @u1.payments.last
        described_class.handle_paypal_event("payment_date" => p1.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                            "receiver_email_0" => p1.user.payment_address,
                                            "masspay_txn_id_0" => "sometxn1",
                                            "status_0" => "Pending",
                                            "unique_id_0" => p1.id,
                                            "mc_fee_0" => "2.99")

        expect(p1.reload.state).to eq "completed"
      end

      it "enqueues a job to set the status from PayPal for payments with pending status" do
        paypal_response_stub = { "TIMESTAMP" => "2018-08-16T08:07:09Z", "CORRELATIONID" => "357a5b454bd3d", "ACK" => "Success", "VERSION" => "90.0", "BUILD" => "46457558" }
        WebMock.stub_request(:post, PAYPAL_ENDPOINT).to_return(body: paypal_response_stub.to_query)

        Payouts.create_payments_for_balances_up_to_date_for_users(Date.yesterday, PayoutProcessorType::PAYPAL, User.holding_balance)

        payment1 = @u1.payments.last
        payment2 = @u2.payments.last

        described_class.handle_paypal_event("payment_date" => payment1.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                            "receiver_email_0" => payment1.user.payment_address,
                                            "masspay_txn_id_0" => "sometxn12",
                                            "status_0" => "Pending",
                                            "unique_id_0" => payment1.id,
                                            "mc_fee_0" => "29.99",
                                            "receiver_email_1" => payment2.user.payment_address,
                                            "masspay_txn_id_1" => "sometxn23",
                                            "status_1" => "Completed",
                                            "unique_id_1" => payment2.id,
                                            "mc_fee_1" => "39.99")

        payment1.reload
        payment2.reload

        expect(UpdatePayoutStatusWorker).to have_enqueued_sidekiq_job(payment1.id)
        expect(payment1.state).to eq("processing")
        expect(payment2.state).to eq("completed")
        expect(payment1.processor_fee_cents).to eq(2999)
        expect(payment2.processor_fee_cents).to eq(3999)
        expect(payment1.txn_id).to eq("sometxn12")
        expect(payment2.txn_id).to eq("sometxn23")
      end
    end

    describe "creator is not payable through paypal" do
      before do
        @u1 = create(:singaporean_user_with_compliance_info, payment_address: nil)
        @balance1_1 = create(:balance, user: @u1, amount_cents: 1_000, date: Date.today - 3)
        @balance1_2 = create(:balance, user: @u1, amount_cents: 2_000, date: Date.today - 2)
        @balance1_3 = create(:balance, user: @u1, amount_cents: 3_000, date: Date.today - 1)
        @balance1_4 = create(:balance, user: @u1, amount_cents: 4_000, date: Date.today)
      end

      it "does not create a Payment object" do
        expect do
          Payouts.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [@u1])
        end.not_to change { Payment.count }
      end
    end
  end

  describe "perform_payment_in_split_mode" do
    before do
      @creator = create(:singaporean_user_with_compliance_info, payment_address: "amir_1351103838_biz@gumroad.com", should_paypal_payout_be_split: true)
      @balance1_1 = create(:balance, user: @creator, amount_cents: 20_000_00, date: Date.today - 9)
      @balance1_2 = create(:balance, user: @creator, amount_cents: 1_000_00, date: Date.today - 10)
      WebMock.stub_request(:post, PAYPAL_ENDPOINT)
             .to_return(body: "TIMESTAMP=2012%2d10%2d26T20%3a29%3a14Z&CORRELATIONID=c51c5e0cecbce&ACK=Success&VERSION=90%2e0&BUILD=4072860")
    end

    it "creates the correct payment objects and update them once the IPN comes in" do
      Payouts.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [@creator])

      payment = @creator.payments.last
      expect(payment.was_created_in_split_mode).to eq true
      expect(payment.state).to eq "processing"
      expect(@balance1_1.reload.state).to eq "processing"
      expect(@balance1_2.reload.state).to eq "processing"
      expect(payment.balances.size).to eq 2
      expect(payment.balances).to include(@balance1_1)
      expect(payment.balances).to include(@balance1_2)

      expect(payment.gumroad_fee_cents).to eq (@creator.balances.processing.sum(:amount_cents) * PaypalPayoutProcessor::PAYPAL_PAYOUT_FEE_PERCENT / 100.0).ceil
      expect(payment.amount_cents).to eq @creator.balances.processing.sum(:amount_cents) - payment.gumroad_fee_cents
      expect(payment.payment_address).to eq @creator.payment_address
    end
  end

  describe "a payout PayPal refuses outright" do
    let(:short_balance) { "ACK=Failure&CORRELATIONID=c51c5e0cecbce&L_ERRORCODE0=10321&L_SHORTMESSAGE0=Insufficient%20funds&L_LONGMESSAGE0=The%20account%20does%20not%20have%20sufficient%20funds" }
    let(:other_refusal) { "ACK=Failure&CORRELATIONID=c51c5e0cecbce&L_ERRORCODE0=10004&L_SHORTMESSAGE0=Invalid" }
    let(:accepted) { "ACK=Success&CORRELATIONID=c51c5e0cecbce" }
    let(:user) { create(:singaporean_user_with_compliance_info, payment_address: "seller@example.com") }

    def stub_paypal(body) = WebMock.stub_request(:post, PAYPAL_ENDPOINT).to_return(body:)
    def payout(**) = create(:payment, user:, payment_address: "seller@example.com", state: "processing", correlation_id: nil, **)

    after do
      $redis.del(RedisKey.paypal_payout_balance_short)
      Sidekiq.redis { |redis| redis.del(RedisKey.paypal_payout_balance_short) }
    end

    it "remembers a shortage reported after PayPal accepted the request" do
      stub_paypal(accepted)
      payment = payout
      described_class.perform_payments([payment])
      expect(PaypalPayoutBalance.early_payouts_blocked?).to be(false)

      described_class.handle_paypal_event("unique_id_0" => payment.id, "status_0" => "Failed", "reason_code_0" => "1002", "masspay_txn_id_0" => "txn")

      expect(PaypalPayoutBalance.early_payouts_blocked?).to be(true)
    end

    it "records that our own balance was short for every payout in the request" do
      stub_paypal(short_balance)
      payments = [payout, payout]
      described_class.perform_payments(payments)

      expect(payments.map { _1.reload.attributes.slice("state", "failure_reason") }.uniq)
        .to eq([{ "state" => "failed", "failure_reason" => Payment::FailureReason::GUMROAD_PAYPAL_BALANCE_SHORT }])
      expect(PaypalPayoutBalance.early_payouts_blocked?).to be(true)
    end

    it "records no reason for another refusal" do
      stub_paypal(other_refusal)
      payment = payout
      described_class.perform_payments([payment])

      expect(payment.reload).to have_attributes(state: "failed", failure_reason: nil)
      expect(PaypalPayoutBalance.early_payouts_blocked?).to be(false)
    end

    it "records the short balance for a split payout and sends no further parts" do
      request = stub_paypal(short_balance)
      user.update!(should_paypal_payout_be_split: true)
      payment = payout(amount_cents: described_class::MAX_SPLIT_PAYMENT_BY_CENTS + 1_00)
      described_class.perform_split_payment(payment)

      expect(payment.reload).to have_attributes(state: "failed", failure_reason: Payment::FailureReason::GUMROAD_PAYPAL_BALANCE_SHORT)
      expect(request).to have_been_requested.once
      expect(PaypalPayoutBalance.early_payouts_blocked?).to be(true)
    end

    def complete(payment)
      described_class.handle_paypal_event("unique_id_0" => payment.id, "status_0" => "Completed", "masspay_txn_id_0" => "txn", "mc_fee_0" => "0.25")
      expect(payment.reload).to be_completed
    end

    it "keeps a newer shortage when an earlier payout completes last" do
      older_payment = payout(created_at: 1.hour.ago)
      stub_paypal(accepted)
      described_class.perform_payments([older_payment])
      stub_paypal(short_balance)
      described_class.perform_payments([payout])

      complete(older_payment)

      expect(PaypalPayoutBalance.early_payouts_blocked?).to be(true)
    end

    it "uses payout order when both payouts start before PayPal reports the shortage" do
      older = payout
      newer = payout
      stub_paypal(short_balance)
      described_class.perform_payments([older])
      stub_paypal(accepted)
      described_class.perform_payments([newer])

      expect(PaypalPayoutBalance.early_payouts_blocked?).to be(true)
      complete(newer)
      expect(PaypalPayoutBalance.early_payouts_blocked?).to be(false)
    end

    it "ignores an older failure after a newer payout completes" do
      older = payout
      newer = payout
      stub_paypal(accepted)
      described_class.perform_payments([older, newer])
      complete(newer)

      described_class.handle_paypal_event("unique_id_0" => older.id, "status_0" => "Failed", "reason_code_0" => "1002", "masspay_txn_id_0" => "failed")

      expect(older.reload.failure_reason).to eq(Payment::FailureReason::PAYPAL_SENDER_INSUFFICIENT_FUNDS)
      expect(PaypalPayoutBalance.early_payouts_blocked?).to be(false)
    end

    it "still rejects an older failure after the one-day block expires" do
      newer = payout
      stub_paypal(accepted)
      described_class.perform_payments([newer])
      complete(newer)

      expect($redis.ttl(RedisKey.paypal_payout_balance_short)).to eq(-1)
      travel 2.days do
        PaypalPayoutBalance.record(newer.id - 1, "short")
        expect(PaypalPayoutBalance.early_payouts_blocked?).to be(false)
      end
    end

    it "keeps the latest shortage when later writes reach only the fallback" do
      older, paid, newer = payout, payout, payout
      PaypalPayoutBalance.record(paid.id, "completed")
      allow($redis).to receive(:eval).and_call_original
      allow($redis).to receive(:eval).with(anything, keys: [RedisKey.paypal_payout_balance_short], argv: anything).and_raise(Redis::CannotConnectError)

      PaypalPayoutBalance.record(newer.id, "short")
      PaypalPayoutBalance.record(older.id, "short")
      expect(PaypalPayoutBalance.early_payouts_blocked?).to be(true)

      PaypalPayoutBalance.record(payout.id, "completed")
      expect(PaypalPayoutBalance.early_payouts_blocked?).to be(false)
    end

    it "records a failed status write on the fallback without resending the payout" do
      request = stub_paypal(short_balance)
      payment = payout
      allow($redis).to receive(:eval).and_call_original
      allow($redis).to receive(:eval).with(anything, keys: [RedisKey.paypal_payout_balance_short], argv: anything).and_raise(Redis::CannotConnectError)
      expect(ErrorNotifier).to receive(:notify).with(an_instance_of(Redis::CannotConnectError))

      described_class.perform_payments([payment])

      expect(payment.reload).to have_attributes(state: "failed", failure_reason: Payment::FailureReason::GUMROAD_PAYPAL_BALANCE_SHORT)
      expect(PaypalPayoutBalance.early_payouts_blocked?).to be(true)
      allow($redis).to receive(:eval).and_call_original
      travel 1.hour do
        expect(PaypalPayoutBalance.early_payouts_blocked?).to be(true)
      end
      travel 1.day + 1.second do
        expect(PaypalPayoutBalance.early_payouts_blocked?).to be(false)
      end
      expect(request).to have_been_requested.once
    end

    it "waits for a newer payout to complete before offering early payouts again" do
      stub_paypal(short_balance)
      described_class.perform_payments([payout])
      travel 1.minute do
        stub_paypal(accepted)
        payment = payout
        described_class.perform_payments([payment])
        expect(PaypalPayoutBalance.early_payouts_blocked?).to be(true)

        complete(payment)
        expect(PaypalPayoutBalance.early_payouts_blocked?).to be(false)
      end
    end

    it "keeps a payout complete when Redis fails" do
      stub_paypal(accepted)
      payment = payout
      described_class.perform_payments([payment])
      allow($redis).to receive(:eval).and_call_original
      expect($redis).to receive(:eval).with(anything, keys: [RedisKey.paypal_payout_balance_short], argv: anything).and_raise(Redis::CannotConnectError)
      expect(ErrorNotifier).to receive(:notify).with(an_instance_of(Redis::CannotConnectError))

      complete(payment)
    end

    it "does not clear the shortage on a rolled back completion" do
      PaypalPayoutBalance.record(create(:payment).id, "short")
      travel 1.minute do
        payment = payout(correlation_id: "paid", txn_id: "txn", processor_fee_cents: 25)
        Payment.transaction(requires_new: true) do
          payment.mark_completed!
          raise ActiveRecord::Rollback
        end
        expect(payment.reload).to be_processing
        expect(PaypalPayoutBalance.early_payouts_blocked?).to be(true)
      end
    end
  end

  describe "a batch PayPal accepts and then denies as a whole" do
    def payout(**) = create(:payment, payment_address: "seller@example.com", state: "processing", correlation_id: "abc", **)

    def notify(payments, payment_status: "Denied", **rows)
      event = { "txn_type" => "masspay", "payment_status" => payment_status }
      payments.each_with_index do |payment, i|
        event.merge!("unique_id_#{i}" => payment.id.to_s, "status_#{i}" => "Failed", "masspay_txn_id_#{i}" => "txn#{i}")
      end
      described_class.handle_paypal_event(event.merge(rows.stringify_keys))
    end

    it "gives every payout its own reason and pauses nobody" do
      payments = [payout, payout]
      (Payment::MAX_CONSECUTIVE_FAILED_PAYOUTS - 1).times do
        payout(user: payments.first.user).mark_failed!(Payment::FailureReason::PAYPAL_PAYOUT_FAILED)
      end
      notify(payments)

      expect(payments.map { _1.reload.failure_reason }.uniq).to eq([Payment::FailureReason::PAYPAL_BATCH_DENIED])
      expect(payments.map(&:state).uniq).to eq(["failed"])
      expect(payments.first.user.reload.payouts_paused?).to be(false)
    end

    it "keeps the code when PayPal gives one" do
      payment = payout
      notify([payment], reason_code_0: "9302")

      expect(payment.reload.failure_reason).to eq("PAYPAL 9302")
    end

    it "keeps the usual reasons when only some payouts have a code" do
      payments = [payout, payout]
      notify(payments, reason_code_1: "3015")

      expect(payments.map { _1.reload.failure_reason }).to eq([Payment::FailureReason::PAYPAL_PAYOUT_FAILED, "PAYPAL 3015"])
    end

    it "keeps the usual reason when PayPal processed the batch" do
      payment = payout
      notify([payment], payment_status: "Completed")

      expect(payment.reload.failure_reason).to eq(Payment::FailureReason::PAYPAL_PAYOUT_FAILED)
    end
  end

  describe "handle_paypal_event_for_split_payment" do
    before do
      @creator = create(:singaporean_user_with_compliance_info, payment_address: "amir_1351103838_biz@gumroad.com", should_paypal_payout_be_split: true)
      @balance1_1 = create(:balance, user: @creator, amount_cents: 21_000_00, date: Date.today - 9)
      @balance1_2 = create(:balance, user: @creator, amount_cents: 1_000_00, date: Date.today - 10)
      WebMock.stub_request(:post, PAYPAL_ENDPOINT)
             .to_return(body: "TIMESTAMP=2012%2d10%2d26T20%3a29%3a14Z&CORRELATIONID=c51c5e0cecbce&ACK=Success&VERSION=90%2e0&BUILD=4072860")
    end

    it "keeps early payouts blocked until every part of a newer payout completes" do
      PaypalPayoutBalance.record(create(:payment).id, "short")
      travel 1.minute do
        Payouts.create_payments_for_balances_up_to_date_for_users(Date.yesterday, PayoutProcessorType::PAYPAL, [@creator])
        payment = @creator.payments.last
        expect(payment.split_payments_info.size).to eq(2)
        prefix = "#{described_class::SPLIT_PAYMENT_UNIQUE_ID_PREFIX}#{payment.id}"

        described_class.handle_paypal_event("unique_id_0" => "#{prefix}-1", "status_0" => "Completed", "masspay_txn_id_0" => "txn1")
        expect(PaypalPayoutBalance.early_payouts_blocked?).to be(true)
        described_class.handle_paypal_event("unique_id_0" => "#{prefix}-2", "status_0" => "Completed", "masspay_txn_id_0" => "txn2")

        expect(payment.reload).to be_completed
        expect(PaypalPayoutBalance.early_payouts_blocked?).to be(false)
      end
    ensure
      $redis.del(RedisKey.paypal_payout_balance_short)
    end

    it "records the denied batch only when PayPal denied every part without a code" do
      { nil => Payment::FailureReason::PAYPAL_BATCH_DENIED, "9302" => "PAYPAL 9302" }.each do |second_code, reason|
        payment = create(:payment, user: @creator, state: "processing", correlation_id: "abc", was_created_in_split_mode: true,
                                   split_payments_info: Array.new(2) { { "state" => "processing" } })
        [nil, second_code].each.with_index(1) do |code, part|
          described_class.handle_paypal_event({ "payment_status" => "Denied", "status_0" => "Failed", "masspay_txn_id_0" => "txn#{part}",
                                                "unique_id_0" => "#{described_class::SPLIT_PAYMENT_UNIQUE_ID_PREFIX}#{payment.id}-#{part}",
                                                "reason_code_0" => code }.compact)
        end

        expect(payment.reload).to have_attributes(state: "failed", failure_reason: reason)
      end
    end

    it "remembers a shortage reported for one part of a payout" do
      Payouts.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [@creator])
      payment = @creator.payments.last

      described_class.handle_paypal_event("unique_id_0" => "#{described_class::SPLIT_PAYMENT_UNIQUE_ID_PREFIX}#{payment.id}-1",
                                          "status_0" => "Failed", "reason_code_0" => "1002", "masspay_txn_id_0" => "txn")

      expect(PaypalPayoutBalance.early_payouts_blocked?).to be(true)
    ensure
      $redis.del(RedisKey.paypal_payout_balance_short)
    end

    it "creates the correct payment objects and update them once the IPN comes in" do
      Payouts.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [@creator])

      payment = @creator.payments.last
      expect(payment.was_created_in_split_mode).to eq true
      expect(payment.state).to eq "processing"
      expect(@balance1_1.reload.state).to eq "processing"
      expect(@balance1_2.reload.state).to eq "processing"
      expect(payment.balances.size).to eq 2
      expect(payment.balances).to include(@balance1_1)
      expect(payment.balances).to include(@balance1_2)

      expect(payment.gumroad_fee_cents).to eq (@creator.balances.processing.sum(:amount_cents) * PaypalPayoutProcessor::PAYPAL_PAYOUT_FEE_PERCENT / 100.0).ceil
      expect(payment.amount_cents).to eq @creator.balances.processing.sum(:amount_cents) - payment.gumroad_fee_cents
      expect(payment.payment_address).to eq @creator.payment_address

      # IPN for the first split payment:
      described_class.handle_paypal_event("payment_date" => payment.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_0" => payment.user.payment_address,
                                          "masspay_txn_id_0" => "sometxn1",
                                          "status_0" => "Completed",
                                          "unique_id_0" => "#{PaypalPayoutProcessor::SPLIT_PAYMENT_UNIQUE_ID_PREFIX}#{payment.id}-1",
                                          "mc_fee_0" => "3")

      expect(payment.reload.state).to eq "processing"
      expect(@balance1_1.reload.state).to eq "processing"
      expect(@balance1_2.reload.state).to eq "processing"
      expect(payment.processor_fee_cents).to eq 300
      expect(@creator.reload.unpaid_balance_cents).to eq 0

      # IPN for the second split payment:
      described_class.handle_paypal_event("payment_date" => payment.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_0" => payment.user.payment_address,
                                          "masspay_txn_id_0" => "sometxn2",
                                          "status_0" => "Completed",
                                          "unique_id_0" => "#{PaypalPayoutProcessor::SPLIT_PAYMENT_UNIQUE_ID_PREFIX}#{payment.id}-2",
                                          "mc_fee_0" => "2")

      expect(payment.reload.state).to eq "completed"

      expect(payment.split_payments_info[0]["amount_cents"]).to eq 20_000_00
      expect(payment.split_payments_info[1]["amount_cents"]).to eq 1_560_00
      expect(payment.split_payments_info[0]["errors"]).to eq []
      expect(payment.split_payments_info[1]["errors"]).to eq []
      expect(payment.split_payments_info[0]["state"]).to eq "completed"
      expect(payment.split_payments_info[1]["state"]).to eq "completed"
      expect(payment.split_payments_info[0]["txn_id"]).to eq "sometxn1"
      expect(payment.split_payments_info[1]["txn_id"]).to eq "sometxn2"
      expect(payment.processor_fee_cents).to eq 500
    end

    it "enqueues a job to set the status from PayPal for payments with pending status" do
      Payouts.create_payments_for_balances_up_to_date_for_users(Date.yesterday, PayoutProcessorType::PAYPAL, [@creator])
      payment = @creator.payments.last
      expect(payment.was_created_in_split_mode).to eq true

      # IPN for the first split payment
      described_class.handle_paypal_event("payment_date" => payment.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_0" => payment.user.payment_address,
                                          "masspay_txn_id_0" => "sometxn1",
                                          "status_0" => "Pending",
                                          "unique_id_0" => "#{PaypalPayoutProcessor::SPLIT_PAYMENT_UNIQUE_ID_PREFIX}#{payment.id}-1",
                                          "mc_fee_0" => "3")
      # IPN for the second split payment
      described_class.handle_paypal_event("payment_date" => payment.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_0" => payment.user.payment_address,
                                          "masspay_txn_id_0" => "sometxn2",
                                          "status_0" => "Completed",
                                          "unique_id_0" => "#{PaypalPayoutProcessor::SPLIT_PAYMENT_UNIQUE_ID_PREFIX}#{payment.id}-2",
                                          "mc_fee_0" => "2")

      expect(UpdatePayoutStatusWorker).to have_enqueued_sidekiq_job(payment.id)

      expect(payment.reload.state).to eq "processing"
      expect(payment.split_payments_info[0]["state"]).to eq "pending"
      expect(payment.split_payments_info[1]["state"]).to eq "completed"
    end

    it "transitions the split payment from pending to completed on correct IPN from paypal" do
      paypal_response_stub = { "TIMESTAMP" => "2018-08-16T08:07:09Z", "CORRELATIONID" => "357a5b454bd3d", "ACK" => "Success", "VERSION" => "90.0", "BUILD" => "46457558" }
      WebMock.stub_request(:post, PAYPAL_ENDPOINT).to_return(body: paypal_response_stub.to_query)
      Payouts.create_payments_for_balances_up_to_date_for_users(Date.yesterday, PayoutProcessorType::PAYPAL, [@creator])
      payment = @creator.payments.last
      expect(payment.was_created_in_split_mode).to eq true

      # IPN for the first split payment
      described_class.handle_paypal_event("payment_date" => payment.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_0" => payment.user.payment_address,
                                          "masspay_txn_id_0" => "sometxn1",
                                          "status_0" => "Pending",
                                          "unique_id_0" => "#{PaypalPayoutProcessor::SPLIT_PAYMENT_UNIQUE_ID_PREFIX}#{payment.id}-1",
                                          "mc_fee_0" => "3")
      # IPN for the second split payment
      described_class.handle_paypal_event("payment_date" => payment.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_0" => payment.user.payment_address,
                                          "masspay_txn_id_0" => "sometxn2",
                                          "status_0" => "Completed",
                                          "unique_id_0" => "#{PaypalPayoutProcessor::SPLIT_PAYMENT_UNIQUE_ID_PREFIX}#{payment.id}-2",
                                          "mc_fee_0" => "2")

      expect(payment.reload.state).to eq "processing"
      expect(payment.split_payments_info[0]["state"]).to eq "pending"
      expect(payment.split_payments_info[1]["state"]).to eq "completed"

      # IPN for the first split payment again with status as completed
      described_class.handle_paypal_event("payment_date" => payment.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_0" => payment.user.payment_address,
                                          "masspay_txn_id_0" => "sometxn1",
                                          "status_0" => "Completed",
                                          "unique_id_0" => "#{PaypalPayoutProcessor::SPLIT_PAYMENT_UNIQUE_ID_PREFIX}#{payment.id}-1",
                                          "mc_fee_0" => "3")

      expect(payment.reload.state).to eq "completed"
      expect(payment.split_payments_info[0]["state"]).to eq "completed"
      expect(payment.split_payments_info[1]["state"]).to eq "completed"
    end

    it "is idempotent" do
      Payouts.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [@creator])

      payment = @creator.payments.last

      # IPN for the first split payment:
      described_class.handle_paypal_event("payment_date" => payment.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_0" => payment.user.payment_address,
                                          "masspay_txn_id_0" => "sometxn1",
                                          "status_0" => "Completed",
                                          "unique_id_0" => "#{PaypalPayoutProcessor::SPLIT_PAYMENT_UNIQUE_ID_PREFIX}#{payment.id}-1",
                                          "mc_fee_0" => "3")
      # Duplicated IPN for the first split payment:
      described_class.handle_paypal_event("payment_date" => payment.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_0" => payment.user.payment_address,
                                          "masspay_txn_id_0" => "sometxn1",
                                          "status_0" => "Completed",
                                          "unique_id_0" => "#{PaypalPayoutProcessor::SPLIT_PAYMENT_UNIQUE_ID_PREFIX}#{payment.id}-1",
                                          "mc_fee_0" => "3")
      # IPN for the second split payment:
      described_class.handle_paypal_event("payment_date" => payment.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_0" => payment.user.payment_address,
                                          "masspay_txn_id_0" => "sometxn2",
                                          "status_0" => "Completed",
                                          "unique_id_0" => "#{PaypalPayoutProcessor::SPLIT_PAYMENT_UNIQUE_ID_PREFIX}#{payment.id}-2",
                                          "mc_fee_0" => "2")

      expect(payment.reload.state).to eq "completed"

      expect(payment.split_payments_info.count).to eq 2
      expect(payment.processor_fee_cents).to eq 500
    end
  end

  describe ".update_split_payment_state" do
    let(:user) { create(:user, payment_address: "seller@example.com") }
    let(:payment) do
      create(:payment, user:, payment_address: user.payment_address, was_created_in_split_mode: true,
                       split_payments_info: split_payments_info)
    end

    context "when every part failed with the same PayPal rejection code" do
      let(:split_payments_info) do
        [{ "state" => "failed", "reason_code" => "3148" }, { "state" => "failed", "reason_code" => "3148" }]
      end

      it "records the code, so a permanently refused split payout stops being retried" do
        described_class.update_split_payment_state(payment)

        expect(payment.reload.state).to eq "failed"
        expect(payment.failure_reason).to eq "PAYPAL 3148"
        expect(payment.terminal_paypal_failure?).to eq true
      end
    end

    context "when PayPal sent no rejection code" do
      let(:split_payments_info) { [{ "state" => "failed" }, { "state" => "failed" }] }

      it "falls back to the generic reason and keeps retrying" do
        described_class.update_split_payment_state(payment)

        expect(payment.reload.state).to eq "failed"
        expect(payment.failure_reason).to eq Payment::FailureReason::PAYPAL_PAYOUT_FAILED
        expect(payment.terminal_paypal_failure?).to eq false
      end
    end

    context "when the parts disagree and none of them stops the retries" do
      let(:split_payments_info) do
        [{ "state" => "failed", "reason_code" => "3015" }, { "state" => "failed", "reason_code" => "1002" }]
      end

      it "falls back to the generic reason rather than picking one part's code" do
        described_class.update_split_payment_state(payment)

        expect(payment.reload.failure_reason).to eq Payment::FailureReason::PAYPAL_PAYOUT_FAILED
      end
    end

    context "when the parts disagree and one of them stops the retries" do
      let(:split_payments_info) do
        [{ "state" => "failed", "reason_code" => "14159" }, { "state" => "failed", "reason_code" => "3148" }]
      end

      it "keeps the retry-blocking code, so the unreachable address stops being paid out to" do
        described_class.update_split_payment_state(payment)

        expect(payment.reload.failure_reason).to eq "PAYPAL 3148"
        expect(payment.terminal_paypal_failure?).to eq true
      end
    end
  end

  describe ".handle_paypal_event_for_non_split_payment" do
    before do
      @creator = create(:singaporean_user_with_compliance_info, payment_address: "amir_1351103838_biz@gumroad.com", should_paypal_payout_be_split: true)
      @balance1_1 = create(:balance, user: @creator, amount_cents: 2_000_00, date: Date.today - 9)
      @balance1_2 = create(:balance, user: @creator, amount_cents: 1_000_00, date: Date.today - 10)
      WebMock.stub_request(:post, PAYPAL_ENDPOINT)
          .to_return(body: "TIMESTAMP=2012%2d10%2d26T20%3a29%3a14Z&CORRELATIONID=c51c5e0cecbce&ACK=Success&VERSION=90%2e0&BUILD=4072860")
    end

    it "does not do anything if the payment is in a terminal state" do
      Payouts.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [@creator])

      payment = @creator.payments.last
      expect(payment.was_created_in_split_mode).to eq false
      expect(payment.state).to eq "processing"
      expect(@balance1_1.reload.state).to eq "processing"
      expect(@balance1_2.reload.state).to eq "processing"
      expect(payment.balances.size).to eq 2
      expect(payment.balances).to include(@balance1_1)
      expect(payment.balances).to include(@balance1_2)

      expect(payment.gumroad_fee_cents).to eq (@creator.balances.processing.sum(:amount_cents) * PaypalPayoutProcessor::PAYPAL_PAYOUT_FEE_PERCENT / 100.0).ceil
      expect(payment.amount_cents).to eq @creator.balances.processing.sum(:amount_cents) - payment.gumroad_fee_cents
      expect(payment.payment_address).to eq @creator.payment_address

      # IPN for payment reversed:
      described_class.handle_paypal_event("payment_date" => payment.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_0" => payment.user.payment_address,
                                          "masspay_txn_id_0" => "sometxn",
                                          "status_0" => "Reversed",
                                          "unique_id_0" => "#{payment.id}",
                                          "mc_fee_0" => "3")

      expect(payment.reload.state).to eq "reversed"
      expect(payment.amount_cents).to eq 2_940_00
      expect(payment.gumroad_fee_cents).to eq 60_00
      expect(payment.txn_id).to eq "sometxn"
      expect(payment.processor_fee_cents).to eq 300

      # IPN for payment returned:
      described_class.handle_paypal_event("payment_date" => payment.created_at.strftime("%T+%b+%d,+%Y+%Z"),
                                          "receiver_email_0" => payment.user.payment_address,
                                          "masspay_txn_id_0" => "sometxn",
                                          "status_0" => "Returned",
                                          "unique_id_0" => "#{payment.id}",
                                          "mc_fee_0" => "3")

      expect(payment.reload.state).to eq "reversed"
      expect(payment.amount_cents).to eq 2_940_00
      expect(payment.gumroad_fee_cents).to eq 60_00
      expect(payment.txn_id).to eq "sometxn"
      expect(payment.processor_fee_cents).to eq 300
    end
  end

  describe "IPN fee recording" do
    it "records a regular payout's fractional fee in integer cents without truncating" do
      payment = create(:payment, processor_fee_cents: 0)

      described_class.handle_paypal_event(
        "masspay_txn_id_0" => "sometxn",
        "status_0" => "Completed",
        "unique_id_0" => payment.id.to_s,
        "mc_fee_0" => "1.15"
      )

      expect(payment.reload.processor_fee_cents).to eq 115
    end
  end

  describe ".split_payment_by_cents" do
    it "returns the value from the database if is present and less than the maximum" do
      user = create(:user, split_payment_by_cents: 5000_00)

      expect(described_class.split_payment_by_cents(user)).to eq(5000_00)
    end

    it "returns the maximum value if the database value is greater than the maximum" do
      user = create(:user, split_payment_by_cents: described_class::MAX_SPLIT_PAYMENT_BY_CENTS + 1)

      expect(described_class.split_payment_by_cents(user)).to eq(described_class::MAX_SPLIT_PAYMENT_BY_CENTS)
    end

    it "returns the maximum value if no value is present in the database" do
      user = create(:user)

      expect(described_class.split_payment_by_cents(user)).to eq(described_class::MAX_SPLIT_PAYMENT_BY_CENTS)
    end
  end

  describe "#search_payment_on_paypal", :vcr do
    it "searches transaction on PayPal using transaction id if it present" do
      amount_cents = 89771
      transaction_id = "75K708962P9301333"
      start_date = Date.new(2023, 12, 25).beginning_of_day - 1.day

      expected_response = { state: "completed", transaction_id:, correlation_id: "e168129b8a7bc", paypal_fee: "-17.95" }

      expect(described_class.search_payment_on_paypal(amount_cents:, transaction_id:, start_date:)).to eq(expected_response)
    end

    it "searches transaction on PayPal using amount, payment address, and period if transaction id is not present" do
      amount_cents = 89771
      payment_address = "sb-dmsfs3088295@business.example.com"
      start_date = Date.new(2023, 12, 25).beginning_of_day - 1.day
      end_date = Date.new(2023, 12, 25).end_of_day + 1.day

      expected_response = { state: "completed", transaction_id: "75K708962P9301333", correlation_id: "daef8e34fb2c0", paypal_fee: "-17.95" }

      expect(described_class.search_payment_on_paypal(amount_cents:, payment_address:, start_date:, end_date:)).to eq(expected_response)
    end

    it "raises error if more than one transaction found in the same period with same payment address and amount" do
      amount_cents = 89771
      payment_address = "sb-dmsfs3088295@business.example.com"
      start_date = Date.new(2023, 12, 28).beginning_of_day - 1.day
      end_date = Date.new(2023, 12, 28).end_of_day + 1.day

      error_message = "Multiple PayPal transactions found for sb-dmsfs3088295@business.example.com with amount 897.71 between 2023-12-27 00:00:00 UTC and 2023-12-29 23:59:59 UTC"
      expect do
        described_class.search_payment_on_paypal(amount_cents:, payment_address:, start_date:, end_date:)
      end.to raise_error(RuntimeError, error_message)
    end
  end

  describe "#search_payment_on_paypal ACK handling" do
    it "raises when TransactionSearch ACK is not Success or SuccessWithWarning" do
      allow(HTTParty).to receive(:post).and_return(
        instance_double(HTTParty::Response, parsed_response: "ACK=Failure&CORRELATIONID=c51c5e0cecbce")
      )

      expect do
        described_class.search_payment_on_paypal(
          amount_cents: 1000,
          payment_address: "seller@example.com",
          start_date: 1.day.ago,
          end_date: Time.current
        )
      end.to raise_error(RuntimeError, /PayPal TransactionSearch failed \(ACK="Failure"\)/)
    end

    it "returns nil when ACK is Success but no transactions are returned" do
      allow(HTTParty).to receive(:post).and_return(
        instance_double(HTTParty::Response, parsed_response: "ACK=Success&CORRELATIONID=c51c5e0cecbce")
      )

      expect(
        described_class.search_payment_on_paypal(
          amount_cents: 1000,
          payment_address: "seller@example.com",
          start_date: 1.day.ago,
          end_date: Time.current
        )
      ).to be_nil
    end
  end

  describe ".perform_payments" do
    let(:payment) { create(:payment, correlation_id: nil) }

    it "marks the slice processor_unavailable when MassPay never leaves the box" do
      allow(ErrorNotifier).to receive(:notify)
      allow(HTTParty).to receive(:post).and_raise(Socket::ResolutionError)

      described_class.perform_payments([payment])

      expect(payment.reload.state).to eq("failed")
      expect(payment.failure_reason).to eq(Payment::FailureReason::PROCESSOR_UNAVAILABLE)
      expect(payment.correlation_id).to be_nil
      expect(ErrorNotifier).to have_received(:notify).with(an_instance_of(Socket::ResolutionError))
    end

    it "does not fail the slice on a read timeout, because PayPal may have accepted the MassPay" do
      allow(HTTParty).to receive(:post).and_raise(Net::ReadTimeout)

      expect { described_class.perform_payments([payment]) }.to raise_error(Net::ReadTimeout)
      expect(payment.reload.state).to eq("processing")
      expect(payment.failure_reason).to be_nil
    end

    it "still marks the rest of the slice processor_unavailable when one mark_failed! raises" do
      payment_ok = create(:payment, correlation_id: nil)
      payment_bad = create(:payment, correlation_id: nil)
      allow(ErrorNotifier).to receive(:notify)
      allow(HTTParty).to receive(:post).and_raise(Socket::ResolutionError)
      allow(payment_bad).to receive(:mark_failed!).and_raise(RuntimeError, "mark_failed boom")

      described_class.perform_payments([payment_bad, payment_ok])

      expect(payment_ok.reload.state).to eq("failed")
      expect(payment_ok.failure_reason).to eq(Payment::FailureReason::PROCESSOR_UNAVAILABLE)
      expect(payment_bad.reload.state).to eq("processing")
    end
  end

  describe "IPN item-level failure without a reason code" do
    let(:user) { create(:singaporean_user_with_compliance_info, payment_address: "seller@example.com") }
    let(:payment) { create(:payment, user:, payment_address: user.payment_address, amount_cents: 5_000) }

    it "records a generic diagnostic reason so the failure is not silently retried" do
      described_class.handle_paypal_event_for_non_split_payment(payment.id.to_s,
                                                                { "masspay_txn_id" => "",
                                                                  "status" => "Failed",
                                                                  "unique_id" => payment.id })

      expect(payment.reload.state).to eq("failed")
      expect(payment.failure_reason).to eq(Payment::FailureReason::PAYPAL_PAYOUT_FAILED)
    end

    it "still records the PayPal reason code when one is provided" do
      described_class.handle_paypal_event_for_non_split_payment(payment.id.to_s,
                                                                { "masspay_txn_id" => "",
                                                                  "status" => "Failed",
                                                                  "reason_code" => "3148",
                                                                  "unique_id" => payment.id })

      expect(payment.reload.failure_reason).to eq("PAYPAL 3148")
    end
  end

  describe ".topup_amount_in_transit" do
    around { |example| travel_to(Time.utc(2026, 9, 11, 14, 0, 0)) { example.run } }

    def paypal_nvp(pairs)
      instance_double(HTTParty::Response, parsed_response: Rack::Utils.build_query(pairs))
    end

    def uncleared_transfer(txn_id, amount)
      {
        "L_TRANSACTIONID0" => txn_id,
        "L_TIMESTAMP0" => "2026-09-10T12:00:00Z",
        "L_TYPE0" => "Transfer",
        "L_NAME0" => "Bank Account",
        "L_STATUS0" => "Uncleared",
        "L_AMT0" => amount
      }
    end

    def stub_searches(funds_added:, unfiltered:)
      allow(HTTParty).to receive(:post) do |_url, opts|
        paypal_nvp(opts[:body]["TRANSACTIONCLASS"] == "FundsAdded" ? funds_added : unfiltered)
      end
    end

    it "searches added funds and all transactions without an amount filter" do
      bodies = []
      allow(HTTParty).to receive(:post) do |_url, opts|
        bodies << opts[:body]
        paypal_nvp("ACK" => "Success")
      end

      expect(described_class.topup_amount_in_transit).to eq(0)
      expect(bodies.pluck("METHOD")).to eq(["TransactionSearch", "TransactionSearch"])
      expect(bodies.pluck("TRANSACTIONCLASS")).to eq(["FundsAdded", nil])
      expect(bodies.pluck("AMT")).to eq([nil, nil])
      expect(bodies.pluck("STARTDATE").uniq.size).to eq(1)
    end

    it "finds a transfer that the unfiltered page walk leaves out" do
      stub_searches(
        funds_added: { "ACK" => "Success" }.merge(uncleared_transfer("txn_topup", "100000.00")),
        unfiltered: { "ACK" => "Success" }
      )

      expect(described_class.topup_amount_in_transit).to eq(100_000)
    end

    it "finds a transfer that only the unfiltered page walk returns" do
      stub_searches(
        funds_added: { "ACK" => "Success" },
        unfiltered: { "ACK" => "Success" }.merge(uncleared_transfer("txn_topup", "100000.00"))
      )

      expect(described_class.topup_amount_in_transit).to eq(100_000)
    end

    it "counts a transfer once when both searches return it, and adds different transfers" do
      stub_searches(
        funds_added: { "ACK" => "Success" }.merge(uncleared_transfer("txn_topup", "100000.00")),
        unfiltered: { "ACK" => "Success" }.merge(uncleared_transfer("txn_topup", "100000.00"))
      )
      expect(described_class.topup_amount_in_transit).to eq(100_000)

      stub_searches(
        funds_added: { "ACK" => "Success" }.merge(uncleared_transfer("txn_topup", "100000.00")),
        unfiltered: { "ACK" => "Success" }.merge(uncleared_transfer("txn_other", "100000.00"))
      )
      expect(described_class.topup_amount_in_transit).to eq(200_000)
    end

    it "raises when either search fails" do
      stub_searches(funds_added: { "ACK" => "Failure" }, unfiltered: { "ACK" => "Success" })
      expect { described_class.topup_amount_in_transit }.to raise_error(/ACK="Failure"/)

      stub_searches(funds_added: { "ACK" => "Success" }, unfiltered: { "ACK" => "Failure" })
      expect { described_class.topup_amount_in_transit }.to raise_error(/ACK="Failure"/)
    end

    it "sums uncleared bank-account transfers of any amount" do
      allow(HTTParty).to receive(:post).and_return(
        paypal_nvp(
          "ACK" => "Success",
          "L_TRANSACTIONID0" => "txn_small",
          "L_TYPE0" => "Transfer",
          "L_NAME0" => "Bank Account",
          "L_STATUS0" => "Uncleared",
          "L_AMT0" => "25000.00",
          "L_TRANSACTIONID1" => "txn_large",
          "L_TYPE1" => "Transfer",
          "L_NAME1" => "Bank Account",
          "L_STATUS1" => "Uncleared",
          "L_AMT1" => "100000.00",
          "L_TRANSACTIONID2" => "txn_cleared",
          "L_TYPE2" => "Transfer",
          "L_NAME2" => "Bank Account",
          "L_STATUS2" => "Completed",
          "L_AMT2" => "100000.00",
          "L_TRANSACTIONID3" => "txn_other",
          "L_TYPE3" => "Payment",
          "L_NAME3" => "Someone",
          "L_STATUS3" => "Uncleared",
          "L_AMT3" => "50.00"
        )
      )

      expect(described_class.topup_amount_in_transit).to eq(125_000)
    end

    it "keeps fractional transfer dollars" do
      allow(HTTParty).to receive(:post).and_return(
        paypal_nvp(
          "ACK" => "Success",
          "L_TRANSACTIONID0" => "txn_cents",
          "L_TYPE0" => "Transfer",
          "L_NAME0" => "Bank Account",
          "L_STATUS0" => "Uncleared",
          "L_AMT0" => "25000.50"
        )
      )

      expect(described_class.topup_amount_in_transit).to eq(BigDecimal("25000.50"))
    end

    it "raises when the first TransactionSearch request fails" do
      allow(HTTParty).to receive(:post).and_return(paypal_nvp("ACK" => "Failure"))

      expect { described_class.topup_amount_in_transit }.to raise_error(/ACK="Failure"/)
    end

    it "pages older windows when TransactionSearch is truncated" do
      first = paypal_nvp(
        "ACK" => "SuccessWithWarning",
        "L_ERRORCODE0" => "11002",
        "L_TRANSACTIONID0" => "txn_recent",
        "L_TIMESTAMP0" => "2026-09-11T12:00:00Z",
        "L_TYPE0" => "Transfer",
        "L_NAME0" => "Bank Account",
        "L_STATUS0" => "Uncleared",
        "L_AMT0" => "25000.00"
      )
      second = paypal_nvp(
        "ACK" => "Success",
        "L_TRANSACTIONID0" => "txn_older",
        "L_TIMESTAMP0" => "2026-09-01T12:00:00Z",
        "L_TYPE0" => "Transfer",
        "L_NAME0" => "Bank Account",
        "L_STATUS0" => "Uncleared",
        "L_AMT0" => "100000.00"
      )
      expect(HTTParty).to receive(:post).ordered.and_return(paypal_nvp("ACK" => "Success"))
      expect(HTTParty).to receive(:post).ordered do |_url, opts|
        expect(opts[:body]["ENDDATE"]).to be_nil
        first
      end
      expect(HTTParty).to receive(:post).ordered do |_url, opts|
        expect(opts[:body]["ENDDATE"]).to eq("2026-09-11T12:00:00Z")
        second
      end

      expect(described_class.topup_amount_in_transit).to eq(125_000)
    end

    it "raises when truncation cannot be paged" do
      allow(HTTParty).to receive(:post).and_return(
        paypal_nvp("ACK" => "SuccessWithWarning", "L_ERRORCODE0" => "11002")
      )

      expect { described_class.topup_amount_in_transit }.to raise_error(/truncated \(11002\)/)
    end

    it "raises when a continuation request fails after a truncated page" do
      first = paypal_nvp(
        "ACK" => "SuccessWithWarning",
        "L_ERRORCODE0" => "11002",
        "L_TRANSACTIONID0" => "txn_recent",
        "L_TIMESTAMP0" => "2026-09-11T12:00:00Z",
        "L_TYPE0" => "Transfer",
        "L_NAME0" => "Bank Account",
        "L_STATUS0" => "Uncleared",
        "L_AMT0" => "25000.00"
      )
      expect(HTTParty).to receive(:post).ordered.and_return(paypal_nvp("ACK" => "Success"))
      expect(HTTParty).to receive(:post).ordered.and_return(first)
      expect(HTTParty).to receive(:post).ordered.and_return(paypal_nvp("ACK" => "Failure"))

      expect { described_class.topup_amount_in_transit }.to raise_error(/ACK="Failure"/)
    end

    it "keeps uncleared transfers that share the truncated page's oldest timestamp" do
      first = paypal_nvp(
        "ACK" => "SuccessWithWarning",
        "L_ERRORCODE0" => "11002",
        "L_TRANSACTIONID0" => "txn_recent",
        "L_TIMESTAMP0" => "2026-09-11T12:00:00Z",
        "L_TYPE0" => "Transfer",
        "L_NAME0" => "Bank Account",
        "L_STATUS0" => "Uncleared",
        "L_AMT0" => "25000.00"
      )
      second = paypal_nvp(
        "ACK" => "Success",
        "L_TRANSACTIONID0" => "txn_recent",
        "L_TIMESTAMP0" => "2026-09-11T12:00:00Z",
        "L_TYPE0" => "Transfer",
        "L_NAME0" => "Bank Account",
        "L_STATUS0" => "Uncleared",
        "L_AMT0" => "25000.00",
        "L_TRANSACTIONID1" => "txn_same_second",
        "L_TIMESTAMP1" => "2026-09-11T12:00:00Z",
        "L_TYPE1" => "Transfer",
        "L_NAME1" => "Bank Account",
        "L_STATUS1" => "Uncleared",
        "L_AMT1" => "100000.00"
      )
      expect(HTTParty).to receive(:post).ordered.and_return(paypal_nvp("ACK" => "Success"))
      expect(HTTParty).to receive(:post).ordered do |_url, opts|
        expect(opts[:body]["ENDDATE"]).to be_nil
        first
      end
      expect(HTTParty).to receive(:post).ordered do |_url, opts|
        expect(opts[:body]["ENDDATE"]).to eq("2026-09-11T12:00:00Z")
        second
      end

      expect(described_class.topup_amount_in_transit).to eq(125_000)
    end

    it "raises when the page limit is exhausted while still truncated" do
      stub_const("#{described_class}::TOPUP_SEARCH_PAGE_LIMIT", 3)
      allow(HTTParty).to receive(:post) do |_url, opts|
        n = @page_n.to_i
        @page_n = n + 1
        paypal_nvp(
          "ACK" => "SuccessWithWarning",
          "L_ERRORCODE0" => "11002",
          "L_TRANSACTIONID0" => "txn_#{n}",
          "L_TIMESTAMP0" => (Time.iso8601("2026-09-11T12:00:00Z") - n.seconds).iso8601,
          "L_TYPE0" => "Transfer",
          "L_NAME0" => "Bank Account",
          "L_STATUS0" => "Uncleared",
          "L_AMT0" => "1.00"
        )
      end

      expect { described_class.topup_amount_in_transit }.to raise_error(/pagination budget exhausted/)
    end
  end
end
