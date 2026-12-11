# frozen_string_literal: true

require "spec_helper"

describe PurchaseErrorCode do
  describe ".is_error_retryable?" do
    it "retries soft issuer declines, including insufficient funds" do
      %w[card_declined_insufficient_funds card_declined_generic_decline card_declined_do_not_honor
         card_declined_try_again_later card_declined_issuer_not_available].each do |code|
        expect(described_class.is_error_retryable?(code)).to be(true), code
      end
    end

    it "never retries hard declines or unrelated codes" do
      %w[card_declined_lost_card card_declined_stolen_card card_declined_pickup_card card_declined_fraudulent
         card_declined_do_not_try_again card_declined_expired_card card_declined_authentication_required
         expired_card incorrect_number generic_decline].each do |code|
        expect(described_class.is_error_retryable?(code)).to be(false), code
      end
      expect(described_class.is_error_retryable?(nil)).to be(false)
    end
  end

  describe ".for_processor_error" do
    it "names the cause when the seller's account cannot receive the transfer" do
      expect(described_class.for_processor_error("insufficient_capabilities_for_transfer"))
        .to eq(described_class::PROCESSOR_MERCHANT_CANNOT_RECEIVE_TRANSFERS)
    end

    it "names PayPal's compliance violation as a payee-side cause" do
      expect(described_class.for_processor_error("COMPLIANCE_VIOLATION"))
        .to eq(described_class::PAYPAL_PAYEE_COMPLIANCE_VIOLATION)
    end

    it "keeps an unnamed processor rejection in the generic bucket" do
      # A code we cannot explain must keep wearing the catch-all label, or the next unnamed
      # regression becomes indistinguishable from the causes we have named.
      expect(described_class.for_processor_error("payment_intent_invalid_parameter"))
        .to eq(described_class::PROCESSOR_INVALID_REQUEST)
    end

    it "keeps a missing processor code in the generic bucket" do
      expect(described_class.for_processor_error(nil)).to eq(described_class::PROCESSOR_INVALID_REQUEST)
      expect(described_class.for_processor_error("")).to eq(described_class::PROCESSOR_INVALID_REQUEST)
    end
  end

  describe ".buyer_facing_message" do
    it "falls back to the generic retry copy for codes it does not name" do
      expect(described_class.buyer_facing_message(described_class::STRIPE_UNAVAILABLE))
        .to eq(described_class::GENERIC_PROCESSOR_FAILURE_MESSAGE)
      expect(described_class.buyer_facing_message(described_class::PROCESSING_ERROR))
        .to eq(described_class::GENERIC_PROCESSOR_FAILURE_MESSAGE)
    end

    it "tells the buyer an unnamed request rejection is on our side, not their card" do
      [nil, "", "resource_missing", "payment_intent_mandate_invalid"].each do |processor_error_code|
        message = described_class.buyer_facing_message(described_class::PROCESSOR_INVALID_REQUEST, processor_error_code)

        expect(message).to eq(described_class::PLATFORM_REQUEST_FAILURE_MESSAGE)
        expect(message).to include("not charged")
        expect(message).not_to match(/declin|card was|resource|mandate/i)
      end
    end

    it "asks the buyer to pick another funding source when PayPal refuses theirs" do
      described_class::PAYPAL_PAYER_DECLINED_ISSUES.each do |issue|
        message = described_class.buyer_facing_message(described_class::PROCESSOR_INVALID_REQUEST, issue)

        expect(message).to eq(described_class::PAYPAL_PAYER_DECLINED_MESSAGE)
      end
      expect(described_class::PAYPAL_PAYER_DECLINED_MESSAGE).to include("not charged")
      expect(described_class::PAYPAL_PAYER_DECLINED_MESSAGE).not_to match(/instrument|limit|restrict|locked/i)
    end

    it "tells a buyer paying with the creator's own PayPal account to use another one" do
      expect(described_class.buyer_facing_message(described_class::PROCESSOR_INVALID_REQUEST, "CANNOT_PAY_SELF"))
        .to eq(described_class::PAYPAL_PAYER_IS_PAYEE_MESSAGE)
    end

    it "gives a seller-side PayPal rejection the creator copy without naming the account state" do
      %w[PAYEE_ACCOUNT_LOCKED_OR_CLOSED PAYEE_ACCOUNT_RESTRICTED COMPLIANCE_VIOLATION].each do |issue|
        message = described_class.buyer_facing_message(described_class::PROCESSOR_INVALID_REQUEST, issue)

        expect(message).to eq(described_class.buyer_facing_message(described_class::PAYPAL_PAYEE_COMPLIANCE_VIOLATION))
        expect(message).not_to match(/locked|closed|restrict|complian/i)
      end
    end

    it "keeps the named code's copy when the error code is already named" do
      expect(described_class.buyer_facing_message(described_class::PROCESSOR_MERCHANT_CANNOT_RECEIVE_TRANSFERS, "INSTRUMENT_DECLINED"))
        .to eq(described_class.buyer_facing_message(described_class::PROCESSOR_MERCHANT_CANNOT_RECEIVE_TRANSFERS))
    end

    it "does not name the seller's account state to the buyer" do
      message = described_class.buyer_facing_message(described_class::PROCESSOR_MERCHANT_CANNOT_RECEIVE_TRANSFERS)

      expect(message).to include("was not charged")
      expect(message).not_to match(/stripe|transfers|capabilit|verif/i)
    end

    it "tells the buyer about a PayPal compliance violation without inviting a retry or naming the compliance state" do
      message = described_class.buyer_facing_message(described_class::PAYPAL_PAYEE_COMPLIANCE_VIOLATION)

      expect(message).to include("was not charged")
      expect(message).not_to match(/try again|retry|complian|violation|restrict/i)
    end
  end

  describe ".is_temporary_network_error?" do
    it "keeps the new code retryable so subscription renewals self-heal" do
      # Behaviour-preserving: these failures were PROCESSOR_INVALID_REQUEST before the split,
      # which is retryable. Terminating a subscription while a seller's account is blocked would
      # be a worse outcome than a renewal that succeeds once the account clears.
      expect(described_class.is_temporary_network_error?(described_class::PROCESSOR_MERCHANT_CANNOT_RECEIVE_TRANSFERS)).to be(true)
    end

    it "keeps the PayPal compliance violation code as retryable as the generic code it was split from" do
      expect(described_class.is_temporary_network_error?(described_class::PAYPAL_PAYEE_COMPLIANCE_VIOLATION)).to be(true)
    end
  end

  describe "PAYMENT_ERROR_CODES" do
    it "includes the named causes" do
      expect(described_class::PAYMENT_ERROR_CODES)
        .to include(described_class::PROCESSOR_MERCHANT_CANNOT_RECEIVE_TRANSFERS, described_class::PAYPAL_PAYEE_COMPLIANCE_VIOLATION)
    end
  end
end
