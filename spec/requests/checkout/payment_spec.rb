# frozen_string_literal: true

require "spec_helper"

describe "Checkout payment", :js, type: :system do
  before do
    @product = create(:product, price_cents: 1000)
    Feature.deactivate(:disable_braintree_sales)
  end

  it "shows native, braintree, or no paypal button depending on availability" do
    create(:merchant_account_paypal, user: @product.user, charge_processor_merchant_id: "CJS32DZ7NDN5L", currency: "gbp")
    visit "/l/#{@product.unique_permalink}"
    add_to_cart(@product)
    choose "PayPal"
    if PAYPAL_PARTNER_CLIENT_ID.blank? || PAYPAL_PARTNER_CLIENT_ID.start_with?("test-")
      supports_paypal = page.evaluate_script("JSON.parse(document.querySelector('[data-page]').getAttribute('data-page')).props.checkout.add_products[0].product.supports_paypal")
      expect(supports_paypal).to eq("native")
    else
      expect(page).to have_selector("iframe[title=PayPal]")
    end
    expect(supports_paypal).to eq("native")

    product2 = create(:product, price_cents: 1000)
    visit "/l/#{product2.unique_permalink}"
    add_to_cart(product2)
    choose "PayPal"
    expect(page).to_not have_selector("iframe[title=PayPal]")
    expect(page).to have_button "Pay"

    product3 = create(:product, price_cents: 1000)
    product3.user.update!(disable_paypal_sales: true)
    visit "/l/#{product3.unique_permalink}"
    add_to_cart(product3)
    expect(page).to_not have_field("PayPal", type: "radio")
  end

  it "lets the buyer retry with Pay after the price quote fails, then complete the purchase" do
    quote_fails = true
    allow_any_instance_of(CustomerSurchargeController).to receive(:calculate_all).and_wrap_original do |original, *|
      quote_fails ? original.receiver.head(:internal_server_error) : original.call
    end
    visit @product.long_url
    add_to_cart(@product)
    expect(page).to have_alert(text: "Sorry, something went wrong. Please try again.")
    # Fill in everything first, so that only the missing quote can hold back the payment.
    fill_checkout_form(@product, email: "buyer@example.com")
    wait_for_checkout_surcharges_loaded
    expect(page).to_not have_text("Total US$10", normalize_ws: true)

    quote_fails = false
    click_on "Pay"
    expect(page).to have_text("Total US$10", normalize_ws: true)
    expect(page).to have_button("Pay US$10")
    expect(@product.sales.count).to eq(0)

    click_on "Pay US$10"
    expect(page).to have_alert(text: "Your purchase was successful! We sent a receipt to buyer@example.com", visible: :all, wait: 60)
    expect(@product.sales.successful.count).to eq(1)
  end

  it "keeps a press on Pay while the price loads, and orders only at the total the buyer has read" do
    @product.user.update!(tipping_enabled: true)
    visit @product.long_url
    add_to_cart(@product)
    fill_checkout_form(@product, email: "buyer@example.com")
    allow_any_instance_of(CustomerSurchargeController).to receive(:calculate_all).and_wrap_original do |original, *|
      sleep 2
      original.call
    end

    choose "20%"
    click_on "Pay"
    expect(page).to have_button("Updating total…", disabled: true)
    expect(page).to have_text("The total changed, so you haven't been charged yet.")
    expect(page).to have_button("Pay US$12")
    expect(@product.sales.count).to eq(0)

    fill_in "Email address", with: "other@example.com"
    click_on "Pay"
    expect(page).to have_alert(text: "Your purchase was successful! We sent a receipt to other@example.com", visible: :all, wait: 60)
    expect(@product.sales.successful.count).to eq(1)
    expect(@product.sales.successful.last.price_cents).to eq(1200)
  end

  context "email typo suggestions" do
    it "disables the payment button until typo suggestion is resolved" do
      visit @product.long_url
      add_to_cart(@product)

      expect(page).to have_button "Pay", disabled: false

      fill_in "Email address", with: "hi@gnail.com"
      unfocus
      expect(page).to have_text "Did you mean hi@gmail.com?"
      expect(page).to have_button "Pay", disabled: true

      # Rejecting the typo suggestion does NOT update the field value.
      within_fieldset "Email address" do
        click_on "No"
      end
      expect(page).to have_field("Email address", with: "hi@gnail.com")
      expect(page).to have_button "Pay", disabled: false

      fill_in "Email address", with: "hi@hotnail.com"
      unfocus
      expect(page).to have_text "Did you mean hi@hotmail.com?"
      expect(page).to have_button "Pay", disabled: true

      # Accepting the typo suggestion updates the field value.
      within_fieldset "Email address" do
        click_on "Yes"
      end
      expect(page).to have_field("Email address", with: "hi@hotmail.com")
      expect(page).to have_button "Pay", disabled: false

      # Re-entering a typo that has been acknowledged should not show
      # suggestions again.
      fill_in "Email address", with: "hi@gnail.com"
      unfocus
      expect(page).to_not have_text "Did you mean"
      expect(page).to have_button "Pay", disabled: false
    end

    it "leaves valid close-looking email domains alone" do
      visit @product.long_url
      add_to_cart(@product)

      ["hi@proton.me", "hi@gmx.at"].each do |email|
        fill_in "Email address", with: email
        unfocus
        expect(page).to_not have_text "Did you mean"
        expect(page).to have_button "Pay", disabled: false
      end
    end

    it "preserves the host when correcting a mistyped TLD" do
      visit @product.long_url
      add_to_cart(@product)

      # The host here intentionally contains the same letters as the typo ("con"): the
      # suggestion must only rewrite the TLD at the end, not the first occurrence in the host.
      fill_in "Email address", with: "hi@concast.con"
      unfocus

      expect(page).to have_text "Did you mean hi@concast.com?"
      expect(page).to have_button "Pay", disabled: true
    end
  end
end
