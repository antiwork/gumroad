# frozen_string_literal: true

require("spec_helper")
require "timeout"

# E2E coverage for the Payment Element client-confirm handshake against Stripe test mode.
describe("PurchaseScenario using StripeJs client-confirm", type: :system, js: true) do
  def checkout_payment_props
    page.evaluate_script(<<~JS)
      JSON.parse(document.querySelector("[data-page]").getAttribute("data-page")).props.checkout_payment
    JS
  end

  before do
    @seller = create(:user)
    # Keep token minting, client confirmation, and the deferred intent on the same Stripe account.
    MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) ||
      create(:merchant_account, user: nil, charge_processor_merchant_id: "acct_#{SecureRandom.hex(8)}")
    @product = create(:product_with_pdf_file, user: @seller, price_cents: 1000)
    Feature.activate_user(Checkout::StripePaymentPresenter::STRIPE_PAYMENT_ELEMENT_CHECKOUT_FEATURE_NAME, @seller)
    Feature.activate_user(Checkout::StripePaymentPresenter::STRIPE_PAYMENT_ELEMENT_CLIENT_CONFIRM_FEATURE_NAME, @seller)
  end

  # The Payment Element needs the quote's amount to mount, so a failed first quote leaves the page without card fields.
  it "lets the buyer retry with Pay when the first price quote fails, then complete the purchase" do
    quote_fails = true
    allow_any_instance_of(CustomerSurchargeController).to receive(:calculate_all).and_wrap_original do |original, *|
      quote_fails ? original.receiver.head(:internal_server_error) : original.call
    end
    visit("/checkout?product=#{@product.unique_permalink}")
    expect(checkout_payment_props["integration"]).to eq("payment_element_client_confirm")
    expect(page).to have_alert(text: "Sorry, something went wrong. Please try again.")
    expect(page).not_to have_selector("iframe[src*='elements-inner-payment']")

    quote_fails = false
    click_on "Pay"
    expect(page).to have_text("Total US$10", normalize_ws: true)

    check_out(@product, payment_element: true)
  end

  it "completes a card purchase through the client-confirm handshake, charging exactly once" do
    visit("/checkout?product=#{@product.unique_permalink}")

    checkout_payment = checkout_payment_props
    expect(checkout_payment["integration"]).to eq("payment_element_client_confirm")
    expect(checkout_payment["fallback_reason"]).to be_nil
    expect(page).to have_selector("iframe[src*='elements-inner-payment']")

    # Both paths produce a ch_ charge, so assert this does not fall back to server-confirm.
    expect(Order::ChargeService).not_to receive(:new)

    check_out(@product, payment_element: true)

    purchase = Purchase.last
    expect(purchase.successful?).to be(true)
    # The platform-account Payment Element confirms the entered 4242 card directly.
    expect(purchase.stripe_transaction_id).to match(/\Ach_/)
    expect(purchase.card_visual).to eq("**** **** **** 4242")
    # The intent -> order mapping is durable and written at prepare time: the unconfirmed PaymentIntent (pi_)
    # is stamped on the Charge and mirrored on a ProcessorPaymentIntent before the browser confirms.
    expect(purchase.processor_payment_intent).to be_present
    expect(purchase.processor_payment_intent.intent_id).to match(/\Api_/)
    expect(purchase.charge.stripe_payment_intent_id).to eq(purchase.processor_payment_intent.intent_id)
    expect(@product.sales.successful.count).to eq(1)
  end

  it "charges the card typed before the buyer accepts another seller's product at checkout" do
    owner = create(:user)
    offered_product = create(:product, user: owner, price_cents: 700)
    Feature.activate_user(Checkout::StripePaymentPresenter::STRIPE_PAYMENT_ELEMENT_CHECKOUT_FEATURE_NAME, owner)
    Feature.activate_user(:affiliate_cross_sells, @seller)
    affiliate = create(:direct_affiliate, seller: owner, affiliate_user: @seller, affiliate_basis_points: 3000, products: [offered_product])
    upsell = create(:upsell, selected_products: [@product], seller: @seller, product: offered_product, cross_sell: true)

    visit("/checkout?product=#{@product.unique_permalink}")
    expect(checkout_payment_props["integration"]).to eq("payment_element_client_confirm")
    fill_checkout_form(@product, payment_element: true)
    click_on "Pay", text: CheckoutHelpers::PAY_BUTTON_TEXT
    within_modal upsell.text do
      click_on "Add to cart"
    end

    # Two sellers' products are charged on the server, through the card form the buyer already filled in.
    expect(page).to have_alert(text: "Your purchase was successful! We sent a receipt to test@gumroad.com", visible: :all, wait: 60)
    expect(@product.sales.successful.sole).to have_attributes(price_cents: 1000, card_visual: "**** **** **** 4242")
    expect(offered_product.sales.successful.sole).to have_attributes(price_cents: 700, card_visual: "**** **** **** 4242", affiliate:)
  end

  it "saves the card of a one-time purchase, and the buyer can pay another seller with it" do
    Feature.activate_user(Checkout::ClientConfirmSaveCard::FEATURE_NAME, @seller)
    buyer = create(:user, credit_card: nil)
    login_as(buyer)
    visit("/checkout?product=#{@product.unique_permalink}")

    expect(checkout_payment_props["integration"]).to eq("payment_element_client_confirm")
    expect(page).to have_checked_field("Save card for future purchases")
    check_out(@product, payment_element: true, logged_in_user: buyer)

    purchase = @product.sales.successful.sole
    expect(purchase.credit_card).to have_attributes(visual: "**** **** **** 4242", stripe_customer_id: /\Acus_/, processor_payment_method_id: /\Apm_/)
    expect(buyer.reload.credit_card).to eq(purchase.credit_card)

    other_product = create(:product, price_cents: 700)
    visit("/checkout?product=#{other_product.unique_permalink}")
    check_out(other_product, logged_in_user: buyer, credit_card: nil)

    expect(other_product.sales.successful.sole.credit_card).to eq(purchase.credit_card)
  end

  it "does not save the card when the buyer unticks the box" do
    Feature.activate_user(Checkout::ClientConfirmSaveCard::FEATURE_NAME, @seller)
    buyer = create(:user, credit_card: nil)
    login_as(buyer)
    visit("/checkout?product=#{@product.unique_permalink}")

    uncheck "Save card for future purchases"
    check_out(@product, payment_element: true, logged_in_user: buyer)

    expect(@product.sales.successful.sole.credit_card).to be_nil
    expect(buyer.reload.credit_card).to be_nil
  end

  it "shows no save-card box while the card cannot be saved" do
    login_as(create(:user))
    visit("/checkout?product=#{@product.unique_permalink}")

    expect(page).to have_selector("iframe[src*='elements-inner-payment']")
    expect(page).not_to have_field("Save card for future purchases")
  end

  it "completes a card purchase on a connected account through the client-confirm handshake" do
    @seller.update!(check_merchant_account_is_linked: true)
    connect_account = create(:merchant_account_stripe_connect, charge_processor_merchant_id: "acct_1SOb0DEwFhlcVS6d", user: @seller)

    visit("/checkout?product=#{@product.unique_permalink}")

    checkout_payment = checkout_payment_props
    expect(checkout_payment["integration"]).to eq("payment_element_client_confirm")
    expect(checkout_payment.dig("elements_options", "stripe_connect_account_id")).to eq(connect_account.charge_processor_merchant_id)
    expect(page).to have_selector("iframe[src*='elements-inner-payment']")

    expect(Order::ChargeService).not_to receive(:new)

    check_out(@product, payment_element: true)

    purchase = Purchase.last
    expect(purchase.successful?).to be(true)
    expect(purchase.merchant_account).to eq(connect_account)
    expect(purchase.stripe_transaction_id).to match(/\Ach_/)
    expect(purchase.processor_payment_intent.intent_id).to match(/\Api_/)
    expect(purchase.charge.stripe_payment_intent_id).to eq(purchase.processor_payment_intent.intent_id)
  end

  it "surfaces a decline and creates no successful purchase when the card is declined at client confirm" do
    visit("/checkout?product=#{@product.unique_permalink}")

    expect(checkout_payment_props["integration"]).to eq("payment_element_client_confirm")

    # Client-side confirm errors never reach #finalize, so the built purchase remains in_progress.
    fill_checkout_form(@product, credit_card: nil)
    fill_in_payment_element(number: "4000000000000002")
    click_on "Pay", text: CheckoutHelpers::PAY_BUTTON_TEXT

    # Exact Stripe copy is brittle; the stable substring proves the error rendered.
    expect(page).to have_text(/declined/i, wait: 60)
    expect(page).not_to have_alert(text: "Your purchase was successful!")

    expect(@product.sales.successful.count).to eq(0)
    leftover = @product.sales.last
    expect(leftover.purchase_state).to eq("in_progress")
    expect(leftover.stripe_transaction_id).to be_nil
  end

  it "completes an inline 3DS challenge under client-confirm and fulfills" do
    # Stripe's 3DS test card is issued in France, and Chrome has no GeoIP country at 127.0.0.1, so
    # the deferred tax-location guard refuses the United States selection before an intent exists
    # and no challenge renders. Same stub as the server-confirm SCA specs.
    use_united_states_buyer_ip
    visit("/checkout?product=#{@product.unique_permalink}")

    expect(checkout_payment_props["integration"]).to eq("payment_element_client_confirm")

    # Covers confirmPayment rather than the older confirmCardPayment path.
    check_out(@product, payment_element: true, credit_card: { number: "4000002500003155" }, sca: true)

    purchase = Purchase.last
    expect(purchase.successful?).to be(true)
    expect(purchase.stripe_transaction_id).to match(/\Ach_/)
  end

  it "surfaces an authentication failure when the inline 3DS challenge is failed under client-confirm" do
    use_united_states_buyer_ip
    visit("/checkout?product=#{@product.unique_permalink}")

    expect(checkout_payment_props["integration"]).to eq("payment_element_client_confirm")

    fill_checkout_form(@product, credit_card: nil)
    fill_in_payment_element(number: "4000002500003155")
    click_on "Pay", text: CheckoutHelpers::PAY_BUTTON_TEXT

    within_sca_frame { click_on "Fail" }

    # A failed client-side challenge never reaches #finalize, so the purchase remains
    # in_progress and no charge lands.
    expect(page).to have_text(/authenticat/i, wait: 60)
    expect(@product.sales.successful.count).to eq(0)
    leftover = @product.sales.last
    expect(leftover.purchase_state).to eq("in_progress")
    expect(leftover.stripe_transaction_id).to be_nil
  end
end
