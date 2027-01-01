# frozen_string_literal: true

require "spec_helper"

describe "Membership change with a card whose bank asks at every payment", :js, type: :system do
  include ManageSubscriptionHelpers

  before do
    MerchantAccount.find_or_create_by!(user_id: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id) do |ma|
      ma.charge_processor_alive_at = Time.current
    end

    setup_subscription(recurrence: BasePrice::Recurrence::QUARTERLY)
    card = create(:credit_card, user: @user, chargeable: create(:chargeable, card: StripePaymentMethodHelper.success_with_sca_at_every_payment))
    @subscription.update!(credit_card: card)
    travel_to(today)
    @seller = @product.user
    flags.each { Feature.activate_user(_1, @seller) }
  end

  after { flags.each { Feature.deactivate_user(_1, @seller) } }

  let(:today) { @originally_subscribed_at + 1.month }
  let(:flags) { [:membership_card_action, :membership_manage_sessions, :embedded_checkout] }

  context "in a tab" do
    before do
      setup_subscription_token
      visit "/subscriptions/#{@subscription.external_id}/manage?token=#{@subscription.token}"
      choose "Second Tier"
      expect(page).to have_text "You'll be charged"
      click_on "Update membership"
    end

    it "moves to the new tier after the buyer approves" do
      within_sca_frame { click_on "Complete" }

      expect(page).to have_alert(text: "Your membership has been updated.")
      expect(@subscription.reload.original_purchase.variant_attributes).to eq([@new_tier])
      expect(@subscription.purchases.is_upgrade_purchase.last).to be_successful
    end

    it "keeps the old tier and says what to do when the buyer does not approve" do
      within_sca_frame { click_on "Fail" }

      expect(page).to have_alert(text: PurchaseErrorCode::MEMBERSHIP_BANK_DID_NOT_APPROVE_MESSAGE)
      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
      expect(@subscription.purchases.is_upgrade_purchase.last).to be_failed
    end
  end

  context "with a new card" do
    before do
      @former_card = @subscription.credit_card
      setup_subscription_token
      visit "/subscriptions/#{@subscription.external_id}/manage?token=#{@subscription.token}"
      choose "Second Tier"
      click_on "Use a different card?"
      fill_in_credit_card(number: "4000002760003184")
      expect(page).to have_text "You'll be charged"
      click_on "Update membership"
      # The bank asks when the card is saved, and again at the payment.
      within_sca_frame { click_on "Complete" }
      expect(page).to have_no_selector(SCA_CHALLENGE_IFRAME)
    end

    it "moves to the new tier and the new card after the buyer approves the payment" do
      within_sca_frame { click_on "Complete" }

      expect(page).to have_alert(text: "Your membership has been updated.")
      expect(@subscription.reload.original_purchase.variant_attributes).to eq([@new_tier])
      expect(@subscription.credit_card.visual).to eq("**** **** **** 3184")
    end

    it "keeps the old tier and the old card when the buyer does not approve the payment" do
      within_sca_frame { click_on "Fail" }

      expect(page).to have_alert(text: PurchaseErrorCode::MEMBERSHIP_BANK_DID_NOT_APPROVE_MESSAGE)
      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
      expect(@subscription.credit_card).to eq(@former_card)
    end
  end

  context "in a frame on the seller's site" do
    before do
      session = @subscription.manage_session(expires_at: 1.hour.from_now)
      seller_site = "http://localhost:#{Capybara.server_port}"
      @seller.update!(embedded_checkout_sites: [seller_site])
      manage_url = manage_subscription_url(@subscription.external_id, manage_session: session, embed: true, host: Capybara.app_host)

      visit "#{seller_site}/healthcheck"
      expect(page.evaluate_script("location.origin")).to eq(seller_site)
      page.execute_script(<<~JS, manage_url)
        const frame = document.createElement("iframe");
        frame.id = "membership";
        frame.src = arguments[0];
        frame.style.cssText = "width: 480px; height: 900px; border: 0";
        document.body.replaceChildren(frame);
      JS
    end

    it "asks the member by email before a more expensive plan" do
      within_frame("membership") do
        choose "Second Tier"
        click_on "Email me a link to confirm"
        expect(page).to have_text("Email the link again")
      end

      expect(@subscription.reload.original_purchase).to eq(@original_purchase)
      expect(@subscription.purchases.is_upgrade_purchase).to be_empty
    end

    context "when a payment is due" do
      let(:today) { @originally_subscribed_at + 4.months }

      def pay_in_frame
        within_frame("membership") do
          expect(page).to have_text("A payment is due.")
          click_on "Pay US$"
          yield
        end
      end

      it "takes the payment after the buyer approves" do
        pay_in_frame do
          within_sca_frame { click_on "Complete" }
          expect(page).to have_text("You paid US$")
        end

        expect(@subscription.reload).not_to be_overdue_for_charge
        expect(@subscription.purchases.last).to be_successful
      end

      it "says what to do when the buyer does not approve" do
        pay_in_frame do
          within_sca_frame { click_on "Fail" }
          expect(page).to have_text(PurchaseErrorCode::MEMBERSHIP_BANK_DID_NOT_APPROVE_MESSAGE)
        end

        expect(@subscription.reload).to be_overdue_for_charge
        expect(@subscription.purchases.last).to be_failed
      end
    end
  end
end
