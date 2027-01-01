# frozen_string_literal: true

describe SendPaymentReminderWorker do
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
