# frozen_string_literal: true

require "spec_helper"

describe "The seller's offer to a member who is about to cancel", :js, type: :system do
  include ManageSubscriptionHelpers

  let(:offer_code) { create(:fixed_cancellation_discount_offer_code, user: @product.user, products: [@product]) }

  before do
    setup_subscription(recurrence: BasePrice::Recurrence::MONTHLY)
    # The browser displays the local date. Midnight UTC is April 30 in the Americas.
    @subscription.original_purchase.update!(succeeded_at: @originally_subscribed_at + 12.hours)
    offer_code
    Feature.activate_user(Subscription::CancellationOffer::FEATURE, @product.user)
    travel_to(@originally_subscribed_at + 1.week)
    setup_subscription_token
    visit "/subscriptions/#{@subscription.external_id}/manage?token=#{@subscription.token}"
    click_on "Cancel membership"
  end

  after { Feature.deactivate_user(Subscription::CancellationOffer::FEATURE, @product.user) }

  it "keeps the member at the lower price for the next payments" do
    manage_url = page.current_url
    within_modal "Keep your membership for $2 a month?" do
      expect(page).to have_text("If you stay, your next 3 payments, from May 1, 2020, are $2 instead of $3. After that, you pay $3 a month again.")
      click_on "Keep it for $2 a month"
    end

    expect(page).to have_alert(text: "Saved. Your next payment, on May 1, 2020, is $2.")
    expect(page).to_not have_modal
    expect(page).to have_text("You pay $2 a month for 3 more payments. After that, it's $3 a month.")
    expect(@subscription.reload).to be_alive(include_pending_cancellation: false)
    expect(@subscription.offer_code).to eq(offer_code)
    expect(@subscription.next_charge_price_cents).to eq(2_00)

    expect(page.current_url).to eq(manage_url)
    page.refresh
    expect(page).to have_text("You pay $2 a month for 3 more payments.")

    # Each member can take it once, so the next time the button cancels at once.
    click_on "Cancel membership"
    expect(page).to have_alert(text: "Your membership has been cancelled.")
    expect(@subscription.reload).to be_pending_cancellation
  end

  it "asks again with the offer as it is now when the seller changed it in the meantime" do
    within_modal "Keep your membership for $2 a month?" do
      offer_code.update!(amount_cents: 50)
      click_on "Keep it for $2 a month"
    end

    expect(page).to have_alert(text: "This offer just changed. Check it and try again.")
    expect(@subscription.reload.offer_code).to be_nil
    within_modal "Keep your membership for $2.50 a month?" do
      click_on "Keep it for $2.50 a month"
    end
    expect(page).to have_alert(text: "Saved. Your next payment, on May 1, 2020, is $2.50.")
    expect(@subscription.reload.next_charge_price_cents).to eq(2_50)
  end

  it "cancels for a member who doesn't want it" do
    within_modal do
      expect(page).to have_text("If you cancel, you keep your membership until May 1, 2020 and pay nothing more.")
      click_on "Cancel membership"
    end

    expect(page).to have_alert(text: "Your membership has been cancelled.")
    expect(@subscription.reload).to be_pending_cancellation
    expect(@subscription.offer_code).to be_nil
  end
end
