# frozen_string_literal: true

require "spec_helper"

describe Purchase::CreateService, "withdrawal consent" do
  let(:seller) { create(:named_seller) }
  let(:product) { create(:product, user: seller, price_cents: 10_00) }
  let(:version) { Product::WithdrawalConsent::CURRENT_WITHDRAWAL_CONSENT_VERSION }
  let(:refusal) { "Please confirm immediate delivery before you pay. If you don't see the checkboxes, refresh the page." }

  before do
    Feature.activate_user(:no_refund_withdrawal_consent, seller)
    seller.refund_policy.update!(max_refund_period_in_days: 0)
  end

  # A combined charge leaves the purchase uncharged, which is how the order flow builds it.
  def buy(country: "GB", consent: version, price_cents: 10_00, price_range: nil, product: self.product, **params)
    described_class.new(
      product:,
      params: {
        purchase: {
          email: "buyer@example.com", quantity: 1, perceived_price_cents: price_cents, price_range:,
          ip_address: "0.0.0.0", sales_tax_country_code_election: country,
        },
        is_part_of_combined_charge: true,
        withdrawal_consent_version: consent,
        immediate_supply_consent: true,
        loss_of_right_acknowledged: true,
        **params,
      },
    ).perform
  end

  it "records when the buyer agreed and the wording, for UK and EU buyers" do
    freeze_time do
      %w[GB DE CZ].each do |country|
        purchase, error = buy(country:, product: create(:product, user: seller, price_cents: 10_00))

        expect(error).to be_nil
        expect(purchase.reload.withdrawal_consent_version).to eq(version)
        expect(Time.zone.parse(purchase.withdrawal_consent_at)).to eq(Time.current)
      end
    end
  end

  it "refuses the sale when the consent is missing or its wording is unknown" do
    [nil, "", "1999-01-01"].each do |consent|
      _, error = buy(consent:)

      expect(error).to eq(refusal)
    end
    expect(product.sales.count).to eq(0)
  end

  it "requires consent for a paid product when the checkout omits the perceived price" do
    _, error = buy(consent: nil, price_cents: nil)

    expect(error).to eq(refusal)
    expect(product.sales.count).to eq(0)
  end

  it "requires consent for a custom price above a free minimum without a perceived price" do
    customizable = create(:product, user: seller, price_cents: 0, customizable_price: true)
    _, error = buy(consent: nil, price_cents: nil, price_range: "5.00", product: customizable)

    expect(error).to eq(refusal)
    expect(customizable.sales.count).to eq(0)
  end

  it "uses the share of a cart discount allocated to the product when the price is missing" do
    code = create(:universal_offer_code, user: seller, amount_cents: 15_00, amount_percentage: nil,
                                         currency_type: "usd", once_per_cart: true)
    allocation = { offer_code_id: code.id, amount_cents: 5_00, allocation_id: SecureRandom.uuid }
    _, error = buy(consent: nil, price_cents: nil, once_per_cart_discount_allocation: allocation)

    expect(error).to eq(refusal)
    expect(product.sales.count).to eq(0)
  end

  it "needs no consent when the cart discount covers the full price" do
    code = create(:universal_offer_code, user: seller, amount_cents: 15_00, amount_percentage: nil,
                                         currency_type: "usd", once_per_cart: true)
    allocation = { offer_code_id: code.id, amount_cents: 10_00, allocation_id: SecureRandom.uuid }
    purchase, error = buy(consent: nil, price_cents: nil, once_per_cart_discount_allocation: allocation)

    expect(error).to be_nil
    expect(purchase.displayed_price_cents).to eq(0)
    expect(purchase.withdrawal_consent_version).to be_nil
  end

  it "still allows a free product when the checkout omits the perceived price" do
    free_product = create(:product, user: seller, price_cents: 0, customizable_price: true)
    _, error = buy(consent: nil, price_cents: nil, product: free_product)

    expect(error).to be_nil
  end

  it "requires a separate confirmation for each statement" do
    %i[immediate_supply_consent loss_of_right_acknowledged].each do |key|
      [nil, false, "false"].each do |value|
        _, error = buy(key => value)
        expect(error).to eq(refusal)
      end
    end
    expect(product.sales.count).to eq(0)
  end

  it "asks and records nothing outside the UK and the EU" do
    purchase, error = buy(country: "CA")

    expect(error).to be_nil
    expect(purchase.reload.withdrawal_consent_version).to be_nil
  end

  it "asks and records nothing when the seller allows refunds" do
    seller.refund_policy.update!(max_refund_period_in_days: 30)
    purchase, error = buy

    expect(error).to be_nil
    expect(purchase.reload.withdrawal_consent_version).to be_nil
  end

  it "asks nothing while the seller does not have the feature" do
    Feature.deactivate_user(:no_refund_withdrawal_consent, seller)
    purchase, error = buy

    expect(error).to be_nil
    expect(purchase.reload.withdrawal_consent_version).to be_nil
  end

  it "asks nothing for a free product, even with a tip" do
    seller.update!(tipping_enabled: true)

    [0, 5_00].each do |tip_cents|
      free_product = create(:product, user: seller, price_cents: 0, customizable_price: true)
      _, error = buy(consent: nil, price_cents: tip_cents, tip_cents:, product: free_product)

      expect(error).to be_nil
    end
  end
end
