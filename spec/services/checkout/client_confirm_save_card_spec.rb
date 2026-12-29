# frozen_string_literal: true

require "spec_helper"

describe Checkout::ClientConfirmSaveCard do
  let(:seller) { create(:user) }

  describe ".available_for?" do
    it "is false until the feature is on for the seller" do
      expect(described_class.available_for?(seller)).to eq(false)

      Feature.activate_user(described_class::FEATURE_NAME, seller)

      expect(described_class.available_for?(seller)).to eq(true)
      expect(described_class.available_for?(create(:user))).to eq(false)
    end

    it "is false without a seller" do
      Feature.activate(described_class::FEATURE_NAME)

      expect(described_class.available_for?(nil)).to eq(false)
    end

    it "is true for a seller on a Gumroad-managed account" do
      Feature.activate_user(described_class::FEATURE_NAME, seller)
      create(:merchant_account, user: seller)

      expect(described_class.available_for?(seller.reload)).to eq(true)
    end

    it "is false for a seller whose charges are made on their own Stripe account" do
      seller.update!(check_merchant_account_is_linked: true)
      Feature.activate_user(described_class::FEATURE_NAME, seller)
      create(:merchant_account_stripe_connect, user: seller)

      expect(described_class.available_for?(seller.reload)).to eq(false)
    end
  end

  describe ".requested_on?" do
    def intent(**attributes)
      Stripe::PaymentIntent.construct_from(id: "pi_1", **attributes)
    end

    it "is true only when the intent keeps its card for later use" do
      expect(described_class.requested_on?(intent(payment_method_options: { card: { setup_future_usage: "off_session" } }))).to eq(true)
      expect(described_class.requested_on?(intent(payment_method_options: { card: { request_three_d_secure: "automatic" } }))).to eq(false)
      expect(described_class.requested_on?(intent(payment_method_options: { upi: {} }))).to eq(false)
      expect(described_class.requested_on?(intent(payment_method_options: nil))).to eq(false)
      expect(described_class.requested_on?(intent(setup_future_usage: "off_session"))).to eq(false)
    end
  end
end
