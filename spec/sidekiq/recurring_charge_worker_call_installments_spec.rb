# frozen_string_literal: true

require "spec_helper"

describe RecurringChargeWorker do
  context "when a call is sold in installments" do
    let(:product) do
      create(:call_product, :available_for_a_year, price_cents: 300_00).tap { create(:product_installment_plan, link: _1, number_of_installments: 3) }.reload
    end
    let(:credit_card) { CreditCard.new(charge_processor_id: "stripe", visual: "**** 4242", card_type: "visa").tap { _1.save!(validate: false) } }
    let(:subscription) { create(:subscription, link: product, is_installment_plan: true, charge_occurrence_count: 3, credit_card:) }
    let!(:booking) do
      create(:call_purchase, link: product, subscription:, is_original_subscription_purchase: true, is_installment_payment: true,
                             installment_plan: product.installment_plan, price_cents: 100_00, variant_attributes: [product.alive_variants.first]).call
    end
    let(:charged_cents) { [] }

    before do
      chargeable = double("chargeable").as_null_object
      allow(chargeable).to receive_messages(charge_processor_ids: ["stripe"], charge_processor_id: "stripe", visual: "**** 4242", card_type: "visa",
                                            fingerprint: "fp", expiry_month: 12, expiry_year: 2030, country: "US", zip_code: nil, funding_type: "credit",
                                            requires_mandate?: false, can_be_saved?: false, stripe_setup_intent_id: nil, stripe_payment_intent_id: nil)
      allow_any_instance_of(CreditCard).to receive(:to_chargeable).and_return(chargeable)
      allow(ChargeProcessor).to receive(:create_payment_intent_or_charge!) do |*args, **|
        charged_cents << args[2]
        raise ChargeProcessorCardError.new("card_declined", "Declined") if declined
        charge = BaseProcessorCharge.new.tap do
          _1.charge_processor_id = StripeChargeProcessor.charge_processor_id
          _1.id = "ch_#{charged_cents.size}"
          _1.status = "succeeded"
          _1.refunded = false
          _1.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, args[2])
        end
        ChargeIntent.new.tap { _1.charge = charge }
      end
    end

    def renew
      travel_to(subscription.reload.end_time_of_subscription + 1.minute)
      described_class.new.perform(subscription.id)
    end

    context "and the card works" do
      let(:declined) { false }

      it "charges the remaining installments without booking the call again" do
        3.times { renew }

        expect(charged_cents).to eq [100_00, 100_00]
        expect(subscription.purchases.successful.count).to eq 3
        expect(Call.all).to eq [booking]
      end

      it "keeps the slot taken once the plan is paid off" do
        2.times { renew }
        EndSubscriptionWorker.new.perform(subscription.id)

        expect(subscription.reload.ended_at).to be_present
        expect(Call.occupies_availability).to eq [booking]
      end
    end

    context "and the card is declined" do
      let(:declined) { true }

      it "records the failed payment" do
        renew

        expect(subscription.purchases.failed.sole).to have_attributes(price_cents: 100_00, call: nil)
      end

      it "frees the slot once the plan fails" do
        subscription.unsubscribe_and_fail!

        expect(Call.occupies_availability).to be_empty
      end
    end
  end

  it "still requires a booking on the first payment" do
    product = create(:call_product, :available_for_a_year)
    purchase = build(:purchase, link: product, subscription: build(:subscription, link: product), is_original_subscription_purchase: true)

    expect(purchase).not_to be_valid
    expect(purchase.errors[:call]).to be_present
  end
end
