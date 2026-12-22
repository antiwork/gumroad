# frozen_string_literal: true

require "spec_helper"

describe StripeConnectPaymentMethodDomainRegistration do
  let(:user) { create(:user, username: "currentseller") }
  let!(:account) { create(:merchant_account_stripe_connect, user:, charge_processor_merchant_id: "acct_connect") }
  let(:options) { { stripe_account: "acct_connect" } }

  before { stub_const("ROOT_DOMAIN", "gumroad.com") }

  describe ".register" do
    let(:active_domain) { Stripe::PaymentMethodDomain.construct_from(apple_pay: { status: "active" }) }

    it "registers and validates both checkout hosts on the connected account" do
      expect(Stripe::PaymentMethodDomain).to receive(:list)
        .with({ domain_name: "gumroad.com", limit: 1 }, options).and_return(double(data: []))
      expect(Stripe::PaymentMethodDomain).to receive(:list)
        .with({ domain_name: "seller.gumroad.com", limit: 1 }, options).and_return(double(data: []))
      expect(Stripe::PaymentMethodDomain).to receive(:create)
        .with({ domain_name: "gumroad.com" }, options).and_return(double(id: "pmd_root"))
      expect(Stripe::PaymentMethodDomain).to receive(:create)
        .with({ domain_name: "seller.gumroad.com" }, options).and_return(double(id: "pmd_seller"))
      expect(Stripe::PaymentMethodDomain).to receive(:validate).with("pmd_root", {}, options).and_return(active_domain)
      expect(Stripe::PaymentMethodDomain).to receive(:validate).with("pmd_seller", {}, options).and_return(active_domain)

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
      expect(Stripe::PaymentMethodDomain).to receive(:validate).with("pmd_root", {}, options).and_return(active_domain)
      expect(Stripe::PaymentMethodDomain).to receive(:validate).with("pmd_seller", {}, options).and_return(active_domain)

      described_class.register(user:, domain: "seller.gumroad.com")
    end

    it "reports inactive Apple Pay and still validates the next host" do
      allow(Stripe::PaymentMethodDomain).to receive(:list).and_return(double(data: []))
      allow(Stripe::PaymentMethodDomain).to receive(:create).and_return(double(id: "pmd_root"), double(id: "pmd_seller"))
      expect(Stripe::PaymentMethodDomain).to receive(:validate).with("pmd_root", {}, options)
        .and_return(Stripe::PaymentMethodDomain.construct_from(apple_pay: { status: "inactive" }))
      expect(Stripe::PaymentMethodDomain).to receive(:validate).with("pmd_seller", {}, options).and_return(active_domain)
      expect(ErrorNotifier).to receive(:notify).with("Apple Pay is inactive on a Stripe Connect domain", user_id: user.id, domain_id: "pmd_root").once

      described_class.register(user:, domain: "seller.gumroad.com")
    end

    it "does nothing without a connected account" do
      account.update_column(:deleted_at, Time.current)
      expect(Stripe::PaymentMethodDomain).not_to receive(:list)

      described_class.register(user:, domain: "seller.gumroad.com")
    end

    it "registers a just-linked account even when the worker first sees a stale association" do
      allow(user).to receive(:stripe_connect_account).and_return(nil)
      expect(ApplicationRecord).to receive(:connected_to).with(role: :writing).and_call_original
      allow(Stripe::PaymentMethodDomain).to receive(:list).and_return(double(data: []))
      allow(Stripe::PaymentMethodDomain).to receive(:create).and_return(double(id: "pmd_new"))
      expect(Stripe::PaymentMethodDomain).to receive(:validate).twice.and_return(active_domain)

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

    it "keeps the connected-account host enabled when a delayed delete targets the current subdomain" do
      user.update!(username: "seller")
      expect(Stripe::PaymentMethodDomain).not_to receive(:list)

      described_class.disable(user:, domain: "seller.gumroad.com")
    end
  end
end
