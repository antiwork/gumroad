# frozen_string_literal: true

require "spec_helper"

describe "chargeback-rate payout reserve" do
  def pause_for_chargeback_rate!(user)
    user.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
    user.comments.create!(
      content: "Payouts automatically paused due to chargeback rate (4.0%) exceeding #{User::MAX_CHARGEBACK_RATE_ALLOWED_FOR_PAYOUTS}% volume over the last #{User::PAYOUT_CHARGEBACK_RATE_WINDOW.inspect}.",
      comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
      author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate]
    )
  end

  def payable_stripe_seller
    seller = create(:user_with_compliance_info)
    create(:merchant_account, user: seller, charge_processor_merchant_id: "acct_reserve_#{SecureRandom.hex(4)}")
    create(:ach_account, user: seller, stripe_bank_account_id: "ba_bankaccountid")
    seller.update!(user_risk_state: "compliant")
    seller
  end

  def unpaid_balance(user, cents:, on: Date.today - 3)
    merchant_account = user.merchant_accounts.first || create(:merchant_account, user: user)
    create(:balance, user:, merchant_account:, date: on, amount_cents: cents, holding_amount_cents: cents)
  end

  def claim_balance!(row, payment_amount_cents: row.amount_cents, currency: nil, payment_created_at: Time.current)
    row.mark_processing!
    row.mark_paid!
    attrs = { user: row.user, amount_cents: payment_amount_cents, created_at: payment_created_at }
    attrs[:currency] = currency if currency
    payment = create(:payment_completed, **attrs)
    payment.balances << row
    row
  end

  def stub_stripe_prepare!
    allow(StripePayoutProcessor).to receive(:prepare_payment_and_set_amount) do |payment, balances|
      payment.currency = Currency::USD
      payment.amount_cents = balances.sum(&:holding_amount_cents)
      []
    end
  end

  describe User::Risk, "#chargeback_rate_payout_reserve_active?" do
    let(:seller) { create(:user) }

    it "is true only for the automatic chargeback-volume hold" do
      expect(seller.chargeback_rate_payout_reserve_active?).to eq(false)

      pause_for_chargeback_rate!(seller)
      expect(seller.chargeback_rate_payout_reserve_active?).to eq(true)
    end

    it "stays off for a system pause that is not the chargeback-volume hold" do
      seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)
      seller.comments.create!(
        content: "paused after repeated failures",
        comment_type: Comment::COMMENT_TYPE_ON_PROBATION,
        author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:repeated_failed_payouts]
      )

      expect(seller.chargeback_rate_payout_reserve_active?).to eq(false)
    end

    it "is off when the seller paused payouts themselves on top of the hold" do
      pause_for_chargeback_rate!(seller)
      seller.update!(payouts_paused_by_user: true)

      expect(seller.chargeback_rate_payout_reserve_active?).to eq(false)
    end

    it "is off for an account deleted while under the hold" do
      pause_for_chargeback_rate!(seller)
      # Deletion keeps payouts_paused_by "system" and the chargeback comment stays newest,
      # so without the deleted? guard the reserve would pay 75% of a closed account.
      seller.update!(deleted_at: Time.current)

      expect(seller.chargeback_rate_payout_reserve_active?).to eq(false)
    end

    it "is off when the kill switch is on" do
      pause_for_chargeback_rate!(seller)
      allow(Feature).to receive(:active?).and_call_original
      allow(Feature).to receive(:active?).with(:disable_chargeback_rate_payout_reserve).and_return(true)

      expect(seller.chargeback_rate_payout_reserve_active?).to eq(false)
    end

    describe "#chargeback_rate_payout_reserve_available?" do
      it "stays true when the seller paused payouts themselves, so turning that pause off restores the reserve" do
        pause_for_chargeback_rate!(seller)
        seller.update!(payouts_paused_by_user: true)

        expect(seller.chargeback_rate_payout_reserve_available?).to eq(true)
        expect(seller.chargeback_rate_payout_reserve_active?).to eq(false)

        seller.update!(payouts_paused_by_user: false)
        expect(seller.chargeback_rate_payout_reserve_active?).to eq(true)
      end

      it "is off for a deleted account, for another system pause, and when the kill switch is on" do
        expect(seller.chargeback_rate_payout_reserve_available?).to eq(false)

        pause_for_chargeback_rate!(seller)
        allow(Feature).to receive(:active?).and_call_original
        allow(Feature).to receive(:active?).with(:disable_chargeback_rate_payout_reserve).and_return(true)
        expect(seller.chargeback_rate_payout_reserve_available?).to eq(false)

        allow(Feature).to receive(:active?).with(:disable_chargeback_rate_payout_reserve).and_return(false)
        seller.update!(deleted_at: Time.current)
        expect(seller.chargeback_rate_payout_reserve_available?).to eq(false)
      end
    end
  end

  describe Payouts do
    describe ".chargeback_rate_reserve_cents" do
      it "holds 25 percent, rounding up so a payout cannot send more than 75 percent" do
        expect(described_class.chargeback_rate_reserve_cents(0)).to eq(0)
        expect(described_class.chargeback_rate_reserve_cents(100_00)).to eq(25_00)
        # 100_01 * 25% = 2500.25; ceil is 2501. floor/to_i/round all give 2500.
        expect(described_class.chargeback_rate_reserve_cents(100_01)).to eq(25_01)
      end
    end

    describe ".is_user_payable" do
      let(:date) { Date.today - 1 }

      it "lets a chargeback-volume hold through at 75 percent instead of skipping" do
        seller = payable_stripe_seller
        # Four $100 rows so a prefix fits under the $300 cap; a single $400 row cannot.
        4.times { |i| unpaid_balance(seller, cents: 100_00, on: date - 5 + i) }
        pause_for_chargeback_rate!(seller)

        expect(described_class.is_user_payable(seller, date, processor_type: PayoutProcessorType::STRIPE)).to eq(true)
      end

      it "still skips a generic system pause that is not the chargeback-volume hold" do
        seller = payable_stripe_seller
        unpaid_balance(seller, cents: 400_00, on: date - 2)
        seller.update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_SYSTEM)

        expect(described_class.is_user_payable(seller, date, processor_type: PayoutProcessorType::STRIPE, add_comment: true)).to eq(false)
        expect(seller.comments.with_type_payout_note.last.content).to include("paused by the system")
      end

      it "still skips when the seller paused payouts themselves on top of the chargeback-volume hold" do
        seller = payable_stripe_seller
        4.times { |i| unpaid_balance(seller, cents: 100_00, on: date - 5 + i) }
        pause_for_chargeback_rate!(seller)
        seller.update!(payouts_paused_by_user: true)

        expect(described_class.is_user_payable(seller, date, processor_type: PayoutProcessorType::STRIPE)).to eq(false)
      end

      it "still skips instant payouts under the chargeback-volume hold" do
        seller = payable_stripe_seller
        4.times { |i| unpaid_balance(seller, cents: 100_00, on: date - 5 + i) }
        pause_for_chargeback_rate!(seller)

        expect(
          described_class.is_user_payable(
            seller, date, processor_type: PayoutProcessorType::STRIPE, payout_type: Payouts::PAYOUT_TYPE_INSTANT
          )
        ).to eq(false)
      end

      it "skips when no whole unpaid row fits under the 75 percent cap" do
        seller = payable_stripe_seller
        unpaid_balance(seller, cents: 400_00, on: date - 2)
        pause_for_chargeback_rate!(seller)

        expect(described_class.is_user_payable(seller, date, processor_type: PayoutProcessorType::STRIPE)).to eq(false)
      end

      it "records a positive balance reduced to zero by reserve selection only during the batch" do
        seller = payable_stripe_seller
        unpaid_balance(seller, cents: 400_00, on: date - 2)
        pause_for_chargeback_rate!(seller)

        expect(described_class.is_user_payable(seller, date, processor_type: PayoutProcessorType::STRIPE)).to be(false)
        expect(seller.latest_payout_note).to be_nil

        expect(described_class.is_user_payable(seller, date, processor_type: PayoutProcessorType::STRIPE, add_comment: true)).to be(false)
        expect(seller.latest_payout_note.content).to include("STRIPE", date.to_s, "chargeback reserve")
        expect(seller.latest_seller_visible_payout_note).to be_nil
      end

      it "does not claim a PayPal payout was due before checking the bank and monthly schedule" do
        seller = payable_stripe_seller
        seller.update!(payout_frequency: User::MONTHLY)
        unpaid_balance(seller, cents: 400_00, on: date - 2)
        pause_for_chargeback_rate!(seller)

        expect(described_class.is_user_payable(seller, date, processor_type: PayoutProcessorType::PAYPAL, add_comment: true)).to be(false)
        expect(seller.latest_payout_note.content).to include("PAYPAL", "before payout method and schedule checks")
      end

      it "keeps a seller note visible across repeated reserve skips with distinct cutoffs" do
        seller = payable_stripe_seller
        unpaid_balance(seller, cents: 400_00, on: date - 1.year)
        pause_for_chargeback_rate!(seller)
        note = seller.add_payout_note(content: "Check your payout settings.")

        PayoutNoteVisibility::MAX_NOTES_SCANNED.times do |week|
          described_class.is_user_payable(seller, date - week.weeks, processor_type: PayoutProcessorType::STRIPE, add_comment: true)
        end

        expect(seller.latest_seller_visible_payout_note).to eq(note)
        expect(seller.comments.with_type_payout_note.count).to eq(PayoutNoteVisibility::MAX_NOTES_SCANNED + 1)
      end

      it "skips when 75 percent of the unpaid balance is below the minimum" do
        seller = payable_stripe_seller
        unpaid_balance(seller, cents: 120_00, on: date - 2)
        pause_for_chargeback_rate!(seller)

        expect(described_class.is_user_payable(seller, date, processor_type: PayoutProcessorType::STRIPE)).to eq(false)
      end
    end

    describe ".chargeback_rate_reserve_cents_for_run" do
      it "anchors the 25 percent on unpaid plus what was already paid under the hold, so repeat runs cannot drain the reserve" do
        seller = create(:user)
        pause_for_chargeback_rate!(seller)
        claim_balance!(unpaid_balance(seller, cents: 75_00, on: Date.today - 8))

        # $100 originally held: $75 paid on the first run, $25 remaining. The reserve is still
        # 25% of $100, clamped to the $25 that is left — nothing more releases.
        expect(described_class.chargeback_rate_reserve_cents_for_run(seller, 25_00)).to eq(25_00)
      end

      it "counts claimed USD balance cents, not a payout-currency amount" do
        seller = create(:user)
        pause_for_chargeback_rate!(seller)
        claim_balance!(unpaid_balance(seller, cents: 75_00, on: Date.today - 8), payment_amount_cents: 6_375_00, currency: Currency::INR)

        # Remaining unpaid is large so counting a local-currency payout amount would
        # clamp the reserve to the whole pot instead of 25% of (paid USD + unpaid).
        expect(described_class.chargeback_rate_reserve_cents_for_run(seller, 400_00)).to eq(118_75)
      end

      it "counts claimed USD balance cents after the hold, not a fee-net payout amount" do
        seller = create(:user)
        pause_for_chargeback_rate!(seller)
        claim_balance!(unpaid_balance(seller, cents: 75_00, on: Date.today - 8), payment_amount_cents: 73_17)

        expect(described_class.chargeback_rate_reserve_cents_for_run(seller, 25_00)).to eq(25_00)
      end

      it "ignores balances claimed before the hold started" do
        seller = create(:user)
        claim_balance!(unpaid_balance(seller, cents: 500_00, on: Date.today - 10), payment_created_at: 2.days.ago)
        pause_for_chargeback_rate!(seller)

        # Unanchored would count the $500 too: min(25% of $600, $100) = $100.
        expect(described_class.chargeback_rate_reserve_cents_for_run(seller, 100_00)).to eq(25_00)
      end

      it "ignores a pre-hold processing payout that mark_paid after the hold starts" do
        seller = create(:user)
        row = unpaid_balance(seller, cents: 500_00, on: Date.today - 10)
        row.mark_processing!
        payment = create(:payment_completed, user: seller, amount_cents: 500_00, created_at: 2.days.ago)
        payment.balances << row
        pause_for_chargeback_rate!(seller)
        row.mark_paid!

        expect(described_class.chargeback_rate_reserve_cents_for_run(seller, 100_00)).to eq(25_00)
      end

      it "ignores a pre-hold processing payout that is touched after the hold starts" do
        seller = create(:user)
        row = unpaid_balance(seller, cents: 500_00, on: Date.today - 10)
        row.mark_processing!
        payment = create(:payment, user: seller, amount_cents: 500_00, created_at: 2.days.ago)
        payment.balances << row
        pause_for_chargeback_rate!(seller)
        row.touch

        expect(described_class.chargeback_rate_reserve_cents_for_run(seller, 100_00)).to eq(25_00)
      end

      it "ignores a payout claimed before the hold whose Payment is saved after the hold starts" do
        seller = payable_stripe_seller
        date = Date.today - 1
        unpaid_balance(seller, cents: 1_000_00, on: date - 5)
        allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
        stub_stripe_prepare!
        # No hold yet: the pause lands after the claim (and its seller lock) and before payment.save!.
        allow(described_class).to receive(:mark_balances_processing).and_wrap_original do |original, *args, **kwargs|
          balances, under_reserve = original.call(*args, **kwargs)
          travel 1.hour
          pause_for_chargeback_rate!(seller)
          [balances, under_reserve]
        end

        payment, payment_errors = described_class.create_payment(date.to_s, PayoutProcessorType::STRIPE, seller)
        expect(payment_errors).to eq([])
        expect(payment.balances.sum(&:amount_cents)).to eq(1_000_00)

        unpaid_balance(seller, cents: 400_00, on: date)
        # Counting the $1000 would take 25% of $1400, clamped to $350 of the $400 remaining.
        expect(described_class.chargeback_rate_reserve_cents_for_run(seller, 400_00)).to eq(100_00)
      end

      it "does not pay the reserved 25 percent when the hold activates before balances are claimed" do
        seller = payable_stripe_seller
        date = Date.today - 1
        4.times { |i| unpaid_balance(seller, cents: 250_00, on: date - 5 + i) }
        allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
        stub_stripe_prepare!
        # Hold is off on `seller` when create_payment starts; another process activates it
        # before selection. Pause via a fresh find so in-memory flags on `seller` stay stale
        # until with_lock reloads — otherwise the example cannot catch a same-object re-read.
        expect(seller.chargeback_rate_payout_reserve_active?).to eq(false)
        allow(described_class).to receive(:mark_balances_processing).and_wrap_original do |original, *args, **kwargs|
          pause_for_chargeback_rate!(User.find(seller.id))
          original.call(*args, **kwargs)
        end

        payment, payment_errors = described_class.create_payment(date.to_s, PayoutProcessorType::STRIPE, seller)
        expect(payment_errors).to eq([])
        expect(payment.balances.sum(&:amount_cents)).to eq(750_00)
        expect(seller.balances.unpaid.sum(:amount_cents)).to eq(250_00)
        expect(seller.latest_payout_note).to be_nil
        # The $750 was claimed under the hold, so the next run still holds 25% of the original pot.
        expect(described_class.chargeback_rate_reserve_cents_for_run(seller, 250_00)).to eq(250_00)
      end

      it "returns claimed balances to unpaid when the Payment fails to save, so an orphan cannot inflate the reserve" do
        seller = payable_stripe_seller
        pause_for_chargeback_rate!(seller)
        date = Date.today - 1
        4.times { |i| unpaid_balance(seller, cents: 100_00, on: date - 5 + i) }
        allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
        allow_any_instance_of(Payment).to receive(:save!).and_raise(ActiveRecord::RecordNotSaved.new("boom"))

        expect do
          described_class.create_payment(date.to_s, PayoutProcessorType::STRIPE, seller)
        end.to raise_error(ActiveRecord::RecordNotSaved)

        expect(seller.balances.processing.count).to eq(0)
        expect(seller.balances.unpaid.sum(:amount_cents)).to eq(400_00)
        # An orphaned $300 claim would make this 25% of $700 = $175 instead of $100.
        expect(described_class.chargeback_rate_reserve_cents_for_run(seller, 400_00)).to eq(100_00)
      end

      it "rolls back the claim without a separate unpaid transition when saving fails" do
        seller = payable_stripe_seller
        pause_for_chargeback_rate!(seller)
        date = Date.today - 1
        4.times { |i| unpaid_balance(seller, cents: 100_00, on: date - 5 + i) }
        allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
        allow_any_instance_of(Payment).to receive(:save!).and_raise(ActiveRecord::RecordNotSaved.new("boom"))
        expect_any_instance_of(Balance).not_to receive(:mark_unpaid!)

        expect do
          described_class.create_payment(date.to_s, PayoutProcessorType::STRIPE, seller)
        end.to raise_error(ActiveRecord::RecordNotSaved)

        expect(seller.balances.unpaid.count).to eq(4)
        expect(seller.balances.processing.count).to eq(0)
      end

      it "counts in-flight processing balances before a Payment row exists" do
        seller = create(:user)
        pause_for_chargeback_rate!(seller)
        unpaid_balance(seller, cents: 75_00, on: Date.today - 8).mark_processing!

        expect(described_class.chargeback_rate_reserve_cents_for_run(seller, 25_00)).to eq(25_00)
      end

      it "ignores a payment-less processing balance orphaned before the hold started" do
        seller = create(:user)
        orphan = unpaid_balance(seller, cents: 1_000_00, on: Date.today - 30)
        orphan.mark_processing!
        # Claimed (and orphaned by a failed save!) before the hold: without the updated_at
        # anchor it inflates the base forever and blocks every reserve payout.
        orphan.update_column(:updated_at, 2.days.ago)
        pause_for_chargeback_rate!(seller)

        expect(described_class.chargeback_rate_reserve_cents_for_run(seller, 100_00)).to eq(25_00)
      end

      it "counts balances attached to a Payment that is still creating" do
        seller = create(:user)
        pause_for_chargeback_rate!(seller)
        row = unpaid_balance(seller, cents: 75_00, on: Date.today - 8)
        row.mark_processing!
        payment = create(:payment, user: seller, state: Payment::CREATING, created_at: Time.current)
        payment.balances << row

        expect(described_class.chargeback_rate_reserve_cents_for_run(seller, 25_00)).to eq(25_00)
      end

      it "counts processing balances attached to processing or unclaimed payments" do
        seller = create(:user)
        pause_for_chargeback_rate!(seller)
        processing_row = unpaid_balance(seller, cents: 50_00, on: Date.today - 8)
        unclaimed_row = unpaid_balance(seller, cents: 25_00, on: Date.today - 7)
        processing_row.mark_processing!
        unclaimed_row.mark_processing!
        create(:payment, user: seller, state: Payment::PROCESSING, created_at: Time.current).balances << processing_row
        create(:payment, user: seller, state: Payment::UNCLAIMED, created_at: Time.current).balances << unclaimed_row

        expect(described_class.chargeback_rate_reserve_cents_for_run(seller, 25_00)).to eq(25_00)
      end
    end

    describe ".apply_chargeback_rate_reserve" do
      it "keeps the oldest rows whose sum is at most 75 percent and does not split a row" do
        seller = create(:user)
        pause_for_chargeback_rate!(seller)
        older = unpaid_balance(seller, cents: 40_00, on: Date.today - 10)
        middle = unpaid_balance(seller, cents: 30_00, on: Date.today - 5)
        newer = unpaid_balance(seller, cents: 30_00, on: Date.today - 2)

        selected = described_class.send(:apply_chargeback_rate_reserve, seller, [newer, older, middle], minimum_cents: 0)

        expect(selected).to eq([older, middle])
        expect(selected.sum(&:amount_cents)).to eq(70_00)
      end

      it "pays nothing this cycle when the oldest row is larger than the 75 percent cap" do
        seller = create(:user)
        pause_for_chargeback_rate!(seller)
        fat = unpaid_balance(seller, cents: 90_00, on: Date.today - 3)
        thin = unpaid_balance(seller, cents: 10_00, on: Date.today - 2)

        selected = described_class.send(:apply_chargeback_rate_reserve, seller, [fat, thin], minimum_cents: 0)

        expect(selected).to eq([])
      end

      it "pays nothing when whole-row selection stops below the payout minimum" do
        seller = create(:user)
        pause_for_chargeback_rate!(seller)
        # Aggregate $200 clears the $100 minimum after the reserve ($150 cap), but only the
        # $90 row fits under the cap once the $110 row cannot be split — $90 < $100 minimum.
        small = unpaid_balance(seller, cents: 90_00, on: Date.today - 5)
        big = unpaid_balance(seller, cents: 110_00, on: Date.today - 2)

        selected = described_class.send(:apply_chargeback_rate_reserve, seller, [small, big], minimum_cents: 100_00)

        expect(selected).to eq([])
      end

      it "credits cents already claimed this payout date toward the minimum" do
        seller = create(:user)
        pause_for_chargeback_rate!(seller)
        # $100 pot, $25 reserve, $75 cap: only the $60 row fits. Alone it is under the $100
        # minimum, but with $60 already claimed by another rail the date's total clears it.
        row = unpaid_balance(seller, cents: 60_00, on: Date.today - 4)
        newer = unpaid_balance(seller, cents: 40_00, on: Date.today - 3)

        without_credit = described_class.send(:apply_chargeback_rate_reserve, seller, [row, newer], minimum_cents: 100_00, unpaid_cents: 100_00)
        with_credit = described_class.send(:apply_chargeback_rate_reserve, seller, [row, newer], minimum_cents: 100_00, unpaid_cents: 100_00, paid_cents: 60_00)

        expect(without_credit).to eq([])
        expect(with_credit).to eq([row])
      end

      it "releases nothing further on a later run once 75 percent has already been paid under the hold" do
        seller = create(:user)
        pause_for_chargeback_rate!(seller)
        claim_balance!(unpaid_balance(seller, cents: 75_00, on: Date.today - 8))
        # Two rows, so a reserve recomputed from the $25 remainder (cap $18.75) would still
        # select the $15 row — only the anchored reserve holds the whole remainder back.
        remainder_old = unpaid_balance(seller, cents: 15_00, on: Date.today - 3)
        remainder_new = unpaid_balance(seller, cents: 10_00, on: Date.today - 2)

        selected = described_class.send(:apply_chargeback_rate_reserve, seller, [remainder_old, remainder_new], minimum_cents: 0)

        expect(selected).to eq([])
      end

      it "does not filter balances when the reserve is not active" do
        seller = create(:user)
        balances = [unpaid_balance(seller, cents: 40_00, on: Date.today - 2)]

        expect(described_class.send(:apply_chargeback_rate_reserve, seller, balances, minimum_cents: 100_00)).to eq(balances)
      end

      it "uses the full unpaid pot as the cap even when selecting a processor-filtered slice" do
        seller = create(:user)
        pause_for_chargeback_rate!(seller)
        stripe_row = unpaid_balance(seller, cents: 100_00, on: Date.today - 4)
        unpaid_balance(seller, cents: 100_00, on: Date.today - 3)

        # Slice is only the first rail's $100. Base is $200, so cap is $150 and the
        # whole $100 row fits — a slice-only base would cap at $75 and skip it.
        selected = described_class.send(
          :apply_chargeback_rate_reserve,
          seller,
          [stripe_row],
          minimum_cents: 0,
          unpaid_cents: 200_00
        )

        expect(selected).to eq([stripe_row])
      end
    end

    describe ".create_payment under the hold" do
      let(:date) { Date.today - 1 }

      it "claims 75 percent of unpaid Stripe rows on the payment path" do
        seller = payable_stripe_seller
        4.times { |i| unpaid_balance(seller, cents: 100_00, on: date - 5 + i) }
        pause_for_chargeback_rate!(seller)
        allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
        stub_stripe_prepare!

        payment, payment_errors = described_class.create_payment(date.to_s, PayoutProcessorType::STRIPE, seller)

        expect(payment_errors).to eq([])
        expect(payment.balances.sum(&:amount_cents)).to eq(300_00)
        expect(seller.balances.unpaid.sum(:amount_cents)).to eq(100_00)
      end

      it "selects a processor slice using the full unpaid pot as the cap" do
        seller = payable_stripe_seller
        stripe_row = unpaid_balance(seller, cents: 100_00, on: date - 4)
        other_row = unpaid_balance(seller, cents: 100_00, on: date - 3)
        pause_for_chargeback_rate!(seller)
        allow(StripePayoutProcessor).to receive(:is_balance_payable) { |balance| balance.id == stripe_row.id }
        stub_stripe_prepare!

        payment, payment_errors = described_class.create_payment(date.to_s, PayoutProcessorType::STRIPE, seller)

        expect(payment_errors).to eq([])
        expect(payment.balances.map(&:id)).to eq([stripe_row.id])
        expect(other_row.reload).to be_unpaid
      end

      it "does not let a newer processor slice leapfrog an older row on another rail" do
        seller = payable_stripe_seller
        older_other_rail = unpaid_balance(seller, cents: 1_000_00, on: date - 5)
        newer_stripe_row = unpaid_balance(seller, cents: 300_00, on: date - 4)
        pause_for_chargeback_rate!(seller)
        allow(StripePayoutProcessor).to receive(:is_balance_payable) { |balance| balance.id == newer_stripe_row.id }
        allow(StripePayoutProcessor).to receive(:filter_aggregate_payable_balances) { |_user, balances| balances }
        allow(PaypalPayoutProcessor).to receive(:is_balance_payable) { |balance| balance.id == older_other_rail.id }

        payment = described_class.create_payment(date.to_s, PayoutProcessorType::STRIPE, seller)

        expect(payment).to be_nil
        expect(older_other_rail.reload).to be_unpaid
        expect(newer_stripe_row.reload).to be_unpaid
      end

      it "pays a rail's share below the minimum when the selected prefix as a whole clears it" do
        seller = payable_stripe_seller
        stripe_row = unpaid_balance(seller, cents: 60_00, on: date - 5)
        paypal_row = unpaid_balance(seller, cents: 60_00, on: date - 4)
        newer_paypal_row = unpaid_balance(seller, cents: 40_00, on: date - 3)
        pause_for_chargeback_rate!(seller)
        allow(StripePayoutProcessor).to receive(:is_balance_payable) { |balance| balance.id == stripe_row.id }
        allow(StripePayoutProcessor).to receive(:filter_aggregate_payable_balances) { |_user, balances| balances }
        allow(PaypalPayoutProcessor).to receive(:is_balance_payable) { |balance| [paypal_row.id, newer_paypal_row.id].include?(balance.id) }
        stub_stripe_prepare!

        # $160 unpaid, $40 reserve, $120 cap: the prefix is the two $60 rows, which clears the
        # $100 minimum even though each rail's share is only $60. A per-rail floor pays nothing.
        payment, payment_errors = described_class.create_payment(date.to_s, PayoutProcessorType::STRIPE, seller)

        expect(payment_errors).to eq([])
        expect(payment.balances.map(&:id)).to eq([stripe_row.id])
        expect(newer_paypal_row.reload).to be_unpaid
      end

      it "pays the second rail's below-minimum share after the first rail claimed toward the same date" do
        seller = payable_stripe_seller
        seller.update!(payment_address: "reserve-paypal@example.com")
        stripe_row = unpaid_balance(seller, cents: 60_00, on: date - 5)
        paypal_row = unpaid_balance(seller, cents: 60_00, on: date - 4)
        newer_paypal_row = unpaid_balance(seller, cents: 40_00, on: date - 3)
        pause_for_chargeback_rate!(seller)
        allow(StripePayoutProcessor).to receive(:is_balance_payable) { |balance| balance.id == stripe_row.id }
        allow(StripePayoutProcessor).to receive(:filter_aggregate_payable_balances) { |_user, balances| balances }
        allow(PaypalPayoutProcessor).to receive(:is_balance_payable) { |balance| [paypal_row.id, newer_paypal_row.id].include?(balance.id) }
        stub_stripe_prepare!
        allow(PaypalPayoutProcessor).to receive(:prepare_payment_and_set_amount) do |payment, balances|
          payment.currency = Currency::USD
          payment.amount_cents = balances.sum(&:holding_amount_cents)
          []
        end

        described_class.create_payment(date.to_s, PayoutProcessorType::STRIPE, seller)
        # Second rail re-selects from the $100 residual ($40 reserve of the $160 base leaves a
        # $60 cap): its $60 share is under the $100 minimum alone, but the date's total clears it.
        paypal_payment, paypal_errors = described_class.create_payment(date.to_s, PayoutProcessorType::PAYPAL, seller)

        expect(paypal_errors).to eq([])
        expect(paypal_payment.balances.map(&:id)).to eq([paypal_row.id])
        expect(newer_paypal_row.reload).to be_unpaid
      end

      it "does not let a payment-less orphaned claim from another date pass the minimum" do
        seller = payable_stripe_seller
        # A processing balance with no Payment (payment.save! raised on an earlier run) must not
        # credit a later date's minimum. Unpaid $240, orphan $60 in the reserve base → $75
        # reserve, $165 cap: the $40 row fits but sits under the $100 minimum unless the orphan
        # is (wrongly) credited toward it.
        orphan = unpaid_balance(seller, cents: 60_00, on: date - 10)
        orphan.mark_processing!
        row = unpaid_balance(seller, cents: 40_00, on: date - 4)
        unpaid_balance(seller, cents: 200_00, on: date - 3)
        pause_for_chargeback_rate!(seller)
        allow(StripePayoutProcessor).to receive(:is_balance_payable) { |balance| balance.id == row.id }
        allow(StripePayoutProcessor).to receive(:filter_aggregate_payable_balances) { |_user, balances| balances }
        stub_stripe_prepare!

        payment = described_class.create_payment(date.to_s, PayoutProcessorType::STRIPE, seller)

        expect(payment).to be_nil
        expect(row.reload).to be_unpaid
      end

      it "claims nothing for an instant payout while the hold is live" do
        seller = payable_stripe_seller
        row = unpaid_balance(seller, cents: 500_00, on: date - 5)
        pause_for_chargeback_rate!(seller)
        allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
        stub_stripe_prepare!

        # is_user_payable blocks instant payouts up front; this pins the locked re-check so a
        # hold activating after that eligibility pass cannot claim 100% via the instant path.
        payment = described_class.create_payment(date.to_s, PayoutProcessorType::STRIPE, seller, payout_type: Payouts::PAYOUT_TYPE_INSTANT)

        expect(payment).to be_nil
        expect(row.reload).to be_unpaid
      end

      it "claims nothing when the seller paused payouts on top of the hold" do
        seller = payable_stripe_seller
        row = unpaid_balance(seller, cents: 500_00, on: date - 5)
        pause_for_chargeback_rate!(seller)
        seller.update!(payouts_paused_by_user: true)
        allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
        stub_stripe_prepare!

        payment = described_class.create_payment(date.to_s, PayoutProcessorType::STRIPE, seller)

        expect(payment).to be_nil
        expect(row.reload).to be_unpaid
      end

      it "records an empty selection when the reserve lands between eligibility and the claim" do
        seller = payable_stripe_seller
        row = unpaid_balance(seller, cents: 500_00, on: date - 5)
        expect(described_class.is_user_payable(seller, date, processor_type: PayoutProcessorType::STRIPE)).to be(true)
        pause_for_chargeback_rate!(User.find(seller.id))

        expect(described_class.create_payment(date.to_s, PayoutProcessorType::STRIPE, seller)).to be_nil
        expect(row.reload).to be_unpaid
        expect(seller.latest_payout_note.content).to include("chargeback reserve")
        expect(seller.latest_seller_visible_payout_note).to be_nil
      end

      it "records a skipped PayPal claim when the reserve selects only a Stripe balance" do
        seller = create(:user_with_compliance_info, user_risk_state: "compliant", payment_address: "seller@example.com")
        stripe_row = unpaid_balance(seller, cents: 100_00, on: date - 5)
        gumroad_row = create(:balance, user: seller, date: date - 4, amount_cents: 100_00, holding_amount_cents: 100_00,
                                       merchant_account: MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id))
        pause_for_chargeback_rate!(seller)

        expect(described_class.is_user_payable(seller, date, processor_type: PayoutProcessorType::PAYPAL)).to be(true)
        expect(described_class.create_payment(date.to_s, PayoutProcessorType::PAYPAL, seller)).to be_nil
        expect(stripe_row.reload).to be_unpaid
        expect(gumroad_row.reload).to be_unpaid
        expect(seller.latest_payout_note.content).to include("PAYPAL", date.to_s, "chargeback reserve")
        expect(seller.latest_seller_visible_payout_note).to be_nil
      end

      it "records the live pause at claim time, even if the eligible object was stale" do
        seller = payable_stripe_seller
        row = unpaid_balance(seller, cents: 500_00, on: date - 5)
        expect(described_class.is_user_payable(seller, date, processor_type: PayoutProcessorType::STRIPE)).to be(true)
        User.find(seller.id).update!(payouts_paused_internally: true, payouts_paused_by: User::PAYOUT_PAUSE_SOURCE_ADMIN)

        expect(described_class.create_payment(date.to_s, PayoutProcessorType::STRIPE, seller)).to be_nil
        expect(row.reload).to be_unpaid
        expect(seller.latest_payout_note.content).to include("STRIPE", date.to_s, "paused at claim")
        expect(seller.latest_seller_visible_payout_note).to be_nil
      end

      it "claims nothing when an admin pause replaces the hold after eligibility" do
        seller = payable_stripe_seller
        row = unpaid_balance(seller, cents: 500_00, on: date - 5)
        pause_for_chargeback_rate!(seller)
        # An admin pause overwrites payouts_paused_by, so the chargeback predicate goes false:
        # the stronger pause must be a full block, not an unrestricted 100% claim.
        seller.update!(payouts_paused_by: "admin-actor-1")
        allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
        stub_stripe_prepare!

        payment = described_class.create_payment(date.to_s, PayoutProcessorType::STRIPE, seller)

        expect(payment).to be_nil
        expect(row.reload).to be_unpaid
      end

      it "claims nothing under the hold when the kill switch is on (pre-reserve full skip)" do
        seller = payable_stripe_seller
        row = unpaid_balance(seller, cents: 500_00, on: date - 5)
        pause_for_chargeback_rate!(seller)
        allow(Feature).to receive(:active?).and_call_original
        allow(Feature).to receive(:active?).with(:disable_chargeback_rate_payout_reserve).and_return(true)
        allow(StripePayoutProcessor).to receive(:is_balance_payable).and_return(true)
        stub_stripe_prepare!

        payment = described_class.create_payment(date.to_s, PayoutProcessorType::STRIPE, seller)

        expect(payment).to be_nil
        expect(row.reload).to be_unpaid
      end
    end
  end
end
