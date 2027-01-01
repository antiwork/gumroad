# frozen_string_literal: true

require "spec_helper"

describe "PurchaseSubscription", :vcr do
  include CurrencyHelper
  include ProductsHelper

  def verify_balance(user, expected_balance)
    expect(user.unpaid_balance_cents).to eq expected_balance
  end

  describe "Subscription#current_subscription_price_cents" do
    it "keeps a positive once-per-cart renewal total at the currency minimum" do
      subscription = build(:subscription, link: build(:product, price_currency_type: "usd"))
      auto_discount = double(offer_code: instance_double(OfferCode, is_cents?: true, once_per_cart?: true))
      allow(subscription).to receive(:reuse_original_discount_on_next_charge?).and_return(false)
      allow(subscription).to receive(:renewal_pre_discount_total_cents).and_return(2_00)
      allow(subscription).to receive(:auto_renewal_offer_code).and_return(auto_discount)
      allow(subscription).to receive(:auto_renewal_discount_amount_off_cents).and_return(1_50)

      expect(subscription.current_subscription_price_cents).to eq(99)
    end

    it "ranks automatic renewal discounts by their floored totals" do
      subscription = build(:subscription, link: build(:product, price_currency_type: "usd"))
      fixed_discount = double(
        offer_code: instance_double(OfferCode, is_cents?: true, once_per_cart?: true),
        offer_code_amount: 1_00,
        offer_code_is_percent: false
      )
      percentage_discount = double(
        offer_code: instance_double(OfferCode, is_cents?: false, once_per_cart?: false),
        offer_code_amount: 40,
        offer_code_is_percent: true
      )

      fixed_total = subscription.send(:auto_renewal_discounted_total_cents, fixed_discount, 1_50)
      percentage_total = subscription.send(:auto_renewal_discounted_total_cents, percentage_discount, 1_50)

      expect(fixed_total).to eq(99)
      expect(percentage_total).to eq(90)
      expect(1_50 - percentage_total).to be > 1_50 - fixed_total
    end
  end

  describe "subscriptions" do
    describe "original subscription purchase" do
      before do
        tier_prices = [
          { monthly: { enabled: true, price_cents: 2_00 }, quarterly: { enabled: true, price_cents: 12_00 },
            biannually: { enabled: true, price_cents: 20_00 }, yearly: { enabled: true, price_cents: 30_00 },
            every_two_years: { enabled: true, price_cents: 50_00 } },
          { monthly: { enabled: true, price_cents: 4_00 }, quarterly: { enabled: true, price_cents: 13_00 },
            biannually: { enabled: true, price_cents: 21_00 }, yearly: { enabled: true, price_cents: 31_00 },
            every_two_years: { enabled: true, price_cents: 51_00 } }
        ]
        @product = create(:membership_product_with_preset_tiered_pricing, recurrence_price_values: tier_prices)
        @seller = @product.user
        @merchant_account = create(:merchant_account, user: @seller)
        @buyer = create(:user)
        @purchase = create(:membership_purchase, link: @product, seller: @seller, subscription: @subscription, price_cents: 200, purchase_state: "in_progress", merchant_account: @merchant_account)
        @subscription = @purchase.subscription
        @buyer = @purchase.purchaser
      end

      describe "when set to successful" do
        it "increments seller's balance" do
          expect { @purchase.update_balance_and_mark_successful! }.to change {
            @purchase.link.user.reload.unpaid_balance_cents
          }.by(@purchase.payment_cents)
        end

        it "creates url_redirect" do
          expect { @purchase.update_balance_and_mark_successful! }.to change {
            UrlRedirect.count
          }
        end

        describe "subscription jobs" do
          it "enqueues a recurring charge" do
            freeze_time do
              @purchase.update_balance_and_mark_successful!

              expect(RecurringChargeWorker).to have_enqueued_sidekiq_job(@subscription.id).at(@subscription.reload.end_time_of_subscription)
            end
          end

          describe "renewal reminders" do
            before { allow(@subscription).to receive(:send_renewal_reminders?).and_return(true) }

            it "schedules a renewal reminder if the billing period is quarterly" do
              freeze_time do
                payment_option = @subscription.last_payment_option
                payment_option.update!(price: @product.prices.find_by(recurrence: "quarterly"))

                @purchase.update_balance_and_mark_successful!

                reminder_time = @subscription.reload.send_renewal_reminder_at
                expect(RecurringChargeReminderWorker).to have_enqueued_sidekiq_job(@subscription.id).at(reminder_time)
              end
            end

            it "schedules a renewal reminder if the billing period is biannually" do
              freeze_time do
                payment_option = @subscription.last_payment_option
                payment_option.update!(price: @product.prices.find_by(recurrence: "biannually"))

                @purchase.update_balance_and_mark_successful!

                reminder_time = @subscription.reload.send_renewal_reminder_at
                expect(RecurringChargeReminderWorker).to have_enqueued_sidekiq_job(@subscription.id).at(reminder_time)
              end
            end

            it "schedules a renewal reminder if the billing period is yearly" do
              freeze_time do
                payment_option = @subscription.last_payment_option
                payment_option.update!(price: @product.prices.find_by(recurrence: "yearly"))

                @purchase.update_balance_and_mark_successful!

                reminder_time = @subscription.reload.send_renewal_reminder_at
                expect(RecurringChargeReminderWorker).to have_enqueued_sidekiq_job(@subscription.id).at(reminder_time)
              end
            end

            %w[yearly every_two_years].each do |recurrence|
              it "also schedules an advance notice 30 days out if the billing period is #{recurrence}" do
                freeze_time do
                  @subscription.last_payment_option.update!(price: @product.prices.find_by(recurrence:))

                  @purchase.update_balance_and_mark_successful!

                  advance_at = @subscription.reload.end_time_of_subscription - 30.days
                  expect(RecurringChargeReminderWorker).to have_enqueued_sidekiq_job(@subscription.id, RecurringChargeReminderWorker::ADVANCE).at(advance_at)
                end
              end
            end

            it "schedules no advance notice once its time has passed" do
              freeze_time do
                @subscription.last_payment_option.update!(price: @product.prices.find_by(recurrence: "yearly"))
                allow_any_instance_of(Subscription).to receive(:end_time_of_subscription).and_return(20.days.from_now)

                @purchase.update_balance_and_mark_successful!

                expect(RecurringChargeReminderWorker.jobs.map { _1["args"] }).to eq([[@subscription.id]])
              end
            end

            it "schedules no advance notice if the billing period is quarterly" do
              freeze_time do
                @subscription.last_payment_option.update!(price: @product.prices.find_by(recurrence: "quarterly"))

                @purchase.update_balance_and_mark_successful!

                expect(RecurringChargeReminderWorker.jobs.map { _1["args"] }).to eq([[@subscription.id]])
              end
            end

            it "schedules a renewal reminder if the billing period is every two years" do
              freeze_time do
                payment_option = @subscription.last_payment_option
                payment_option.update!(price: @product.prices.find_by(recurrence: "every_two_years"))

                @purchase.update_balance_and_mark_successful!

                reminder_time = @subscription.reload.send_renewal_reminder_at
                expect(RecurringChargeReminderWorker).to have_enqueued_sidekiq_job(@subscription.id).at(reminder_time)
              end
            end

            it "schedules a renewal reminder if the billing period is monthly" do
              freeze_time do
                payment_option = @subscription.last_payment_option
                payment_option.update!(price: @product.prices.find_by(recurrence: "monthly"))

                @purchase.update_balance_and_mark_successful!

                reminder_time = @subscription.reload.send_renewal_reminder_at
                expect(RecurringChargeReminderWorker).to have_enqueued_sidekiq_job(@subscription.id).at(reminder_time)
              end
            end

            it "does not schedule a renewal reminder irrespective of the billing period if the feature is disabled" do
              allow(@subscription).to receive(:send_renewal_reminders?).and_return(false)

              freeze_time do
                payment_option = @subscription.last_payment_option
                payment_option.update!(price: @product.prices.find_by(recurrence: "quarterly"))

                @purchase.update_balance_and_mark_successful!

                expect(RecurringChargeReminderWorker.jobs.count).to eq(0)
              end
            end
          end

          describe "with shipping information" do
            before do
              @product = create(:product, user: @seller, is_recurring_billing: true, subscription_duration: :monthly, require_shipping: true)
              @subscription = create(:subscription, link: @product)
              @purchase = create(:purchase, is_original_subscription_purchase: true, credit_card: create(:credit_card), purchaser: @buyer,
                                            link: @product, seller: @seller, price_cents: 200, fee_cents: 10, purchase_state: "successful",
                                            full_name: "Edgar Gumstein", street_address: "123 Gum Road", country: "USA", state: "CA",
                                            city: "San Francisco", subscription: @subscription, zip_code: "94117")
            end

            it "is valid without shipping information" do
              @recurring_charge = build(:purchase, is_original_subscription_purchase: false, credit_card: create(:credit_card), purchaser: @buyer,
                                                   link: @product, seller: @seller, price_cents: 200, fee_cents: 10,
                                                   purchase_state: "in_progress", subscription: @subscription)
              expect(@recurring_charge.update_balance_and_mark_successful!).to be(true)
            end
          end

          describe "yearly subscriptions" do
            before do
              @product = create(:product, user: @seller, is_recurring_billing: true, subscription_duration: :yearly)
              @subscription = create(:subscription, link: @product)
              @purchase = build(:purchase, is_original_subscription_purchase: true, credit_card: create(:credit_card), purchaser: @buyer,
                                           link: @product, seller: @seller, subscription: @subscription, price_cents: 200, fee_cents: 10, purchase_state: "in_progress")
            end

            it "enqueues a recurring charge" do
              mail_double = double
              allow(mail_double).to receive(:deliver_later)
              freeze_time do
                @purchase.update_balance_and_mark_successful!

                expect(RecurringChargeWorker).to have_enqueued_sidekiq_job(@subscription.id)
                expect(RecurringChargeWorker.jobs.last["at"]).to be_within(2).of(1.year.from_now.to_f)
              end
            end
          end

          describe "quarterly subscriptions" do
            before do
              @product = create(:product, user: @seller, is_recurring_billing: true, subscription_duration: :quarterly)
              @subscription = create(:subscription, link: @product)
              @purchase = build(:purchase, is_original_subscription_purchase: true, credit_card: create(:credit_card), purchaser: @buyer,
                                           link: @product, seller: @seller, subscription: @subscription, price_cents: 200, fee_cents: 10, purchase_state: "in_progress")
            end

            it "enqueues a recurring charge" do
              mail_double = double
              allow(mail_double).to receive(:deliver_later)
              freeze_time do
                @purchase.update_balance_and_mark_successful!

                expect(RecurringChargeWorker).to have_enqueued_sidekiq_job(@subscription.id)
                expect(RecurringChargeWorker.jobs.last["at"]).to be_within(2).of(3.months.from_now.to_f)
              end
            end
          end

          describe "biannually subscriptions" do
            before do
              @product = create(:product, user: @seller, is_recurring_billing: true, subscription_duration: :biannually)
              @subscription = create(:subscription, link: @product)
              @purchase = build(:purchase, is_original_subscription_purchase: true, credit_card: create(:credit_card), purchaser: @buyer,
                                           link: @product, seller: @seller, subscription: @subscription, price_cents: 200, fee_cents: 10, purchase_state: "in_progress")
            end

            it "enqueues a recurring charge" do
              mail_double = double
              allow(mail_double).to receive(:deliver_later)
              freeze_time do
                @purchase.update_balance_and_mark_successful!

                expect(RecurringChargeWorker).to have_enqueued_sidekiq_job(@subscription.id)
                expect(RecurringChargeWorker.jobs.last["at"]).to be_within(2).of(6.months.from_now.to_f)
              end
            end
          end

          describe "every two years subscriptions" do
            before do
              @product = create(:product, user: @seller, is_recurring_billing: true, subscription_duration: :every_two_years)
              @subscription = create(:subscription, link: @product)
              @purchase = build(:purchase, is_original_subscription_purchase: true, credit_card: create(:credit_card), purchaser: @buyer,
                                           link: @product, seller: @seller, subscription: @subscription, price_cents: 200, fee_cents: 10, purchase_state: "in_progress")
            end

            it "enqueues a recurring charge" do
              mail_double = double
              allow(mail_double).to receive(:deliver_later)
              freeze_time do
                @purchase.update_balance_and_mark_successful!

                expect(RecurringChargeWorker).to have_enqueued_sidekiq_job(@subscription.id)
                expect(RecurringChargeWorker.jobs.last["at"]).to be_within(2).of(2.years.from_now.to_f)
              end
            end
          end
        end
      end
    end

    describe "recurring subscription purchase" do
      context "for a digital product" do
        let(:seller) { create(:named_seller) }
        let(:link) { create(:product, user: seller, is_recurring_billing: true, subscription_duration: :monthly) }
        let(:buyer) { create(:user) }
        let(:subscription) { create(:subscription, link:) }
        let(:purchase) do
          build(:purchase, credit_card: create(:credit_card), purchaser: buyer, link:, seller:,
                           price_cents: 200, fee_cents: 10, purchase_state: "in_progress", subscription:)
        end
        before do
          create(:purchase, subscription:, is_original_subscription_purchase: true)
          index_model_records(Purchase)
        end

        describe "when set to successful" do
          it "increments seller's balance" do
            expect { purchase.update_balance_and_mark_successful! }.to change {
              seller.reload.unpaid_balance_cents
            }.by(purchase.payment_cents)
          end

          it "creates url_redirect" do
            expect { purchase.update_balance_and_mark_successful! }.to change {
              UrlRedirect.count
            }
          end

          it "enqueues a job to send the receipt" do
            purchase.update_balance_and_mark_successful!
            expect(SendPurchaseReceiptJob).to have_enqueued_sidekiq_job(purchase.id).on("critical")
          end

          it "sends an email to the creator" do
            mail_double = double
            allow(mail_double).to receive(:deliver_later)
            expect(ContactingCreatorMailer).to receive(:notify).and_return(mail_double)

            purchase.update_balance_and_mark_successful!
          end

          it "does not send an email to the creator if notifications are disabled" do
            expect(ContactingCreatorMailer).to_not receive(:mail)
            seller.update!(enable_recurring_subscription_charge_email: true)

            Sidekiq::Testing.inline! do
              purchase.update_balance_and_mark_successful!
            end
          end

          it "does not send a push notification to the creator if notifications are disabled" do
            seller.update!(enable_recurring_subscription_charge_push_notification: true)

            Sidekiq::Testing.inline! do
              purchase.update_balance_and_mark_successful!
            end

            expect(PushNotificationWorker.jobs.size).to eq(0)
          end

          it "bills the original amount even when subscription and variant prices change" do
            category = create(:variant_category, title: "sizes", link:)
            variant = create(:variant, name: "small", price_difference_cents: 300, variant_category: category, max_purchase_count: 5)
            subscription = create(:subscription, link:)
            purchase = build(:purchase, subscription:, is_original_subscription_purchase: true, seller: link.user, link:)
            purchase.variant_attributes << variant
            purchase.save!

            link.update!(price_cents: 9999)
            variant.update!(price_difference_cents: 500)

            travel_to(1.day.from_now) do
              subscription.charge!
            end

            expect(subscription.purchases.size).to be 2
            expect(subscription.purchases.last.price_cents).to be purchase.price_cents
          end

          describe "monthly charges" do
            let(:link) { create(:product, user: seller, is_recurring_billing: true, subscription_duration: :monthly) }

            it "enqueues a recurring charge" do
              freeze_time do
                purchase.update_balance_and_mark_successful!

                expect(RecurringChargeWorker).to have_enqueued_sidekiq_job(subscription.id).at(1.month.from_now)
              end
            end
          end

          describe "yearly charges" do
            let(:link) { create(:product, user: seller, is_recurring_billing: true, subscription_duration: :yearly) }

            it "enqueues a recurring charge" do
              freeze_time do
                purchase.update_balance_and_mark_successful!

                expect(RecurringChargeWorker).to have_enqueued_sidekiq_job(subscription.id).at(1.year.from_now)
              end
            end
          end

          describe "quarterly charges" do
            let(:link) { create(:product, user: seller, is_recurring_billing: true, subscription_duration: :quarterly) }

            it "enqueues a recurring charge" do
              freeze_time do
                purchase.update_balance_and_mark_successful!

                expect(RecurringChargeWorker).to have_enqueued_sidekiq_job(subscription.id).at(3.months.from_now)
              end
            end
          end

          describe "biannually charges" do
            let(:link) { create(:product, user: seller, is_recurring_billing: true, subscription_duration: :biannually) }

            it "enqueues a recurring charge" do
              freeze_time do
                purchase.update_balance_and_mark_successful!

                expect(RecurringChargeWorker).to have_enqueued_sidekiq_job(subscription.id).at(6.months.from_now)
              end
            end
          end

          describe "every two years charges" do
            let(:link) { create(:product, user: seller, is_recurring_billing: true, subscription_duration: :every_two_years) }

            it "enqueues a recurring charge" do
              freeze_time do
                purchase.update_balance_and_mark_successful!

                expect(RecurringChargeWorker).to have_enqueued_sidekiq_job(subscription.id).at(2.years.from_now)
              end
            end
          end

          it "is successful even if the product is unpublished" do
            link.update_attribute(:purchase_disabled_at, Time.current)
            purchase.update_balance_and_mark_successful!
            expect(purchase.reload.successful?).to be(true)
          end
        end

        describe "when subscription is invalid" do
          before do
            @seller = create(:user)
            @product = create(:subscription_product, user: @seller)
            @buyer = create(:user)

            @subscription = create(:subscription, link: @product)
            create(:purchase, subscription: @subscription, is_original_subscription_purchase: true)

            @subscription.cancelled_at = Time.current
            @subscription.save
            @purchase = build(:purchase, is_original_subscription_purchase: false, credit_card: create(:credit_card), purchaser: @buyer,
                                         link: @product, seller: @seller, price_cents: 200, fee_cents: 10,
                                         purchase_state: "in_progress", subscription: @subscription.reload)
          end

          it "purchase is not valid" do
            expect(@purchase.save).to be(true)
            expect(@purchase.error_code).to eq "subscription_inactive"
          end
        end
      end

      context "for a physical product" do
        let(:seller) { create(:named_seller) }
        let(:product) do
          product = create(:physical_product, user: seller, is_recurring_billing: true, subscription_duration: :monthly)
          product.shipping_destinations.first.update!(country_code: Compliance::Countries::USA.alpha2)
          product
        end
        let(:subscription) { create(:subscription, link: product) }
        let(:original_purchase) do
          create(:physical_purchase, link: product, subscription:, is_original_subscription_purchase: true)
        end

        before do
          expect(original_purchase.shipping_cents).to eq(0) # Creates the original purchase as well
        end

        it "uses the original shipping cost" do
          # Set a new shipping cost
          product.shipping_destinations.first.update!(one_item_rate_cents: 500, multiple_items_rate_cents: 500)

          purchase = create(:physical_purchase, credit_card: create(:credit_card), purchaser: create(:user),
                                                link: product, seller:, price_cents: 200, fee_cents: 10,
                                                purchase_state: "in_progress", subscription:)
          purchase.process!

          expect(purchase.shipping_cents).to eq(0)
        end
      end
    end

    describe "with dollars and cents price difference" do
      before do
        @buyer = create(:user)
        @seller = create(:user)
        @product = create(:product, user: @seller, is_recurring_billing: true, subscription_duration: :monthly)
        @subscription = create(:subscription, link: @product)
        @purchase = create(:purchase, is_original_subscription_purchase: true, credit_card: create(:credit_card), purchaser: @buyer,
                                      link: @product, seller: @seller, price_cents: 250, subscription: @subscription, purchase_state: "in_progress")
        expect(@purchase.update_balance_and_mark_successful!).to be(true)
      end

      it "recurring charges are valid" do
        @recurring_charge = build(:purchase, is_original_subscription_purchase: false, credit_card: create(:credit_card), purchaser: @buyer,
                                             link: @product, seller: @seller, price_cents: 250,
                                             subscription: @subscription, purchase_state: "in_progress")
        @recurring_charge.process!
        expect(@recurring_charge.errors.present?).to be(false)
        expect(@recurring_charge.update_balance_and_mark_successful!).to be(true)
      end
    end

    describe "sanctions screening on a renewal" do
      let(:product) { create(:membership_product) }
      let(:subscription) { original_purchase.subscription }
      let(:sanctions_message) { "Sorry, this item is not available in your location." }

      # `skip_preparing_for_charge` runs the real renewal path — price/fee/tax calculation and the
      # `before_create` chain that screens location — without reaching the charge processor.
      def renewal_of(subscription)
        purchase = subscription.build_purchase
        purchase.purchase_state = "in_progress"
        purchase.skip_preparing_for_charge = true
        purchase.process!
        purchase
      end

      context "when only the inherited IP fields point at a sanctioned jurisdiction" do
        let(:original_purchase) do
          create(:membership_purchase, link: product, country: "United States", state: "CA",
                                       ip_address: "1.2.3.4", ip_country: "Cuba", ip_state: "03")
        end

        it "does not reject the renewal" do
          # The subscriber subscribed from Cuba and has since moved; the IP columns still say Cuba
          # because `build_purchase` copies them, so screening them would fail every renewal forever.
          purchase = renewal_of(subscription)

          expect(purchase.errors.full_messages).not_to include sanctions_message
          expect(purchase.error_code).to be_nil
          expect(purchase.persisted?).to be true
        end

        it "does not consult a live geolocation of the inherited IP either" do
          allow(GeoIp).to receive(:lookup).and_return(
            GeoIp::Result.new(country_name: "Cuba", country_code: "CU", region_name: "03",
                              city_name: "Havana", postal_code: nil, latitude: nil, longitude: nil)
          )

          purchase = renewal_of(subscription)

          expect(purchase.errors.full_messages).not_to include sanctions_message
          expect(purchase.error_code).to be_nil
          expect(purchase.persisted?).to be true
        end
      end

      context "when the subscriber's declared address is in a sanctioned jurisdiction" do
        let(:original_purchase) do
          create(:membership_purchase, link: product, country: "Cuba", state: "03",
                                       ip_address: "1.2.3.4", ip_country: "United States", ip_state: "CA")
        end

        it "rejects the renewal" do
          # The address is what a subscriber can change from Manage subscription, so it is the signal
          # renewals screen on — this is the half of the gate that must keep working.
          purchase = renewal_of(subscription)

          expect(purchase.errors.full_messages).to include sanctions_message
          expect(purchase.error_code).to eq PurchaseErrorCode::BLOCKED_SANCTIONED_LOCATION
          expect(purchase.stripe_transaction_id).to be_nil
        end
      end

      context "when a caller supplies a live IP" do
        let(:original_purchase) do
          create(:membership_purchase, link: product, country: "United States", state: "CA",
                                       ip_address: "1.2.3.4", ip_country: "Cuba", ip_state: "03")
        end

        it "drops the original purchase's derived IP location rather than screening it as current" do
          purchase = subscription.build_purchase(override_params: { ip_address: "5.6.7.8" })

          expect(purchase.ip_location_inherited).to be false
          expect(purchase.ip_country).to be_nil
          expect(purchase.ip_state).to be_nil
        end

        it "screens the live IP's own geolocation" do
          allow(GeoIp).to receive(:lookup).with("5.6.7.8").and_return(
            GeoIp::Result.new(country_name: "Cuba", country_code: "CU", region_name: "03",
                              city_name: "Havana", postal_code: nil, latitude: nil, longitude: nil)
          )

          purchase = subscription.build_purchase(override_params: { ip_address: "5.6.7.8" })
          purchase.purchase_state = "in_progress"
          purchase.skip_preparing_for_charge = true
          purchase.process!

          expect(purchase.errors.full_messages).to include sanctions_message
          expect(purchase.error_code).to eq PurchaseErrorCode::BLOCKED_SANCTIONED_LOCATION
          expect(purchase.stripe_transaction_id).to be_nil
        end
      end
    end

    describe "VAT-exempt territory on a renewal" do
      let(:product) { create(:membership_product_with_preset_tiered_pricing, recurrence_price_values: [{ monthly: { enabled: true, price_cents: 10_00 } }, { monthly: { enabled: true, price_cents: 20_00 } }]) }
      let(:original_purchase) do
        create(:membership_purchase, link: product, price_cents: 1000, country: "Spain", ip_country: "Spain", ip_address: "83.48.106.100")
      end
      let(:subscription) { original_purchase.subscription }

      before { create(:zip_tax_rate, country: "ES", state: nil, zip_code: nil, combined_rate: 0.21, is_seller_responsible: false) }

      def renewal_of(subscription)
        purchase = subscription.build_purchase
        purchase.purchase_state = "in_progress"
        purchase.skip_preparing_for_charge = true
        purchase.process!
        purchase
      end

      it "charges Spanish VAT from the checkout IP by default" do
        expect(renewal_of(subscription).gumroad_tax_cents).to eq 210
      end

      it "charges no VAT once the subscription is marked as an exempt territory" do
        subscription.mark_vat_exempt_territory!

        purchase = renewal_of(subscription)
        expect(purchase.vat_exempt_territory?).to be(true)
        expect(purchase.gumroad_tax_cents).to eq 0
        expect(purchase.errors).to be_empty
      end

      it "charges no VAT once the subscriber saves a Canary Islands postal code" do
        original_purchase.update!(zip_code: "35001")

        purchase = renewal_of(subscription.reload)
        expect(purchase.zip_code).to eq "35001"
        expect(purchase.gumroad_tax_cents).to eq 0
        expect(purchase.errors).to be_empty
      end

      ["3500A", ""].each do |postal_code|
        it "still charges VAT for #{postal_code.inspect} instead of granting the postal exemption" do
          original_purchase.update!(zip_code: postal_code)

          purchase = renewal_of(subscription.reload)
          expect(purchase.gumroad_tax_cents).to eq 210
          expect(purchase.errors).to be_empty
        end
      end

      it "still charges VAT for a mainland postal code" do
        original_purchase.update!(zip_code: "28001")

        expect(renewal_of(subscription.reload).gumroad_tax_cents).to eq 210
      end
    end
  end
end
