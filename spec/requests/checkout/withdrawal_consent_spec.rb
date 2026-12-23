# frozen_string_literal: true

require "spec_helper"

describe "Withdrawal consent at checkout", type: :system, js: true do
  let(:seller) { create(:named_seller) }
  let(:product) { create(:product, user: seller, name: "Digital guide", price_cents: 10_00) }
  let(:statements) { product.withdrawal_consent_props[:statements] }

  before do
    Feature.activate_user(:no_refund_withdrawal_consent, seller)
    seller.refund_policy.update!(max_refund_period_in_days: 0)
  end

  it "holds a UK buyer's payment until both boxes are ticked, and records the agreement" do
    visit product.long_url
    add_to_cart(product)
    expect(page).not_to have_text("Immediate delivery")

    fill_checkout_form(product, country: "United Kingdom", zip_code: nil)
    fill_in "Full name", with: "Gumhead Moneybags"
    expect(page).to have_unchecked_field(statements[:immediate_supply])
    expect(page).to have_unchecked_field(statements[:loss_of_right])

    check statements[:immediate_supply]
    click_on "Pay", text: CheckoutHelpers::PAY_BUTTON_TEXT
    expect(page).to have_text("Confirm this to continue.", count: 1)
    expect(product.sales.count).to eq(0)

    check statements[:loss_of_right]
    click_on "Pay", text: CheckoutHelpers::PAY_BUTTON_TEXT
    expect(page).to have_alert(text: "Your purchase was successful!", visible: :all, wait: 60)

    purchase = product.sales.successful.sole
    expect(purchase.withdrawal_consent_version).to eq(Product::WithdrawalConsent::CURRENT_WITHDRAWAL_CONSENT_VERSION)
    expect(purchase.withdrawal_consent_at).to be_present
  end
end
