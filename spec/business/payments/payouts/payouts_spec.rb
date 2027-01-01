# frozen_string_literal: true

require "spec_helper"

describe Payouts do
  # A wording the broad "can this seller see an explanation of a terminal PayPal block" check
  # recognises. It matches any note containing one of the seller-facing rejection reasons, current or
  # historical, so this is one example of that shape rather than the only string that works.
  #
  # Deliberately NOT the explanation of any particular rejection: the date is not one a real note
  # carries, which is what the narrower "is this the explanation of THIS rejection" check keys on.
  # Use seller_blocked_by_paypal_reading_the_explanation when the seller has to be reading the
  # genuine explanation of the rejection blocking them.
  def terminal_paypal_explanation_note_content
    "Your payout on July 1st, 2026 could not be sent because " \
      "#{Payment::FailureReason::TERMINAL_PAYPAL_FAILURE_SELLER_REASONS.fetch("PAYPAL 3148")}. " \
      "Add a bank account in your payout settings."
  end

  # A seller under a live terminal PayPal rejection — no bank account, no Stripe Connect route, and
  # a failed payout to the address on file — who is currently reading the explanation of it.
  #
  # The note is generated from the rejection itself rather than hand-written, because the payout walk
  # decides whether the seller still needs telling by asking whether the note on their page explains
  # that specific rejection (its payout date plus its restriction). A hand-typed date would make this
  # seller look unexplained and every example built on it would silently exercise the restore path.
  def seller_blocked_by_paypal_reading_the_explanation
    seller = create(:compliant_user, payment_address: "stuck@example.com")
    create(:user_compliance_info, user: seller)
    create(:balance, user: seller, amount_cents: 100_00, date: Date.today - 3)
    rejection = create(:payment_failed, user: seller, payment_address: "stuck@example.com",
                                        failure_reason: "PAYPAL 3148", txn_id: nil, processor_fee_cents: nil)
    seller.add_payout_note(content: rejection.terminal_paypal_failure_seller_note, seller_visible: true)
    seller
  end

  describe "is_user_payable" do
    let(:payout_date) { Date.today - 1 }

    it "returns false for creators with paused payouts" do
      creator = create(:user, payment_address: "payme@example.com", payouts_paused_internally: true)
      create(:balance, user: creator, amount_cents: 100_001, date: 3.days.ago)

      expect(described_class.is_user_payable(creator, payout_date)).to be(false)
    end

    describe "risk state" do
      def expect_processors_not_called
        PayoutProcessorType.all.each do |payout_processor_type|
          expect(PayoutProcessorType.get(payout_processor_type)).not_to receive(:is_user_payable)
        end
      end

      it "returns false for creators suspended for TOS violation" do
        expect_processors_not_called
        creator = create(:user, payment_address: "payme@example.com", user_risk_state: "suspended_for_tos_violation")
        create(:balance, user: creator, amount_cents: 100_001, date: Date.today - 3)

        expect(described_class.is_user_payable(creator, payout_date)).to be(false)
      end

      it "returns false for creators suspended for fraud" do
        expect_processors_not_called
        creator = create(:user, payment_address: "payme@example.com", user_risk_state: "suspended_for_fraud")
        create(:balance, user: creator, amount_cents: 100_001, date: Date.today - 3)

        expect(described_class.is_user_payable(creator, payout_date)).to be(false)
      end

      it "returns true for creators that are compliant" do
        creator = create(:singaporean_user_with_compliance_info, payment_address: "payme@example.com", user_risk_state: "compliant")
        create(:balance, user: creator, amount_cents: 100_001, date: Date.today - 3)

        expect(described_class.is_user_payable(creator, payout_date)).to be(true)
      end

      it "returns true for compliant creators who have a PayPal account connected", :vcr do
        creator = create(:singaporean_user_with_compliance_info, payment_address: "", user_risk_state: "compliant")
        create(:merchant_account_paypal, user: creator, charge_processor_merchant_id: "B66YJBBNCRW6L")
        create(:balance, user: creator, amount_cents: 100_001, date: Date.today - 3)

        expect(described_class.is_user_payable(creator, payout_date)).to be(true)
      end

      it "returns false for accounts not reviewed" do
        expect_processors_not_called
        creator = create(:user, payment_address: "payme@example.com", user_risk_state: "not_reviewed")
        create(:balance, user: creator, amount_cents: 100_001, date: Date.today - 3)

        expect(described_class.is_user_payable(creator, payout_date)).to be(false)
      end

      it "returns false for accounts on probation" do
        expect_processors_not_called
        creator = create(:user, payment_address: "payme@example.com", user_risk_state: "on_probation")
        create(:balance, user: creator, amount_cents: 100_001, date: Date.today - 3)

        expect(described_class.is_user_payable(creator, payout_date)).to be(false)
      end

      it "returns false for accounts flagged for terms violation" do
        expect_processors_not_called
        creator = create(:user, payment_address: "payme@example.com", user_risk_state: "flagged_for_tos_violation")
        create(:balance, user: creator, amount_cents: 100_001, date: Date.today - 3)

        expect(described_class.is_user_payable(creator, payout_date)).to be(false)
      end

      it "returns false for accounts flagged for fraud" do
        expect_processors_not_called
        creator = create(:user, payment_address: "payme@example.com", user_risk_state: "flagged_for_fraud")
        create(:balance, user: creator, amount_cents: 100_001, date: Date.today - 3)

        expect(described_class.is_user_payable(creator, payout_date)).to be(false)
      end

      describe "non-compliant user from admin" do
        let(:payout_date) { Date.today }
        let(:user) { create(:tos_user, payment_address: "bob1@example.com") }

        before do
          create(:balance, user: user, amount_cents: 100_01, date: payout_date - 3)
          create(:user_compliance_info, user:)
        end

        it "returns true" do
          expect(described_class.is_user_payable(user, payout_date, from_admin: true)).to eq(true)
        end
      end
    end

    describe "unpaid balance" do
      let(:payout_date) { Date.today }
      let(:u1) { create(:singaporean_user_with_compliance_info, user_risk_state: "compliant", payment_address: "bob1@example.com") }
      let(:u1b1) { create(:balance, user: u1, amount_cents: 49_99, date: payout_date - 3) }
      let(:u1b2) { create(:balance, user: u1, amount_cents: 50_01, date: payout_date - 2) }

      describe "enough money in balance to meet minimum" do
        before { u1b1 && u1b2 }

        it "considers the user payable" do
          expect(described_class.is_user_payable(u1, payout_date)).to eq(true)
        end
      end

      describe "not enough money in balance to meet minimum" do
        before { u1b1 }

        describe "no other paid balances for the same payout date" do
          it "considers the user NOT payable" do
            expect(described_class.is_user_payable(u1, payout_date)).to eq(false)
          end
        end

        describe "paid balances for the same payout date" do
          let(:u1p1) { create(:payment_completed, user: u1, payout_period_end_date: payout_date, amount_cents: 50_01) }

          before { u1b1 && u1p1 }

          it "considers the user payable" do
            expect(described_class.is_user_payable(u1, payout_date)).to eq(true)
          end
        end

        describe "returned balances for the same payout date" do
          let(:u1p1) { create(:payment_returned, user: u1, payout_period_end_date: payout_date, amount_cents: 50_01) }

          before { u1p1 }

          it "considers the user NOT payable" do
            expect(described_class.is_user_payable(u1, payout_date)).to eq(false)
          end
        end
      end
    end

    describe "below the minimum payout amount held by a processor" do
      let(:payout_date) { Date.today }
      let(:seller) { create(:singaporean_user_with_compliance_info, user_risk_state: "compliant", payment_address: "bob1@example.com") }

      before do
        create(:balance, user: seller, amount_cents: 50_00, date: payout_date - 2)
        allow(PaypalPayoutProcessor).to receive(:is_user_payable).and_return(true)
        allow(StripePayoutProcessor).to receive(:is_user_payable).and_return(true)
        allow_any_instance_of(User).to receive(:unpaid_balance_cents_up_to_date_held_by_gumroad).and_return(0)
      end

      it "considers the user NOT payable from admin without bypass_minimum_payout" do
        expect(described_class.is_user_payable(seller, payout_date, from_admin: true)).to eq(false)
      end

      it "considers the user payable from admin with bypass_minimum_payout" do
        expect(described_class.is_user_payable(seller, payout_date, from_admin: true, bypass_minimum_payout: true)).to eq(true)
      end

      it "ignores bypass_minimum_payout when the request is not from admin" do
        expect(described_class.is_user_payable(seller, payout_date, bypass_minimum_payout: true)).to eq(false)
      end

      it "does not add a skipped-below-minimum note when the payout is forced from admin" do
        expect do
          described_class.is_user_payable(seller, payout_date, from_admin: true, bypass_minimum_payout: true, add_comment: true)
        end.not_to change { seller.comments.with_type_payout_note.count }
      end

      it "still rejects a forced payout when the balance is not positive" do
        allow_any_instance_of(User).to receive(:unpaid_balance_cents_up_to_date).and_return(0)
        allow_any_instance_of(User).to receive(:paid_payments_cents_for_date).and_return(0)
        expect(described_class.is_user_payable(seller, payout_date, from_admin: true, bypass_minimum_payout: true)).to eq(false)
      end
    end

    describe "instant payouts" do
      let(:seller) { create(:compliant_user) }

      before do
        allow(StripePayoutProcessor).to receive(:is_user_payable).and_return(true)
        create(:balance, user: seller, amount_cents: 100_00, date: payout_date - 3)
      end

      it "returns true when instant payouts are supported and the user has an eligible balance" do
        allow_any_instance_of(User).to receive(:instant_payouts_supported?).and_return(true)
        expect(described_class.is_user_payable(seller, payout_date, payout_type: Payouts::PAYOUT_TYPE_INSTANT)).to be(true)
      end

      it "returns false when instant payouts are not supported" do
        allow_any_instance_of(User).to receive(:instant_payouts_supported?).and_return(false)
        expect(described_class.is_user_payable(seller, payout_date, payout_type: Payouts::PAYOUT_TYPE_INSTANT)).to be(false)
      end

      it "calls the stripe payout processor with only the instantly payable balance amount" do
        allow_any_instance_of(User).to receive(:instant_payouts_supported?).and_return(true)
        allow_any_instance_of(User).to receive(:instantly_payable_unpaid_balance_cents_up_to_date).and_return(100_00)
        allow_any_instance_of(User).to receive(:unpaid_balance_cents_up_to_date).and_return(200_00)
        expect(StripePayoutProcessor).to receive(:is_user_payable).with(seller, 100_00, add_comment: false, from_admin: false, payout_type: anything)
        described_class.is_user_payable(seller, payout_date, payout_type: Payouts::PAYOUT_TYPE_INSTANT)
      end

      it "shows the ineligible-for-instant-payouts note to a seller with nothing else to read" do
        allow_any_instance_of(User).to receive(:instant_payouts_supported?).and_return(false)

        described_class.is_user_payable(seller, payout_date, payout_type: Payouts::PAYOUT_TYPE_INSTANT, add_comment: true)

        expect(PayoutNoteVisibility.seller_visible?(seller.comments.with_type_payout_note.last)).to eq(true)
      end

      # This note repeats on every daily run, so for a seller whose PayPal account can never receive
      # the money it would bury the one note telling them why — the same burial the weekly pause
      # note is suppressed for. Instant payouts are not what stopped their money.
      it "does not let the ineligible-for-instant-payouts note bury a terminal PayPal explanation" do
        allow_any_instance_of(User).to receive(:instant_payouts_supported?).and_return(false)
        blocked_seller = seller_blocked_by_paypal_reading_the_explanation

        described_class.is_user_payable(blocked_seller, payout_date, payout_type: Payouts::PAYOUT_TYPE_INSTANT, add_comment: true)

        skipped_note = blocked_seller.comments.with_type_payout_note.last
        expect(skipped_note.content).to include("not eligible for instant payouts")
        expect(PayoutNoteVisibility.seller_visible?(skipped_note)).to eq(false)
        expect(blocked_seller.reload.latest_seller_visible_payout_note.content)
          .to include("payments cannot be received in the country on that account's address")
      end

      # Every daily run adds a row whether or not the seller sees it, and the note lookups only scan
      # back 25 notes — so repeating the hidden note would push the explanation out of that window,
      # at which point this note would go back to being written visible and re-bury the explanation
      # the suppression exists to protect.
      it "does not write a second hidden ineligible-for-instant-payouts note on the next run" do
        allow_any_instance_of(User).to receive(:instant_payouts_supported?).and_return(false)
        blocked_seller = seller_blocked_by_paypal_reading_the_explanation

        described_class.is_user_payable(blocked_seller, payout_date, payout_type: Payouts::PAYOUT_TYPE_INSTANT, add_comment: true)

        expect do
          described_class.is_user_payable(blocked_seller, payout_date, payout_type: Payouts::PAYOUT_TYPE_INSTANT, add_comment: true)
        end.to_not change { blocked_seller.comments.with_type_payout_note.count }

        expect(blocked_seller.reload.latest_seller_visible_payout_note.content)
          .to include("payments cannot be received in the country on that account's address")
      end

      # A seller who has since fixed their PayPal account still carries the old explanation as their
      # newest visible note. Hiding today's note from them would leave that stale explanation as the
      # only thing they can read, so the suppression is tied to the live block, not to the wording.
      it "shows the ineligible-for-instant-payouts note when the PayPal block is no longer live" do
        allow_any_instance_of(User).to receive(:instant_payouts_supported?).and_return(false)
        recovered_seller = create(:compliant_user)
        create(:ach_account, user: recovered_seller)
        create(:balance, user: recovered_seller, amount_cents: 100_00, date: payout_date - 3)
        recovered_seller.add_payout_note(content: terminal_paypal_explanation_note_content, seller_visible: true)

        described_class.is_user_payable(recovered_seller, payout_date, payout_type: Payouts::PAYOUT_TYPE_INSTANT, add_comment: true)

        skipped_note = recovered_seller.comments.with_type_payout_note.last
        expect(skipped_note.content).to include("not eligible for instant payouts")
        expect(PayoutNoteVisibility.seller_visible?(skipped_note)).to eq(true)
      end
    end

    describe "sellers under 18" do
      let(:payout_date) { Date.today }

      # A US seller who is 15 today, with enough balance and a working payout route, so the ONLY
      # thing that can make them unpayable is the legal-guardian requirement. Age comes from the
      # birthday because that is what the requirement reads; a fixed date would age out of the
      # 13-17 window and quietly turn every example here into an adult-seller example.
      def minor_seller(country: "United States", guardian: nil)
        seller = create(:compliant_user, payment_address: "minor@example.com")
        create(:balance, user: seller, amount_cents: 200_00, date: payout_date - 3)
        create(:user_compliance_info, user: seller, country:, birthday: 15.years.ago.to_date, guardian:)
        seller
      end

      it "does not pay out a minor with no guardian" do
        seller = minor_seller

        expect(described_class.is_user_payable(seller, payout_date)).to be(false)
      end

      it "pays out a minor whose guardian details are complete" do
        seller = create(:compliant_user, payment_address: "minor@example.com")
        create(:balance, user: seller, amount_cents: 200_00, date: payout_date - 3)
        guardian = create(:guardian, user: seller)
        create(:user_compliance_info, user: seller, birthday: 15.years.ago.to_date, guardian:)

        expect(described_class.is_user_payable(seller, payout_date)).to be(true)
      end

      # The distinction the whole gate turns on: a guardian ROW is not a satisfied requirement. An
      # incomplete guardian is exactly the state our payment partner refuses to verify, so treating
      # its presence as enough would pay out against an account that is still unverified.
      it "does not pay out a minor whose guardian is missing their tax identifier" do
        seller = create(:compliant_user, payment_address: "minor@example.com")
        create(:balance, user: seller, amount_cents: 200_00, date: payout_date - 3)
        guardian = create(:guardian, user: seller, individual_tax_id: nil)
        create(:user_compliance_info, user: seller, birthday: 15.years.ago.to_date, guardian:)

        expect(described_class.is_user_payable(seller, payout_date)).to be(false)
      end

      it "does not pay out a minor whose guardian has not accepted our payment partner's terms" do
        seller = create(:compliant_user, payment_address: "minor@example.com")
        create(:balance, user: seller, amount_cents: 200_00, date: payout_date - 3)
        guardian = create(:guardian, user: seller, stripe_tos_accepted: false, stripe_tos_accepted_at: nil, stripe_tos_ip: nil)
        create(:user_compliance_info, user: seller, birthday: 15.years.ago.to_date, guardian:)

        expect(described_class.is_user_payable(seller, payout_date)).to be(false)
      end

      it "does not pay out a minor in a country with no guardian path, even with a complete guardian" do
        seller = create(:compliant_user, payment_address: "minor@example.com")
        create(:balance, user: seller, amount_cents: 200_00, date: payout_date - 3)
        guardian = create(:guardian, user: seller)
        create(:user_compliance_info, user: seller, country: "Brazil", state: "SP", zip_code: "01000-000",
                                      birthday: 15.years.ago.to_date, guardian:)

        expect(described_class.is_user_payable(seller, payout_date)).to be(false)
      end

      it "pays out an adult seller with no guardian" do
        seller = create(:compliant_user, payment_address: "adult@example.com")
        create(:balance, user: seller, amount_cents: 200_00, date: payout_date - 3)
        create(:user_compliance_info, user: seller, birthday: 30.years.ago.to_date)

        expect(described_class.is_user_payable(seller, payout_date)).to be(true)
      end

      # Support releasing a balance by hand has already made this judgement, the same as every other
      # gate in this method.
      it "pays out a minor with no guardian when the payout comes from admin" do
        seller = minor_seller

        expect(described_class.is_user_payable(seller, payout_date, from_admin: true)).to be(true)
      end

      # There is no Gumroad-managed account for a guardian to go on, the payout settings page offers
      # these sellers no form, and Stripe verifies the account under its own agreement with them. So
      # blocking here would strand them with nothing to do — the one outcome this gate must not
      # cause, and the reason the presenter exempts the same sellers.
      it "pays out a minor with no guardian who is paid through their own connected Stripe account" do
        seller = minor_seller
        allow(seller).to receive(:has_stripe_account_connected?).and_return(true)
        allow(seller).to receive(:stripe_connect_account).and_return(
          double(is_a_brazilian_stripe_connect_account?: false)
        )

        expect(described_class.is_user_payable(seller, payout_date)).to be(true)
      end

      # The guardian gate sits ahead of the others, so folding the seller's OWN details into it
      # would blame the guardian for a missing tax id and, because the note does not repeat,
      # permanently withhold the one naming the field they are actually missing.
      it "does not blame the guardian when the seller's own details are what is incomplete" do
        seller = create(:compliant_user, payment_address: "minor@example.com")
        create(:balance, user: seller, amount_cents: 200_00, date: payout_date - 3)
        guardian = create(:guardian, user: seller)
        compliance_info = create(:user_compliance_info, user: seller, birthday: 15.years.ago.to_date, guardian:)
        compliance_info.update_columns(individual_tax_id: nil)

        described_class.is_user_payable(seller.reload, payout_date, add_comment: true)

        expect(seller.comments.with_type_payout_note.last&.content.to_s)
          .not_to include("sellers under 18 need a legal guardian")
      end

      describe "the note the seller reads" do
        it "tells a minor to add a guardian, visibly" do
          seller = minor_seller

          described_class.is_user_payable(seller, payout_date, add_comment: true)

          note = seller.comments.with_type_payout_note.last
          expect(note.content).to include("sellers under 18 need a legal guardian")
          expect(note.content).to include("Add your guardian's details in your payout settings")
          expect(PayoutNoteVisibility.seller_visible?(note)).to be(true)
        end

        it "tells a minor with no guardian path that payouts start at 18, and does not ask for a guardian" do
          seller = minor_seller(country: "Brazil")

          described_class.is_user_payable(seller, payout_date, add_comment: true)

          note = seller.comments.with_type_payout_note.last
          expect(note.content).to include("cannot verify a seller under 18 in your country")
          expect(note.content).to include("Payouts will start once you turn 18")
          expect(note.content).not_to include("Add your guardian's details")
          expect(PayoutNoteVisibility.seller_visible?(note)).to be(true)
        end

        it "writes no note when add_comment is false" do
          seller = minor_seller

          expect do
            described_class.is_user_payable(seller, payout_date, add_comment: false)
          end.not_to change { seller.comments.with_type_payout_note.count }
        end

        # Otherwise a seller on daily payouts buries their own note within a month: the Payouts
        # banner only scans back PayoutNoteVisibility::MAX_NOTES_SCANNED notes, so the one thing
        # telling them what to do scrolls out of the window and the page goes silent.
        it "does not repeat the note on the next payout run" do
          seller = minor_seller

          described_class.is_user_payable(seller, payout_date, add_comment: true)

          expect do
            described_class.is_user_payable(seller, payout_date, add_comment: true)
          end.not_to change { seller.comments.with_type_payout_note.count }
        end

        # The two wordings say different things about what the seller can do, so a stale one must not
        # suppress the other. This is why the dedupe keys on one pattern per wording rather than one
        # pattern covering both.
        it "writes the unsupported-country note over an existing add-a-guardian note" do
          seller = minor_seller

          described_class.is_user_payable(seller, payout_date, add_comment: true)
          seller.alive_user_compliance_info.update_columns(country: "Brazil", state: "SP", zip_code: "01000-000")

          described_class.is_user_payable(seller.reload, payout_date, add_comment: true)

          expect(seller.comments.with_type_payout_note.last.content).to include("cannot verify a seller under 18 in your country")
        end
      end
    end

    describe "instant payouts with an ineligible balance" do
      let(:settling_seller) { create(:compliant_user) }

      before do
        allow(settling_seller).to receive(:instant_payouts_supported?).and_return(true)
        allow(settling_seller).to receive(:instantly_payable_unpaid_balance_cents_up_to_date).and_return(0)
        allow(settling_seller).to receive(:unpaid_balance_cents_up_to_date).and_return(200_00)
      end

      it "returns false and adds an eligibility note without a settlement estimate when add_comment is true" do
        expect(described_class.is_user_payable(settling_seller, payout_date, payout_type: Payouts::PAYOUT_TYPE_INSTANT, add_comment: true)).to be(false)

        date = Time.current.to_fs(:formatted_date_full_month)
        expect(settling_seller.comments.with_type_payout_note.last.content).to eq(
          "Instant Payout on #{date} was skipped because the unpaid balance is not currently eligible for an instant payout."
        )
      end

      it "returns false without adding a note when add_comment is false" do
        expect do
          described_class.is_user_payable(settling_seller, payout_date, payout_type: Payouts::PAYOUT_TYPE_INSTANT, add_comment: false)
        end.not_to change { settling_seller.comments.with_type_payout_note.count }
      end

      it "does not treat a $60 settled leftover as still settling" do
        allow(settling_seller).to receive(:instantly_payable_unpaid_balance_cents_up_to_date).and_return(60_00)
        allow(StripePayoutProcessor).to receive(:is_user_payable).and_return(true)

        expect(described_class.is_user_payable(
          settling_seller,
          payout_date,
          processor_type: PayoutProcessorType::STRIPE,
          payout_type: Payouts::PAYOUT_TYPE_INSTANT,
          add_comment: true
        )).to be(true)
        expect(settling_seller.comments.with_type_payout_note).to be_empty
      end

      it "does not apply the standard $100 floor before a $60 instant payout" do
        allow(settling_seller).to receive(:unpaid_balance_cents_up_to_date).and_return(60_00)
        allow(settling_seller).to receive(:instantly_payable_unpaid_balance_cents_up_to_date).and_return(60_00)
        expect(StripePayoutProcessor).to receive(:is_user_payable).with(
          settling_seller,
          60_00,
          add_comment: false,
          from_admin: false,
          payout_type: Payouts::PAYOUT_TYPE_INSTANT
        ).and_return(true)

        expect(described_class.is_user_payable(
          settling_seller,
          payout_date,
          processor_type: PayoutProcessorType::STRIPE,
          payout_type: Payouts::PAYOUT_TYPE_INSTANT
        )).to be(true)
      end
    end

    describe "payout processor logic" do
      let(:u1) { create(:compliant_user) }

      before do
        create(:balance, user: u1, amount_cents: 49_99, date: payout_date - 2)
        create(:balance, user: u1, amount_cents: 50_01, date: payout_date - 1)
      end

      describe "no payout processor type specified" do
        it "asks all payout processors" do
          expect(PaypalPayoutProcessor).to receive(:is_user_payable).with(u1, 100_00, add_comment: false, from_admin: false, payout_type: anything)
          expect(StripePayoutProcessor).to receive(:is_user_payable).with(u1, 100_00, add_comment: false, from_admin: false, payout_type: anything)
          described_class.is_user_payable(u1, payout_date)
        end

        describe "all processors say no" do
          before do
            allow(PaypalPayoutProcessor).to receive(:is_user_payable).with(u1, 100_00, add_comment: false, from_admin: false, payout_type: anything).and_return(false)
            allow(StripePayoutProcessor).to receive(:is_user_payable).with(u1, 100_00, add_comment: false, from_admin: false, payout_type: anything).and_return(false)
          end

          it "considers the user NOT payable" do
            expect(described_class.is_user_payable(u1, payout_date)).to eq(false)
          end
        end

        describe "one processor says yes, rest say no" do
          before do
            allow(PaypalPayoutProcessor).to receive(:is_user_payable).with(u1, 100_00, add_comment: false, from_admin: false, payout_type: anything).and_return(false)
            allow(StripePayoutProcessor).to receive(:is_user_payable).with(u1, 100_00, add_comment: false, from_admin: false, payout_type: anything).and_return(true)
          end

          it "considers the user payable" do
            expect(described_class.is_user_payable(u1, payout_date)).to eq(true)
          end
        end

        describe "all processors say yes" do
          before do
            allow(PaypalPayoutProcessor).to receive(:is_user_payable).with(u1, 100_00, add_comment: false, from_admin: false, payout_type: anything).and_return(true)
            allow(StripePayoutProcessor).to receive(:is_user_payable).with(u1, 100_00, add_comment: false, from_admin: false, payout_type: anything).and_return(true)
          end

          it "considers the user payable" do
            expect(described_class.is_user_payable(u1, payout_date)).to eq(true)
          end
        end
      end

      describe "a payout processor type specified" do
        let(:payout_processor_type) { PayoutProcessorType::STRIPE }

        it "asks only that payout processors" do
          expect(PaypalPayoutProcessor).to_not receive(:is_user_payable).with(u1, 100_00, add_comment: anything, payout_type: anything)
          expect(StripePayoutProcessor).to receive(:is_user_payable).with(u1, 100_00, add_comment: false, from_admin: false, payout_type: anything)
          described_class.is_user_payable(u1, payout_date, processor_type: payout_processor_type)
        end

        describe "processor says no" do
          before do
            allow(StripePayoutProcessor).to receive(:is_user_payable).with(u1, 100_00, add_comment: false, from_admin: false, payout_type: anything).and_return(false)
          end

          it "considers the user NOT payable" do
            expect(described_class.is_user_payable(u1, payout_date, processor_type: payout_processor_type)).to eq(false)
          end
        end

        describe "processor says yes" do
          before do
            allow(StripePayoutProcessor).to receive(:is_user_payable).with(u1, 100_00, add_comment: false, from_admin: false, payout_type: anything).and_return(true)
          end

          it "considers the user payable" do
            expect(described_class.is_user_payable(u1, payout_date, processor_type: payout_processor_type)).to eq(true)
          end
        end
      end
    end
  end

  describe "create_payments_for_balances_up_to_date" do
    let(:payout_date) { Date.yesterday }
    let(:payout_processor_type) { PayoutProcessorType::PAYPAL }

    it "hands every holding-balance seller to a slice job" do
      create(:user, unpaid_balance_cents: 0)
      u2 = create(:user, unpaid_balance_cents: 1)
      u3 = create(:user, unpaid_balance_cents: 10)
      u4 = create(:user, unpaid_balance_cents: 1000)

      expect(PerformPayoutsForUserSliceWorker).to receive(:perform_in)
        .with(0, payout_processor_type, payout_date.to_s, [u2.id, u3.id, u4.id], nil)

      described_class.create_payments_for_balances_up_to_date(payout_date, payout_processor_type)
    end

    it "fans the cohort out to one job per bounded slice, staggered, instead of walking it inline" do
      # Regression test for gumroad-private#1021 and #1284: checking eligibility for the
      # whole ~195k-seller cohort inside one job took about two hours, which is longer than
      # a worker lives, so the job was recycled and restarted from the beginning until it
      # was buried in the dead set with the cohort unpaid. Each slice must therefore get its
      # own job, so a recycle costs one slice instead of the whole run.
      stub_const("Payouts::USER_LOOKUP_BATCH_SIZE", 2)
      users = create_list(:user, 5, unpaid_balance_cents: 100)

      enqueued_ids = []
      delays = []
      expect(PerformPayoutsForUserSliceWorker).to receive(:perform_in).exactly(3).times do |delay, processor, date_string, user_ids, bank_account_type|
        expect(processor).to eq(payout_processor_type)
        expect(date_string).to eq(payout_date.to_s)
        expect(bank_account_type).to be_nil
        delays << delay
        enqueued_ids.concat(user_ids)
      end

      described_class.create_payments_for_balances_up_to_date(payout_date, payout_processor_type)

      expect(enqueued_ids).to match_array(users.map(&:id))
      # Staggered so the whole cohort's payout jobs don't hit the processors at once.
      expect(delays).to eq([0, Payouts::SLICE_ENQUEUE_STAGGER, 2 * Payouts::SLICE_ENQUEUE_STAGGER])
    end

    it "does not evaluate eligibility itself, so the orchestrator stays short-lived" do
      create(:user, unpaid_balance_cents: 100)
      allow(PerformPayoutsForUserSliceWorker).to receive(:perform_in)

      expect(described_class).not_to receive(:create_payments_for_balances_up_to_date_for_users)

      described_class.create_payments_for_balances_up_to_date(payout_date, payout_processor_type)
    end
  end

  describe "create_payments_for_balances_up_to_date_for_user_ids" do
    let(:payout_date) { Date.yesterday }

    it "evaluates the given sellers and enqueues their payouts asynchronously" do
      users = create_list(:user, 2, unpaid_balance_cents: 100)

      expect(described_class).to receive(:create_payments_for_balances_up_to_date_for_users) do |date, processor, relation, **kwargs|
        expect(date).to eq(payout_date)
        expect(processor).to eq(PayoutProcessorType::PAYPAL)
        expect(relation).to match_array(users)
        expect(kwargs[:perform_async]).to eq(true)
        expect(kwargs[:bank_account_type]).to be_nil
      end

      described_class.create_payments_for_balances_up_to_date_for_user_ids(payout_date, PayoutProcessorType::PAYPAL, users.map(&:id))
    end

    it "limits the Friday Stripe run to sellers with an active Stripe Connect account" do
      u1 = create(:user, unpaid_balance_cents: 200) # Has balance and a Stripe account but no Stripe Connect account
      u2 = create(:user, unpaid_balance_cents: 100) # Has balance and an active Stripe Connect account
      u3 = create(:user, unpaid_balance_cents: 1000) # Has balance and an inactive Stripe Connect account
      u4 = create(:user, unpaid_balance_cents: 1000) # Has balance but no Stripe or Stripe Connect account

      create(:merchant_account, charge_processor_merchant_id: "stripe_u1", user: u1)
      create(:merchant_account_stripe_connect, charge_processor_merchant_id: "stripe_connect_u2", user: u2)
      create(:merchant_account_stripe_connect, charge_processor_merchant_id: "stripe_connect_u3", user: u3, deleted_at: Time.current)

      expect(described_class).to receive(:create_payments_for_balances_up_to_date_for_users) do |_date, _processor, relation, **_kwargs|
        expect(relation.to_a).to eq([u2])
      end

      described_class.create_payments_for_balances_up_to_date_for_user_ids(payout_date, PayoutProcessorType::STRIPE, [u1, u2, u3, u4].map(&:id))
    end

    it "does not apply the Stripe Connect filter to a bank-account-type run" do
      # Bank-account-type runs pay Gumroad-managed Stripe accounts, which have no Stripe
      # Connect merchant account — filtering on one would pay nobody.
      user = create(:user, unpaid_balance_cents: 100)

      expect(described_class).to receive(:create_payments_for_balances_up_to_date_for_users).with(payout_date, PayoutProcessorType::STRIPE, [user], perform_async: true, bank_account_type: "AchAccount")

      described_class.create_payments_for_balances_up_to_date_for_user_ids(payout_date, PayoutProcessorType::STRIPE, [user.id], bank_account_type: "AchAccount")
    end
  end

  describe "create_instant_payouts_for_balances_up_to_date" do
    let(:payout_date) { Date.yesterday }

    it "calls create_instant_payouts_for_balances_up_to_date_for_users with all users holding balance with a payout frequency of daily" do
      weekly_holder = create(:user, unpaid_balance_cents: 100, payout_frequency: User::PayoutSchedule::WEEKLY)
      create(:user, unpaid_balance_cents: 0, payout_frequency: User::PayoutSchedule::WEEKLY)
      create(:user, unpaid_balance_cents: 0, payout_frequency: User::PayoutSchedule::DAILY)
      u4 = create(:user, unpaid_balance_cents: 100, payout_frequency: User::PayoutSchedule::DAILY)

      expect(described_class).to receive(:create_instant_payouts_for_balances_up_to_date_for_users).with(payout_date, [u4], perform_async: true, add_comment: true)

      queries = []
      callback = lambda { |*, payload|
        sql = payload[:sql]
        next unless sql.start_with?("SELECT")
        queries << sql
      }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        described_class.create_instant_payouts_for_balances_up_to_date(payout_date)
      end

      grouped = queries.grep(/SUM\(amount_cents\)/)
      expect(grouped.join).to match(/`user_id` IN \(/)
      expect(grouped.join).to include(u4.id.to_s)
      expect(grouped.join).not_to include(weekly_holder.id.to_s)
    end
  end

  describe "create_instant_payouts_for_balances_up_to_date_for_users" do
    let(:payout_date) { Date.yesterday }

    context "when the seller does not support instant payouts" do
      it "does not create payments" do
        creator = create(:user_with_compliance_info)
        allow_any_instance_of(User).to receive(:instant_payouts_supported?).and_return(false)

        expect do
          described_class.create_instant_payouts_for_balances_up_to_date_for_users(payout_date, [creator])
        end.to_not change { Payment.count }
      end
    end

    context "when the seller is payable" do
      # Daily-scheduled payouts must always be enqueued as instant payouts. That is what
      # makes the daily fee identical to the manual instant payout fee: both paths go
      # through StripePayoutProcessor#prepare_payment_and_set_amount, which deducts
      # StripePayoutProcessor::INSTANT_PAYOUT_FEE_PERCENT for PAYOUT_TYPE_INSTANT payments.
      it "enqueues the payout as an instant payout so the instant payout fee applies" do
        creator = create(:user_with_compliance_info)
        allow(described_class).to receive(:is_user_payable).and_return(true)

        expect(StripePayoutProcessor).to receive(:enqueue_payments).with(
          [creator.id], payout_date.to_s, payout_type: Payouts::PAYOUT_TYPE_INSTANT
        )

        described_class.create_instant_payouts_for_balances_up_to_date_for_users(payout_date, [creator], perform_async: true)
      end
    end
  end

  describe ".create_payment" do
    let(:payout_date) { Date.today - 1 }
    let(:user) { create(:user) }
    let!(:merchant_account) { create(:merchant_account, user:) }
    # Named so the nested `.create_payments` group can opt out: its fixtures hold one currency per
    # account, and the default USD balance here would be a second group there.
    let!(:default_balance) { create(:balance, user:, merchant_account:, date: payout_date - 1, amount_cents: 10_00) }

    before do
      create(:ach_account, user:)
    end

    it "marks the payment as processing when preparation succeeds" do
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
      allow(StripePayoutProcessor).to receive(:prepare_payment_and_set_amount) do |payment, balances|
        payment.currency = Currency::USD
        payment.amount_cents = balances.sum(&:holding_amount_cents)
        []
      end

      payment, payment_errors = described_class.create_payment(payout_date.to_s, PayoutProcessorType::STRIPE, user)

      expect(payment.state).to eq("processing")
      expect(payment_errors).to eq([])
    end

    it "does not attempt to mark the payment as processing when the processor failed it during preparation" do
      # The Stripe payout processor marks the payment as failed inside prepare_payment_and_set_amount
      # when, for example, the user has no valid merchant account or a balance's holding currency does
      # not match the payout destination. Attempting to mark such a payment as processing raises
      # StateMachines::InvalidTransition (failed → processing is not a valid transition).
      error_message = "Cannot process payout: no valid merchant account found for user."
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
      allow(StripePayoutProcessor).to receive(:prepare_payment_and_set_amount) do |payment, _balances|
        payment.currency = Currency::USD
        payment.amount_cents = 0
        payment.mark_failed!
        [error_message]
      end

      expect do
        payment, payment_errors = described_class.create_payment(payout_date.to_s, PayoutProcessorType::STRIPE, user)

        expect(payment.state).to eq("failed")
        expect(payment_errors).to eq([error_message])
      end.not_to raise_error
    end

    it "skips a balance that left unpaid between selection and lock instead of raising" do
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
      balance = user.balances.sole
      expect(balance).to be_unpaid

      # Simulate the concurrent loser: it selected this row while unpaid, then the winner
      # marked it processing before the loser's with_lock ran. unpaid_balances_up_to_date
      # would normally omit processing rows, so stub the stale selection the loser still holds.
      balance.mark_processing!
      allow(user).to receive(:unpaid_balances_up_to_date).with(payout_date).and_return(Balance.where(id: balance.id))

      # Without the unpaid? guard, mark_processing! raises StateMachines::InvalidTransition.
      marked = nil
      expect do
        marked, _under_reserve = described_class.send(:mark_balances_processing, payout_date, PayoutProcessorType::STRIPE, user)
      end.not_to raise_error

      expect(marked).to eq([])
      expect(balance.reload).to be_processing
    end

    it "marks only still-unpaid balances when a concurrent winner took part of the selection" do
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
      first = user.balances.sole
      second = create(:balance, user:, merchant_account:, date: payout_date - 2, amount_cents: 5_00)
      expect(first).to be_unpaid
      expect(second).to be_unpaid

      # Stale selection holds both ids as unpaid in memory; the winner already claimed `first`.
      first.mark_processing!
      allow(user).to receive(:unpaid_balances_up_to_date).with(payout_date).and_return(
        Balance.where(id: [first.id, second.id]).order(:id)
      )

      marked = nil
      expect do
        marked, _under_reserve = described_class.send(:mark_balances_processing, payout_date, PayoutProcessorType::STRIPE, user)
      end.not_to raise_error

      expect(marked.map(&:id)).to eq([second.id])
      expect(first.reload).to be_processing
      expect(second.reload).to be_processing
    end
  end

  describe ".create_payments" do
    let(:payout_date) { Date.today - 1 }
    let(:user) { create(:user) }
    let!(:merchant_account) { create(:merchant_account, user:, currency: Currency::HUF) }

    before do
      create(:ach_account, user:)
      create(:balance, user:, merchant_account:, date: payout_date - 1, amount_cents: 10_00,
                       holding_currency: Currency::HUF, holding_amount_cents: 15_209_249)
    end

    it "leaves a foreign group's bank unknown when preparation fails before setting payout fields" do
      allow(StripePayoutProcessor).to receive(:pay_out_currencies).and_return([Currency::EUR])
      allow(StripePayoutProcessor).to receive(:prepare_payment_and_set_amount).and_raise(Stripe::APIConnectionError.new("connection refused"))
      allow(ErrorNotifier).to receive(:notify)
      create(:balance, user:, merchant_account:, date: payout_date - 2, amount_cents: 33_12,
                       holding_currency: Currency::EUR, holding_amount_cents: 4_303)

      pairs = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)

      foreign_payment = pairs.map(&:first).find { |payment| payment.balances.first.holding_currency == Currency::EUR }
      expect(foreign_payment.reload).to be_failed
      expect(foreign_payment.bank_account).to be_nil
      expect(foreign_payment.currency).to eq(Currency::EUR)
      expect(foreign_payment.stripe_connect_account_id).to eq(merchant_account.charge_processor_merchant_id)
    end

    it "creates one payment per currency group so a seller holding two currencies is paid both" do
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
      allow(StripePayoutProcessor).to receive(:prepare_payment_and_set_amount) do |payment, balances, _account, payout_currency|
        payment.currency = payout_currency
        payment.amount_cents = balances.sum(&:holding_amount_cents)
        []
      end
      eur_balance = create(:balance, user:, merchant_account:, date: payout_date - 2, amount_cents: 33_12,
                                     holding_currency: Currency::EUR, holding_amount_cents: 4_303)

      pairs = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)

      expect(pairs.size).to eq(2)
      expect(pairs.map { |payment, _errors| payment.currency }).to contain_exactly(Currency::HUF, Currency::EUR)
      expect(pairs.flat_map { |payment, _| payment.balances.map(&:id) }).to contain_exactly(
        user.balances.find_by(holding_currency: Currency::HUF).id, eur_balance.id
      )
      expect(pairs.map { |payment, _errors| payment.state }.uniq).to eq(["processing"])
    end

    it "keeps the single-payment path for a seller holding one currency" do
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
      allow(StripePayoutProcessor).to receive(:prepare_payment_and_set_amount) do |payment, balances, _account, payout_currency|
        payment.currency = payout_currency
        payment.amount_cents = balances.sum(&:holding_amount_cents)
        []
      end

      pairs = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)

      expect(pairs.size).to eq(1)
      payment, errors = pairs.first
      expect(errors).to eq([])
      expect(payment.currency).to eq(Currency::HUF)
      expect(payment.balances.count).to eq(1)
    end

    it "fails a group whose preparation raises so its claimed balances go back to unpaid" do
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
      allow(StripePayoutProcessor).to receive(:prepare_payment_and_set_amount)
        .and_raise(Stripe::APIConnectionError.new("connection refused"))
      allow(ErrorNotifier).to receive(:notify)

      pairs = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)

      expect(pairs.size).to eq(1)
      payment, errors = pairs.first
      expect(payment).to be_failed
      expect(payment.failure_reason).to eq(Payment::FailureReason::PROCESSOR_UNAVAILABLE)
      expect(errors).to eq(["connection refused"])
      expect(user.balances.reload.map(&:state).uniq).to eq(["unpaid"])
    end

    it "returns an empty array when there is nothing payable" do
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(false)

      expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)).to eq([])
    end

    it "pays nothing while one currency group carries a debt, so a positive group cannot outrun the seller's net ledger" do
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
      expect(StripePayoutProcessor).not_to receive(:prepare_payment_and_set_amount)
      create(:balance, user:, merchant_account:, date: payout_date - 2, amount_cents: -3_00,
                       holding_currency: Currency::EUR, holding_amount_cents: -2_60)

      expect do
        expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)).to eq([])
      end.not_to change(Payment, :count)
      expect(user.balances.reload.map(&:state).uniq).to eq(["unpaid"])
    end

    it "records one support-only note for a continuing hold without paying the positive group" do
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
      expect(StripePayoutProcessor).not_to receive(:prepare_payment_and_set_amount)
      debt = create(:balance, user:, merchant_account:, date: payout_date - 2, amount_cents: -3_00,
                              holding_currency: Currency::EUR, holding_amount_cents: -2_60)
      alerts = []
      expect(ActiveRecord).to receive(:after_all_transactions_commit).twice { |&block| alerts << block }
      expect(ErrorNotifier).to receive(:notify).twice

      expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)).to eq([])
      expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)).to eq([])
      expect(user.comments.with_type_payout_note.alive.sole.json_data["ledger_hold_notification_state"]).to eq("claimed")
      alerts.each(&:call)
      25.times do |week|
        expect(described_class.create_payments((payout_date + ((week + 1) * 7)).to_s, PayoutProcessorType::STRIPE, user)).to eq([])
      end
      create(:balance, user:, merchant_account:, date: payout_date - 2, amount_cents: -1_00,
                       holding_currency: Currency::GBP, holding_amount_cents: -80)
      expect(described_class.create_payments((payout_date + (26 * 7)).to_s, PayoutProcessorType::STRIPE, user)).to eq([])
      expect(alerts.size).to eq(2)
      alerts.last.call

      notes = user.comments.with_type_payout_note.alive.where("content LIKE ?", "Payout STRIPE withheld for %")
      expect(notes.count).to eq(2)
      expect(notes.map(&:content).uniq.size).to eq(2)
      expect(notes.map { |item| item.json_data["ledger_hold_notification_state"] }).to all(eq("notified"))
      expect(notes.map(&:content)).to all(include("the unpaid ledger is not payable", "Reconcile the unpaid balance ledger before retry"))
      expect(notes.map { |item| PayoutNoteVisibility.seller_visible?(item) }).to all(eq(false))
      debt.update!(amount_cents: 0, holding_amount_cents: 0)
      expect(described_class.create_payments((payout_date + (27 * 7)).to_s, PayoutProcessorType::STRIPE, user)).to eq([])
      expect(alerts.size).to eq(2)
      expect(user.comments.with_type_payout_note.alive.where("content LIKE ?", "Payout STRIPE withheld for %").count).to eq(2)
      expect(user.payments.count).to eq(0)
      expect(user.balances.reload.map(&:state).uniq).to eq(["unpaid"])
      expect(debt.reload).to be_unpaid
    end

    it "records a zero-net ledger hold even without a negative currency group" do
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
      expect(StripePayoutProcessor).not_to receive(:prepare_payment_and_set_amount)
      create(:balance, user:, merchant_account:, date: payout_date - 2, amount_cents: -10_00,
                       holding_currency: Currency::HUF, holding_amount_cents: -15_209_249)
      expect(ErrorNotifier).to receive(:notify).once.with(
        "Payout withheld for non-payable ledger",
        user_id: user.id, payout_period_end_date: payout_date.to_s, processor_type: PayoutProcessorType::STRIPE
      )
      allow(ActiveRecord).to receive(:after_all_transactions_commit) { |&block| block.call }

      expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)).to eq([])
      note = user.comments.with_type_payout_note.alive.sole
      expect(note.content).to include("the unpaid ledger is not payable")
      expect(PayoutNoteVisibility.seller_visible?(note)).to eq(false)
      expect(user.payments.count).to eq(0)
      expect(user.balances.reload.map(&:state).uniq).to eq(["unpaid"])
    end

    it "keeps a committed hold when its operator notification fails" do
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
      create(:balance, user:, merchant_account:, date: payout_date - 2, amount_cents: -3_00,
                       holding_currency: Currency::EUR, holding_amount_cents: -2_60)
      callback = nil
      allow(ActiveRecord).to receive(:after_all_transactions_commit) { |&block| callback = block }
      allow(ErrorNotifier).to receive(:notify).and_raise(StandardError, "notification unavailable")
      expect(Rails.logger).to receive(:error).with(/ledger hold notification failed.*notification unavailable/)

      expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)).to eq([])
      expect { callback.call }.not_to raise_error
      expect(user.comments.with_type_payout_note.alive.count).to eq(1)
      expect(user.comments.with_type_payout_note.alive.sole.json_data["ledger_hold_notification_state"]).to eq("failed")
      expect(ErrorNotifier).to receive(:notify).with(
        "Payout withheld for non-payable ledger",
        user_id: user.id, payout_period_end_date: (payout_date + 7).to_s, processor_type: PayoutProcessorType::STRIPE
      ).and_return(nil)
      expect(described_class.create_payments((payout_date + 7).to_s, PayoutProcessorType::STRIPE, user)).to eq([])
      expect(user.comments.with_type_payout_note.alive.sole.json_data["ledger_hold_notification_state"]).to eq("claimed")
      expect { callback.call }.not_to raise_error
      expect(user.comments.with_type_payout_note.alive.sole.json_data["ledger_hold_notification_state"]).to eq("notified")
      expect(user.payments.count).to eq(0)
      expect(user.balances.reload.map(&:state).uniq).to eq(["unpaid"])
    end

    it "records a new hold after the previous debt is resolved" do
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
      debt = create(:balance, user:, merchant_account:, date: payout_date - 2, amount_cents: -3_00,
                              holding_currency: Currency::EUR, holding_amount_cents: -2_60)
      allow(ActiveRecord).to receive(:after_all_transactions_commit) { |&block| block.call }
      expect(ErrorNotifier).to receive(:notify).twice
      expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)).to eq([])

      debt.update!(amount_cents: 0, holding_amount_cents: 0)
      create(:balance, user:, merchant_account:, date: payout_date + 1, amount_cents: -4_00,
                       holding_currency: Currency::EUR, holding_amount_cents: -3_60)
      expect(described_class.create_payments((payout_date + 7).to_s, PayoutProcessorType::STRIPE, user)).to eq([])
      expect(user.comments.with_type_payout_note.alive.count).to eq(2)
      expect(user.payments.count).to eq(0)
    end

    it "reports a new negative transaction on a reused balance after debt is cleared" do
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
      debt = create(:balance, user:, merchant_account:, date: payout_date - 2, amount_cents: -3_00,
                              holding_currency: Currency::EUR, holding_amount_cents: -2_60)
      record_transaction = lambda do |amount|
        BalanceTransaction.new(
          user:, merchant_account:, balance: debt,
          credit: create(:credit, user:, merchant_account:, balance: debt),
          issued_amount_currency: Currency::USD, issued_amount_gross_cents: amount,
          issued_amount_net_cents: amount, holding_amount_currency: Currency::EUR,
          holding_amount_gross_cents: amount, holding_amount_net_cents: amount
        ).save!
      end
      record_transaction.call(-3_00)
      allow(ActiveRecord).to receive(:after_all_transactions_commit) { |&block| block.call }
      expect(ErrorNotifier).to receive(:notify).twice
      expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)).to eq([])

      debt.update!(amount_cents: -1_00, holding_amount_cents: -1_00)
      record_transaction.call(2_00)
      expect(described_class.create_payments((payout_date + 7).to_s, PayoutProcessorType::STRIPE, user)).to eq([])
      expect(user.comments.with_type_payout_note.alive.count).to eq(1)
      debt.update!(amount_cents: 0, holding_amount_cents: 0)
      debt.update!(amount_cents: -2_00, holding_amount_cents: -2_00)
      record_transaction.call(-2_00)
      expect(described_class.create_payments((payout_date + 14).to_s, PayoutProcessorType::STRIPE, user)).to eq([])
      expect(user.comments.with_type_payout_note.alive.count).to eq(2)
      expect(user.payments.count).to eq(0)
    end

    it "keeps the negative-group note out of a later period after the debt is resolved" do
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
      debt = create(:balance, user:, merchant_account:, date: payout_date - 2, amount_cents: -3_00,
                              holding_currency: Currency::EUR, holding_amount_cents: -2_60)
      allow(ErrorNotifier).to receive(:notify)
      expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)).to eq([])
      debt.update!(amount_cents: 0, holding_amount_cents: 0)
      allow(StripePayoutProcessor).to receive(:prepare_payment_and_set_amount).and_return([])

      expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)).not_to be_empty
      expect(user.comments.with_type_payout_note.alive.count).to eq(1)
    end

    [
      ["US", 260_00, %w[processing processing]],
      ["CA", 300_00, %w[processing unpaid]],
    ].each do |country, paid_cents, states|
      it "does not mark a Gumroad-held debt paid for nothing on an account in #{country}" do
        merchant_account.update!(currency: Currency::USD, country:)
        sales = user.balances.sole
        sales.update!(amount_cents: 300_00, holding_currency: Currency::USD, holding_amount_cents: 300_00)
        debt = create(:balance, user:, date: payout_date - 2, amount_cents: -40_00)
        allow(StripePayoutProcessor).to receive(:pay_out_currencies).and_return([Currency::USD])
        allow(Stripe::Balance).to receive(:retrieve).and_return(
          Stripe::Balance.construct_from(available: [{ currency: Currency::USD, amount: 300_00 }], pending: [])
        )
        allow(Stripe::Transfer).to receive(:create).and_return(Stripe::Transfer.construct_from(id: "tr_debt"))

        payment, errors = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user).sole

        expect(errors).to eq([])
        expect(payment.reload).to be_processing
        expect(payment.amount_cents).to eq(paid_cents)
        expect([sales, debt].map { |balance| balance.reload.state }).to eq(states)
      end
    end

    context "with mixed source accounts in the group ledger" do
      before do
        allow(StripePayoutProcessor).to receive(:pay_out_currencies).and_return([Currency::EUR])
        allow(StripePayoutProcessor).to receive(:prepare_payment_and_set_amount).and_return([])
      end

      it "blocks a Stripe credit merged with larger Gumroad-held debt even when another currency is positive" do
        merchant_account.update!(currency: Currency::USD)
        user.balances.sole.update!(amount_cents: 100_00, holding_currency: Currency::USD, holding_amount_cents: 100_00)
        create(:balance, user:, date: payout_date - 2, amount_cents: -200_00)
        create(:balance, user:, merchant_account:, date: payout_date - 3, amount_cents: 300_00,
                         holding_currency: Currency::EUR, holding_amount_cents: 270_00)

        expect do
          expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)).to eq([])
        end.not_to change(Payment, :count)

        expect(StripePayoutProcessor).not_to have_received(:prepare_payment_and_set_amount)
        expect(user.balances.reload.map(&:state).uniq).to eq(["unpaid"])
      end

      [Currency::USD, Currency::HUF].each do |home_currency|
        it "nets Gumroad-held credit against Stripe debt in the #{home_currency} home group using USD ledger amounts" do
          merchant_account.update!(currency: home_currency)
          stripe_debt = user.balances.sole
          stripe_debt.update!(amount_cents: -100_00, holding_currency: home_currency,
                              holding_amount_cents: home_currency == Currency::USD ? -100_00 : -35_000_00)
          gumroad_credit = create(:balance, user:, date: payout_date - 2, amount_cents: 200_00)
          foreign_credit = create(:balance, user:, merchant_account:, date: payout_date - 3, amount_cents: 300_00,
                                            holding_currency: Currency::EUR, holding_amount_cents: 270_00)

          pairs = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)

          expect(pairs.map { |payment, _| [payment.currency, payment.balances.ids.sort] }).to contain_exactly(
            [home_currency, [stripe_debt.id, gumroad_credit.id].sort], [Currency::EUR, [foreign_credit.id]]
          )
          expect(pairs.map(&:last)).to eq([[], []])
          expect(user.balances.reload.map(&:state).uniq).to eq(["processing"])
        end
      end

      it "does not offset a group's debt with the same currency on another Stripe account" do
        other_account = create(:merchant_account, user:, currency: Currency::HUF)
        create(:balance, user:, merchant_account:, date: payout_date - 2, amount_cents: -100_00,
                         holding_currency: Currency::EUR, holding_amount_cents: -90_00)
        create(:balance, user:, merchant_account: other_account, date: payout_date - 3, amount_cents: 200_00,
                         holding_currency: Currency::EUR, holding_amount_cents: 180_00)

        expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)).to eq([])

        expect(StripePayoutProcessor).not_to have_received(:prepare_payment_and_set_amount)
        expect(user.payments.count).to eq(0)
        expect(user.balances.reload.map(&:state).uniq).to eq(["unpaid"])
      end
    end

    context "with debt sources excluded from the claim" do
      before do
        user.balances.sole.update!(amount_cents: 200_00, holding_currency: Currency::EUR, holding_amount_cents: 180_00)
        allow(StripePayoutProcessor).to receive(:pay_out_currencies).and_return([Currency::EUR, Currency::GBP])
        allow(StripePayoutProcessor).to receive(:prepare_payment_and_set_amount).and_return([])
      end

      [nil, Currency::GBP, Currency::HUF].each do |additional_currency|
        it "blocks filtered Gumroad debt with EUR#{additional_currency ? " and #{additional_currency}" : ' alone'} claimed" do
          create(:balance, user:, date: payout_date - 2, amount_cents: -50_00)
          if additional_currency
            create(:balance, user:, merchant_account:, date: payout_date - 3, amount_cents: 25_00,
                             holding_currency: additional_currency, holding_amount_cents: 25_00)
          end

          expect do
            expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)).to eq([])
          end.not_to change(Payment, :count)

          expect(StripePayoutProcessor).not_to have_received(:prepare_payment_and_set_amount)
          expect(user.balances.reload.map(&:state).uniq).to eq(["unpaid"])
        end
      end

      [0, 1].each do |remaining_cents|
        it "allows EUR when filtered Gumroad sales and refunds net to #{remaining_cents} cents" do
          eur_credit = user.balances.sole
          gumroad_credit = create(:balance, user:, date: payout_date - 2, amount_cents: 50_00)
          gumroad_refund = create(:balance, user:, date: payout_date - 3, amount_cents: -50_00 + remaining_cents)

          pairs = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)

          expect(pairs.map { |payment, _| [payment.currency, payment.balances.ids] }).to eq([[Currency::EUR, [eur_credit.id]]])
          expect(pairs.sole.last).to eq([])
          expect(eur_credit.reload).to be_processing
          expect(gumroad_credit.reload).to be_unpaid
          expect(gumroad_refund.reload).to be_unpaid
        end
      end
    end

    it "pays nothing when the seller nets to zero or less across groups" do
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
      expect(StripePayoutProcessor).not_to receive(:prepare_payment_and_set_amount)
      create(:balance, user:, merchant_account:, date: payout_date - 2, amount_cents: -10_00,
                       holding_currency: Currency::EUR, holding_amount_cents: -8_70)

      expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)).to eq([])
      expect(user.balances.reload.map(&:state).uniq).to eq(["unpaid"])
    end

    it "refuses the single-payment entry point for a seller who needs several, leaving the claim untouched" do
      allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
      expect(StripePayoutProcessor).not_to receive(:prepare_payment_and_set_amount)
      create(:balance, user:, merchant_account:, date: payout_date - 2, amount_cents: 33_12,
                       holding_currency: Currency::EUR, holding_amount_cents: 4_303)

      expect do
        described_class.create_payment(payout_date.to_s, PayoutProcessorType::STRIPE, user)
      end.to raise_error(Payouts::MultiplePayoutGroupsError).and not_change(Payment, :count)
      expect(user.balances.reload.map(&:state).uniq).to eq(["unpaid"])
    end

    it "keeps rows that cover a debt in a currency the account cannot pay out right now unpaid" do
      allow(StripePayoutProcessor).to receive(:pay_out_currencies).and_return([Currency::EUR])
      allow(StripePayoutProcessor).to receive(:prepare_payment_and_set_amount).and_return([])
      create(:balance, user:, merchant_account:, date: payout_date - 3, amount_cents: 150_00,
                       holding_currency: Currency::HUF, holding_amount_cents: 228_138_735)
      eur_credit = create(:balance, user:, merchant_account:, date: payout_date - 2, amount_cents: 33_12,
                                    holding_currency: Currency::EUR, holding_amount_cents: 4_303)
      gbp_debt = create(:balance, user:, merchant_account:, date: payout_date - 3, amount_cents: -20_00,
                                  holding_currency: Currency::GBP, holding_amount_cents: -15_00)

      payment, _ = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user).sole

      expect(payment.balances.map(&:holding_currency)).to eq([Currency::HUF, Currency::HUF])
      expect([eur_credit, gbp_debt].map { |balance| balance.reload.state }.uniq).to eq(["unpaid"])
      expect(user.balances.unpaid.sum(:amount_cents)).to eq(33_12 - 20_00)
    end

    context "with a legacy debt held in a currency the account never holds" do
      let(:seller) { create(:user) }
      let(:pln_account) { create(:merchant_account, user: seller, currency: Currency::PLN, charge_processor_merchant_id: "acct_legacy_debt_pln") }
      let!(:pln_credits) do
        [
          create(:balance, user: seller, merchant_account: pln_account, date: payout_date - 3, amount_cents: 150_00,
                           holding_currency: Currency::PLN, holding_amount_cents: 555_00),
          create(:balance, user: seller, merchant_account: pln_account, date: payout_date - 2, amount_cents: 146_62,
                           holding_currency: Currency::PLN, holding_amount_cents: 546_89),
        ]
      end
      let!(:usd_debt) do
        create(:balance, user: seller, merchant_account: pln_account, date: payout_date - 700, amount_cents: -61_22,
                         holding_currency: Currency::USD, holding_amount_cents: -61_22)
      end

      before do
        allow(StripePayoutProcessor).to receive(:pay_out_currencies).and_return([Currency::PLN])
        allow(StripePayoutProcessor).to receive(:prepare_payment_and_set_amount).and_return([])
        allow(ErrorNotifier).to receive(:notify)
        allow(ActiveRecord).to receive(:after_all_transactions_commit) { |&block| block.call }
      end

      def hold_notes
        seller.comments.with_type_payout_note.alive.where("content LIKE ?", "Payout STRIPE withheld for ledger %")
      end

      def debt_reserve_notes
        seller.comments.with_type_payout_note.alive.where("content LIKE ?", "Payout STRIPE left % unpaid to cover a %")
      end

      it "pays net of the debt by keeping the row that covers it unpaid" do
        pairs = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, seller)

        payment, errors = pairs.sole
        expect(errors).to eq([])
        expect(payment.currency).to eq(Currency::PLN)
        expect(payment.balances.ids).to eq([pln_credits.first.id])
        expect(pln_credits.first.reload).to be_processing
        expect(pln_credits.last.reload).to be_unpaid
        expect(usd_debt.reload).to be_unpaid
        expect(seller.balances.unpaid.sum(:amount_cents)).to eq(146_62 - 61_22)
        expect(ErrorNotifier).not_to have_received(:notify)
        expect(hold_notes).to be_empty
        note = debt_reserve_notes.sole
        expect(PayoutNoteVisibility.seller_visible?(note)).to eq(false)
        expect(note.content).to include("left $146.62 unpaid to cover a $61.22 debt")
      end

      it "does not repeat the reserve note while the same debt keeps reserving rows" do
        2.times do |week|
          described_class.create_payments((payout_date + (week * 7)).to_s, PayoutProcessorType::STRIPE, seller)
          seller.balances.processing.each(&:mark_unpaid!)
        end

        expect(debt_reserve_notes.count).to eq(1)
      end

      it "writes a new reserve note when the debt changes" do
        described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, seller)
        seller.balances.processing.each(&:mark_unpaid!)
        usd_debt.update!(amount_cents: -70_00, holding_amount_cents: -70_00)

        described_class.create_payments((payout_date + 7).to_s, PayoutProcessorType::STRIPE, seller)

        expect(debt_reserve_notes.map(&:content)).to contain_exactly(
          a_string_including("to cover a $61.22 debt"), a_string_including("to cover a $70.00 debt")
        )
      end

      it "pays in full when unclaimed credits already cover the debt" do
        eur_credit = create(:balance, user: seller, merchant_account: pln_account, date: payout_date - 1, amount_cents: 100_00,
                                      holding_currency: Currency::EUR, holding_amount_cents: 90_00)
        allow(StripePayoutProcessor).to receive(:pay_out_currencies).and_return([Currency::PLN, Currency::EUR])
        allow(described_class).to receive(:payable_balances_for_processor).and_wrap_original do |original, *args|
          original.call(*args).reject { |balance| balance.id == eur_credit.id }
        end

        payment, _ = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, seller).sole

        expect(payment.balances.ids).to match_array(pln_credits.map(&:id))
        expect(debt_reserve_notes).to be_empty
      end

      it "keeps a whole group unpaid when keeping single rows would release a negative group" do
        pln_credits.first.update!(amount_cents: 300_00, holding_amount_cents: 1_110_00)
        pln_credits.last.update!(amount_cents: -180_00, holding_amount_cents: -666_00)
        eur_credit = create(:balance, user: seller, merchant_account: pln_account, date: payout_date - 1, amount_cents: 400_00,
                                      holding_currency: Currency::EUR, holding_amount_cents: 360_00)
        usd_debt.update!(amount_cents: -150_00, holding_amount_cents: -150_00)
        allow(StripePayoutProcessor).to receive(:pay_out_currencies).and_return([Currency::PLN, Currency::EUR])

        payment, _ = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, seller).sole

        expect(payment.balances.ids).to match_array(pln_credits.map(&:id))
        expect([eur_credit, usd_debt].map { |balance| balance.reload.state }.uniq).to eq(["unpaid"])
        expect(seller.balances.unpaid.sum(:amount_cents)).to eq(400_00 - 150_00)
      end

      it "holds the payout when the currency probe fails, since it cannot prove the debt's currency is unpayable" do
        allow(StripePayoutProcessor).to receive(:pay_out_currencies).and_call_original
        allow(Stripe::Account).to receive(:list_external_accounts).and_raise(Stripe::APIConnectionError, "probe unavailable")
        StripePayoutProcessor.pay_out_currencies_cache.delete(pln_account.charge_processor_merchant_id)

        expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, seller)).to eq([])

        expect(seller.payments.count).to eq(0)
        expect((pln_credits + [usd_debt]).map { |balance| balance.reload.state }.uniq).to eq(["unpaid"])
        expect(hold_notes.count).to eq(1)
      ensure
        StripePayoutProcessor.pay_out_currencies_cache.delete(pln_account.charge_processor_merchant_id)
      end

      it "keeps a whole newer row unpaid when it alone covers the debt" do
        eur_credit = create(:balance, user: seller, merchant_account: pln_account, date: payout_date - 1, amount_cents: 400_00,
                                      holding_currency: Currency::EUR, holding_amount_cents: 360_00)
        usd_debt.update!(amount_cents: -300_00, holding_amount_cents: -300_00)
        allow(StripePayoutProcessor).to receive(:pay_out_currencies).and_return([Currency::PLN, Currency::EUR])

        payment, _ = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, seller).sole

        expect(payment.balances.ids).to match_array(pln_credits.map(&:id))
        expect(eur_credit.reload).to be_unpaid
        expect(usd_debt.reload).to be_unpaid
        expect(seller.balances.unpaid.sum(:amount_cents)).to eq(400_00 - 300_00)
      end

      it "keeps the set of rows that covers the debt with the least left over unpaid" do
        usd_debt.update!(amount_cents: -120_00, holding_amount_cents: -120_00)
        pln_credits.first.update!(amount_cents: 500_00, holding_amount_cents: 1_850_00, date: payout_date - 1)
        pln_credits.last.update!(amount_cents: 100_00, holding_amount_cents: 370_00)
        pln_small = create(:balance, user: seller, merchant_account: pln_account, date: payout_date - 4, amount_cents: 50_00,
                                     holding_currency: Currency::PLN, holding_amount_cents: 185_00)

        payment, _ = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, seller).sole

        expect(payment.balances.ids).to eq([pln_credits.first.id])
        expect([pln_credits.last, pln_small, usd_debt].map { |balance| balance.reload.state }.uniq).to eq(["unpaid"])
        expect(seller.balances.unpaid.sum(:amount_cents)).to eq(100_00 + 50_00 - 120_00)
      end

      it "holds the payout when the rows left to pay fall below the seller's minimum" do
        usd_debt.update!(amount_cents: -160_00, holding_amount_cents: -160_00)
        expect(seller.minimum_payout_amount_cents).to be > 0

        expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, seller)).to eq([])

        expect(seller.payments.count).to eq(0)
        expect((pln_credits + [usd_debt]).map { |balance| balance.reload.state }.uniq).to eq(["unpaid"])
        expect(hold_notes.count).to eq(1)
        expect(debt_reserve_notes).to be_empty
      end

      it "counts an unclaimed refund in the shortfall, so the rows left unpaid still cover every debt" do
        pln_refund = create(:balance, user: seller, merchant_account: pln_account, date: payout_date - 1, amount_cents: -250_00,
                                      holding_currency: Currency::PLN, holding_amount_cents: -925_00)
        eur_credit = create(:balance, user: seller, merchant_account: pln_account, date: payout_date - 1, amount_cents: 400_00,
                                      holding_currency: Currency::EUR, holding_amount_cents: 360_00)
        allow(StripePayoutProcessor).to receive(:pay_out_currencies).and_return([Currency::PLN, Currency::EUR])
        allow(described_class).to receive(:payable_balances_for_processor).and_wrap_original do |original, *args|
          original.call(*args).reject { |balance| balance.id == pln_refund.id }
        end

        payment, _ = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, seller).sole

        expect(payment.balances.ids).to match_array(pln_credits.map(&:id))
        expect([pln_refund, eur_credit, usd_debt].map { |balance| balance.reload.state }.uniq).to eq(["unpaid"])
        expect(seller.balances.unpaid.sum(:amount_cents)).to eq(400_00 - 250_00 - 61_22)
      end

      it "counts an unclaimed Gumroad-held debt in the shortfall" do
        gumroad_debt = create(:balance, user: seller, date: payout_date - 1, amount_cents: -296_62)
        eur_credit = create(:balance, user: seller, merchant_account: pln_account, date: payout_date - 1, amount_cents: 400_00,
                                      holding_currency: Currency::EUR, holding_amount_cents: 360_00)
        allow(StripePayoutProcessor).to receive(:pay_out_currencies).and_return([Currency::PLN, Currency::EUR])

        payment, _ = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, seller).sole

        expect(payment.balances.ids).to match_array(pln_credits.map(&:id))
        expect([gumroad_debt, eur_credit, usd_debt].map { |balance| balance.reload.state }.uniq).to eq(["unpaid"])
        expect(seller.balances.unpaid.sum(:amount_cents)).to eq(400_00 - 296_62 - 61_22)
      end

      it "holds the payout when no rows kept unpaid leave a payout within the ledger and above the minimum" do
        pln_credits.first.destroy!
        pln_credits.last.update!(amount_cents: -50_00, holding_amount_cents: -185_00, date: payout_date - 4)
        pln_newest = create(:balance, user: seller, merchant_account: pln_account, date: payout_date - 1, amount_cents: 100_00,
                                      holding_currency: Currency::PLN, holding_amount_cents: 370_00)
        eur_credit = create(:balance, user: seller, merchant_account: pln_account, date: payout_date - 6, amount_cents: 200_00,
                                      holding_currency: Currency::EUR, holding_amount_cents: 180_00)
        allow(StripePayoutProcessor).to receive(:pay_out_currencies).and_return([Currency::PLN, Currency::EUR])

        expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, seller)).to eq([])

        expect(seller.payments.count).to eq(0)
        expect([pln_credits.last, pln_newest, eur_credit, usd_debt].map { |balance| balance.reload.state }.uniq).to eq(["unpaid"])
        expect(hold_notes.count).to eq(1)
      end

      it "holds the payout when the debt outweighs the whole ledger even though no payable group is positive" do
        pln_refund = create(:balance, user: seller, merchant_account: pln_account, date: payout_date - 1, amount_cents: -296_62,
                                      holding_currency: Currency::PLN, holding_amount_cents: -1_101_89)

        expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, seller)).to eq([])

        expect((pln_credits + [pln_refund, usd_debt]).map { |balance| balance.reload.state }.uniq).to eq(["unpaid"])
        expect(ErrorNotifier).to have_received(:notify).once
        expect(hold_notes.count).to eq(1)
      end

      it "pays nothing when the debt outweighs the whole ledger, and does not repeat the note or alert" do
        usd_debt.update!(amount_cents: -500_00, holding_amount_cents: -500_00)

        2.times do
          expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, seller)).to eq([])
        end

        expect(seller.payments.count).to eq(0)
        expect(seller.balances.reload.map(&:state).uniq).to eq(["unpaid"])
        expect(ErrorNotifier).to have_received(:notify).once
        expect(hold_notes.count).to eq(1)
      end

      it "still holds every group on a debt in a currency the account does hold" do
        eur_credit = create(:balance, user: seller, merchant_account: pln_account, date: payout_date - 1, amount_cents: 400_00,
                                      holding_currency: Currency::EUR, holding_amount_cents: 360_00)
        pln_refund = create(:balance, user: seller, merchant_account: pln_account, date: payout_date - 1, amount_cents: -300_00,
                                      holding_currency: Currency::PLN, holding_amount_cents: -1_110_00)
        usd_debt.destroy!
        allow(StripePayoutProcessor).to receive(:pay_out_currencies).and_return([Currency::PLN, Currency::EUR])

        expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, seller)).to eq([])

        expect(seller.payments.count).to eq(0)
        expect((pln_credits + [eur_credit, pln_refund]).map { |balance| balance.reload.state }.uniq).to eq(["unpaid"])
        expect(ErrorNotifier).to have_received(:notify).once
        expect(hold_notes.count).to eq(1)
      end
    end
  end

  # Retired-account debts must remain in the claim even when they block the payout.
  describe ".create_payments with Stripe-held balances stranded on a retired account" do
    let(:payout_date) { Date.today - 1 }
    let(:user) { create(:user) }
    let!(:compliance_info) { create(:user_compliance_info, user:) }
    let!(:connected_account) { create(:merchant_account_stripe_connect, user:, created_at: 90.days.ago) }
    let!(:retired_account) do
      create(:merchant_account, user:, currency: Currency::AUD, charge_processor_merchant_id: "acct_retired_aud")
        .tap(&:delete_charge_processor_account!)
    end
    let!(:stripe_debts) do
      [
        create(:balance, user:, merchant_account: retired_account, date: payout_date - 4, amount_cents: -50_00,
                         holding_currency: Currency::AUD, holding_amount_cents: -215_00),
        create(:balance, user:, merchant_account: retired_account, date: payout_date - 3, amount_cents: -23_63,
                         holding_currency: Currency::AUD, holding_amount_cents: -100_39),
      ]
    end
    let!(:gumroad_credits) do
      [
        create(:balance, user:, date: payout_date - 2, amount_cents: 281_78),
        create(:balance, user:, date: payout_date - 1, amount_cents: 281_78),
      ]
    end

    before do
      Feature.activate_user(:merchant_migration, user)
      expect(StripeTransferInternallyToCreator).not_to receive(:transfer_funds_to_account)
      expect(Stripe::Transfer).not_to receive(:create)
      expect(Stripe::Payout).not_to receive(:create)
      expect(Stripe::Balance).not_to receive(:retrieve)
    end
    after { Feature.deactivate_user(:merchant_migration, user) }

    it "merges the Gumroad-held credit into the retired account's group, so the seller-level debt check passes it" do
      balances = user.unpaid_balances_up_to_date(payout_date).to_a
      expect(balances.all? { |balance| StripePayoutProcessor.is_balance_payable(balance) }).to eq(true)

      groups = StripePayoutProcessor.payout_groups(user, balances)

      expect(groups.map { |account, currency, group| [account, currency, group.map(&:id).sort] })
        .to eq([[retired_account, Currency::AUD, balances.map(&:id).sort]])
      expect(groups.sole.last.sum(&:amount_cents)).to be_positive
      expect(stripe_debts.sum(&:holding_amount_cents)).to be_negative
      expect(stripe_debts.sum(&:amount_cents)).to be_negative
    end

    it "keeps the debt hold visible without claiming which account holds the debt" do
      current_account = create(:merchant_account, user:, currency: Currency::AUD)
      allow(user).to receive(:stripe_account).and_return(current_account)
      allow(ErrorNotifier).to receive(:notify)

      expect(described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)).to eq([])

      note = user.comments.with_type_payout_note.alive.order(id: :desc).first
      expect(note.content).to include("the unpaid ledger is not payable")
      expect(PayoutNoteVisibility.seller_visible?(note)).to eq(false)
      expect(user.payments.count).to eq(0)
      expect(user.balances.reload.map(&:state).uniq).to eq(["unpaid"])
    end

    it "fails the payout closed before the internal transfer and returns every claimed balance to unpaid" do
      ledger_cents = user.balances.sum(:amount_cents)

      pairs = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)

      payment, errors = pairs.sole
      expect(errors.sole).to include("acct_retired_aud", "blocked before transfer", "balances remain unpaid")
      expect(payment.reload).to be_failed
      expect(payment.failure_reason).to eq(Payment::FailureReason::DESTINATION_ACCOUNT_RETIRED)
      expect(payment.stripe_connect_account_id).to eq("acct_retired_aud")
      expect(payment.stripe_internal_transfer_id).to be_nil
      expect(payment.balances.ids).to match_array((stripe_debts + gumroad_credits).map(&:id))
      expect(user.balances.reload.map(&:state).uniq).to eq(["unpaid"])
      expect(user.balances.sum(:amount_cents)).to eq(ledger_cents)
      expect(user.reload.payouts_paused?).to eq(false)
    end

    it "dispatches nothing when the payout runs through PayoutUsersService" do
      payments = PayoutUsersService.new(date_string: payout_date.to_s, processor_type: PayoutProcessorType::STRIPE, user_ids: user.id).process

      expect(payments).to eq([])
      expect(user.payments.sole).to be_failed
      expect(user.payments.sole.failure_reason).to eq(Payment::FailureReason::DESTINATION_ACCOUNT_RETIRED)
      expect(user.balances.reload.map(&:state).uniq).to eq(["unpaid"])
    end
  end

  describe ".create_payments with positive Stripe-held balances left on a retired account" do
    let(:payout_date) { Date.today - 1 }
    let(:user) { create(:user) }
    let!(:compliance_info) { create(:user_compliance_info, user:) }
    let!(:retired_account) do
      create(:merchant_account, user:, currency: Currency::AUD, charge_processor_merchant_id: "acct_retired_aud")
        .tap(&:delete_charge_processor_account!)
    end
    let!(:retired_balances) do
      [
        create(:balance, user:, merchant_account: retired_account, date: payout_date - 4, amount_cents: 100_00,
                         holding_currency: Currency::AUD, holding_amount_cents: 150_00),
        create(:balance, user:, merchant_account: retired_account, date: payout_date - 3, amount_cents: 50_00,
                         holding_currency: Currency::AUD, holding_amount_cents: 75_00),
      ]
    end
    # The bank the retired account paid out to while it was live. It is what the drain names, and
    # without it there is nothing to pay out to.
    let!(:retired_bank_account) do
      create(:ach_account, user:, stripe_connect_account_id: "acct_retired_aud", stripe_bank_account_id: "ba_retired_aud")
    end

    it "pays them out from that account without an internal transfer" do
      allow(Stripe::Balance).to receive(:retrieve).and_return(
        Stripe::Balance.construct_from(available: [{ currency: Currency::AUD, amount: 225_00 }], pending: [])
      )
      expect(StripeTransferInternallyToCreator).not_to receive(:transfer_funds_to_account)

      payment, errors = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user).sole

      expect(errors).to eq([])
      expect(payment.reload).not_to be_failed
      expect(payment.stripe_connect_account_id).to eq("acct_retired_aud")
      expect(payment.amount_cents).to eq(225_00)
      expect(payment.bank_account).to eq(retired_bank_account)
      expect(payment.balances.ids).to match_array(retired_balances.map(&:id))
    end
  end

  describe ".create_payments with a retired account holding more than one currency" do
    let(:payout_date) { Date.today - 1 }
    let(:user) { create(:user) }
    let!(:compliance_info) { create(:user_compliance_info, user:) }
    let!(:active_account) do
      create(:merchant_account, user:, currency: Currency::AUD, charge_processor_merchant_id: "acct_active_aud")
    end
    let!(:retired_account) do
      create(:merchant_account, user:, currency: Currency::AUD, charge_processor_merchant_id: "acct_retired_mixed")
        .tap(&:delete_charge_processor_account!)
    end
    let!(:retired_balances) do
      [
        create(:balance, user:, merchant_account: retired_account, date: payout_date - 4, amount_cents: 100_00,
                         holding_currency: Currency::AUD, holding_amount_cents: 150_00),
        create(:balance, user:, merchant_account: retired_account, date: payout_date - 3, amount_cents: 50_00,
                         holding_currency: Currency::USD, holding_amount_cents: 50_00),
      ]
    end
    let!(:retired_bank_account) do
      create(:ach_account, user:, stripe_connect_account_id: "acct_retired_mixed", stripe_bank_account_id: "ba_retired_mixed")
    end

    # One Stripe payout is one currency, so a retired account holding two cannot be drained in a
    # single pass. Those balances stay on the user-level destination instead, where preparation
    # refuses them: fail closed, money unmoved.
    it "refuses them and leaves the balances unpaid" do
      allow(Stripe::Balance).to receive(:retrieve).and_return(
        Stripe::Balance.construct_from(available: [{ currency: Currency::AUD, amount: 150_00 },
                                                   { currency: Currency::USD, amount: 50_00 }], pending: [])
      )
      allow(Stripe::Account).to receive(:list_external_accounts).and_return(
        [Stripe::BankAccount.construct_from(currency: Currency::AUD), Stripe::BankAccount.construct_from(currency: Currency::USD)]
      )
      expect(Stripe::Payout).not_to receive(:create)

      payments = described_class.create_payments(payout_date.to_s, PayoutProcessorType::STRIPE, user)

      expect(payments).not_to be_empty
      expect(payments.map { |payment, _| payment.reload.failure_reason }.uniq)
        .to eq([Payment::FailureReason::CURRENCY_MISMATCH])
      expect(payments.map { |payment, _| payment.state }.uniq).to eq(["failed"])
      expect(user.balances.reload.map(&:state).uniq).to eq(["unpaid"])
    end
  end

  describe ".create_payments_for_balances_up_to_date_for_bank_account_types" do
    let(:payout_date) { Date.today - 1 }
    let(:payout_processor_type) { PayoutProcessorType::STRIPE }

    let(:u0_0) do
      create(:user, unpaid_balance_cents: 0)
    end
    let(:u0_1) do
      user = create(:user, unpaid_balance_cents: 0)
      create(:ach_account, user:)
      user
    end
    let(:u0_2) do
      user = create(:user, unpaid_balance_cents: 0)
      create(:australian_bank_account, user:)
      user
    end
    before { u0_0 && u0_1 && u0_2 }

    let(:u1_0) do
      create(:user, unpaid_balance_cents: 10_00)
    end
    let(:u1_1) do
      user = create(:user, unpaid_balance_cents: 10_00)
      create(:ach_account, user:)
      user
    end
    let(:u1_2) do
      user = create(:user, unpaid_balance_cents: 10_00)
      create(:australian_bank_account, user:)
      user
    end
    before { u1_0 && u1_1 && u1_2 }

    let(:u2_0) do
      create(:user, unpaid_balance_cents: 100_00)
    end
    let(:u2_1) do
      user = create(:user, unpaid_balance_cents: 100_00)
      create(:ach_account, user:)
      user
    end
    let(:u2_2) do
      user = create(:user, unpaid_balance_cents: 100_00)
      create(:australian_bank_account, user:).mark_deleted!
      create(:australian_bank_account, user:)
      user
    end
    before { u2_0 && u2_1 && u2_2 }

    let(:u3_0) do
      user = create(:user, unpaid_balance_cents: 100_00)
      create(:canadian_bank_account, user:)
      user
    end
    before { u3_0 }

    it "enqueues a slice job for the users holding balance once for every bank account type" do
      slices = []
      allow(PerformPayoutsForUserSliceWorker).to receive(:perform_in) do |_delay, processor, date_string, user_ids, bank_account_type|
        expect(processor).to eq(payout_processor_type)
        expect(date_string).to eq(payout_date.to_s)
        slices << [bank_account_type, user_ids]
      end

      described_class.create_payments_for_balances_up_to_date_for_bank_account_types(payout_date, payout_processor_type, [AustralianBankAccount.name, CanadianBankAccount.name])

      expect(slices).to match_array([
                                      ["AustralianBankAccount", [u1_2.id, u2_2.id]],
                                      ["CanadianBankAccount", [u3_0.id]],
                                    ])
    end

    it "looks up bank accounts in chunks of holding-balance user ids" do
      stub_const("Payouts::BANK_ACCOUNT_LOOKUP_BATCH_SIZE", 1)

      expect(PerformPayoutsForUserSliceWorker).to receive(:perform_in)
        .with(0, payout_processor_type, payout_date.to_s, [u1_2.id, u2_2.id], "AustralianBankAccount")

      expect(BankAccount).to receive(:alive).at_least(:twice).and_call_original

      described_class.create_payments_for_balances_up_to_date_for_bank_account_types(payout_date, payout_processor_type, [AustralianBankAccount.name])
    end

    it "selects the same users when the holding-balance ids are materialized in multiple batches" do
      stub_const("Payouts::HOLDING_BALANCE_ID_BATCH_SIZE", 1)

      expect(PerformPayoutsForUserSliceWorker).to receive(:perform_in)
        .with(0, payout_processor_type, payout_date.to_s, [u1_2.id, u2_2.id], "AustralianBankAccount")

      described_class.create_payments_for_balances_up_to_date_for_bank_account_types(payout_date, payout_processor_type, [AustralianBankAccount.name])
    end

    it "hands the matched users to slice jobs in id-bounded batches so a large cohort cannot force a full-table scan" do
      stub_const("Payouts::USER_LOOKUP_BATCH_SIZE", 1)

      enqueued_slices = []
      allow(PerformPayoutsForUserSliceWorker).to receive(:perform_in) do |_delay, _processor, _date_string, user_ids, _bank_account_type|
        enqueued_slices << user_ids
      end

      described_class.create_payments_for_balances_up_to_date_for_bank_account_types(payout_date, payout_processor_type, [AustralianBankAccount.name])

      # One slice per user at a batch size of 1: no single lookup ever exceeds the cap,
      # and the union across slices is still the full Australian cohort.
      expect(enqueued_slices.size).to eq(2)
      expect(enqueued_slices.map(&:size)).to all(be <= 1)
      expect(enqueued_slices.flatten).to match_array([u1_2.id, u2_2.id])
    end
  end

  describe ".holding_balance_user_ids" do
    let!(:zero_balance_user) { create(:user, unpaid_balance_cents: 0) }
    let!(:below_minimum_user) { create(:user, unpaid_balance_cents: 10_00) }
    let!(:above_minimum_user) { create(:user, unpaid_balance_cents: 100_00) }
    let!(:multiple_balances_user) do
      user = create(:user)
      create(:balance, user:, amount_cents: 60_00, date: Date.today - 3)
      create(:balance, user:, amount_cents: -20_00, date: Date.today - 2)
      user
    end
    let!(:negative_net_balance_user) do
      user = create(:user)
      create(:balance, user:, amount_cents: 10_00, date: Date.today - 3)
      create(:balance, user:, amount_cents: -30_00, date: Date.today - 2)
      user
    end
    let!(:paid_balance_user) do
      user = create(:user)
      create(:balance, user:, amount_cents: 500_00, date: Date.today - 3, state: "paid")
      user
    end
    let!(:mixed_bank_type_user) do
      user = create(:user, unpaid_balance_cents: 200_00)
      create(:ach_account, user:)
      create(:australian_bank_account, user:)
      user
    end

    it "returns exactly the same user set as the single-statement User.holding_balance query" do
      expect(described_class.holding_balance_user_ids.sort).to eq(User.holding_balance.ids.sort)
      expect(described_class.holding_balance_user_ids).to match_array(
        [below_minimum_user.id, above_minimum_user.id, multiple_balances_user.id, mixed_bank_type_user.id]
      )
    end

    it "returns the same user set when materialized across multiple batches" do
      stub_const("Payouts::HOLDING_BALANCE_ID_BATCH_SIZE", 1)

      expect(described_class.holding_balance_user_ids.sort).to eq(User.holding_balance.ids.sort)
    end

    it "never splits a user's balance aggregation across batches" do
      stub_const("Payouts::HOLDING_BALANCE_ID_BATCH_SIZE", 1)

      # negative_net_balance_user has a positive row and a larger negative row; a
      # per-row (rather than per-user) batching bug would surface them as holding
      # a balance.
      expect(described_class.holding_balance_user_ids).not_to include(negative_net_balance_user.id)
      expect(described_class.holding_balance_user_ids).to include(multiple_balances_user.id)
    end
  end

  describe "create_payments_for_balances_up_to_date_for_users" do
    context "when the seller is on a non-Friday payout rail" do
      # The per-user gate in this method compares the batch's payout period against the seller's
      # own next_payout_date. Moving that date onto the seller's rail weekday must not make the
      # very job that pays them skip them, so assert the seller is still paid on their own day.
      it "still pays a seller whose projected date is their rail's weekday" do
        travel_to(Time.local(2026, 7, 28, 12)) do # Tuesday, the cross-border run's day
          creator = create(:user_with_compliance_info)
          create(:merchant_account, user: creator, charge_processor_merchant_id: "acct_railweekdaytest")
          create(:philippines_bank_account, user: creator, stripe_bank_account_id: "ba_bankaccountid")
          create(:balance, user: creator, amount_cents: 100_001, date: 20.days.ago)

          expect(creator.next_payout_date).to eq Date.new(2026, 7, 28)

          expect do
            described_class.create_payments_for_balances_up_to_date_for_users(
              User::PayoutSchedule.next_scheduled_payout_end_date, PayoutProcessorType::STRIPE, [creator]
            )
          end.to change { Payment.count }.by(1)
        end
      end

      it "still pays a seller when the batch is run after their rail's weekday has passed" do
        # A payout batch is scheduled by the cycle, but it can run later in the same week — a
        # slice job that died on Tuesday is retried on Wednesday, for instance. The batch's
        # payout period is fixed when it is enqueued, so the seller must still be paid; a gate
        # comparing that period against the seller's own Tuesday would read the retry as
        # belonging to next week and quietly pay nobody.
        creator = create(:user_with_compliance_info)
        create(:merchant_account, user: creator, charge_processor_merchant_id: "acct_railretrytest")
        create(:philippines_bank_account, user: creator, stripe_bank_account_id: "ba_bankaccountid")
        create(:balance, user: creator, amount_cents: 100_001, date: Date.new(2026, 7, 8))

        payout_period_end_date = travel_to(Time.local(2026, 7, 28, 12)) do # Tuesday, the run's day
          User::PayoutSchedule.next_scheduled_payout_end_date
        end

        travel_to(Time.local(2026, 7, 29, 12)) do # Wednesday, the day after
          expect do
            described_class.create_payments_for_balances_up_to_date_for_users(
              payout_period_end_date, PayoutProcessorType::STRIPE, [creator]
            )
          end.to change { Payment.count }.by(1)
        end
      end
    end

    context "when payouts are paused for the seller" do
      it "does not create payments" do
        creator = create(:user_with_compliance_info, payouts_paused_internally: true)
        create(:merchant_account, user: creator)
        create(:ach_account, user: creator, stripe_bank_account_id: "ba_bankaccountid")
        create(:balance, user: creator, amount_cents: 100_001, date: 20.days.ago)

        expect do
          described_class.create_payments_for_balances_up_to_date_for_users(10.days.ago, PayoutProcessorType::STRIPE, [creator])
        end.to_not change { Payment.count }
      end
    end

    describe "attempting to payout for today" do
      it "raises an argument error" do
        expect do
          described_class.create_payments_for_balances_up_to_date_for_users(Date.today, PayoutProcessorType::PAYPAL, [])
        end.to raise_error(ArgumentError)
      end
    end

    describe "attempting to payout for a future date" do
      it "raises an argument error" do
        expect do
          described_class.create_payments_for_balances_up_to_date_for_users(Date.today + 10, PayoutProcessorType::PAYPAL, [])
        end.to raise_error(ArgumentError)
      end
    end

    describe "payout schedule" do
      let(:seller) { create(:compliant_user, payment_address: "seller@example.com") }
      let(:payout_date) { Date.today - 1 }

      # Pinned because these examples only hold Wed-Fri. From Saturday through Tuesday the
      # balance below lands inside the upcoming Friday cycle's period, so it clears the minimum,
      # the cycle stays put, and the gate in .create_payments_for_balances_up_to_date_for_users
      # accepts where these examples expect a reject.
      before do
        travel_to(Time.utc(2026, 8, 5, 12))
        create(:balance, user: seller, date: payout_date - 3, amount_cents: 1000_00)
        create(:user_compliance_info, user: seller)
      end

      it "does not create payments if the seller's payout cycle is past this payout date" do
        # The gate reads #next_payout_cycle_date, not the seller's own rail day.
        allow(seller).to receive(:next_payout_cycle_date).and_return(payout_date + 2.weeks)

        expect do
          described_class.create_payments_for_balances_up_to_date_for_users(payout_date, PayoutProcessorType::PAYPAL, [seller])
        end.not_to change { Payment.count }
      end

      it "records a weekly cycle skip once for support without hiding the seller's note" do
        seller.add_payout_note(content: "Check your payout settings.")
        cycle = payout_date + 2.weeks
        allow(seller).to receive(:next_payout_cycle_date).and_return(cycle)
        expect(PaypalPayoutProcessor).to receive(:enqueue_payments).with([], payout_date.to_s).twice

        expect do
          2.times do
            described_class.create_payments_for_balances_up_to_date_for_users(payout_date, PayoutProcessorType::PAYPAL, [seller], perform_async: true)
          end
        end.to change { seller.comments.with_type_payout_note.count }.by(1)

        note = seller.latest_payout_note
        expect(note.content).to include("PAYPAL", payout_date.to_s, "next cycle is #{cycle}")
        expect(PayoutNoteVisibility.seller_visible?(note)).to be(false)
        expect(seller.latest_seller_visible_payout_note.content).to eq("Check your payout settings.")
      end

      it "distinguishes a missing cycle from a later one" do
        allow(seller).to receive(:next_payout_cycle_date).and_return(nil)
        described_class.create_payments_for_balances_up_to_date_for_users(payout_date, PayoutProcessorType::PAYPAL, [seller])
        expect(seller.latest_payout_note.content).to include("no scheduled cycle")
      end

      it "does not add weekly skip notes while a non-weekly seller waits for their next cycle" do
        allow(seller).to receive(:next_payout_cycle_date).and_return(payout_date + 2.weeks)
        [User::MONTHLY, User::QUARTERLY, User::DAILY].each do |frequency|
          seller.update!(payout_frequency: frequency)
          expect do
            described_class.create_payments_for_balances_up_to_date_for_users(payout_date, PayoutProcessorType::PAYPAL, [seller])
          end.not_to change { seller.comments.with_type_payout_note.count }
        end
      end

      it "creates payments when retrying even though the cycle has moved past this payout date" do
        # The real requeue shape: a payment row already exists for the period, failed or not.
        # What puts the cycle past this payout date here is the balance being too new for the
        # coming Friday's period, not this row — the row's own advance needs cycle == today.
        create(:payment, user: seller, payout_period_end_date: payout_date, state: "processing")
                .mark_failed!(Payment::FailureReason::PROCESSOR_RATE_LIMITED)
        expect(payout_date + User::PayoutSchedule::PAYOUT_DELAY_DAYS).to be < seller.reload.next_payout_cycle_date

        expect(PaypalPayoutProcessor).to receive(:enqueue_payments).with([seller.id], payout_date.to_s)

        described_class.create_payments_for_balances_up_to_date_for_users(payout_date, PayoutProcessorType::PAYPAL, [seller], perform_async: true, retrying: true)
        expect(seller.latest_payout_note).to be_nil
      end

      it "skips the seller when not retrying and the cycle has moved past this payout date" do
        create(:payment, user: seller, payout_period_end_date: payout_date, state: "processing")
                .mark_failed!(Payment::FailureReason::PROCESSOR_RATE_LIMITED)
        expect(payout_date + User::PayoutSchedule::PAYOUT_DELAY_DAYS).to be < seller.reload.next_payout_cycle_date

        expect(PaypalPayoutProcessor).to receive(:enqueue_payments).with([], payout_date.to_s)

        described_class.create_payments_for_balances_up_to_date_for_users(payout_date, PayoutProcessorType::PAYPAL, [seller], perform_async: true)
      end
    end

    describe "payout skipped notes" do
      it "adds a comment if payout is skipped due to low balance", :vcr do
        payout_time = Date.today.in_time_zone("UTC").beginning_of_week(:friday).change(hour: 10)
        travel_to payout_time + 1.day

        seller = create(:compliant_user, payment_address: "seller@gr.co")
        create(:user_compliance_info, user: seller)
        create(:balance, user: seller, date: Date.today - 3, amount_cents: 99_00)
        seller2 = create(:compliant_user, payment_address: "seller@gr.co")
        create(:user_compliance_info, user: seller2)
        create(:balance, user: seller2, date: Date.today - 3, amount_cents: 100_00)
        seller3 = create(:compliant_user, payment_address: "seller@gr.co")
        create(:user_compliance_info, user: seller3)
        expect(seller3.unpaid_balance_cents).to eq(0)

        expect do
          expect do
            expect do
              described_class.create_payments_for_balances_up_to_date_for_users(payout_time.to_date, PayoutProcessorType::PAYPAL, [seller, seller2])
            end.to change { seller.comments.with_type_payout_note.count }.by(1)
          end.not_to change { seller2.comments.count }
        end.not_to change { seller3.comments.count }

        date = Time.current.to_fs(:formatted_date_full_month)
        content = "Your payout on #{date} was skipped because your balance of $99 was below the $100 minimum. You'll be paid out automatically once your balance reaches $100."
        expect(seller.comments.with_type_payout_note.last.content).to eq(content)
      end

      it "adds a comment if payout is skipped because the account is under review" do
        seller = create(:user, payment_address: "seller@example.com")
        create(:user_compliance_info, user: seller)
        create(:balance, user: seller, date: Date.today - 3, amount_cents: 1000_00)

        expect do
          described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [seller])
        end.to change { seller.comments.with_type_payout_note.count }.by(1)

        date = Time.current.to_fs(:formatted_date_full_month)
        content = "Payout on #{date} was skipped because the account was under review."
        expect(seller.comments.with_type_payout_note.count).to eq 1
        expect(seller.comments.with_type_payout_note.last.content).to eq(content)
      end

      it "adds a below-minimum comment instead of an under-review one when a not-reviewed account is below the payout minimum" do
        seller = create(:user, payment_address: "seller@example.com")
        create(:user_compliance_info, user: seller)
        create(:balance, user: seller, date: Date.today - 3, amount_cents: 59_72)

        expect do
          described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [seller])
        end.to change { seller.comments.with_type_payout_note.count }.by(1)

        date = Time.current.to_fs(:formatted_date_full_month)
        content = "Your payout on #{date} was skipped because your balance of $59.72 was below the $100 minimum. You'll be paid out automatically once your balance reaches $100."
        expect(seller.comments.with_type_payout_note.last.content).to eq(content)
      end

      it "adds an under-review comment for a not-reviewed account with a zero balance" do
        seller = create(:user, payment_address: "seller@example.com")
        create(:user_compliance_info, user: seller)
        create(:balance, user: seller, date: Date.today - 3, amount_cents: 1000)
        create(:balance, user: seller, date: Date.today - 2, amount_cents: -1000)

        expect do
          described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [seller])
        end.to change { seller.comments.with_type_payout_note.count }.by(1)

        date = Time.current.to_fs(:formatted_date_full_month)
        content = "Payout on #{date} was skipped because the account was under review."
        expect(seller.comments.with_type_payout_note.last.content).to eq(content)
      end

      it "adds a comment if payout is skipped because the account is suspended" do
        seller = create(:user, user_risk_state: "suspended_for_fraud", payment_address: "seller@example.com")
        create(:user_compliance_info, user: seller)
        create(:balance, user: seller, date: Date.today - 3, amount_cents: 1000)

        expect do
          described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [seller])
        end.to change { seller.comments.with_type_payout_note.count }.by(1)

        date = Time.current.to_fs(:formatted_date_full_month)
        content = "Payout on #{date} was skipped because the account was not compliant."
        expect(seller.comments.with_type_payout_note.count).to eq 1
        expect(seller.comments.with_type_payout_note.last.content).to eq(content)

        seller.update!(user_risk_state: "suspended_for_tos_violation")

        expect do
          described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [seller])
        end.to change { seller.comments.with_type_payout_note.count }.by(1)

        expect(seller.comments.with_type_payout_note.count).to eq 2
        expect(seller.comments.with_type_payout_note.last.content).to eq(content)
      end

      it "adds a comment if payout is skipped because payouts are paused by admin" do
        seller = create(:compliant_user, payment_address: "seller@gr.co")
        create(:user_compliance_info, user: seller)
        create(:balance, user: seller, date: Date.today - 3, amount_cents: 1000)
        seller.update!(payouts_paused_internally: true)

        expect do
          described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [seller])
        end.to change { seller.comments.with_type_payout_note.count }.by(1)

        date = Time.current.to_fs(:formatted_date_full_month)
        content = "Payout on #{date} was skipped because payouts on the account were paused by the admin."
        expect(seller.comments.with_type_payout_note.last.content).to eq(content)
      end

      it "adds a comment if payout is skipped because payouts are paused by stripe" do
        seller = create(:compliant_user)
        create(:ach_account, user: seller)
        create(:user_compliance_info, user: seller)
        create(:balance, user: seller, date: Date.today - 3, amount_cents: 1000)
        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_STRIPE)

        expect do
          described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::STRIPE, [seller])
        end.to change { seller.comments.with_type_payout_note.count }.by(1)

        date = Time.current.to_fs(:formatted_date_full_month)
        content = "Payout on #{date} was skipped because payouts on the account were paused by the payout processor."
        expect(seller.comments.with_type_payout_note.last.content).to eq(content)
      end

      it "adds a comment if payout is skipped because payouts are paused by the system" do
        seller = create(:compliant_user)
        create(:ach_account, user: seller)
        create(:user_compliance_info, user: seller)
        create(:balance, user: seller, date: Date.today - 3, amount_cents: 1000)
        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)

        expect do
          described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::STRIPE, [seller])
        end.to change { seller.comments.with_type_payout_note.count }.by(1)

        date = Time.current.to_fs(:formatted_date_full_month)
        content = "Payout on #{date} was skipped because payouts on the account were paused by the system."
        expect(seller.comments.with_type_payout_note.last.content).to eq(content)
      end

      [false, true].each do |retrying|
        it "dates the reserve check without claiming a payout was due (retrying: #{retrying})" do
          travel_to Time.zone.local(2026, 6, 12, 10)
          seller = create(:compliant_user, payout_frequency: User::MONTHLY, payouts_paused_by_user: true,
                                           payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
          seller.comments.create!(content: "Payouts automatically paused due to chargeback rate.",
                                  comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
                                  author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate])
          create(:balance, user: seller, date: 3.weeks.ago.to_date, amount_cents: 120_00)
          expect(seller.next_payout_cycle_date).to eq(Date.new(2026, 6, 26))

          payments = described_class.create_payments_for_balances_up_to_date_for_users(Date.new(2026, 6, 5), PayoutProcessorType::PAYPAL, [seller], retrying:)
          expect(payments).to be_empty
          expect(seller.latest_seller_visible_payout_note.content).to eq("When we checked on June 12, 2026, Pause payouts was on. This setting also stops scheduled payouts under the chargeback reserve.")
        end
      end

      it "names the seller's switch when it stops a scheduled reserve payout" do
        seller = create(:compliant_user, payouts_paused_by_user: true, payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        seller.comments.create!(content: "Payouts automatically paused due to chargeback rate.",
                                comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
                                author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate])
        4.times { |i| create(:balance, user: seller, date: 3.weeks.ago.to_date + i, amount_cents: 100_00) }

        expect(described_class.is_user_payable(seller, Date.yesterday, add_comment: true, payout_type: Payouts::PAYOUT_TYPE_INSTANT)).to be(false)
        expect(seller.latest_seller_visible_payout_note.content).to end_with("paused by the system.")

        expect(described_class.is_user_payable(seller, Date.yesterday, add_comment: true)).to be(false)
        expect(seller.latest_seller_visible_payout_note.content).to include("Pause payouts", "chargeback reserve")
        expect(seller.latest_seller_visible_payout_note.content).to match(described_class::PAUSED_PAYOUT_NOTE_REGEX)
        expect(seller.reload).to be_payouts_paused_by_user
        expect(seller).to be_payouts_paused_internally

        scheduled_note = seller.latest_seller_visible_payout_note
        expect(described_class.is_user_payable(seller, Date.yesterday, add_comment: true, payout_type: Payouts::PAYOUT_TYPE_INSTANT)).to be(false)
        expect(seller.latest_payout_note.content).to end_with("paused by the system.")
        expect(seller.latest_seller_visible_payout_note).to eq(scheduled_note)
      end

      it "does not offer reserve payouts under a different system hold and a seller pause" do
        seller = create(:compliant_user, payouts_paused_by_user: true, payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
        seller.comments.create!(content: "Repeated failures", comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
                                author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:repeated_failed_payouts])

        expect(described_class.is_user_payable(seller, Date.yesterday, add_comment: true)).to be(false)
        expect(seller.latest_seller_visible_payout_note.content).to end_with("paused by the system.")
      end

      it "adds a comment if payout is skipped because payouts are paused by the seller" do
        seller = create(:compliant_user)
        create(:ach_account, user: seller)
        create(:user_compliance_info, user: seller)
        create(:balance, user: seller, date: Date.today - 3, amount_cents: 1000)
        seller.update!(payouts_paused_by_user: true)

        expect do
          described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::STRIPE, [seller])
        end.to change { seller.comments.with_type_payout_note.count }.by(1)

        date = Time.current.to_fs(:formatted_date_full_month)
        content = "Payout on #{date} was skipped because payouts on the account were paused by the user."
        expect(seller.comments.with_type_payout_note.last.content).to eq(content)
      end

      # A seller whose PayPal account can never receive the money is told so once, and that note is
      # the only thing on their Payouts page telling them what to do about it. The banner shows the
      # newest note they are allowed to see, so writing this weekly note seller-visible would put
      # them back to reading "payouts were paused by the system" within one payout cycle.
      it "does not let the paused-payout note bury a terminal PayPal explanation" do
        seller = seller_blocked_by_paypal_reading_the_explanation
        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)

        expect do
          described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [seller])
        end.to change { seller.comments.with_type_payout_note.count }.by(1)

        # Support still gets the note; the seller keeps seeing the explanation.
        paused_note = seller.comments.with_type_payout_note.last
        expect(paused_note.content).to include("payouts on the account were paused by the system")
        expect(PayoutNoteVisibility.seller_visible?(paused_note)).to eq(false)
        expect(seller.reload.latest_seller_visible_payout_note.content)
          .to include("payments cannot be received in the country on that account's address")
      end

      it "still shows the paused-payout note to a seller with no terminal PayPal explanation" do
        seller = create(:compliant_user)
        create(:ach_account, user: seller)
        create(:user_compliance_info, user: seller)
        create(:balance, user: seller, date: Date.today - 3, amount_cents: 1000)
        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)

        described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::STRIPE, [seller])

        paused_note = seller.comments.with_type_payout_note.last
        expect(PayoutNoteVisibility.seller_visible?(paused_note)).to eq(true)
      end

      # Hiding a pause note takes information away from the seller, so it lasts only as long as the
      # PayPal block does. The explanation stays their newest visible note forever once written, so
      # keying on its wording alone would hide every future pause note — including pauses placed for
      # reasons that have nothing to do with PayPal.
      it "shows the paused-payout note again once the seller is no longer blocked by PayPal" do
        seller = seller_blocked_by_paypal_reading_the_explanation
        # The seller fixed it the way we asked them to.
        create(:ach_account, user: seller)
        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)

        described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [seller])

        paused_note = seller.comments.with_type_payout_note.last
        expect(paused_note.content).to include("payouts on the account were paused by the system")
        expect(PayoutNoteVisibility.seller_visible?(paused_note)).to eq(true)
      end

      # For a seller who paused their own payouts, the note naming that switch is the actionable
      # message — and the explanation they would see instead may promise a payout date their own
      # pause now prevents, because its wording was chosen when it was written.
      it "still shows the paused-payout note to a seller who paused their own payouts" do
        seller = seller_blocked_by_paypal_reading_the_explanation
        seller.update!(payouts_paused_by_user: true)

        described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [seller])

        paused_note = seller.comments.with_type_payout_note.last
        expect(paused_note.content).to include("payouts on the account were paused by the user")
        expect(PayoutNoteVisibility.seller_visible?(paused_note)).to eq(true)
      end

      # Every run adds a row whether or not the seller sees it, and the note lookups only scan back
      # 25 notes — so repeating the hidden note would push the explanation out of that window and
      # silently disarm the suppression, besides flooding accounts that already carry hundreds of
      # automated comments.
      it "does not write a second hidden paused-payout note on the next run" do
        seller = seller_blocked_by_paypal_reading_the_explanation
        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)

        described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [seller])

        expect do
          described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [seller])
        end.to_not change { seller.comments.with_type_payout_note.count }

        # And the explanation is still what the seller sees.
        expect(seller.reload.latest_seller_visible_payout_note.content)
          .to include("payments cannot be received in the country on that account's address")
      end

      # A held seller can be reading an explanation of a rejection they have already left behind:
      # rejected on one PayPal address, switched to another, rejected again. The note on their page
      # names the address they abandoned, so it quotes a payout date that is not the one that
      # stopped their money and — because the two rejections say different things — possibly the
      # wrong restriction. They are held, so the PayPal processor's own re-explain never runs for
      # them; this walk is the only thing that can correct it.
      it "restores the explanation for a held seller reading one about an address they left" do
        seller = create(:compliant_user, payment_address: "old@example.com")
        create(:user_compliance_info, user: seller)
        create(:balance, user: seller, date: Date.today - 3, amount_cents: 1000)
        old_rejection = create(:payment_failed, user: seller, payment_address: "old@example.com",
                                                failure_reason: "PAYPAL 3148", txn_id: nil, processor_fee_cents: nil)
        seller.add_payout_note(content: old_rejection.terminal_paypal_failure_seller_note, seller_visible: true)

        # They moved to a different PayPal account, which PayPal refused for a different reason.
        seller.update!(payment_address: "new@example.com")
        create(:payment_failed, user: seller, payment_address: "new@example.com",
                                failure_reason: "PAYPAL 14159", txn_id: nil, processor_fee_cents: nil)
        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)

        described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [seller])

        expect(seller.reload.latest_seller_visible_payout_note.content)
          .to include("your PayPal account cannot receive US dollars")
      end

      # The hold is checked before any processor runs, so a held seller never reaches the PayPal
      # processor's own re-explain. Without a restore here they read "payouts were paused by the
      # system" every week with nothing telling them PayPal is what stopped the money — the exact
      # dead end gumroad-private#1478 exists to remove, and permanent, because nothing else writes
      # the explanation again.
      it "restores the explanation for a held seller whose explanation was buried" do
        seller = create(:compliant_user, payment_address: "stuck@example.com")
        create(:user_compliance_info, user: seller)
        create(:balance, user: seller, date: Date.today - 3, amount_cents: 1000)
        create(:payment_failed, user: seller, payment_address: "stuck@example.com",
                                failure_reason: "PAYPAL 3148", txn_id: nil, processor_fee_cents: nil)
        # A different, true blocker took the explanation's place on their Payouts page.
        seller.add_payout_note(content: "Payout on July 8th, 2026 was skipped because the account was under review.",
                               seller_visible: true)
        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)

        described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [seller])

        expect(seller.reload.latest_seller_visible_payout_note.content)
          .to include("payments cannot be received in the country on that account's address")
        # Support still gets the pause note, hidden, exactly as when an explanation is visible.
        paused_note = seller.comments.with_type_payout_note.order(created_at: :desc, id: :desc).find do |note|
          note.content.include?("payouts on the account were paused by the")
        end
        expect(PayoutNoteVisibility.seller_visible?(paused_note)).to eq(false)
      end

      # Once restored, the next run must settle into the ordinary suppressed-and-deduped state
      # rather than writing the explanation again every week.
      it "does not restore the explanation again on the next run" do
        seller = create(:compliant_user, payment_address: "stuck@example.com")
        create(:user_compliance_info, user: seller)
        create(:balance, user: seller, date: Date.today - 3, amount_cents: 1000)
        create(:payment_failed, user: seller, payment_address: "stuck@example.com",
                                failure_reason: "PAYPAL 3148", txn_id: nil, processor_fee_cents: nil)
        seller.add_payout_note(content: "Payout on July 8th, 2026 was skipped because the account was under review.",
                               seller_visible: true)
        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)

        described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [seller])

        expect do
          described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [seller])
        end.to_not change { seller.comments.with_type_payout_note.count }
      end

      # A seller who is NOT blocked by PayPal must not be handed an explanation of a block they are
      # not under — the restore is tied to the live block, like the suppression it sits beside.
      it "does not restore an explanation for a held seller who is not blocked by PayPal" do
        seller = create(:compliant_user)
        create(:ach_account, user: seller)
        create(:user_compliance_info, user: seller)
        create(:balance, user: seller, date: Date.today - 3, amount_cents: 1000)
        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)

        described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::STRIPE, [seller])

        expect(seller.reload.latest_seller_visible_payout_note.content)
          .to include("payouts on the account were paused by the system")
      end
    end

    describe "notification" do
      before do
        @seller = create(:compliant_user, payment_address: "seller@gr.co")
        create(:balance, user: @seller, date: Date.today - 3, amount_cents: 900)
        @seller2 = create(:compliant_user, payment_address: "seller@gr.co")
        create(:balance, user: @seller2, date: Date.today - 3, amount_cents: 1000)
      end

      it "sends a started scheduling payouts message when scheduling payouts" do
        allow(Payouts).to receive(:is_user_payable).twice.and_return(true)

        described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [@seller, @seller2], perform_async: true)
      end

      it "sends a retrying message when retrying failed payouts" do
        allow(Payouts).to receive(:is_user_payable).twice.and_return(true)

        described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::PAYPAL, [@seller, @seller2], perform_async: true, retrying: true)
      end

      it "includes the country info if payouts are for creators of a specific country" do
        seller = create(:user, unpaid_balance_cents: 100_00)
        create(:canadian_bank_account, user: seller)
        seller2 = create(:user, unpaid_balance_cents: 50_00)
        create(:canadian_bank_account, user: seller2)
        seller3 = create(:user, unpaid_balance_cents: 20_00)
        create(:korea_bank_account, user: seller3)
        seller4 = create(:user, unpaid_balance_cents: 220_00)
        create(:korea_bank_account, user: seller4)
        seller5 = create(:user, unpaid_balance_cents: 120_00)
        create(:korea_bank_account, user: seller5)
        seller6 = create(:user, unpaid_balance_cents: 120_00)
        create(:european_bank_account, user: seller6)
        seller7 = create(:user, unpaid_balance_cents: 120_00)
        create(:european_bank_account, user: seller7)

        allow(Payouts).to receive(:is_user_payable).exactly(7).times.and_return(true)

        described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::STRIPE, [seller, seller2], perform_async: true, bank_account_type: "CanadianBankAccount")
        described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::STRIPE, [seller3, seller4, seller5], perform_async: true, bank_account_type: "KoreaBankAccount")
        described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::STRIPE, [seller6, seller7], perform_async: true, bank_account_type: "EuropeanBankAccount")
      end

      it "includes the bank or debit card info if payouts are for creators from US", :vcr do
        seller = create(:user, unpaid_balance_cents: 100_00)
        create(:ach_account, user: seller)
        seller2 = create(:user, unpaid_balance_cents: 100_00)
        create(:ach_account, user: seller2)
        seller3 = create(:user, unpaid_balance_cents: 100_00)
        create(:ach_account, user: seller3)
        seller4 = create(:user, unpaid_balance_cents: 50_00)
        create(:card_bank_account, user: seller4)
        seller5 = create(:user, unpaid_balance_cents: 50_00)
        create(:card_bank_account, user: seller5)
        seller6 = create(:user, unpaid_balance_cents: 50_00)
        create(:card_bank_account, user: seller6)
        seller7 = create(:user, unpaid_balance_cents: 50_00)
        create(:card_bank_account, user: seller7)

        allow(Payouts).to receive(:is_user_payable).exactly(7).times.and_return(true)

        described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::STRIPE, [seller, seller2, seller3], perform_async: true, bank_account_type: "AchAccount")
        described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::STRIPE, [seller4, seller5, seller6, seller7], perform_async: true, bank_account_type: "CardBankAccount")
      end

      it "includes the Stripe Connect info for Stripe payouts without a bank account type" do
        seller = create(:user, unpaid_balance_cents: 100_00)
        create(:merchant_account_stripe_connect, user: seller)
        seller2 = create(:user, unpaid_balance_cents: 100_00)
        create(:merchant_account_stripe_connect, user: seller2)

        allow(Payouts).to receive(:is_user_payable).exactly(2).times.and_return(true)

        described_class.create_payments_for_balances_up_to_date_for_users(Date.today - 1, PayoutProcessorType::STRIPE, [seller, seller2], perform_async: true)
      end
    end

    describe "a user is payable but balances are changed (e.g. by a chargeback) and will make for a negative payment" do
      let(:payout_date) { Date.today - 1 }
      let(:payout_processor_type) { PayoutProcessorType::PAYPAL }

      let(:u1) { create(:user) }
      let(:u1a1) { create(:ach_account, user: u1) }
      let(:u1b1) { create(:balance, user: u1, date: payout_date - 3, amount_cents: 1_00) }
      let(:u1b2) { create(:balance, user: u1, date: payout_date - 2, amount_cents: -15_00) }

      before do
        u1 && u1a1 && u1b1 && u1b2
        expect(described_class).to receive(:is_user_payable).and_return(true) # let the user be thought to be payable on the initial check
      end

      let(:create_payments_for_balances_up_to_date_for_users) do
        described_class.create_payments_for_balances_up_to_date_for_users(payout_date, payout_processor_type, [u1])
      end

      it "remarks the balances as unpaid" do
        create_payments_for_balances_up_to_date_for_users
        expect(u1b1.reload.state).to eq("unpaid")
        expect(u1b2.reload.state).to eq("unpaid")
      end

      it "does not alter the user's balance" do
        create_payments_for_balances_up_to_date_for_users
        expect(u1.reload.unpaid_balance_cents).to eq(-14_00)
      end

      it "does not create a payment" do
        expect { create_payments_for_balances_up_to_date_for_users }.to_not change { Payment.count }
      end
    end
  end
end
