# frozen_string_literal: true

require "spec_helper"

describe StripeConnectPaymentMethodDomainRegistration do
  let(:account) { double(charge_processor_merchant_id: "acct_connect") }
  let(:user) { double(stripe_connect_account: account) }
  let(:options) { { stripe_account: "acct_connect" } }

  before { stub_const("ROOT_DOMAIN", "gumroad.com") }

  describe ".register" do
    it "registers and validates both checkout hosts on the connected account" do
      expect(Stripe::PaymentMethodDomain).to receive(:list)
        .with({ domain_name: "gumroad.com", limit: 1 }, options).and_return(double(data: []))
      expect(Stripe::PaymentMethodDomain).to receive(:list)
        .with({ domain_name: "seller.gumroad.com", limit: 1 }, options).and_return(double(data: []))
      expect(Stripe::PaymentMethodDomain).to receive(:create)
        .with({ domain_name: "gumroad.com" }, options).and_return(double(id: "pmd_root"))
      expect(Stripe::PaymentMethodDomain).to receive(:create)
        .with({ domain_name: "seller.gumroad.com" }, options).and_return(double(id: "pmd_seller"))
      expect(Stripe::PaymentMethodDomain).to receive(:validate).with("pmd_root", {}, options)
      expect(Stripe::PaymentMethodDomain).to receive(:validate).with("pmd_seller", {}, options)

      described_class.register(user:, domain: "seller.gumroad.com")
    end

    it "reuses an enabled registration and re-enables a disabled registration" do
      allow(Stripe::PaymentMethodDomain).to receive(:list).and_return(double(data: [double(id: "pmd_root", enabled: true)]))
      allow(Stripe::PaymentMethodDomain).to receive(:list)
        .with({ domain_name: "seller.gumroad.com", limit: 1 }, options)
        .and_return(double(data: [double(id: "pmd_seller", enabled: false)]))
      expect(Stripe::PaymentMethodDomain).not_to receive(:create)
      expect(Stripe::PaymentMethodDomain).to receive(:update)
        .with("pmd_seller", { enabled: true }, options).and_return(double(id: "pmd_seller"))
      expect(Stripe::PaymentMethodDomain).to receive(:validate).with("pmd_root", {}, options)
      expect(Stripe::PaymentMethodDomain).to receive(:validate).with("pmd_seller", {}, options)

      described_class.register(user:, domain: "seller.gumroad.com")
    end

    it "does nothing without a connected account" do
      allow(user).to receive(:stripe_connect_account).and_return(nil)
      expect(Stripe::PaymentMethodDomain).not_to receive(:list)

      described_class.register(user:, domain: "seller.gumroad.com")
    end
  end

  describe ".disable" do
    it "disables only the seller's former host on that connected account" do
      allow(Stripe::PaymentMethodDomain).to receive(:list)
        .with({ domain_name: "seller.gumroad.com", limit: 1 }, options)
        .and_return(double(data: [double(id: "pmd_seller", enabled: true)]))
      expect(Stripe::PaymentMethodDomain).to receive(:update)
        .with("pmd_seller", { enabled: false }, options)

      described_class.disable(user:, domain: "seller.gumroad.com")
    end

    it "keeps the shared root domain registered" do
      expect(Stripe::PaymentMethodDomain).not_to receive(:list)

      described_class.disable(user:, domain: "gumroad.com")
    end
  end
end
