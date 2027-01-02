# frozen_string_literal: true

require "spec_helper"

describe BankAccount do
  describe "example bank codes" do
    let(:message) { "That is the form's example, not a real code. Enter your own bank's SWIFT / BIC code." }

    before { allow(Stripe).to receive(:api_key).and_return("sk_live_dummy") }

    it "refuses every form example Stripe rejects in live mode" do
      expect(BankAccount::EXAMPLE_BANK_CODES.size).to eq(37)

      BankAccount::EXAMPLE_BANK_CODES.each do |type, code|
        account = build(type.underscore.to_sym, bank_code: code)
        account.valid?
        expect(account.errors.full_messages).to include(message), type
      end
    end

    it "refuses a lowercase example, which Stripe receives uppercased" do
      account = build(:taiwan_bank_account, bank_code: "aaaatwtxxxx")
      account.valid?
      expect(account.errors.full_messages).to include(message)

      account = build(:taiwan_bank_account, bank_code: " aaaatwtxxxx ")
      account.valid?
      expect(account.errors.full_messages).to include(message)
    end

    it "accepts the example in Stripe test mode, which takes it" do
      allow(Stripe).to receive(:api_key).and_return("sk_test_dummy")
      expect(build(:algeria_bank_account, bank_code: "AAAADZDZXXX")).to be_valid
    end

    it "accepts a real bank code" do
      expect(build(:algeria_bank_account, bank_code: "EPALDZAL", account_number: "00001234567890123457")).to be_valid
    end

    it "still saves a stored row that already holds the example" do
      account = create(:algeria_bank_account, bank_code: "EPALDZAL", account_number: "00001234567890123457")
      account.update_column(:bank_number, "AAAADZDZXXX")
      account.account_holder_full_name = "Renamed"
      expect(account).to be_valid
    end
  end

  describe "example account numbers" do
    let(:message) { "That is the form's example, not a real account number. Enter your own account number." }

    before { allow(Stripe).to receive(:api_key).and_return("sk_live_dummy") }

    it "lists every example the payout form shows" do
      source = File.read(Rails.root.join("app/javascript/utils/payoutAccountNumbers.ts"))
      hints = source[/COUNTRY_ACCOUNT_NUMBER_HINTS[^=]*= \{(.*?)\n\};/m, 1]
        .scan(/^  ([A-Z]{2}): \{\n    placeholder: "([^"]+)"/).to_h
      examples = BankAccount::EXAMPLE_ACCOUNT_NUMBERS.transform_keys { _1.constantize.new.country }

      expect(hints).not_to be_empty
      expect(examples).to eq(hints)

      form = File.read(Rails.root.join("app/javascript/components/Settings/PaymentsPage/BankAccountSection.tsx"))
      expect(form).to include(%(?? { placeholder: "#{BankAccount::GENERIC_EXAMPLE_ACCOUNT_NUMBER}" }))
    end

    it "refuses the country's example and the generic example" do
      [
        build(:morocco_bank_account, account_number: "MA64011519000001205000534921"),
        build(:vietnam_bank_account, account_number: "1234567890"),
      ].each do |account|
        account.valid?
        expect(account.errors.full_messages).to include(message), account.type
      end
    end

    it "accepts another country's example and an ordinary number" do
      expect(build(:vietnam_bank_account, account_number: "1234567").tap(&:valid?).errors.full_messages).not_to include(message)
      expect(build(:vietnam_bank_account, account_number: "000123456789").tap(&:valid?).errors.full_messages).not_to include(message)
    end

    it "accepts the example in Stripe test mode" do
      allow(Stripe).to receive(:api_key).and_return("sk_test_dummy")
      expect(build(:vietnam_bank_account, account_number: "1234567890")).to be_valid
    end

    it "still saves a stored row that already holds the example" do
      account = create(:vietnam_bank_account)
      account.update_column(:account_number, "1234567890")
      account.account_holder_full_name = "Renamed"
      expect(account).to be_valid
    end
  end

  describe "accounts that belong to someone else" do
    let(:message) { "That IBAN belongs to someone else, such as a bank or company. Enter the IBAN of a bank account in your name." }

    it "refuses the accounts in which Revolut, Aircash and Kapital Bank collect money for all customers" do
      [
        build(:swiss_bank_account, account_number: "CH3704835284238523000"),
        build(:swiss_bank_account, account_number: "ch37 0483 5284 2385 2300 0"),
        build(:european_bank_account, account_number: "HR5223400091511175097"),
        build(:azerbaijan_bank_account, account_number: "AZ71AIIB45010019442900005299"),
      ].each do |account|
        expect(account).not_to be_valid
        expect(account.errors.full_messages).to eq([message]), account.type
      end
    end

    it "refuses an account that is listed as a digest" do
      digest = OpenSSL::HMAC.hexdigest("SHA256", GlobalConfig.get("OBFUSCATE_IDS_CIPHER_KEY"), "account-number:BE68539007547034")
      stub_const("BankAccount::THIRD_PARTY_ACCOUNT_NUMBER_DIGESTS", [digest])

      ["BE68539007547034", "be68 5390 0754 7034"].each do |account_number|
        account = build(:european_bank_account, account_number:)

        expect(account).not_to be_valid
        expect(account.errors.full_messages).to eq([message])
      end
      expect(build(:european_bank_account, account_number: "BE71096123456769")).to be_valid
    end

    it "accepts a customer's own account at the same bank" do
      expect(build(:azerbaijan_bank_account, account_number: "AZ92AIIB45010019442900005298")).to be_valid
    end

    it "still saves a stored row that already holds one" do
      account = create(:european_bank_account)
      account.update_column(:account_number, "HR5223400091511175097")
      account.account_holder_full_name = "Renamed"

      expect(account).to be_valid
    end

    it "does not identify the sellers who share one" do
      accounts = create_list(:swiss_bank_account, 2, stripe_fingerprint: "revolut")
      accounts.each { _1.update_column(:account_number, "CH3704835284238523000") }

      expect(accounts.first.user.bank_accounts.identifying_stripe_fingerprints).to be_empty
      expect(described_class.user_ids_identified_by(["revolut"])).to be_empty
    end

    it "accepts a debit card, which has no account number" do
      expect(CardBankAccount.new).not_to be_third_party_account_number
    end

    it "reads a stored number that holds raw bytes" do
      account = create(:ach_account)
      account.update_column(:account_number, "1234\xC2\xA05678".b)

      expect(account.reload).not_to be_third_party_account_number
    end
  end

  describe ".identifying_stripe_fingerprints" do
    it "returns each fingerprint once, without blanks, example numbers or other users' banks" do
      user = create(:user)
      2.times { create(:ach_account, user:, stripe_fingerprint: "real") }
      create(:ach_account, user:, stripe_fingerprint: nil)
      create(:vietnam_bank_account, user:, account_number: "1234567890", stripe_fingerprint: "example")
      create(:ach_account, stripe_fingerprint: "other_user")

      expect(user.bank_accounts.identifying_stripe_fingerprints).to eq(["real"])
    end
  end

  describe ".user_ids_identified_by" do
    it "leaves out a row that holds the example, even when the other number pads to the same Stripe account" do
      example = create(:vietnam_bank_account, account_number: "1234567890", stripe_fingerprint: "shared")
      padded = create(:vietnam_bank_account, account_number: "01234567890", stripe_fingerprint: "shared")
      create(:vietnam_bank_account, stripe_fingerprint: "other")

      expect(described_class.user_ids_identified_by(["shared"])).to eq([padded.user_id])
      expect(described_class.where.not(user_id: padded.user_id).user_ids_identified_by(["shared"])).to be_empty
      expect(example).to be_example_account_number
    end
  end

  describe "routing_number" do
    let(:australian_bank_account) { build(:australian_bank_account) }

    it "returns the decrypted account number" do
      expect(australian_bank_account.send(:account_number_decrypted)).to eq("1234567")
    end
  end

  describe "#stripe_external_account_routing_number" do
    it "leaves a numeric routing code unchanged" do
      expect(build(:indonesia_bank_account, bank_code: "008").stripe_external_account_routing_number).to eq("008")
    end

    it "upcases a lowercase code without changing the stored bank number" do
      ba = build(:morocco_bank_account, bank_code: "cihmmamc")

      expect(ba.stripe_external_account_routing_number).to eq("CIHMMAMC")
      expect(ba.bank_number).to eq("cihmmamc")
    end
  end

  describe "#supports_instant_payouts?" do
    let(:bank_account) { create(:ach_account) }

    context "when stripe connect and external account IDs are not present" do
      it "returns false" do
        expect(bank_account.supports_instant_payouts?).to be false
      end
    end

    context "when stripe connect and external account IDs are present" do
      before do
        bank_account.update!(
          stripe_connect_account_id: "acct_123",
          stripe_external_account_id: "ba_456"
        )
      end

      context "when external account supports instant payouts" do
        before do
          external_account = double(available_payout_methods: ["instant"])
          allow(Stripe::Account).to receive(:retrieve_external_account)
            .with("acct_123", "ba_456")
            .and_return(external_account)
        end

        it "returns true" do
          expect(bank_account.supports_instant_payouts?).to be true
        end
      end

      context "when external account does not support instant payouts" do
        before do
          external_account = double(available_payout_methods: ["standard"])
          allow(Stripe::Account).to receive(:retrieve_external_account)
            .with("acct_123", "ba_456")
            .and_return(external_account)
        end

        it "returns false" do
          expect(bank_account.supports_instant_payouts?).to be false
        end
      end

      context "when stripe API call fails" do
        before do
          allow(Stripe::Account).to receive(:retrieve_external_account)
            .and_raise(Stripe::StripeError.new)
        end

        it "returns false" do
          expect(bank_account.supports_instant_payouts?).to be false
        end

        it "notifies the error tracker" do
          expect(ErrorNotifier).to receive(:notify)
          bank_account.supports_instant_payouts?
        end
      end

      context "when stripe says the bank account has been deleted" do
        before do
          allow(Stripe::Account).to receive(:retrieve_external_account)
            .and_raise(Stripe::InvalidRequestError.new("The bank account ba_xxx has been deleted and can no longer be used.", "external_account"))
        end

        it "returns false" do
          expect(bank_account.supports_instant_payouts?).to be false
        end

        it "does not notify the error tracker" do
          expect(ErrorNotifier).not_to receive(:notify)
          bank_account.supports_instant_payouts?
        end
      end

      context "when stripe says the external account does not exist" do
        before do
          allow(Stripe::Account).to receive(:retrieve_external_account)
            .and_raise(Stripe::InvalidRequestError.new("No such external account: 'ba_456'", "external_account"))
        end

        it "returns false" do
          expect(bank_account.supports_instant_payouts?).to be false
        end

        it "does not notify the error tracker" do
          expect(ErrorNotifier).not_to receive(:notify)
          bank_account.supports_instant_payouts?
        end
      end
    end
  end

  describe "#routing_field_descriptions" do
    it "names both halves for a country that collects a bank code and a branch code" do
      bank_account = build(:uzbekistan_bank_account, bank_code: "JSCLUZ22XXX", branch_code: "00401")

      expect(bank_account.routing_field_descriptions).to eq(["bank code JSCLUZ22XXX", "branch code 00401"])
    end

    it "uses the label the form shows rather than the underlying column name" do
      bank_account = build(:canadian_bank_account, institution_number: "003", transit_number: "12345")

      expect(bank_account.routing_field_descriptions).to eq(["transit number 12345", "institution number 003"])
    end

    it "describes a column reached under two labels only once, under the label the form shows" do
      # Canada is the only shape where two labels resolve to one column: transit_number aliases
      # branch_code, which is also a label in its own right. Without the dedupe the seller is told
      # their transit number and their "branch code" — the same value, named twice.
      bank_account = build(:canadian_bank_account, institution_number: "003", transit_number: "12345")

      expect(bank_account.routing_field_descriptions.grep(/12345/).size).to eq(1)
      expect(bank_account.routing_field_descriptions).to_not include("branch code 12345")
    end

    it "falls back to the routing number for a country that collects a single unlabelled value" do
      bank_account = build(:ach_account, routing_number: "110000000")

      expect(bank_account.routing_field_descriptions).to eq(["routing number 110000000"])
    end
  end

  describe "#has_separate_branch_code?" do
    it "is true when the seller filled in a bank code and a branch code" do
      expect(build(:uzbekistan_bank_account, bank_code: "JSCLUZ22XXX", branch_code: "00401")).to have_separate_branch_code
    end

    it "is true for Hong Kong, which calls the first half a clearing code" do
      # No HK factory exists; the attributes are what the payout form collects.
      expect(HongKongBankAccount.new(clearing_code: "004", branch_code: "888")).to have_separate_branch_code
    end

    it "is false when the country collects one value" do
      expect(build(:ach_account)).not_to have_separate_branch_code
    end
  end
end
