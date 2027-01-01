# frozen_string_literal: true

describe SendPaymentReminderWorker do
  it "runs on the long queue, whose workers deploys do not restart" do
    expect(described_class.sidekiq_options).to include("queue" => :long, "lock" => :until_executed)
  end

  describe "perform" do
    before do
      @user = create(:user, payment_address: nil)
      @balance = create(:balance, user: @user, amount_cents: 10_000)
    end

    it "notifies users to update payment information" do
      expect do
        described_class.new.perform
      end.to have_enqueued_mail(ContactingCreatorMailer, :remind).with(@user.id)
    end

    it "notifies users whose saved payout address was cleared" do
      @user.update!(payment_address: "")

      expect do
        described_class.new.perform
      end.to have_enqueued_mail(ContactingCreatorMailer, :remind).with(@user.id)
    end

    it "does not notify users whose balance is below the payout minimum" do
      @balance.update!(amount_cents: 9_999)

      expect do
        described_class.new.perform
      end.not_to have_enqueued_mail(ContactingCreatorMailer, :remind).with(@user.id)
    end

    it "does not notify users whose balance is below the higher payout threshold they chose" do
      @user.update!(payout_threshold_cents: 20_000)

      expect do
        described_class.new.perform
      end.not_to have_enqueued_mail(ContactingCreatorMailer, :remind).with(@user.id)

      create(:balance, user: @user, amount_cents: 10_000, date: 1.day.ago)
      expect do
        described_class.new.perform
      end.to have_enqueued_mail(ContactingCreatorMailer, :remind).with(@user.id)
    end

    it "uses the seller's local payout minimum when it is lower than the standard one" do
      Feature.activate_user(:local_payout_minimums, @user)
      create(:user_compliance_info, user: @user, country: "Taiwan")
      minimum_cents = @user.reload.minimum_payout_amount_cents
      expect(minimum_cents).to be_between(1_001, 9_999)

      @balance.update!(amount_cents: minimum_cents - 1)
      expect do
        described_class.new.perform
      end.not_to have_enqueued_mail(ContactingCreatorMailer, :remind).with(@user.id)

      @balance.update!(amount_cents: minimum_cents)
      expect do
        described_class.new.perform
      end.to have_enqueued_mail(ContactingCreatorMailer, :remind).with(@user.id)
    end

    it "reminds a seller once when it runs again in the same month" do
      travel_to(Time.utc(2027, 1, 1, 15)) do
        expect do
          2.times { described_class.new.perform }
        end.to have_enqueued_mail(ContactingCreatorMailer, :remind).with(@user.id).once
      end

      travel_to(Time.utc(2027, 1, 2, 0, 30)) do
        expect do
          described_class.new.perform
        end.not_to have_enqueued_mail(ContactingCreatorMailer, :remind)
      end
    end

    it "reminds the sellers an interrupted run did not reach" do
      travel_to(Time.utc(2027, 1, 1, 15)) do
        described_class.new.perform
        other_user = create(:user, payment_address: nil)
        create(:balance, user: other_user, amount_cents: 10_000)

        expect do
          described_class.new.perform
        end.to have_enqueued_mail(ContactingCreatorMailer, :remind).with(other_user.id).once
        expect(LifecycleEmailDelivery.where(kind: "payment_reminder").pluck(:user_id)).to contain_exactly(@user.id, other_user.id)
      end
    end

    it "reminds the seller again the next month, also after a short February" do
      [Time.utc(2027, 1, 1, 15), Time.utc(2027, 2, 1, 15), Time.utc(2027, 3, 1, 15)].each do |time|
        travel_to(time) do
          expect do
            described_class.new.perform
          end.to have_enqueued_mail(ContactingCreatorMailer, :remind).with(@user.id).once
        end
      end
    end

    it "does not remind a seller whom an overlapping run recorded first" do
      LifecycleEmailDelivery.record!(user_id: @user.id, kind: "payment_reminder")
      allow(LifecycleEmailDelivery).to receive(:sent_this_month?).and_return(false)

      expect do
        described_class.new.perform
      end.not_to have_enqueued_mail(ContactingCreatorMailer, :remind)
    end

    it "does not notify the user to update payment information if they have an active stripe connect account" do
      create(:merchant_account_stripe_connect, user: @user)
      expect do
        described_class.new.perform
      end.not_to have_enqueued_mail(ContactingCreatorMailer, :remind).with(@user.id)

      @user.stripe_connect_account.mark_deleted!
      expect do
        described_class.new.perform
      end.to have_enqueued_mail(ContactingCreatorMailer, :remind).with(@user.id)
    end

    it "does not notify the user to update payment information if they have an active paypal connect account" do
      create(:merchant_account_paypal, user: @user)
      expect do
        described_class.new.perform
      end.not_to have_enqueued_mail(ContactingCreatorMailer, :remind).with(@user.id)

      @user.paypal_connect_account.mark_deleted!
      expect do
        described_class.new.perform
      end.to have_enqueued_mail(ContactingCreatorMailer, :remind).with(@user.id)
    end

    it "does not notify the user to update payment information if they have an active bank account" do
      create(:ach_account, user: @user)
      expect do
        described_class.new.perform
      end.not_to have_enqueued_mail(ContactingCreatorMailer, :remind).with(@user.id)

      @user.active_bank_account.mark_deleted!
      expect do
        described_class.new.perform
      end.to have_enqueued_mail(ContactingCreatorMailer, :remind).with(@user.id)
    end
  end
end
