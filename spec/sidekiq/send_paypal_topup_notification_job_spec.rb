# frozen_string_literal: true

describe SendPaypalTopupNotificationJob do
  describe "#perform" do
    before do
      seller = create(:user)
      seller2 = create(:user)
      create(:balance, user: seller, merchant_account: create(:merchant_account_paypal, user: seller), amount_cents: 152_279_86)
      create(:balance, user: seller2, merchant_account: create(:merchant_account_paypal, user: seller2), amount_cents: 215_145_32)
      create(:payment, state: "completed", txn_id: "txn_id_1", processor_fee_cents: 1, user: seller)
      create(:payment, state: "completed", txn_id: "txn_id_2", processor_fee_cents: 2, user: seller2)

      allow(Rails.env).to receive(:production?).and_return(true)
      allow(PaypalPayoutProcessor).to receive(:current_paypal_balance_cents).and_return(125_000_00)
    end

    context "before Friday's PayPal payout" do
      around do |example|
        travel_to(Time.utc(2026, 9, 9, 14, 0, 0)) { example.run }
      end

      it "sends a notification with the required topup amount and sets redis key to true" do
        allow(PaypalPayoutProcessor).to receive(:topup_amount_in_transit).and_return(0)

        notification_msg = "PayPal balance needs to be $367,425.18 by Friday, September 11 to payout all creators.\n"\
                         "Current PayPal balance is $125,000.\n"\
                         "A top-up of $242,425.18 is needed."

        described_class.new.perform

        expect(InternalNotificationWorker).to have_enqueued_sidekiq_job("payments", "PayPal Top-up", notification_msg, "red")
        expect($redis.get(RedisKey.paypal_topup_needed)).to eq("true")
      end

      it "includes details of payout amount in transit in the notification" do
        allow(PaypalPayoutProcessor).to receive(:topup_amount_in_transit).and_return(100_000)

        notification_msg = "PayPal balance needs to be $367,425.18 by Friday, September 11 to payout all creators.\n"\
                         "Current PayPal balance is $125,000.\n"\
                         "Top-up amount in transit is $100,000.\n"\
                         "At least $142,425.18 is still unfunded even if the uncleared top-up clears. Check PayPal Activity before adding money."

        described_class.new.perform

        expect(InternalNotificationWorker).to have_enqueued_sidekiq_job("payments", "PayPal Top-up", notification_msg, "red")
      end

      it "keeps the healthcheck red when an in-transit topup may be counted in the balance" do
        allow(PaypalPayoutProcessor).to receive(:topup_amount_in_transit).and_return(300_000)

        notification_msg = "PayPal balance needs to be $367,425.18 by Friday, September 11 to payout all creators.\n"\
                         "Current PayPal balance is $125,000.\n"\
                         "Top-up amount in transit is $300,000.\n"\
                         "An uncleared top-up may not be available for Friday's payout. Check PayPal Activity before adding money."

        described_class.new.perform

        expect(InternalNotificationWorker).to have_enqueued_sidekiq_job("payments", "PayPal Top-up", notification_msg, "red")
        expect($redis.get(RedisKey.paypal_topup_needed)).to eq("true")
      end

      it "marks the healthcheck green when the current balance alone covers the payout" do
        allow(PaypalPayoutProcessor).to receive(:current_paypal_balance_cents).and_return(400_000_00)
        allow(PaypalPayoutProcessor).to receive(:topup_amount_in_transit).and_return(0)

        described_class.new.perform

        expect($redis.get(RedisKey.paypal_topup_needed)).to eq("false")
      end

      it "keeps the healthcheck red when PayPal cannot report in-transit topups" do
        allow(PaypalPayoutProcessor).to receive(:topup_amount_in_transit).and_raise("PayPal TransactionSearch failed")

        expect { described_class.new.perform }.to raise_error("PayPal TransactionSearch failed")
        expect($redis.get(RedisKey.paypal_topup_needed)).to eq("true")
        expect(InternalNotificationWorker.jobs.size).to eq(0)
      end

      context "when notify_only_if_topup_needed is true" do
        it "sends notification when topup is needed" do
          allow(PaypalPayoutProcessor).to receive(:topup_amount_in_transit).and_return(0)

          notification_msg = "PayPal balance needs to be $367,425.18 by Friday, September 11 to payout all creators.\n"\
                           "Current PayPal balance is $125,000.\n"\
                           "A top-up of $242,425.18 is needed."

          described_class.new.perform(true)

          expect(InternalNotificationWorker).to have_enqueued_sidekiq_job("payments", "PayPal Top-up", notification_msg, "red")
        end

        it "does not send notification when topup is not needed and sets redis key to false" do
          allow(PaypalPayoutProcessor).to receive(:current_paypal_balance_cents).and_return(400_000_00)
          allow(PaypalPayoutProcessor).to receive(:topup_amount_in_transit).and_return(0)

          described_class.new.perform(true)

          expect(InternalNotificationWorker.jobs.size).to eq(0)
          expect($redis.get(RedisKey.paypal_topup_needed)).to eq("false")
        end
      end
    end

    context "after Friday's PayPal payout has run" do
      around do |example|
        travel_to(Time.utc(2026, 9, 11, 14, 0, 0)) { example.run }
      end

      it "names next Friday, not today" do
        allow(PaypalPayoutProcessor).to receive(:topup_amount_in_transit).and_return(0)

        described_class.new.perform

        expect(InternalNotificationWorker.jobs.size).to eq(1)
        expect(InternalNotificationWorker.jobs.first["args"][2]).to include("by Friday, September 18")
        expect(InternalNotificationWorker.jobs.first["args"][2]).not_to include("by Friday, September 11")
      end
    end
  end
end
