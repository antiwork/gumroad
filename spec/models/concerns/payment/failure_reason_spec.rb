# frozen_string_literal: true

require "spec_helper"

describe Payment::FailureReason do
  let(:payment) { create(:payment) }

  # The payout walk looks the seller-facing wording up by rejection code while deciding whether to
  # explain the block, so a code treated as terminal without wording would raise inside the weekly
  # payout run. These hold that invariant, and the narrower one that matters more: refusing to
  # retry is a strictly stronger claim than explaining, so it must apply to strictly fewer codes.
  describe "TERMINAL_PAYPAL_FAILURE_REASONS" do
    it "explains both account-level rejections but only blocks retries on the unrepairable one" do
      expect(described_class::EXPLAINED_PAYPAL_FAILURE_REASONS).to match_array(["PAYPAL 3148", "PAYPAL 14159", "PAYPAL 3015"])

      # 14159 — "your PayPal account cannot receive US dollars" — is explained but still retried,
      # because PayPal lets a recipient add receive currencies on the same account. The block is
      # keyed on the payout address, which does not change when they do that, so blocking would
      # freeze the balance of a seller who had already fixed it. See
      # RETRY_BLOCKING_PAYPAL_FAILURE_REASONS for what it would take to promote it.
      expect(described_class::RETRY_BLOCKING_PAYPAL_FAILURE_REASONS).to match_array(["PAYPAL 3148"])
      expect(described_class::RETRY_BLOCKING_PAYPAL_FAILURE_REASONS).not_to include("PAYPAL 14159")
    end

    it "never blocks retries on a rejection it cannot explain to the seller" do
      expect(described_class::RETRY_BLOCKING_PAYPAL_FAILURE_REASONS - described_class::EXPLAINED_PAYPAL_FAILURE_SELLER_REASONS.keys)
        .to be_empty
      expect(described_class::EXPLAINED_PAYPAL_FAILURE_REASONS)
        .to match_array(described_class::EXPLAINED_PAYPAL_FAILURE_SELLER_REASONS.keys)
    end

    # The in-place fix and the block are opposites: we only stop retrying because nothing the seller
    # does inside the account changes the answer. An overlap would send a seller to fix something
    # while an address-keyed block guaranteed we never noticed.
    it "never blocks retries on a rejection the seller can repair in place" do
      expect(described_class::REPAIRABLE_IN_PLACE_PAYPAL_FAILURE_REASONS).to match_array(["PAYPAL 14159"])
      expect(described_class::REPAIRABLE_IN_PLACE_PAYPAL_FAILURE_REASONS & described_class::RETRY_BLOCKING_PAYPAL_FAILURE_REASONS)
        .to be_empty
      expect(described_class::REPAIRABLE_IN_PLACE_PAYPAL_FAILURE_REASONS - described_class::EXPLAINED_PAYPAL_FAILURE_REASONS)
        .to be_empty
    end

    # Recognising an already-written note by its wording is how the pipeline knows whether the
    # seller can still see an explanation, so a reword has to keep matching the old rows.
    it "still recognises every wording ever shipped" do
      described_class::HISTORICAL_SELLER_REASONS.each_value do |reasons|
        reasons.each do |reason|
          expect(described_class.terminal_paypal_explanation_note?("Your payout could not be sent because #{reason}."))
            .to eq(true)
        end
      end
    end

    # Every code treated as terminal needs its own historical-wording entry, because the
    # per-rejection match below looks its restriction sentences up by code — a code missing from
    # the map would silently match nothing and the seller would get a duplicate note every run.
    it "records historical wording for every rejection it explains" do
      expect(described_class::HISTORICAL_SELLER_REASONS.keys)
        .to match_array(described_class::EXPLAINED_PAYPAL_FAILURE_REASONS)
    end

    it "does not recognise an unrelated payout note" do
      expect(described_class.terminal_paypal_explanation_note?("Payout on July 1st, 2026 was skipped because the account was under review."))
        .to eq(false)
      expect(described_class.terminal_paypal_explanation_note?(nil)).to eq(false)
    end
  end

  describe "INTERNAL_RECONCILIATION_REASONS" do
    it "counts a retired payout destination as a refusal about Gumroad's own books" do
      expect(described_class::INTERNAL_RECONCILIATION_REASONS)
        .to contain_exactly(described_class::DESTINATION_LEDGER_NEGATIVE, described_class::DESTINATION_ACCOUNT_RETIRED)
    end
  end

  # Deciding whether the seller still needs telling is a narrower question than "carries some
  # terminal-PayPal explanation": a note about a rejection on a PayPal address they have since
  # replaced explains a block they are no longer under.
  describe ".terminal_paypal_explanation_note_for?" do
    let(:rejection) do
      create(:payment_failed, failure_reason: "PAYPAL 14159", created_at: 3.weeks.ago,
                              txn_id: nil, processor_fee_cents: nil)
    end

    it "recognises the note written for that rejection" do
      expect(described_class.terminal_paypal_explanation_note_for?(rejection.terminal_paypal_failure_seller_note, rejection))
        .to eq(true)
    end

    it "recognises a note written under an earlier wording of the same restriction" do
      historical = described_class::HISTORICAL_SELLER_REASONS.fetch("PAYPAL 14159").first
      note = "Your payout on #{rejection.created_at.to_fs(:formatted_date_full_month)} could not be sent " \
             "because #{historical}. Add a bank account in your payout settings."

      expect(described_class.terminal_paypal_explanation_note_for?(note, rejection)).to eq(true)
    end

    it "does not accept a note about a different rejection date" do
      other = create(:payment_failed, user: rejection.user, failure_reason: "PAYPAL 14159",
                                      created_at: 10.weeks.ago, txn_id: nil, processor_fee_cents: nil)

      expect(described_class.terminal_paypal_explanation_note_for?(other.terminal_paypal_failure_seller_note, rejection))
        .to eq(false)
    end

    it "does not accept a note about the other PayPal restriction" do
      other = create(:payment_failed, user: rejection.user, failure_reason: "PAYPAL 3148",
                                      created_at: rejection.created_at, txn_id: nil, processor_fee_cents: nil)

      expect(described_class.terminal_paypal_explanation_note_for?(other.terminal_paypal_failure_seller_note, rejection))
        .to eq(false)
    end

    it "does not accept a blank note" do
      expect(described_class.terminal_paypal_explanation_note_for?(nil, rejection)).to eq(false)
    end
  end

  describe "#add_payment_failure_reason_comment" do
    context "when failure_reason is not present" do
      it "doesn't add payout note to the user" do
        expect do
          payment.mark_failed!
        end.to_not change { payment.user.comments.count }
      end
    end

    context "when failure_reason is present" do
      context "when processor is PAYPAL" do
        context "when solution is present" do
          it "adds payout note to the user" do
            expect do
              payment.mark_failed!("PAYPAL 11711")
            end.to change { payment.user.comments.count }.by(1)

            payout_note = "Payout via Paypal on #{payment.created_at} failed because per-transaction sending limit exceeded. "
            payout_note += "Solution: Contact PayPal to get receiving limit on the account increased. "
            payout_note += "If that's not possible, Gumroad can split their payout, please contact Gumroad Support."
            expect(payment.user.comments.last.content).to eq payout_note
          end
        end

        context "when solution is not present" do
          it "doesn't add payout note to the user" do
            expect do
              payment.mark_failed!("PAYPAL unknown_failure_reason")
            end.to_not change { payment.user.comments.count }
          end
        end

        context "when the rejection is terminal" do
          before do
            # Gumroad supports bank payouts here, so the note may suggest one. Most sellers who hit
            # these rejections are in PayPal-only countries, covered separately below.
            create(:user_compliance_info, user: payment.user, country: "United States")
            # The retry-blocking rejection also takes the PayPal address off the account, and the
            # note says so — this is the state the seller reads it in. The payout carries the address
            # it was attempted against, as a real payout run always sets it.
            payment.user.update!(payment_address: "refused@example.com")
            payment.update!(payment_address: "refused@example.com")
          end

          describe "#terminal_paypal_failure_seller_solution" do
            # The cohort is defined by can_setup_bank_payouts?, not by the country name, so assert
            # the country actually produces it rather than trusting the list not to move.
            def switch_to_paypal_only_country
              payment.user.alive_user_compliance_info.mark_deleted!
              create(:user_compliance_info, user: payment.user, country: "Ukraine")
              expect(payment.user.reload.can_setup_bank_payouts?).to be(false)
            end

            let(:no_payout_rail_solution) do
              "PayPal will not send payments to accounts registered in that country, and bank transfer is not " \
              "available in yours. If you have a PayPal account registered in a country PayPal does pay to, you " \
              "can add it in your payout settings. If you do not, we have no way to pay you right now."
            end

            it "tells a seller with no available payout rail that we may have no way to pay them" do
              switch_to_paypal_only_country

              payment.mark_failed!("PAYPAL 3148")

              solution = payment.reload.terminal_paypal_failure_seller_solution
              expect(solution).to eq(
                "#{no_payout_rail_solution} #{Payment::FailureReason::TERMINAL_PAYPAL_FAILURE_SELLER_NEXT_STEP}"
              )
              expect(solution).to_not include("is not forfeited")
            end

            it "keeps the existing bank account path for country-level PayPal rejections where bank payouts are available" do
              expect(payment.user.can_setup_bank_payouts?).to be(true)

              payment.mark_failed!("PAYPAL 3148")

              expect(payment.reload.terminal_paypal_failure_seller_solution).to eq(
                "We've removed that PayPal account from your payout settings, since we can't pay to it. Add a bank account " \
                "there instead, or a PayPal account registered in a country that can receive PayPal payments. " \
                "Your balance is safe in the meantime and will be paid out on the next payout date after a working payout method is on file."
              )
            end

            it "keeps the in-place PayPal-only path for currency rejections where bank payouts are unavailable" do
              switch_to_paypal_only_country

              payment.mark_failed!("PAYPAL 14159")

              expect(payment.reload.terminal_paypal_failure_seller_solution).to eq(
                "Sign in to PayPal and add US dollars to the currencies your account can receive. PayPal is the only payout " \
                "method we can offer in your country, so the alternative is to use a different PayPal account that can " \
                "receive US dollars, which you can change in your payout settings. " \
                "Your balance is safe in the meantime and will be paid out on the next payout date after a working payout method is on file."
              )
            end

            # gumroad-private#1661: the Russia cohort. The old copy sent them after a PayPal
            # account registered in a receivable country, which is both the wrong diagnosis and,
            # for much of that cohort, unfollowable.
            it "tells a locked-account seller with no bank rail that we may have no way to pay them" do
              switch_to_paypal_only_country

              payment.mark_failed!("PAYPAL 3015")

              solution = payment.reload.terminal_paypal_failure_seller_solution
              expect(solution).to eq(
                "Sign in to PayPal to see whether there are restrictions on your account, or contact PayPal to have them " \
                "lifted. PayPal is the only payout method we can offer in your country, so if PayPal cannot restore your " \
                "account and you do not have another one, we have no way to pay you right now. We hope to have a way to pay " \
                "out your balance in the future. " \
                "Your balance is safe in the meantime and will be paid out on the next payout date after a working payout method is on file."
              )
              expect(solution).to_not include("registered in a country that can receive PayPal payments")
            end

            it "offers the bank rail to a locked-account seller who has one" do
              expect(payment.user.can_setup_bank_payouts?).to be(true)

              payment.mark_failed!("PAYPAL 3015")

              expect(payment.reload.terminal_paypal_failure_seller_solution).to eq(
                "Sign in to PayPal to see whether there are restrictions on your account, or contact PayPal to have them " \
                "lifted. You can also add a bank account in your payout settings, or use a different PayPal account. " \
                "Your balance is safe in the meantime and will be paid out on the next payout date after a working payout method is on file."
              )
            end

            it "writes the locked-account explanation as a seller-visible note instead of a support-only one" do
              expect do
                payment.mark_failed!("PAYPAL 3015")
              end.to change { payment.user.comments.count }.by(1)

              note = payment.user.comments.last
              expect(note.content).to include("your PayPal account is locked or inactive")
              expect(note.content).to_not include("Solution: Log in to your PayPal account")
            end

            it "does not stop retrying a locked account, since only PayPal can unlock it" do
              payment.mark_failed!("PAYPAL 3015")

              expect(payment.reload.terminal_paypal_failure?).to be(false)
              expect(payment.locked_account_paypal_failure?).to be(true)
              expect(payment.explained_paypal_failure?).to be(true)
            end

            # The no-rail wording replaces the fix, not the pause disclosure: a hold is a separate
            # fact and stays true whether or not the seller has a rail to switch to.
            it "still names a hold for a seller with no available payout rail" do
              switch_to_paypal_only_country
              payment.user.update!(payouts_paused_internally: true)

              payment.mark_failed!("PAYPAL 3148")

              solution = payment.reload.terminal_paypal_failure_seller_solution
              expect(solution).to start_with(no_payout_rail_solution)
              expect(solution).to include("Payouts on your account are also on hold")
              expect(solution).to_not include("Add a bank account")
            end
          end

          it "tells the seller PayPal will not send the payout and what to change" do
            expect do
              payment.mark_failed!("PAYPAL 3148")
            end.to change { payment.user.comments.count }.by(2)

            note = payment.user.comments.last
            expect(note.content).to eq(
              "Your payout on #{payment.created_at.to_fs(:formatted_date_full_month)} could not be sent because " \
              "PayPal will not send payouts to your PayPal account, because payments cannot be received in the country on that account's address. " \
              "We've removed that PayPal account from your payout settings, since we can't pay to it. Add a bank account there instead, " \
              "or a PayPal account registered in a country that can receive PayPal payments. " \
              "Your balance is safe in the meantime and will be paid out on the next payout date after a working payout method is on file."
            )
            expect(PayoutNoteVisibility.seller_visible?(note)).to eq(true)
          end

          it "tells a seller whose account is also on hold to contact support instead of promising a date" do
            payment.user.update!(payouts_paused_internally: true)

            payment.mark_failed!("PAYPAL 3148")

            note = payment.user.comments.last
            expect(note.content).to include("Payouts on your account are also on hold")
            # A payout note is not repliable; only the email version says "reply to this email".
            expect(note.content).to include("contact support")
            expect(note.content).to_not include("reply to this message")
            expect(note.content).to_not include("next payout date")
            expect(note.content).to_not include("placed a hold")
            expect(PayoutNoteVisibility.seller_visible?(note)).to eq(true)
          end

          # The payout gate checks the broader payouts_paused?, so this seller is skipped as well —
          # the promise only comes true once they flip their own switch back, so the note says so.
          it "names their own pause for a seller who paused their own payouts" do
            payment.user.update!(payouts_paused_by_user: true)

            payment.mark_failed!("PAYPAL 3148")

            note = payment.user.comments.last
            expect(note.content).to include("paused in your settings")
            expect(note.content).to include("resume payouts there")
            expect(note.content).to include("next payout date")
            expect(note.content).to_not include("contact support")
          end

          # Both flags are independent, so the combined state is real: naming only the hold would
          # imply support can release the balance while the seller's own pause still blocks it.
          # Reviewer finding on #6526.
          it "names both pauses for a seller who is held and paused their own payouts" do
            payment.user.update!(payouts_paused_internally: true, payouts_paused_by_user: true)

            payment.mark_failed!("PAYPAL 3148")

            note = payment.user.comments.last
            expect(note.content).to include("also on hold, and paused in your settings")
            expect(note.content).to include("resume payouts in your settings")
            expect(note.content).to include("contact support")
            expect(note.content).to_not include("on the next payout date")
            expect(PayoutNoteVisibility.seller_visible?(note)).to eq(true)
          end

          it "names the currency restriction when PayPal cannot send US dollars to the account" do
            payment.mark_failed!("PAYPAL 14159")

            expect(payment.user.comments.last.content).to include(
              "your PayPal account cannot receive US dollars"
            )
          end

          it "does not tell a seller in a PayPal-only country to add a bank account" do
            payment.user.alive_user_compliance_info.mark_deleted!
            create(:user_compliance_info, user: payment.user, country: "Ukraine")

            payment.mark_failed!("PAYPAL 3148")

            note = payment.user.comments.last
            expect(note.content).to include("we have no way to pay you right now")
            expect(note.content).to_not include("Add a bank account")
            expect(PayoutNoteVisibility.seller_visible?(note)).to eq(true)
          end

          # The explanation must be the newest note the seller can read; the internal record of the
          # removal is written first and hidden, so it cannot take the banner (gumroad-private#1478).
          it "leaves the explanation as the newest note the seller can see" do
            payment.mark_failed!("PAYPAL 3148")

            expect(payment.user.reload.latest_seller_visible_payout_note.content)
              .to include("could not be sent because")
            expect(payment.user.comments.with_type_payout_note.map(&:content))
              .to include(a_string_including("removed because PayPal permanently refused"))
          end
        end
      end

      context "when processor is Stripe" do
        before do
          payment.update!(processor: PayoutProcessorType::STRIPE)
        end

        context "when solution is present" do
          it "adds payout note to the user" do
            expect do
              payment.mark_failed!("account_closed")
            end.to change { payment.user.comments.count }.by(1)

            payout_note = "Payout via Stripe on #{payment.created_at} failed because the bank account has been closed. "
            payout_note += "Solution: Use another bank account."
            expect(payment.user.comments.last.content).to eq payout_note
          end
        end

        context "when failure reason is bank_account_not_found_at_stripe" do
          it "adds a payout note explaining the bank account needs to be re-added" do
            expect do
              payment.mark_failed!(Payment::FailureReason::BANK_ACCOUNT_NOT_FOUND_AT_STRIPE)
            end.to change { payment.user.comments.count }.by(1)

            payout_note = "Payout via Stripe on #{payment.created_at} failed because the bank account on file at Stripe was replaced, so payouts can no longer be sent to the saved reference. "
            payout_note += "Solution: Re-add the bank account in payout settings to refresh the saved reference."
            expect(payment.user.comments.last.content).to eq payout_note
          end
        end

        context "when failure reason is destination_account_retired" do
          it "adds a payout note that sends the seller to Support without asking them to change payout details" do
            expect do
              payment.mark_failed!(Payment::FailureReason::DESTINATION_ACCOUNT_RETIRED)
            end.to change { payment.user.comments.count }.by(1)

            payout_note = "Payout via Stripe on #{payment.created_at} failed because the selected payout account has been retired. "
            payout_note += "Solution: Contact Gumroad Support to investigate reconciliation before retrying."
            expect(payment.user.comments.last.content).to eq payout_note
          end
        end

        context "when failure reason is destination_currency_mismatch" do
          it "adds a payout note explaining the bank account currency mismatch" do
            expect do
              payment.mark_failed!(Payment::FailureReason::DESTINATION_CURRENCY_MISMATCH)
            end.to change { payment.user.comments.count }.by(1)

            payout_note = "Payout via Stripe on #{payment.created_at} failed because the selected payout bank account cannot receive the payout currency. "
            payout_note += "Solution: Confirm an active bank account that accepts this currency is set up in payout settings. If the issue persists, contact Gumroad Support."
            expect(payment.user.comments.last.content).to eq payout_note
          end
        end

        context "when failure reason is above_stripe_payout_maximum" do
          it "adds a seller-visible payout note that keeps the details alone and names the processor maximum" do
            expect do
              payment.mark_failed!(Payment::FailureReason::ABOVE_STRIPE_PAYOUT_MAXIMUM)
            end.to change { payment.user.comments.count }.by(1)

            note = payment.user.comments.last
            expect(note.content).to eq(
              "Payout via Stripe on #{payment.created_at} failed because the payout amount was above the maximum the payout processor can send in a single payout in your bank account's currency. " \
              "Solution: No action needed in your payout settings — your balance is safe and stays in your account; Gumroad is looking into how to pay out balances above this limit."
            )
            expect(PayoutNoteVisibility.seller_visible?(note)).to eq(true)
          end
        end

        context "when solution is not present" do
          it "doesn't add payout note to the user" do
            expect do
              payment.mark_failed!("unknown_failure_reason")
            end.to_not change { payment.user.comments.count }
          end
        end
      end
    end
  end
end
