# frozen_string_literal: true

require "spec_helper"

describe UserSignupMailer do
  it "includes RescueSmtpErrors" do
    expect(described_class).to include(RescueSmtpErrors)
  end

  describe "#confirmation_instructions" do
    before do
      user = create(:user)
      @mail = described_class.confirmation_instructions(user, {})
    end

    it "sets the correct headers" do
      expect(@mail.subject).to eq "Confirmation instructions"
      expect(@mail.from).to eq [ApplicationMailer::NOREPLY_EMAIL]
      expect(@mail.reply_to).to eq [ApplicationMailer::NOREPLY_EMAIL]
    end

    it "includes the notification message" do
      expect(@mail.body).to include("Confirm your email address")
      expect(@mail.body).to include("Please confirm your account by clicking the button below.")
      expect(@mail.body).to include("If you didn't request this, please ignore this email. You won't get another one!")
    end
  end

  describe "#confirmation_instructions starter guide link" do
    it "links new accounts to the first $5 product guide" do
      mail = described_class.confirmation_instructions(create(:user), {})
      expect(mail.body.encoded).to include("https://gumroad.com/help/article/361-your-first-5-dollar-product")
    end

    it "points an account created from a receipt at the library instead of the selling guide" do
      mail = described_class.confirmation_instructions(create(:user, buyer_signup: true), {})
      expect(mail.body.encoded).to include("you can find your purchases in your")
      expect(mail.body.encoded).to include(Rails.application.routes.url_helpers.library_path)
      expect(mail.body.encoded).not_to include("361-your-first-5-dollar-product")
    end

    it "leaves both links out when a receipt account confirms a new email address" do
      user = create(:user, buyer_signup: true)
      user.update_column(:unconfirmed_email, "new@example.com")
      mail = described_class.confirmation_instructions(user, {})
      expect(mail.body.encoded).not_to include("you can find your purchases in your")
      expect(mail.body.encoded).not_to include("361-your-first-5-dollar-product")
    end

    it "leaves the guide out when an existing account confirms a new email address" do
      user = create(:user)
      user.update_column(:unconfirmed_email, "new@example.com")
      mail = described_class.confirmation_instructions(user, {})
      expect(mail.body.encoded).not_to include("361-your-first-5-dollar-product")
    end
  end

  describe "#reset_password_instructions" do
    it "links to the reset page without mentioning a suspension" do
      mail = described_class.reset_password_instructions(create(:user), "reset-token")

      expect(mail.body.encoded).to include("reset_password_token=reset-token")
      expect(mail.body.encoded).not_to include("Your account is suspended")
    end

    it "links a suspended user to the reset page and says the suspension stays" do
      user = create(:user, user_risk_state: "suspended_for_tos_violation")
      mail = described_class.reset_password_instructions(user, "reset-token")

      expect(mail.body.encoded).to include("reset_password_token=reset-token")
      expect(mail.body.encoded).to include("Changing your password does not lift the suspension.")
    end
  end

  describe "#email_changed" do
    before do
      @user = create(:user, email: "original@example.com", unconfirmed_email: "new@example.com")
      @mail = described_class.email_changed(@user)
    end

    it "sets the correct headers" do
      expect(@mail.subject).to eq "Security alert: Your Gumroad account email is being changed"
      expect(@mail.from).to eq [ApplicationMailer::NOREPLY_EMAIL]
      expect(@mail.reply_to).to eq [ApplicationMailer::NOREPLY_EMAIL]
    end

    it "includes the notification message" do
      expect(@mail.body).to include("Your Gumroad account email is being changed")
      expect(@mail.body).to include("We're contacting you to notify that your Gumroad account email is being changed from original@example.com to new@example.com.")
      expect(@mail.body).to include("If you did not make this change, please contact support immediately by replying to this email.")
      expect(@mail.body).to include("User ID: #{@user.external_id}")
    end

    context "when the change was applied and auto-confirmed before the mail renders (e.g. Google OAuth email sync)" do
      before do
        # In this flow the record already holds the new address and
        # unconfirmed_email is nil at render time. Devise passes the old
        # address as the `to:` option, so the mailer must use that instead of
        # reading mutable state off the record.
        @user = create(:user, email: "new@example.com", unconfirmed_email: nil)
        @mail = described_class.email_changed(@user, to: "original@example.com")
      end

      it "renders the old and new addresses correctly" do
        expect(@mail.to).to eq ["original@example.com"]
        expect(@mail.body).to include("changed from original@example.com to new@example.com.")
      end
    end
  end

  describe "#reset_password_instructions" do
    before do
      user = create(:user)
      @mail = described_class.reset_password_instructions(user, {})
    end

    it "sets the correct headers" do
      expect(@mail.subject).to eq "Reset password instructions"
      expect(@mail.from).to eq [ApplicationMailer::NOREPLY_EMAIL]
      expect(@mail.reply_to).to eq [ApplicationMailer::NOREPLY_EMAIL]
    end

    it "includes the notification message" do
      expect(@mail.body).to include("Forgotten password request")
      expect(@mail.body).to include("It seems you forgot the password for your Gumroad account. You can change your password by clicking the button below:")
      expect(@mail.body).to include("If you didn't request this, please ignore this email. You won't get another one!")
    end
  end
end
