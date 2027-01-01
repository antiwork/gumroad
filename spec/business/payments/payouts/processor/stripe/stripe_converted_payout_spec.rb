# frozen_string_literal: true

require "spec_helper"

describe StripeConvertedPayout do
  let(:seller) { create(:user) }
  let!(:merchant_account) { create(:merchant_account, user: seller, currency: Currency::SEK, charge_processor_merchant_id: "acct_sek") }
  let!(:balances) do
    [[3.days.ago, 40_00, 380_00], [2.days.ago, 65_00, 620_00]].map do |date, amount_cents, holding_amount_cents|
      create(:balance, user: seller, merchant_account:, date: date.to_date, state: "processing", amount_cents:,
                       holding_currency: Currency::SEK, holding_amount_cents:)
    end
  end
  let(:payment) do
    create(:payment, user: seller, processor: PayoutProcessorType::STRIPE, state: "processing", stripe_connect_account_id: "acct_sek",
                     currency: Currency::SEK, amount_cents: 1_000_00, balances:, stripe_transfer_id: "po_1", correlation_id: nil, processor_fee_cents: 0)
  end
  let(:status) { "failed" }
  let(:debit) { { currency: "sek", net: -1_000_00 } }
  let(:returned) { { currency: "eur", net: 89_00 } }
  let(:payout_currency) { "eur" }
  let(:metadata) { { "payment" => payment.external_id } }

  before do
    allow(Stripe::Payout).to receive(:retrieve) do |params, options|
      expect(options).to eq(stripe_account: "acct_sek")
      expanded = params.is_a?(Hash)
      Stripe::Payout.construct_from(id: expanded ? params[:id] : params, currency: payout_currency, status:, automatic: false, metadata:,
                                    failure_code: ("could_not_process" if status == "failed"), arrival_date: 1.day.from_now.to_i,
                                    balance_transaction: expanded ? debit : "txn_debit",
                                    failure_balance_transaction: expanded ? returned : "txn_return")
    end
  end

  def deliver(type)
    StripePayoutProcessor.handle_stripe_event(
      { "id" => "evt_1", "type" => type, "data" => { "object" => { "object" => "payout", "id" => "po_1" } } },
      stripe_connect_account_id: "acct_sek"
    )
  end

  # Unpaid ledger of the connected account: { holding currency => [US cents, holding cents] }
  def ledger
    seller.balances.where(state: "unpaid", merchant_account:).group_by(&:holding_currency)
          .transform_values { |rows| [rows.sum(&:amount_cents), rows.sum(&:holding_amount_cents)] }
  end

  def expect_return_booked
    expect(ledger).to eq("sek" => [0, 0], "eur" => [105_00, 89_00])
    expect(Credit.where(returned_payment: payment).pluck(:amount_cents)).to contain_exactly(-105_00, 105_00)
  end

  describe "the payout webhook" do
    it "completes a payout that Stripe converted" do
      deliver("payout.paid")

      expect(payment.reload).to be_completed
      expect(Credit.count).to eq(0)
    end

    it "books a failed payout in the currency Stripe gave back, once" do
      2.times { deliver("payout.failed") }

      expect(payment.reload).to have_attributes(state: "failed", failure_reason: "could_not_process")
      expect_return_booked
    end

    it "books a payout that failed after it was reported as paid" do
      deliver("payout.paid")
      deliver("payout.failed")

      expect(payment.reload).to be_returned
      expect_return_booked
    end

    it "books a canceled payout" do
      deliver("payout.canceled")

      expect(payment.reload).to be_cancelled
      expect_return_booked
    end

    it "pays the returned money out as its own group, in the currency the account holds" do
      deliver("payout.failed")

      groups = StripePayoutProcessor.payout_groups(seller, seller.balances.where(state: "unpaid").to_a)

      expect(groups.map { |_, currency, rows| [currency, rows.sum(&:holding_amount_cents)] }).to contain_exactly(["sek", 0], ["eur", 89_00])
    end

    it "leaves the balances held while Stripe does not show the return yet" do
      allow(Stripe::Payout).to receive(:retrieve).with({ id: "po_1", expand: anything }, anything)
        .and_return(Stripe::Payout.construct_from(id: "po_1", balance_transaction: debit, failure_balance_transaction: nil))

      expect { deliver("payout.failed") }.to raise_error(/its return cannot be booked/)

      expect(payment.reload).to be_processing
      expect(balances.map { _1.reload.state }).to all(eq("processing"))
    end

    it "does not move the balances when the credits cannot be written" do
      allow(BalanceTransaction).to receive(:create!).and_raise(ActiveRecord::RecordInvalid)

      expect { deliver("payout.failed") }.to raise_error(ActiveRecord::RecordInvalid)

      expect(payment.reload).to be_processing
      expect(balances.map { _1.reload.state }).to all(eq("processing"))
      expect(Credit.count).to eq(0)
    end

    context "when the account was debited in a third currency" do
      let(:debit) { { currency: "usd", net: -105_00 } }

      it "refuses the event" do
        expect { deliver("payout.paid") }.to raise_error(/payout currency does not match payment/)
        expect(payment.reload).to be_processing
      end
    end

    context "when a converted payout does not name the payment" do
      let(:metadata) { {} }

      it "refuses the event" do
        payment

        expect { deliver("payout.paid") }.to raise_error(/payout currency does not match payment/)
      end
    end

    context "when Stripe did not convert the payout" do
      let(:payout_currency) { "sek" }

      it "only puts the balances back" do
        deliver("payout.failed")

        expect(ledger).to eq("sek" => [105_00, 1_000_00])
        expect(Credit.count).to eq(0)
        expect(Stripe::Payout).to have_received(:retrieve).once
      end
    end
  end

  describe "a payout settled by the stuck payout sync" do
    it "books a failed payout in the currency Stripe gave back" do
      payment.sync_with_payout_processor

      expect(payment.errors).to be_empty
      expect(payment.reload).to be_failed
      expect_return_booked
    end

    context "when it was canceled" do
      let(:status) { "canceled" }

      it "books the return" do
        payment.sync_with_payout_processor

        expect(payment.reload).to be_cancelled
        expect_return_booked
      end
    end

    context "when it was paid" do
      let(:status) { "paid" }

      it "completes it without reading a return" do
        payment.sync_with_payout_processor

        expect(payment.reload).to be_completed
        expect(Stripe::Payout).to have_received(:retrieve).once
      end
    end
  end

  it "books a reversed payout from the reversing payout" do
    payment.mark_completed!
    reversal = Stripe::Payout.construct_from(id: "po_reversal", currency: "eur", balance_transaction: { currency: "eur", net: 88_00 })

    StripePayoutProcessor.handle_stripe_event_payout_reversed(payment, reversal)

    expect(payment.reload).to have_attributes(state: "returned", processor_reversing_payout_id: "po_reversal")
    expect(ledger).to eq("sek" => [0, 0], "eur" => [105_00, 88_00])
  end

  it "books every returned part of a split payout and leaves the unsent part" do
    parts = %w[po_1 po_2].map { { "amount_cents" => 400_00, "stripe_payout_id" => _1, "state" => "sent" } } +
            [{ "amount_cents" => 200_00, "stripe_payout_id" => nil, "state" => "not_sent" }]
    payment.update!(was_created_in_split_mode: true, split_payments_info: parts)
    debit[:net] = -400_00
    returned[:net] = 35_00

    deliver("payout.failed")

    expect(payment.reload).to be_failed
    expect(ledger).to eq("sek" => [21_00, 200_00], "eur" => [84_00, 70_00])
  end

  it "moves the whole dollar amount of a payout in won, which Stripe counts without hundredths" do
    merchant_account.update!(currency: Currency::KRW)
    balances.zip([380, 620]).each { |balance, won| balance.update_columns(holding_currency: Currency::KRW, holding_amount_cents: won) }
    payment.update!(currency: Currency::KRW, amount_cents: 1_000_00)
    debit.merge!(currency: "krw", net: -1_000)

    deliver("payout.failed")

    expect(ledger).to eq("krw" => [0, 0], "eur" => [105_00, 89_00])
  end

  it "still records the exchange difference of the reversed internal transfer" do
    deliver("payout.failed")
    allow(Stripe::Charge).to receive(:retrieve)
      .and_return(Stripe::Charge.construct_from(id: "py_1", balance_transaction: { net: 100_00 }, refunds: [{ balance_transaction: "txn_refund" }]))
    allow(Stripe::BalanceTransaction).to receive(:retrieve).and_return(Stripe::BalanceTransaction.construct_from(net: -101_00))
    transfer = Stripe::Transfer.construct_from(id: "tr_1", destination: "acct_sek", destination_payment: "py_1")

    2.times { StripePayoutProcessor.create_credit_for_difference_from_reversed_internal_transfer(payment.reload, transfer) }

    expect(ledger).to eq("sek" => [0, -1_00], "eur" => [105_00, 89_00])
  end
end
