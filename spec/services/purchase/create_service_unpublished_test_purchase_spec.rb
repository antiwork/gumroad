# frozen_string_literal: false

require "spec_helper"

# The product page offers the seller a buy button on their own unpublished product
# (gumroad-private#6031). That purchase is a test purchase, so it must go through for every
# product type before the seller has a payout method, and it must not publish the product.
describe Purchase::CreateService, "test purchase of an unpublished product", :vcr do
  let(:seller) { create(:user, payment_address: nil) }
  let(:visitor) { create(:user) }

  def params_for(product, price_cents: product.price_cents, **purchase)
    {
      purchase: {
        email: seller.email,
        quantity: 1,
        perceived_price_cents: price_cents,
        ip_address: "0.0.0.0",
        session_id: "a107d0b7ab5ab3c1eeb7d3aaf9792977",
        is_mobile: false,
        browser_guid: SecureRandom.uuid,
        **purchase,
      }
    }
  end

  def make_draft(product)
    product.update_columns(draft: true, purchase_disabled_at: Time.current)
    product
  end

  def expect_test_purchase(product, params, state: "test_successful")
    expect(seller.reload.can_publish_products?).to be(false)

    purchase, error = described_class.new(product:, params:, buyer: seller).perform

    expect(error).to be_nil
    expect(purchase.purchase_state).to eq(state)
    expect(purchase).to be_is_test_purchase
    expect(product.reload.draft).to be(true)
    expect(product.alive?).to be(false)
    purchase
  end

  it "takes the seller's test purchase of a draft digital product" do
    product = make_draft(create(:product, user: seller, price_cents: 200))

    expect_test_purchase(product, params_for(product))
  end

  it "refuses another user's purchase of the same draft" do
    product = make_draft(create(:product, user: seller, price_cents: 200))
    params = params_for(product, email: visitor.email)

    purchase, error = described_class.new(product:, params:, buyer: visitor).perform

    expect(error).to eq("This product is not currently for sale.")
    expect(purchase).not_to be_successful
    expect(purchase.purchase_state).not_to eq("test_successful")
  end

  it "takes the seller's test purchase of a draft membership and starts a test subscription" do
    product = make_draft(create(:membership_product, user: seller))
    tier = product.tiers.first
    params = params_for(product, price_cents: tier.prices.alive.first&.price_cents || product.price_cents)
    params[:purchase].delete(:perceived_price_cents)
    params[:price_id] = product.default_price.external_id
    params[:variants] = [tier.external_id]

    purchase = expect_test_purchase(product, params)

    expect(purchase.subscription).to be_is_test_subscription
  end

  it "takes the seller's test purchase of a draft pre-order" do
    product = create(:product, user: seller, price_cents: 200, is_in_preorder_state: true)
    create(:preorder_link, link: product)
    make_draft(product)
    params = params_for(product, is_preorder_authorization: "true")

    expect_test_purchase(product, params, state: "test_preorder_successful")

    expect(Preorder.last.state).to eq("test_authorization_successful")
  end

  it "takes the seller's test purchase of a draft physical product" do
    product = create(:physical_product, user: seller, price_cents: 200)
    product.shipping_destinations << ShippingDestination.new(country_code: Product::Shipping::ELSEWHERE, one_item_rate_cents: 0, multiple_items_rate_cents: 0)
    make_draft(product)
    params = params_for(product, full_name: "Edgar Gumstein", street_address: "123 Gum Road", country: "US",
                                 state: "CA", city: "San Francisco", zip_code: "94117")

    purchase = expect_test_purchase(product, params)

    expect(purchase.street_address).to eq("123 Gum Road")
  end
end
