# frozen_string_literal: true

require "spec_helper"

describe IbanBankAccount do
  describe "#stripe_external_account_country" do
    it "returns the IBAN's country prefix when it differs from the account country and is in SEPA" do
      bank_account = build(:bulgaria_bank_account, account_number: "LT121000011101001000")
      expect(bank_account.stripe_external_account_country).to eq("LT")
    end

    it "returns the account's home country when the IBAN matches it" do
      bank_account = build(:bulgaria_bank_account, account_number: "BG80BNBG96611020345678")
      expect(bank_account.stripe_external_account_country).to eq("BG")
    end

    it "returns the account's home country when the IBAN prefix is non-SEPA" do
      bank_account = build(:bulgaria_bank_account, account_number: "SA0380000000608010167519")
      expect(bank_account.stripe_external_account_country).to eq("BG")
    end

    it "handles non-EUR home currency accounts (Denmark with Lithuanian IBAN)" do
      bank_account = build(:denmark_bank_account, account_number: "LT121000011101001000")
      expect(bank_account.stripe_external_account_country).to eq("LT")
    end
  end

  describe "#stripe_external_account_currency" do
    it "returns 'eur' when the IBAN is cross-border within SEPA" do
      bank_account = build(:denmark_bank_account, account_number: "LT121000011101001000")
      expect(bank_account.stripe_external_account_currency).to eq("eur")
    end

    it "returns the account's home currency when the IBAN matches the home country" do
      bank_account = build(:denmark_bank_account, account_number: "DK5000400440116243")
      expect(bank_account.stripe_external_account_currency).to eq("dkk")
    end

    it "returns the account's home currency when the IBAN prefix is non-SEPA" do
      bank_account = build(:denmark_bank_account, account_number: "SA0380000000608010167519")
      expect(bank_account.stripe_external_account_currency).to eq("dkk")
    end
  end

  describe "#stripe_external_account_routing_number" do
    it "returns nil when the IBAN is cross-border within SEPA, so a home-country BIC is not paired with a foreign IBAN" do
      bank_account = build(:san_marino_bank_account, account_number: "IT60X0542811101000000123456")
      expect(bank_account.stripe_external_account_routing_number).to be_nil
    end

    it "returns the account's routing_number when the IBAN matches the home country" do
      bank_account = build(:san_marino_bank_account, account_number: "SM86U0322509800000000270100")
      expect(bank_account.stripe_external_account_routing_number).to eq("AAAASMSMXXX")
    end

    it "upcases a lowercase routing_number on the home-country branch" do
      bank_account = build(:san_marino_bank_account, account_number: "SM86U0322509800000000270100", bank_code: "aaaasmsmxxx")
      expect(bank_account.stripe_external_account_routing_number).to eq("AAAASMSMXXX")
    end

    it "returns nil for SEPA models that have no routing_number, regardless of cross-border status" do
      expect(build(:bulgaria_bank_account, account_number: "LT121000011101001000").stripe_external_account_routing_number).to be_nil
      expect(build(:bulgaria_bank_account, account_number: "BG80BNBG96611020345678").stripe_external_account_routing_number).to be_nil
    end
  end

  describe "#account_number_visual" do
    it "does not put the account's home country on a cross-border SEPA IBAN" do
      bank_account = build(:czech_republic_bank_account, account_number: "LT121000011101001000", account_number_last_four: "1000")
      expect(bank_account.account_number_visual).to eq("******1000")
    end

    it "keeps the IBAN's own country on EuropeanBankAccount, whose country derives from the IBAN prefix" do
      bank_account = build(:european_bank_account, account_number: "LT121000011101001000", account_number_last_four: "1000")
      expect(bank_account.account_number_visual).to eq("LT******1000")
    end
  end

  describe "#validate_account_number" do
    before { allow(Rails.env).to receive(:production?).and_return(true) }

    it "accepts an IBAN whose country matches the account's home country" do
      expect(build(:bulgaria_bank_account, account_number: "BG80BNBG96611020345678")).to be_valid
    end

    it "accepts a cross-border IBAN within the SEPA zone" do
      expect(build(:bulgaria_bank_account, account_number: "LT121000011101001000")).to be_valid
      expect(build(:denmark_bank_account, account_number: "LT121000011101001000")).to be_valid
    end

    it "rejects an IBAN from a country outside the SEPA zone" do
      bank_account = build(:bulgaria_bank_account, account_number: "SA0380000000608010167519")
      expect(bank_account).not_to be_valid
      expect(bank_account.errors.full_messages.to_sentence).to eq("The account number is invalid.")
    end

    it "rejects IBANs from countries Stripe does not support (AD, VA)" do
      ad_account = build(:bulgaria_bank_account, account_number: "AD1400080001001234567890")
      expect(ad_account).not_to be_valid
      expect(ad_account.errors.full_messages.to_sentence).to eq("The account number is invalid.")

      va_account = build(:bulgaria_bank_account, account_number: "VA59001123000012345678")
      expect(va_account).not_to be_valid
      expect(va_account.errors.full_messages.to_sentence).to eq("The account number is invalid.")
    end

    it "rejects an IBAN with an invalid format" do
      bank_account = build(:bulgaria_bank_account, account_number: "BG12345")
      expect(bank_account).not_to be_valid
      expect(bank_account.errors.full_messages.to_sentence).to eq("The account number is invalid.")
    end

    it "accepts a structurally-valid IBAN whose bank/clearing code is absent from Ibandit's bundled registry (gumroad-private#775: Lunar Bank SE clearing range 9710)" do
      # Synthetic SE IBAN in Lunar Bank's clearing range 9710 (NOT a real account number).
      # It has the same property as the reported case: Ibandit::IBAN#valid? is false (the
      # clearing code is absent from the bundled SE registry) while valid_format? and
      # valid_check_digits? (mod-97) both pass. Stripe accepts such IBANs; the local
      # registry gap should not block the seller.
      bank_account = build(:sweden_bank_account, account_number: "SE1297100000000000000001")
      expect(bank_account).to be_valid
    end

    it "rejects a non-SEPA IBAN on EuropeanBankAccount, whose country derives from the IBAN prefix" do
      bank_account = build(:european_bank_account, account_number: "SA0380000000608010167519")
      expect(bank_account).not_to be_valid
      expect(bank_account.errors.full_messages.to_sentence).to eq("The account number is invalid.")
    end

    context "when the IBAN's country needs Stripe's recipient service agreement" do
      let(:user) { create(:user) }

      {
        "San Marino" => "SM86U0322509800000000270100",
        "Monaco" => "MC5810096180790123456789085",
        "Iceland" => "IS140159260076545510730339",
      }.each do |iban_country, iban|
        it "rejects an IBAN from #{iban_country} for a seller in Italy" do
          create(:user_compliance_info, user:, country: "Italy")
          bank_account = build(:european_bank_account, user:, account_number: iban)

          expect(bank_account).not_to be_valid
          expect(bank_account.errors.full_messages.to_sentence).to eq("We can't pay out to an IBAN from #{iban_country} on your account. Enter an IBAN from your own country instead.")
        end
      end

      it "rejects it on a home-country bank account class too" do
        create(:user_compliance_info, user:, country: "Denmark")
        expect(build(:denmark_bank_account, user:, account_number: "IS140159260076545510730339")).not_to be_valid
      end

      it "uses the business country of a business seller" do
        create(:user_compliance_info_business, user:, country: "San Marino", business_country: "Italy")
        expect(build(:european_bank_account, user:, account_number: "SM86U0322509800000000270100")).not_to be_valid
      end

      it "uses the existing Stripe account country even when the business has moved" do
        create(:user_compliance_info, user:, country: "San Marino")
        create(:merchant_account, user:, country: "IT")

        expect(build(:san_marino_bank_account, user:)).not_to be_valid
      end

      it "uses the recipient agreement of an existing Stripe account" do
        create(:user_compliance_info, user:, country: "Italy")
        create(:merchant_account, user:, country: "SM")

        expect(build(:san_marino_bank_account, user:)).to be_valid
      end

      it "does not rely on a business country that has not been saved" do
        create(:user_compliance_info, user:, country: "Italy")
        bank_account = build(:san_marino_bank_account, user:, legal_country_after_save: "SM")

        expect(bank_account).not_to be_valid
      end

      it "accepts it for a seller whose own country has the agreement" do
        create(:user_compliance_info, user:, country: "San Marino")
        expect(build(:san_marino_bank_account, user:)).to be_valid
      end

      it "still accepts other SEPA IBANs for a seller in Italy" do
        create(:user_compliance_info, user:, country: "Italy")
        expect(build(:european_bank_account, user:, account_number: "LT121000011101001000")).to be_valid
      end

      it "lets a seller delete a row saved before this check" do
        create(:user_compliance_info, user:, country: "Italy")
        bank_account = build(:european_bank_account, user:, account_number: "SM86U0322509800000000270100")
        bank_account.save!(validate: false)

        expect { BankAccount.find(bank_account.id).mark_deleted! }.not_to raise_error
        expect(bank_account.reload.deleted_at).to be_present
      end
    end
  end
end
