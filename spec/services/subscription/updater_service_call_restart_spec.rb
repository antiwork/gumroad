# frozen_string_literal: true

require "spec_helper"

describe Subscription::UpdaterService, "restarting a failed installment plan for a call" do
  let(:product) do
    create(:call_product, :available_for_a_year, price_cents: 300_00).tap { create(:product_installment_plan, link: _1, number_of_installments: 3) }.reload
  end
  let(:credit_card) { CreditCard.new(charge_processor_id: "stripe", visual: "**** 4242", card_type: "visa").tap { _1.save!(validate: false) } }
  let(:subscription) { create(:subscription, link: product, is_installment_plan: true, charge_occurrence_count: 3, credit_card:, user: create(:user)) }
  let(:slot) { { start_time: 80.days.from_now.change(usec: 0), end_time: 80.days.from_now.change(usec: 0) + 30.minutes } }
  let!(:purchase) do
    build(:call_purchase, link: product, subscription:, is_original_subscription_purchase: true, is_installment_payment: true,
                          installment_plan: product.installment_plan, price_cents: 100_00, variant_attributes: [product.alive_variants.first]).tap do
      _1.call = build(:call, purchase: _1, **slot)
      _1.save!
    end
  end

  before do
    allow_any_instance_of(described_class).to receive(:charge_user!).and_return({ success: true })
    travel_to(40.days.from_now)
    subscription.unsubscribe_and_fail!
  end

  def restart
    described_class.new(
      subscription: Subscription.find(subscription.id),
      params: { price_id: subscription.price.external_id, variants: [product.alive_variants.first.external_id], quantity: 1, use_existing_card: true,
                perceived_price_cents: 100_00, perceived_upgrade_price_cents: 100_00, contact_info: { email: purchase.email } },
      logged_in_user: subscription.user, gumroad_guid: "guid", remote_ip: "1.1.1.1"
    ).perform
  end

  def resell_slot
    build(:call_purchase, link: product, variant_attributes: [product.alive_variants.first]).tap do
      _1.call = build(:call, purchase: _1, **slot)
      _1.save!
    end
  end

  it "takes the slot back when it is still free" do
    expect(restart).to include(success: true)
    expect(subscription.reload).to be_alive
    expect(Call.occupies_availability).to eq [purchase.call]
  end

  it "refuses when someone else has booked the slot" do
    resold = resell_slot

    expect(restart).to eq(success: false, error_message: "Your call time has been booked by someone else, so this plan can't be restarted.")
    expect(subscription.reload).not_to be_alive
    expect(Call.occupies_availability).to eq [resold.call]
  end

  it "waits for the seller's call checkouts only on a restart" do
    busy = instance_double(Suo::Client::Redis, lock: nil)
    allow(SuoSemaphore).to receive(:seller_call_inventory).with(product.user_id, anything).and_return(busy)

    expect(restart).to include(success: false)
    subscription.resubscribe!
    expect(restart).to include(success: true)
  end

  it "lets the buyer finish paying after the call has happened" do
    resell_slot
    travel_to(slot[:end_time] + 1.day)

    expect(restart).to include(success: true)
  end
end
