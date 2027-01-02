# frozen_string_literal: true

require "spec_helper"

describe AzerbaijanBankAccount do
  describe "#bank_account_type" do
    it "returns AZ" do
      expect(create(:azerbaijan_bank_account).bank_account_type).to eq("AZ")
    end
  end

  describe "#country" do
    it "returns AZ" do
      expect(create(:azerbaijan_bank_account).country).to eq("AZ")
    end
  end

  describe "#currency" do
    it "returns azn" do
      expect(create(:azerbaijan_bank_account).currency).to eq("azn")
    end
  end

  describe "#routing_number" do
    it "returns valid for 6 digits with hyphen after 3" do
      ba = create(:azerbaijan_bank_account)
      expect(ba).to be_valid
      expect(ba.routing_number).to eq("200004-200004")
    end
  end

  describe "#account_number_visual" do
    it "returns the visual account number without a country prefix" do
      expect(create(:azerbaijan_bank_account, account_number_last_four: "7890").account_number_visual).to eq("******7890")
    end
  end

  describe "#validate_bank_code" do
    it "allows 6 digits only" do
      expect(build(:azerbaijan_bank_account, bank_code: "200004")).to be_valid
      expect(build(:azerbaijan_bank_account, bank_code: "12345")).not_to be_valid
      expect(build(:azerbaijan_bank_account, bank_code: "1234567")).not_to be_valid
      expect(build(:azerbaijan_bank_account, bank_code: "ABCDEF")).not_to be_valid
    end
  end

  describe "#validate_branch_code" do
    it "allows 6 digits only" do
      expect(build(:azerbaijan_bank_account, branch_code: "123456")).to be_valid
      expect(build(:azerbaijan_bank_account, branch_code: "12345")).not_to be_valid
      expect(build(:azerbaijan_bank_account, branch_code: "1234567")).not_to be_valid
      expect(build(:azerbaijan_bank_account, branch_code: "ABCDEF")).not_to be_valid
    end
  end

  describe "copied example bank code" do
    it "refuses a new account with 123456" do
      account = build(:azerbaijan_bank_account, bank_code: "123456")

      expect(account).not_to be_valid
      expect(account.errors.full_messages.to_sentence).to eq("Enter the 6-digit code of your own bank.")
    end

    it "refuses the copied value with a trailing newline, which the format regex would accept" do
      account = build(:azerbaijan_bank_account, bank_code: "123456\n")

      expect(account).not_to be_valid
      expect(account.errors.full_messages.to_sentence).to eq("Enter the 6-digit code of your own bank.")
    end

    it "does not block saving a stored row whose bank code is unchanged" do
      account = create(:azerbaijan_bank_account)
      account.update_column(:bank_number, "123456")

      expect(account.reload.update(account_holder_full_name: "Renamed Creator")).to be(true)
    end
  end

  describe "copied example branch code" do
    it "refuses a new account with 234567" do
      account = build(:azerbaijan_bank_account, branch_code: "234567")

      expect(account).not_to be_valid
      expect(account.errors.full_messages.to_sentence).to eq("Enter the 6-digit branch code of your own bank branch.")
    end

    it "refuses the copied value with a trailing newline, which the format regex would accept" do
      account = build(:azerbaijan_bank_account, branch_code: "234567\n")

      expect(account).not_to be_valid
      expect(account.errors.full_messages.to_sentence).to eq("Enter the 6-digit branch code of your own bank branch.")
    end

    it "does not block saving a stored row whose branch code is unchanged" do
      account = create(:azerbaijan_bank_account)
      account.update_column(:branch_code, "234567")

      expect(account.reload.update(account_holder_full_name: "Renamed Creator")).to be(true)
    end
  end

  describe "an IBAN at the central bank" do
    let(:message) { "That IBAN belongs to someone else, such as a bank or company. Enter the IBAN of a bank account in your name." }

    it "refuses a bank's own correspondent account" do
      ["AZ37NABZ01350100000000001944", "AZ03NABZ01350100000000002944", "az46nabz01350100000000015944"].each do |account_number|
        account = build(:azerbaijan_bank_account, account_number:)

        expect(account).not_to be_valid
        expect(account.errors.full_messages).to eq([message])
      end
    end

    it "accepts an IBAN at another bank that contains the same letters later on" do
      expect(build(:azerbaijan_bank_account, account_number: "AZ77ADJENABZ5678901234567890")).to be_valid
    end

    it "still saves a stored row that already holds one" do
      account = create(:azerbaijan_bank_account)
      account.update_column(:account_number, "AZ03NABZ01350100000000002944")
      account.account_holder_full_name = "Renamed"

      expect(account).to be_valid
    end

    it "does not identify the sellers who share it" do
      accounts = create_list(:azerbaijan_bank_account, 2, stripe_fingerprint: "central_bank")
      accounts.each { _1.update_column(:account_number, "AZ03NABZ01350100000000002944") }

      expect(accounts.first.user.bank_accounts.identifying_stripe_fingerprints).to be_empty
      expect(BankAccount.user_ids_identified_by(["central_bank"])).to be_empty
    end

    it "excludes grouped central bank IBANs from both sides of a fingerprint match" do
      account = create(:azerbaijan_bank_account, stripe_fingerprint: "grouped_iban")
      account.update_column(:account_number, "AZ37 NABZ 0135 0100 0000 0000 1944")

      expect(account.user.bank_accounts.identifying_stripe_fingerprints).to be_empty
      expect(BankAccount.user_ids_identified_by(["grouped_iban"])).to be_empty
    end

    it "still identifies sellers who share an ordinary IBAN" do
      accounts = create_list(:azerbaijan_bank_account, 2, stripe_fingerprint: "ordinary")

      expect(accounts.first.user.bank_accounts.identifying_stripe_fingerprints).to eq(["ordinary"])
      expect(BankAccount.user_ids_identified_by(["ordinary"])).to match_array(accounts.map(&:user_id))
    end

    it "neither flags, suspends nor releases another seller through it" do
      suspended, flaggable, cascaded = create_list(:azerbaijan_bank_account, 3, stripe_fingerprint: "central_bank")
        .each { _1.update_column(:account_number, "AZ03NABZ01350100000000002944") }.map(&:user)
      suspended.suspend_for_fraud!(author_name: "admin", content: "reviewed")
      cascaded.suspend_for_fraud!(author_name: "suspend_sellers_other_accounts", content: "cascade")

      CheckPaymentAddressWorker.new.perform(flaggable.id)
      expect(flaggable.reload.flagged?).to be(false)

      SuspendAccountsWithPaymentAddressWorker.new.perform(suspended.id)
      expect(flaggable.reload.suspended?).to be(false)

      suspended.mark_compliant!(author_name: "admin", clear_suspension: true)
      expect(cascaded.reload).to be_suspended
    end
  end
end
