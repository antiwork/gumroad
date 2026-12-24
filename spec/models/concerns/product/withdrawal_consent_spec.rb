# frozen_string_literal: true

require "spec_helper"

describe Product::WithdrawalConsent do
  let(:seller) { create(:named_seller, :eligible_for_service_products) }
  let(:product) { create(:product, user: seller) }

  before do
    Feature.activate_user(:no_refund_withdrawal_consent, seller)
    seller.refund_policy.update!(max_refund_period_in_days: 0)
  end

  it "applies to a digital product whose seller allows no refunds" do
    expect(product.requires_withdrawal_consent?).to be(true)
    expect(product.withdrawal_consent_props).to include(
      version: described_class::CURRENT_WITHDRAWAL_CONSENT_VERSION,
      country_codes: include("GB", "DE"),
      statements: include(:immediate_supply, :loss_of_right),
    )
  end

  it "does not apply when refunds are allowed or the feature is off" do
    seller.refund_policy.update!(max_refund_period_in_days: 14)
    expect(product.withdrawal_consent_props).to be_nil

    seller.refund_policy.update!(max_refund_period_in_days: 0)
    Feature.deactivate_user(:no_refund_withdrawal_consent, seller)
    expect(product.withdrawal_consent_props).to be_nil
  end

  it "follows the product's own policy when the account-level one is off" do
    seller.update!(refund_policy_enabled: false)
    expect(product.requires_withdrawal_consent?).to be(false)

    create(:product_refund_policy, product:, seller:, max_refund_period_in_days: 0)
    product.reload.update!(product_refund_policy_enabled: true)
    expect(product.requires_withdrawal_consent?).to be(true)
  end

  it "does not apply to goods, services, memberships or pre-orders" do
    [
      create(:product, :is_physical, user: seller),
      create(:product, user: seller, require_shipping: true),
      create(:membership_product, user: seller),
      create(:call_product, user: seller),
      create(:commission_product, user: seller),
      create(:coffee_product, user: seller),
      create(:product, user: seller, is_in_preorder_state: true),
    ].each { |other| expect(other.requires_withdrawal_consent?).to be(false), other.native_type }
  end

  it "excludes a bundle with a pre-order" do
    bundle = create(:product, user: seller, is_bundle: true)
    create(:bundle_product, bundle:, product: create(:product, user: seller, is_in_preorder_state: true))
    expect(bundle.requires_withdrawal_consent?).to be(false)
  end

  it "applies to a bundle only when everything in it is digital content" do
    bundle = create(:product, user: seller, is_bundle: true)
    create(:bundle_product, bundle:, product:)
    expect(bundle.requires_withdrawal_consent?).to be(true)

    create(:bundle_product, bundle:, product: create(:product, :is_physical, user: seller))
    expect(bundle.reload.requires_withdrawal_consent?).to be(false)
  end
end
