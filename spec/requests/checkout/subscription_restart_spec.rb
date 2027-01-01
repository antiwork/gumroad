# frozen_string_literal: true

require "spec_helper"

describe "Subscription restart at checkout", :js, type: :system do
  before do
    @seller = create(:named_user)
    @product = create(:membership_product, user: @seller, price_cents: 500)
    @tier = @product.default_tier
    @buyer = create(:user)
    @credit_card = create(:credit_card, user: @buyer)
    @buyer.update!(credit_card: @credit_card)

    @subscription = create(:subscription, link: @product, user: @buyer, credit_card: @credit_card)
    travel_to(5.minutes.ago) do
      create(:purchase,
             is_original_subscription_purchase: true,
             link: @product,
             subscription: @subscription,
             purchaser: @buyer,
             email: @buyer.email,
             credit_card: @credit_card,
             variant_attributes: [@tier],
             price_cents: 500)
    end

    @subscription.update!(cancelled_at: 1.day.ago, deactivated_at: 1.day.ago, cancelled_by_buyer: true)
  end

  context "with existing card" do
    before do
      # A restart with paid time left is reviewed in Manage; these examples exercise an overdue restart.
      @subscription.original_purchase.update!(succeeded_at: 2.months.ago)
      expect(@subscription.overdue_for_charge?).to be(true)

      # Stub UpdaterService to avoid real Stripe charges while keeping RestartAtCheckoutService integration
      updater_double = instance_double(Subscription::UpdaterService)
      allow(Subscription::UpdaterService).to receive(:new).and_return(updater_double)
      allow(updater_double).to receive(:perform) do
        Subscription.find(@subscription.id).resubscribe!
        { success: true, success_message: "Your membership has been restarted!" }
      end
    end

    it "restarts the cancelled subscription instead of creating a new one" do
      login_as @buyer
      visit "/checkout?product=#{@product.unique_permalink}&option=#{@tier.external_id}&quantity=1"

      expect(page).to have_cart_item(@product.name)
      fill_checkout_form(@product, logged_in_user: @buyer, email: @buyer.email)

      click_on "Pay", text: CheckoutHelpers::PAY_BUTTON_TEXT
      expect(page).to have_text("Your purchase was successful!")

      expect(@subscription.reload).to be_alive
      expect(@subscription.cancelled_at).to be_nil
      expect(@product.subscriptions.count).to eq(1)
    end

    it "still restarts after the buyer reloads the checkout page they arrived on" do
      login_as @buyer
      visit "/checkout?product=#{@product.unique_permalink}&option=#{@tier.external_id}&quantity=1"

      expect(page).to have_cart_item(@product.name)
      Timeout.timeout(30) { sleep 0.1 until @buyer.reload.alive_cart&.alive_cart_products&.map(&:product) == [@product] }

      # The reload is a bare /checkout: the page is rebuilt from the saved cart, which never
      # holds the restart intent, so only this tab's copy of it can let the payment through.
      refresh
      expect(page).to have_current_path("/checkout")
      expect(page).to have_cart_item(@product.name)
      fill_checkout_form(@product, logged_in_user: @buyer, email: @buyer.email)

      click_on "Pay", text: CheckoutHelpers::PAY_BUTTON_TEXT
      expect(page).to have_text("Your purchase was successful!")

      expect(@subscription.reload).to be_alive
      expect(@product.subscriptions.count).to eq(1)
    end
  end

  context "with the India mandate feature" do
    before do
      Feature.activate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @seller)
      @buyer.update!(credit_card: nil)
      @subscription.update!(credit_card: nil)
    end

    after do
      Feature.deactivate_user(StripeChargeProcessor::INDIA_CARD_MANDATE_RELIABILITY_FEATURE, @seller)
    end

    it "keeps a guest restart stopped while Stripe reports the new mandate as pending" do
      visit "/checkout?product=#{@product.unique_permalink}&option=#{@tier.external_id}&quantity=1"

      fill_checkout_form(
        @product,
        email: @buyer.email,
        credit_card: { number: "4000003560000123" }
      )
      click_on "Pay", text: CheckoutHelpers::PAY_BUTTON_TEXT

      failure_message = "We could not verify this card for recurring payments."
      challenge_or_failure = <<~XPATH.squish
        //iframe[starts-with(@src, 'https://js.stripe.com/v3/three-ds-2-challenge')]
        | //*[@role='alert' and contains(normalize-space(.), '#{failure_message}')]
      XPATH
      expect(page).to have_xpath(challenge_or_failure, wait: 60)
      within_sca_frame(wait: 1) { click_on "Complete" } if page.has_selector?(SCA_CHALLENGE_IFRAME, wait: 0)

      expect(page).to have_text(failure_message)
      expect(@subscription.reload).not_to be_alive
      expect(@subscription.stripe_mandate_id).to be_nil
      expect(@subscription.credit_card).to be_nil
      expect(@product.subscriptions.count).to eq(1)
    end
  end

  context "when the restart requires 3D Secure" do
    before do
      @seller.update!(check_merchant_account_is_linked: true)
      @merchant_account = create(:merchant_account_stripe_connect, user: @seller)
      @buyer.update!(credit_card: nil)

      # Create a real Stripe PaymentIntent on the Connect account that requires 3DS action.
      # UpdaterService's off_session charge auto-succeeds for test cards, so we pre-create
      # the PI and stub UpdaterService to return it.
      @payment_intent = Stripe::PaymentIntent.create(
        {
          amount: 10_00,
          currency: "usd",
          payment_method: "pm_card_threeDSecure2Required",
          payment_method_types: ["card"],
          confirm: true,
        },
        { stripe_account: @merchant_account.charge_processor_merchant_id }
      )

      tier_price_cents = @product.read_attribute(:price_cents)
      @upgrade_purchase = create(:purchase_in_progress,
                                 link: @product,
                                 purchaser: @buyer,
                                 email: @buyer.email,
                                 subscription: @subscription,
                                 price_cents: tier_price_cents,
                                 variant_attributes: [@tier],
                                 merchant_account: @merchant_account)
      @upgrade_purchase.create_processor_payment_intent!(intent_id: @payment_intent.id)

      updater_double = instance_double(Subscription::UpdaterService)
      allow(Subscription::UpdaterService).to receive(:new).and_return(updater_double)
      allow(updater_double).to receive(:perform) do
        sub = Subscription.find(@subscription.id)
        sub.resubscribe!
        sub.update_flag!(:is_resubscription_pending_confirmation, true, true)
        {
          success: true,
          requires_card_action: true,
          client_secret: @payment_intent.client_secret,
          purchase: {
            id: @upgrade_purchase.secure_external_id(scope: "confirm", expires_at: 1.hour.from_now),
            stripe_connect_account_id: @merchant_account.charge_processor_merchant_id
          }
        }
      end
    end

    it "completes the SCA challenge and restarts the subscription" do
      login_as @buyer
      visit "/checkout?product=#{@product.unique_permalink}&option=#{@tier.external_id}&quantity=1"

      expect(page).to have_cart_item(@product.name)
      fill_checkout_form(@product, logged_in_user: @buyer, email: @buyer.email,
                                   credit_card: { number: "4000002500003155" })

      click_on "Pay", text: CheckoutHelpers::PAY_BUTTON_TEXT
      within_sca_frame { click_on "Complete" }

      expect(page).to have_text("Your purchase was successful!")

      expect(@subscription.reload).to be_alive
      expect(@subscription.cancelled_at).to be_nil
      expect(@product.subscriptions.count).to eq(1)
    end
  end

  context "when the bank asks the buyer to approve the payment" do
    before do
      Feature.activate_user(:membership_card_action, @seller)
      @subscription.original_purchase.update!(succeeded_at: 2.months.ago)
    end

    after { Feature.deactivate_user(:membership_card_action, @seller) }

    def pay_with(credit_card)
      visit "/checkout?product=#{@product.unique_permalink}&option=#{@tier.external_id}&quantity=1"
      fill_checkout_form(@product, logged_in_user: (@buyer if credit_card.nil?), email: @buyer.email, credit_card:)
      click_on "Pay", text: CheckoutHelpers::PAY_BUTTON_TEXT
    end

    it "restarts the membership on a new card, and the bank does not ask again at the renewal" do
      pay_with({ number: "4000002500003155" })
      within_sca_frame { click_on "Complete" }

      expect(page).to have_text("Your purchase was successful!", wait: 60)
      expect(@subscription.reload).to be_alive
      expect(@subscription.credit_card.visual).to eq("**** **** **** 3155")
      travel_to(@subscription.end_time_of_subscription + 1.hour)
      expect(@subscription.charge!).to be_successful
    end

    it "leaves the membership ended on its former card when the buyer does not approve" do
      pay_with({ number: "4000002500003155" })
      within_sca_frame { click_on "Fail" }

      expect(page).to have_text(PurchaseErrorCode::MEMBERSHIP_BANK_DID_NOT_APPROVE_MESSAGE)
      expect(@subscription.reload).not_to be_alive
      expect(@subscription.credit_card).to eq(@credit_card)
    end

    it "restarts the membership on the saved card" do
      card = create(:credit_card, chargeable: create(:chargeable, card: StripePaymentMethodHelper.success_with_sca_at_every_payment))
      [@buyer, @subscription].each { it.update!(credit_card: card) }
      login_as @buyer
      pay_with(nil)
      within_sca_frame { click_on "Complete" }

      expect(page).to have_text("Your purchase was successful!", wait: 60)
      expect(@subscription.reload).to be_alive
      expect(@subscription.credit_card).to eq(card)
    end
  end

  it "asks for a refresh if the buyer changes the saved card in another tab" do
    @subscription.original_purchase.update!(succeeded_at: 2.months.ago)
    login_as @buyer
    visit "/checkout?product=#{@product.unique_permalink}&option=#{@tier.external_id}&quantity=1"
    fill_checkout_form(@product, logged_in_user: @buyer, email: @buyer.email)
    @buyer.update!(credit_card: create(:credit_card))

    expect do
      click_on "Pay", text: CheckoutHelpers::PAY_BUTTON_TEXT
      expect(page).to have_text("Please refresh checkout and select your payment method again.")
    end.not_to change { @subscription.purchases.count }
    expect(@subscription.reload).to have_attributes(credit_card: @credit_card, alive?: false)
  end

  it "charges the saved card that checkout shows, and not the refused card of the membership" do
    refused_card = create(:credit_card, chargeable: create(:chargeable, card: StripePaymentMethodHelper.success_charge_decline))
    @subscription.update!(credit_card: refused_card)
    @subscription.original_purchase.update!(succeeded_at: 2.months.ago)
    login_as @buyer
    visit "/checkout?product=#{@product.unique_permalink}&option=#{@tier.external_id}&quantity=1"
    fill_checkout_form(@product, logged_in_user: @buyer, email: @buyer.email)
    click_on "Pay", text: CheckoutHelpers::PAY_BUTTON_TEXT

    expect(page).to have_text("Your purchase was successful!", wait: 60)
    expect(@subscription.reload).to be_alive
    expect(@subscription.credit_card).to eq(@credit_card)
  end

  context "when the cancelled membership is offered as a cross-sell on another product" do
    let(:other_product) { create(:product, user: @seller, name: "Sketching bundle", price_cents: 300) }
    let(:updater_double) { instance_double(Subscription::UpdaterService) }

    before do
      create(:upsell, text: "Rejoin the membership", seller: @seller, product: @product, selected_products: [other_product], cross_sell: true)
      allow(Subscription::UpdaterService).to receive(:new).and_return(updater_double)
      allow(updater_double).to receive(:perform) do
        Subscription.find(@subscription.id).resubscribe!
        { success: true, success_message: "Your membership has been restarted!" }
      end
    end

    it "restarts the membership once when the buyer accepts the cross-sell, and charges the unrelated product once" do
      login_as @buyer
      visit "/checkout?product=#{other_product.unique_permalink}&quantity=1"
      expect(page).to have_cart_item(other_product.name)
      fill_checkout_form(other_product, logged_in_user: @buyer, email: @buyer.email)

      expect do
        click_on "Pay", text: CheckoutHelpers::PAY_BUTTON_TEXT
        within_modal "Rejoin the membership" do
          click_on "Add to cart"
        end
        expect(page).to have_text("Your purchase was successful!")
      end.to change { other_product.sales.successful.count }.by(1)

      expect(page).not_to have_selector("[role=alert]", text: "You weren't charged for this membership")
      expect(Subscription::UpdaterService).to have_received(:new).once
      expect(@subscription.reload).to be_alive
      expect(@product.subscriptions.count).to eq(1)
      expect(Charge.count).to eq(1)
    end

    it "leaves the cancelled membership alone when the buyer declines the cross-sell" do
      login_as @buyer
      visit "/checkout?product=#{other_product.unique_permalink}&quantity=1"
      expect(page).to have_cart_item(other_product.name)
      fill_checkout_form(other_product, logged_in_user: @buyer, email: @buyer.email)

      expect do
        click_on "Pay", text: CheckoutHelpers::PAY_BUTTON_TEXT
        within_modal "Rejoin the membership" do
          click_on "Continue without adding"
        end
        expect(page).to have_text("Your purchase was successful!")
      end.to change { other_product.sales.successful.count }.by(1)

      expect(Subscription::UpdaterService).not_to have_received(:new)
      expect(@subscription.reload).not_to be_alive
      expect(@product.subscriptions.count).to eq(1)
      expect(@product.sales.successful.count).to eq(1)
    end
  end

  context "when the cancelled membership is only a stale line in the saved cart" do
    let(:other_product) { create(:product, user: @seller, name: "Sketching bundle", price_cents: 300) }

    before do
      cart = create(:cart, user: @buyer)
      create(:cart_product, cart:, product: @product, option: @tier, created_at: 1.year.ago)
    end

    it "asks the buyer to review the membership and buys only the other product after removal" do
      expect(Subscription::UpdaterService).not_to receive(:new)

      login_as @buyer
      visit "/checkout?product=#{other_product.unique_permalink}&quantity=1"

      expect(page).to have_text("Restart your membership?")
      expect(page).to have_link("Review membership", href: manage_subscription_path(@subscription.external_id))
      click_on "Remove from cart"
      expect(page).to have_cart_item(other_product.name)
      fill_checkout_form(other_product, logged_in_user: @buyer, email: @buyer.email)

      expect do
        click_on "Pay", text: CheckoutHelpers::PAY_BUTTON_TEXT
        expect(page).to have_text("Your purchase was successful!")
      end.to change { other_product.sales.successful.count }.by(1)

      # The unrelated purchase is the only charge and the membership is still inactive.
      expect(@product.subscriptions.count).to eq(1)
      expect(@subscription.reload).not_to be_alive
      expect(@subscription.deactivated_at).to be_present
      expect(@product.sales.successful.count).to eq(1)
      expect(Charge.count).to eq(1)
    end

    it "restarts the membership when the buyer arrives at checkout asking for it" do
      updater_double = instance_double(Subscription::UpdaterService)
      allow(Subscription::UpdaterService).to receive(:new).and_return(updater_double)
      allow(updater_double).to receive(:perform) do
        Subscription.find(@subscription.id).resubscribe!
        { success: true, success_message: "Your membership has been restarted!" }
      end

      login_as @buyer
      visit "/checkout?product=#{@product.unique_permalink}&option=#{@tier.external_id}&quantity=1"

      expect(page).to have_cart_item(@product.name)
      fill_checkout_form(@product, logged_in_user: @buyer, email: @buyer.email)
      click_on "Pay", text: CheckoutHelpers::PAY_BUTTON_TEXT

      expect(page).to have_text("Your purchase was successful!")
      expect(@subscription.reload).to be_alive
      expect(@product.subscriptions.count).to eq(1)
    end
  end
end
