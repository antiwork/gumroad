# frozen_string_literal: true

describe ScheduleMembershipPriceUpdatesJob do
  describe "perform" do
    context "for a non-tiered membership variant" do
      it "does nothing" do
        variant = create(:variant)
        purchase = create(:purchase, variant_attributes: [variant])
        create(:subscription, original_purchase: purchase)

        expect do
          described_class.new.perform(variant.id)
        end.not_to change { SubscriptionPlanChange.count }
      end
    end

    context "for a membership tier" do
      let(:yearly_price) { 10_99 }
      let(:product) do
        recurrence_price_values = [
          { monthly: { enabled: true, price_cents: 3_00 }, yearly: { enabled: true, price_cents: yearly_price } },
          { monthly: { enabled: true, price_cents: 5_00 }, yearly: { enabled: true, price_cents: 24_99 } }
        ]
        create(:membership_product_with_preset_tiered_pricing, recurrence_price_values:)
      end
      let(:effective_on) { 7.days.from_now.to_date }
      let(:enabled_tier) do
        tier = product.tiers.first
        tier.update!(apply_price_changes_to_existing_memberships: true, subscription_price_change_effective_date: effective_on)
        tier
      end
      let(:disabled_tier) { product.tiers.last }
      let(:new_price) { enabled_tier.prices.find_by(recurrence: "monthly").price_cents }
      let(:original_price) { new_price - 1_00 }
      let(:enabled_subscription) { create(:membership_purchase, price_cents: original_price, link: product, variant_attributes: [enabled_tier]).subscription }
      let(:disabled_subscription) { create(:membership_purchase, link: product, variant_attributes: [disabled_tier]).subscription }

      context "for a tier with apply_price_changes_to_existing_memberships disabled" do
        it "does nothing" do
          described_class.new.perform(disabled_tier.id)

          expect(SubscriptionPlanChange.count).to eq(0)
        end

        context "that has a pending plan change to an enabled tier" do
          it "records a plan change" do
            subscription = create(:membership_purchase, link: product, variant_attributes: [disabled_tier]).subscription
            create(:subscription_plan_change, subscription:, tier: enabled_tier)

            described_class.new.perform(enabled_tier.id)

            expect(subscription.subscription_plan_changes.for_product_price_change.alive.count).to eq(1)
          end
        end
      end

      context "for a tier with apply_price_changes_to_existing_memberships enabled" do
        it "records a plan change for each live or pending cancellation subscription on the next charge after the effective date" do
          effective_on_next_billing_period = create(:membership_purchase, link: product, variant_attributes: [enabled_tier], succeeded_at: 2.weeks.ago).subscription
          effective_in_two_billing_periods = create(:membership_purchase, link: product, variant_attributes: [enabled_tier], succeeded_at: 25.days.ago).subscription
          pending_cancellation = create(:membership_purchase, link: product, variant_attributes: [enabled_tier], succeeded_at: 2.weeks.ago).tap do
            _1.subscription.update!(cancelled_at: 1.day.ago)
          end.subscription
          create(:membership_purchase, link: product, variant_attributes: [disabled_tier])
          create(:membership_purchase, variant_attributes: [disabled_tier])
          create(:membership_purchase)

          expect do
            described_class.new.perform(enabled_tier.id)
          end.to change { SubscriptionPlanChange.count }.by(3)
             .and change { Purchase.count }.by(0) # test that `Subscription#update_current_plan!` changes are rolled back

          expect(effective_on_next_billing_period.subscription_plan_changes.for_product_price_change.alive.count).to eq(1)
          expect(effective_on_next_billing_period.subscription_plan_changes.sole.effective_on).to eq(effective_on_next_billing_period.end_time_of_subscription.to_date)

          expect(pending_cancellation.subscription_plan_changes.for_product_price_change.alive.count).to eq(1)
          expect(pending_cancellation.subscription_plan_changes.sole.effective_on).to eq(pending_cancellation.end_time_of_subscription.to_date)

          expect(effective_in_two_billing_periods.subscription_plan_changes.for_product_price_change.alive.count).to eq(1)
          expect(effective_in_two_billing_periods.subscription_plan_changes.sole.effective_on).to eq(
            (effective_in_two_billing_periods.end_time_of_subscription + effective_in_two_billing_periods.period).to_date
          )
        end

        context "when the subscription has an offer code" do
          it "applies the offer code when calculating the new price" do
            offer_code = create(:offer_code, user: product.user, amount_cents: 1_50)
            enabled_subscription.original_purchase.update!(offer_code:)

            expect do
              described_class.new.perform(enabled_tier.id)
            end.to change { enabled_subscription.subscription_plan_changes.count }.by(1)
               .and change { Purchase.count }.by(0) # test that `Subscription#update_current_plan!` changes are rolled back

            latest_plan_change = enabled_subscription.subscription_plan_changes.for_product_price_change.last
            expect(latest_plan_change.tier).to eq enabled_tier
            expect(latest_plan_change.recurrence).to eq enabled_subscription.recurrence
            expect(latest_plan_change.perceived_price_cents).to eq new_price - 1_50
          end

          it "keeps a member free whose code takes off the full price for good" do
            offer_code = create(:percentage_offer_code, products: [product], amount_percentage: 100)
            enabled_subscription.original_purchase.update!(offer_code:, displayed_price_cents: 0)

            expect { described_class.new.perform(enabled_tier.id) }.not_to change { SubscriptionPlanChange.count }
          end

          context "that covers only the first charges" do
            let(:billing_cycles) { 1 }

            before do
              offer_code = create(:percentage_offer_code, products: [product], amount_percentage: 50, duration_in_billing_cycles: billing_cycles)
              purchase = enabled_subscription.original_purchase
              purchase.update!(offer_code:, displayed_price_cents: original_price / 2)
              purchase.create_purchase_offer_code_discount!(
                offer_code:, offer_code_amount: 50, offer_code_is_percent: true,
                pre_discount_minimum_price_cents: original_price, duration_in_billing_cycles: billing_cycles
              )
            end

            it "leaves out a code that has run out" do
              described_class.new.perform(enabled_tier.id)

              expect(enabled_subscription.subscription_plan_changes.sole.perceived_price_cents).to eq new_price
            end

            it "does nothing when the full price has not changed" do
              enabled_tier.prices.alive.find_by(recurrence: "monthly").update!(price_cents: original_price)

              expect { described_class.new.perform(enabled_tier.id) }.not_to change { SubscriptionPlanChange.count }
            end

            it "drops the pending raise when the tier goes back to the full price the member pays now" do
              described_class.new.perform(enabled_tier.id)
              pending = enabled_subscription.subscription_plan_changes.sole
              enabled_tier.prices.alive.find_by(recurrence: "monthly").update!(price_cents: original_price)

              expect { described_class.new.perform(enabled_tier.id) }.not_to change { SubscriptionPlanChange.count }

              expect(pending.reload).to be_deleted
            end

            context "when the member picked their own price" do
              let(:pending_changes) { enabled_subscription.subscription_plan_changes.alive }

              before { enabled_tier.update!(customizable_price: true) }

              def pick(price_cents)
                enabled_subscription.original_purchase.purchase_offer_code_discount.update!(pre_discount_displayed_price_cents: price_cents)
              end

              def set_minimum(price_cents)
                enabled_tier.prices.alive.find_by(recurrence: "monthly").update!(price_cents:)
                described_class.new.perform(enabled_tier.id)
              end

              it "keeps a price that is above the new minimum" do
                pick(new_price + 5_00)

                expect { described_class.new.perform(enabled_tier.id) }.not_to change { SubscriptionPlanChange.count }
              end

              it "raises a price that is below the new minimum, and drops the raise when the minimum goes back" do
                pick(new_price + 5_00)

                set_minimum(new_price + 6_00)
                expect(pending_changes.sole.perceived_price_cents).to eq new_price + 6_00

                set_minimum(new_price)
                expect(pending_changes).to be_empty
              end

              it "raises a lower price the member asked for, also when the job runs again" do
                pick(new_price + 5_00)
                own_change = create(:subscription_plan_change, subscription: enabled_subscription, tier: enabled_tier, recurrence: "monthly", perceived_price_cents: original_price - 50)

                2.times { described_class.new.perform(enabled_tier.id) }

                expect(pending_changes).to include(own_change)
                expect(pending_changes.for_product_price_change.sole.perceived_price_cents).to eq new_price
              end

              it "follows the minimum when the member picked the minimum" do
                pick(original_price)

                set_minimum(original_price - 50)

                expect(pending_changes.sole.perceived_price_cents).to eq original_price - 50
              end
            end

            context "when the member also has an existing-customer code" do
              let(:discounted_new_price) { new_price - (new_price * 0.2).round }

              before do
                buyer = create(:user)
                enabled_subscription.update!(user: buyer)
                enabled_subscription.original_purchase.update!(purchaser: buyer, email: buyer.email)
                create(:percentage_offer_code, products: [product], code: "loyal", amount_percentage: 20, existing_customers_only: true, ownership_products: [product])
              end

              it "applies that code to the new price, and renewals keep it" do
                described_class.new.perform(enabled_tier.id)
                change = enabled_subscription.subscription_plan_changes.sole
                expect(change.perceived_price_cents).to eq discounted_new_price

                change.update!(notified_subscriber_at: Time.current)
                travel_to(enabled_subscription.end_time_of_subscription + 1.minute)
                RecurringChargeWorker.new.perform(enabled_subscription.id)
                expect(Subscription.find(enabled_subscription.id).current_subscription_price_cents).to eq discounted_new_price
              end

              it "applies that code when a price change is already pending" do
                create(:subscription_plan_change, subscription: enabled_subscription, tier: enabled_tier, recurrence: "monthly", perceived_price_cents: new_price + 1_00, for_product_price_change: true)

                described_class.new.perform(enabled_tier.id)

                expect(enabled_subscription.subscription_plan_changes.alive.sole.perceived_price_cents).to eq discounted_new_price
              end

              context "when the first code ends between now and the raise" do
                let(:billing_cycles) { 2 }

                it "applies the existing-customer code" do
                  enabled_tier.update!(subscription_price_change_effective_date: 40.days.from_now.to_date)

                  described_class.new.perform(enabled_tier.id)

                  expect(enabled_subscription.subscription_plan_changes.sole.perceived_price_cents).to eq discounted_new_price
                end
              end
            end

            context "when it still covers the next charge" do
              let(:billing_cycles) { 2 }

              it "applies the code if the raise starts with that charge" do
                described_class.new.perform(enabled_tier.id)

                expect(enabled_subscription.subscription_plan_changes.sole.perceived_price_cents).to eq new_price / 2
              end

              it "leaves out the code if the raise starts later" do
                enabled_tier.update!(subscription_price_change_effective_date: 40.days.from_now.to_date)

                described_class.new.perform(enabled_tier.id)

                expect(enabled_subscription.subscription_plan_changes.sole.perceived_price_cents).to eq new_price
              end
            end
          end
        end

        context "when the subscription has a pending plan change" do
          context "that will switch away from the given tier" do
            it "does nothing" do
              create(:subscription_plan_change, subscription: enabled_subscription, tier: disabled_tier)
              expect do
                described_class.new.perform(enabled_tier.id)
              end.not_to change { enabled_subscription.subscription_plan_changes.count }
            end
          end

          context "that will switch to the given tier" do
            it "records a subscription plan change if the price is different from the agreed on price" do
              create(:subscription_plan_change, subscription: disabled_subscription, tier: enabled_tier, perceived_price_cents: new_price - 1)
              expect do
                described_class.new.perform(enabled_tier.id)
              end.to change { disabled_subscription.purchases.count }.by(0) # test that `Subscription#update_current_plan!` changes are rolled back
                 .and change { disabled_subscription.subscription_plan_changes.count }.by(1)

              latest_plan_change = disabled_subscription.subscription_plan_changes.for_product_price_change.last
              expect(latest_plan_change.tier).to eq enabled_tier
              expect(latest_plan_change.recurrence).to eq enabled_subscription.recurrence
              expect(latest_plan_change.perceived_price_cents).to eq new_price
              expect(latest_plan_change.effective_on).to eq(disabled_subscription.end_time_of_subscription.to_date)
            end

            it "does nothing but notify error tracker if the price is the same as the agreed on price" do
              expect(ErrorNotifier).to receive(:notify).with("Not adding a plan change for membership price change - subscription_id: #{disabled_subscription.id} - reason: price has not changed")
              create(:subscription_plan_change, subscription: disabled_subscription, tier: enabled_tier, perceived_price_cents: new_price)
              expect do
                described_class.new.perform(enabled_tier.id)
              end.not_to change { disabled_subscription.subscription_plan_changes.count }
            end
          end

          context "that switches billing periods" do
            it "records a subscription plan change if the new price is different from the agreed on price" do
              create(:subscription_plan_change, subscription: enabled_subscription, tier: enabled_tier, recurrence: "yearly", perceived_price_cents: yearly_price - 1)
              expect do
                described_class.new.perform(enabled_tier.id)
              end.to change { enabled_subscription.purchases.count }.by(0)
                 .and change { enabled_subscription.subscription_plan_changes.count }.by(1)

              latest_plan_change = enabled_subscription.subscription_plan_changes.for_product_price_change.last
              expect(latest_plan_change.tier).to eq enabled_tier
              expect(latest_plan_change.recurrence).to eq "yearly"
              expect(latest_plan_change.perceived_price_cents).to eq yearly_price
            end

            it "does nothing but notify error tracker if the new price is the same as the agreed on price" do
              expect(ErrorNotifier).to receive(:notify).with("Not adding a plan change for membership price change - subscription_id: #{enabled_subscription.id} - reason: price has not changed")
              create(:subscription_plan_change, subscription: enabled_subscription, tier: enabled_tier, recurrence: "yearly", perceived_price_cents: yearly_price)
              expect do
                described_class.new.perform(enabled_tier.id)
              end.not_to change { enabled_subscription.subscription_plan_changes.count }
            end
          end

          it "drops the pending price change when the tier goes back to the price the member pays now" do
            subscription = create(:membership_purchase, price_cents: new_price, link: product, variant_attributes: [enabled_tier]).subscription
            pending = create(:subscription_plan_change, subscription:, tier: enabled_tier, recurrence: "monthly", perceived_price_cents: new_price + 2_00, for_product_price_change: true)

            expect { described_class.new.perform(enabled_tier.id) }.not_to change { subscription.subscription_plan_changes.count }

            expect(pending.reload).to be_deleted
          end

          it "schedules the latest price for a member who bought from another country than their card's" do
            subscription = create(:membership_purchase, price_cents: original_price, link: product, variant_attributes: [enabled_tier],
                                                        country: "United States", ip_country: "Canada", card_country: "US").subscription
            first_raise = create(:subscription_plan_change, subscription:, tier: enabled_tier, recurrence: "monthly", perceived_price_cents: new_price - 50, for_product_price_change: true)

            described_class.new.perform(enabled_tier.id)

            expect(first_raise.reload).to be_deleted
            expect(subscription.reload.latest_plan_change).to have_attributes(perceived_price_cents: new_price, for_product_price_change: true)
          end

          it "deletes existing plan changes for product price changes, but not user-initiated plan changes" do
            for_price_change = create(:subscription_plan_change, subscription: disabled_subscription, for_product_price_change: true, created_at: 1.minute.ago)
            by_user = create(:subscription_plan_change, subscription: disabled_subscription, tier: enabled_tier, perceived_price_cents: new_price - 1)

            described_class.new.perform(enabled_tier.id)

            expect(by_user.reload).not_to be_deleted
            expect(for_price_change.reload).to be_deleted
          end

          context "but updating the subscription raises an error" do
            it "rolls back the transaction and does not retry" do
              allow_any_instance_of(Subscription).to receive(:update_current_plan!).and_raise(Subscription::UpdateFailed)
              create(:subscription_plan_change, subscription: disabled_subscription, tier: enabled_tier, perceived_price_cents: new_price - 1)
              expect do
                described_class.new.perform(enabled_tier.id)
              end.not_to change { disabled_subscription.purchases.count }

              expect(described_class.jobs.size).to eq(0)
            end
          end
        end

        context "when the seller moves the effective date and keeps the price" do
          let(:pending_change) { enabled_subscription.subscription_plan_changes.for_product_price_change.alive.sole }

          before do
            enabled_subscription
            described_class.new.perform(enabled_tier.id)
          end

          def move_date_to(date)
            enabled_tier.update!(subscription_price_change_effective_date: date)
            described_class.new.perform(enabled_tier.id)
          end

          def current_change
            enabled_subscription.subscription_plan_changes.for_product_price_change.alive.sole
          end

          it "moves a pending change to the first renewal on or after a later date" do
            old_change = pending_change
            new_date = 100.days.from_now.to_date

            move_date_to(new_date)

            expect(old_change.reload).to be_deleted
            expect(current_change.perceived_price_cents).to eq(new_price)
            expect(current_change.effective_on).to be >= new_date
            expect(current_change.effective_on).to be < new_date + 32.days
          end

          it "moves a pending change back when the date becomes earlier again" do
            first_date = pending_change.effective_on
            move_date_to(100.days.from_now.to_date)
            move_date_to(effective_on)

            expect(current_change.effective_on).to eq(first_date)
          end

          it "holds the new price until a member who was already emailed is emailed again" do
            pending_change.update!(notified_subscriber_at: Time.current)
            old_date = pending_change.effective_on

            move_date_to(100.days.from_now.to_date)

            expect(current_change.notified_subscriber_at).to be_nil
            travel_to(old_date + 1.day) do
              expect(enabled_subscription.reload.latest_applicable_plan_change).to be_nil
            end
            travel_to(current_change.effective_on + 1.day) do
              expect(enabled_subscription.reload.latest_applicable_plan_change).to be_nil
              current_change.update!(notified_subscriber_at: Time.current)
              expect(enabled_subscription.reload.latest_applicable_plan_change).to eq(current_change)
            end
          end

          it "keeps the pending change and its notice when the new date leads to the same renewal" do
            pending_change.update!(notified_subscriber_at: Time.current)

            expect { move_date_to(effective_on + 1.day) }.not_to change { enabled_subscription.subscription_plan_changes.count }

            expect(pending_change.reload).not_to be_deleted
            expect(pending_change.notified_subscriber_at).to be_present
          end

          it "leaves a change the member asked for on its own schedule" do
            pending_change.mark_deleted!
            by_member = create(:subscription_plan_change, subscription: enabled_subscription, tier: enabled_tier, perceived_price_cents: new_price)

            expect { move_date_to(100.days.from_now.to_date) }.not_to change { enabled_subscription.subscription_plan_changes.count }

            expect(by_member.reload).not_to be_deleted
          end
        end

        context "for a fixed length subscription that has completed its charges" do
          it "does nothing" do
            sub = create(:membership_purchase, link: product, variant_attributes: [enabled_tier]).subscription
            sub.update!(charge_occurrence_count: 1)

            expect do
              described_class.new.perform(enabled_tier.id)
            end.not_to change { sub.reload.subscription_plan_changes.count }
          end
        end

        context "for a fixed length subscription with one charge left" do
          before { enabled_subscription.update!(charge_occurrence_count: 2) }

          it "records a plan change when that charge comes after the effective date" do
            described_class.new.perform(enabled_tier.id)

            expect(enabled_subscription.subscription_plan_changes.sole.perceived_price_cents).to eq new_price
          end

          it "does nothing when that charge comes before the effective date" do
            enabled_tier.update!(subscription_price_change_effective_date: 40.days.from_now.to_date)

            expect { described_class.new.perform(enabled_tier.id) }.not_to change { SubscriptionPlanChange.count }
          end

          it "drops the earlier plan change when the date moves past that charge" do
            described_class.new.perform(enabled_tier.id)
            enabled_tier.update!(subscription_price_change_effective_date: 40.days.from_now.to_date)

            described_class.new.perform(enabled_tier.id)

            expect(enabled_subscription.subscription_plan_changes.sole).to be_deleted
          end

          it "keeps a pending change to another tier" do
            change = create(:subscription_plan_change, subscription: enabled_subscription, tier: disabled_tier, for_product_price_change: true)
            enabled_tier.update!(subscription_price_change_effective_date: 40.days.from_now.to_date)

            described_class.new.perform(enabled_tier.id)

            expect(change.reload).not_to be_deleted
          end
        end

        context "for a subscription that is inactive" do
          it "does nothing" do
            enabled_subscription.deactivate!
            expect do
              described_class.new.perform(enabled_tier.id)
            end.not_to change { enabled_subscription.subscription_plan_changes.count }
          end
        end

        context "when the price has not changed" do
          it "does nothing but notify error tracker" do
            expect(ErrorNotifier).to receive(:notify).with("Not adding a plan change for membership price change - subscription_id: #{enabled_subscription.id} - reason: price has not changed")
            enabled_subscription.original_purchase.update!(displayed_price_cents: new_price)

            expect do
              described_class.new.perform(enabled_tier.id)
            end.not_to change { enabled_subscription.subscription_plan_changes.count }
          end
        end

        context "when the price for a recurrence is deleted" do
          it "does nothing but notify error tracker" do
            enabled_tier.prices.alive.find_by(recurrence: "monthly").mark_deleted!

            expect(ErrorNotifier).to receive(:notify).with(/subscription_id: #{enabled_subscription.id} - reason: zero or negative price/)

            expect do
              described_class.new.perform(enabled_tier.id)
            end.not_to change { enabled_subscription.reload.subscription_plan_changes.count }

            zero_price_plan_changes = enabled_subscription.subscription_plan_changes
                                                         .for_product_price_change
                                                         .where(perceived_price_cents: 0)
            expect(zero_price_plan_changes.count).to eq(0)
            expect(enabled_subscription.current_subscription_price_cents).to eq(original_price)
            expect(enabled_subscription.latest_applicable_plan_change).to be_nil
            expect(enabled_subscription.build_purchase.perceived_price_cents).to eq(original_price)
          end
        end
      end
    end
  end
end
