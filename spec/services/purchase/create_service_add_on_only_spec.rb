# frozen_string_literal: true

require "spec_helper"

describe Purchase::CreateService, "product sold only with other products" do
  let(:seller) { create(:user) }
  let(:main_product) { create(:product, user: seller) }
  let(:add_on) { create(:product, user: seller, price_cents: 0, customizable_price: true, add_on_only: true) }
  let(:buyer) { create(:user) }
  let(:browser_guid) { SecureRandom.uuid }
  let(:refusal) { "This product isn't sold on its own. Open its page to see what to buy it with." }

  before do
    Feature.activate_user(:add_on_only_products, seller)
    create(:upsell, seller:, product: add_on, cross_sell: true, selected_products: [main_product])
  end

  def buy(buyer: nil, email: "buyer@example.com", **params)
    described_class.new(
      product: add_on,
      params: {
        purchase: {
          email:,
          quantity: 1,
          perceived_price_cents: 0,
          ip_address: "0.0.0.0",
          session_id: "a107d0b7ab5ab3c1eeb7d3aaf9792977",
          is_mobile: false,
          browser_guid:,
        },
        **params,
      },
      buyer:
    ).perform
  end

  def expect_sold(result)
    purchase, error = result

    expect(error).to be_nil
    expect(purchase).to be_successful
  end

  def expect_refused(result)
    purchase, error = result

    expect(error).to eq(refusal)
    expect(purchase.error_code).to eq(PurchaseErrorCode::NOT_FOR_SALE)
    expect(purchase).not_to be_successful
  end

  it "refuses it when no product it is sold with was placed" do
    other_product = create(:product, user: seller)

    expect_refused(buy)
    expect_refused(buy(placed_purchases: [create(:purchase, link: other_product)]))
  end

  it "refuses it when the request only claims to have the other product in the cart" do
    expect_refused(buy(cart_items: [{ permalink: main_product.unique_permalink, price_cents: main_product.price_cents }]))
  end

  it "refuses an unpaid preorder both in the cart and from an earlier visit" do
    authorization = create(:purchase_in_progress, link: main_product, purchaser: buyer, is_preorder_authorization: true)
    expect_refused(buy(placed_purchases: [authorization]))

    authorization.update_column(:purchase_state, "preorder_authorization_successful")
    expect_refused(buy(buyer:, email: buyer.email))
    expect_refused(buy(placed_purchases: [authorization]))
  end

  it "sells it next to a product it is sold with" do
    expect_sold(buy(placed_purchases: [create(:purchase, link: main_product)]))
  end

  it "sells it to a logged-in buyer who has a product it is sold with" do
    create(:free_purchase, link: main_product, purchaser: buyer)

    expect_sold(buy(buyer:, email: buyer.email))
  end

  it "sells it to a guest whose browser bought a product it is sold with, not to one who types that buyer's email" do
    purchase = create(:free_purchase, link: main_product, email: "past@example.com", browser_guid: SecureRandom.uuid)

    expect_refused(buy(email: purchase.email))

    purchase.update!(browser_guid:)
    expect_sold(buy(email: purchase.email))
  end

  it "sells it alone through an offer the seller placed in a post" do
    offer = create(:upsell, seller:, product: add_on, cross_sell: true, is_content_upsell: true)

    expect_sold(buy(accepted_offer: { id: offer.external_id }, cart_items: [{ permalink: add_on.unique_permalink, price_cents: 0 }]))
  end

  it "sells it alone while the feature is off for the seller" do
    Feature.deactivate_user(:add_on_only_products, seller)

    expect_sold(buy)
  end
end
