# frozen_string_literal: true

describe CheckPaymentAddressWorker do
  describe "payment address checks" do
    before do
      @previously_banned_user = create(:user, user_risk_state: "suspended_for_fraud", payment_address: "tuhins@gmail.com")
      @blocked_email_object = PlatformBlock.add!(object_type: PlatformBlock::TYPES[:email], object_value: "fraudulent_email@zombo.com")
    end

    it "does not flag the user for fraud if there are no other banned users with the same payment address" do
      @user = create(:user, payment_address: "cleanuser@gmail.com")

      CheckPaymentAddressWorker.new.perform(@user.id)

      expect(@user.reload.flagged?).to be(false)
    end

    it "flags the user for fraud if there are other banned users with the same payment address" do
      @user = create(:user, payment_address: "tuhins@gmail.com")

      CheckPaymentAddressWorker.new.perform(@user.id)

      expect(@user.reload.flagged?).to be(true)
    end

    it "flags the user for fraud if a blocked email object exists for their payment address" do
      @user = create(:user, payment_address: "fraudulent_email@zombo.com")

      CheckPaymentAddressWorker.new.perform(@user.id)

      expect(@user.reload.flagged?).to be(true)
    end
  end

  describe "stripe fingerprint checks" do
    it "does not flag the user for fraud if there are no suspended users with the same stripe fingerprint" do
      user = create(:user)
      create(:ach_account, user:, stripe_fingerprint: "clean_fingerprint")

      other_user = create(:user)
      create(:ach_account, user: other_user, stripe_fingerprint: "different_fingerprint")

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(false)
    end

    it "flags the user for fraud if a suspended user has the same stripe fingerprint" do
      suspended_user = create(:user, user_risk_state: "suspended_for_fraud")
      create(:ach_account, user: suspended_user, stripe_fingerprint: "same_fingerprint_123")

      user = create(:user)
      create(:ach_account, user:, stripe_fingerprint: "same_fingerprint_123")

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(true)
    end

    it "flags the user for fraud if a suspended_for_tos_violation user has the same stripe fingerprint" do
      suspended_user = create(:user, user_risk_state: "suspended_for_tos_violation")
      create(:ach_account, user: suspended_user, stripe_fingerprint: "same_fingerprint_456")

      user = create(:user)
      create(:ach_account, user:, stripe_fingerprint: "same_fingerprint_456")

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(true)
    end

    it "flags the user for fraud if a blocked fingerprint object exists" do
      user = create(:user)
      create(:ach_account, user:, stripe_fingerprint: "blocked_fingerprint")
      PlatformBlock.add!(object_type: PlatformBlock::TYPES[:charge_processor_fingerprint], object_value: "blocked_fingerprint")

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(true)
    end

    it "flags the user even if the suspended user's bank account is deleted (fraud history is preserved)" do
      suspended_user = create(:user, user_risk_state: "suspended_for_fraud")
      bank_account = create(:ach_account, user: suspended_user, stripe_fingerprint: "same_fingerprint_789")
      bank_account.mark_deleted!

      user = create(:user)
      create(:ach_account, user:, stripe_fingerprint: "same_fingerprint_789")

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(true)
    end

    it "does not flag if the new user's bank account is deleted" do
      suspended_user = create(:user, user_risk_state: "suspended_for_fraud")
      create(:ach_account, user: suspended_user, stripe_fingerprint: "same_fingerprint_abc")

      user = create(:user)
      bank_account = create(:ach_account, user:, stripe_fingerprint: "same_fingerprint_abc")
      bank_account.mark_deleted!

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(false)
    end

    it "does not flag a user who only shares the form's example account number" do
      suspended_user = create(:user, user_risk_state: "suspended_for_fraud")
      create(:ach_account, user: suspended_user, account_number: "1234567890", stripe_fingerprint: "example_fingerprint")
      user = create(:user)
      create(:ach_account, user:, account_number: "1234567890", stripe_fingerprint: "example_fingerprint")
      PlatformBlock.add!(object_type: PlatformBlock::TYPES[:charge_processor_fingerprint], object_value: "example_fingerprint")

      described_class.new.perform(user.id)

      expect(user.reload.flagged?).to be(false)
    end

    it "does not flag a user whose fingerprint only matches a suspended seller's example account number" do
      create(:ach_account, user: create(:user, user_risk_state: "suspended_for_fraud"), account_number: "1234567890", stripe_fingerprint: "shared_fingerprint")
      user = create(:user)
      create(:ach_account, user:, account_number: "01234567890", stripe_fingerprint: "shared_fingerprint")

      described_class.new.perform(user.id)

      expect(user.reload.flagged?).to be(false)
    end

    it "does not flag if stripe fingerprint is blank" do
      user = create(:user)
      create(:ach_account, user:, stripe_fingerprint: nil)

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(false)
    end

    it "checks all fingerprints when new user has multiple bank accounts" do
      suspended_user = create(:user, user_risk_state: "suspended_for_fraud")
      create(:ach_account, user: suspended_user, stripe_fingerprint: "fraud_fingerprint")

      user = create(:user)
      create(:ach_account, user:, stripe_fingerprint: "clean_fingerprint")
      create(:ach_account, user:, stripe_fingerprint: "fraud_fingerprint")

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(true)
    end

    it "flags if any of the user's fingerprints is blocked" do
      user = create(:user)
      create(:ach_account, user:, stripe_fingerprint: "clean_fingerprint")
      create(:ach_account, user:, stripe_fingerprint: "blocked_fingerprint_xyz")
      PlatformBlock.add!(object_type: PlatformBlock::TYPES[:charge_processor_fingerprint], object_value: "blocked_fingerprint_xyz")

      CheckPaymentAddressWorker.new.perform(user.id)

      expect(user.reload.flagged?).to be(true)
    end
  end

  describe "edge cases" do
    it "does not flag the user if they cannot be flagged for fraud" do
      suspended_user = create(:user, user_risk_state: "suspended_for_fraud")
      create(:ach_account, user: suspended_user, stripe_fingerprint: "same_fingerprint")

      already_flagged_user = create(:user, user_risk_state: "flagged_for_fraud")
      create(:ach_account, user: already_flagged_user, stripe_fingerprint: "same_fingerprint")

      CheckPaymentAddressWorker.new.perform(already_flagged_user.id)

      expect(already_flagged_user.reload.user_risk_state).to eq("flagged_for_fraud")
    end

    it "does not raise error if user is not found" do
      expect { CheckPaymentAddressWorker.new.perform(999999999) }.not_to raise_error
    end
  end
end
