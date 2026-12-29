# frozen_string_literal: true

require "spec_helper"
# The VCRs for this charge processor are recorded from manually setup scenarios
# DO NOT delete VCRs in case you are re-recording en masse
#
# Steps to setup an express checkout to record a VCR our of:
#  - Create a product (non recurring charge, non pre order) locally with the desired amount required to auth (thorugh the rails server)
#  - Purchase the product w/o logging in as any user in the desired price-affecting configuration and authenticate through the PayPal lightbox
#  - After this point, you can use the PayPal express checkout token for all further operations available in the charge processor
#    Manually setup the desired scenario.

describe PaypalChargeProcessor, :vcr do
  let(:paypal_auth_token) do
    "Bearer A21AAI9v6NTs3Y42Ufo-5Q-cskFZtTLkOodRO1uJQvdaWnsbiCt078vvzYnSy5X1gLFwGZIyhtT6D_EUZyyyp_YjB9CudeK7w"
  end

  before do
    allow_any_instance_of(PaypalPartnerRestCredentials).to receive(:auth_token).and_return(paypal_auth_token)
  end

  describe ".charge_processor_id" do
    it "returns 'paypal'" do
      expect(described_class.charge_processor_id).to eq "paypal"
    end
  end

  describe "PayPal payment events handler" do
    describe "non payment event determined by the invoice field existing" do
      before do
        raw_payload =
          "payment_type=echeck&payment_date=Sun%20May%2024%202015%2014%3A32%3A31%20GMT-0700%20%28PDT%29&payment_status=Reversed&" \
          "payer_status=verified&first_name=John&last_name=Smith&payer_email=buyer%40paypalsandbox.com&payer_id=TESTBUYERID01&address_name=John%20Smith&address_country=United%20States&" \
          "address_country_code=US&address_zip=95131&address_state=CA&address_city=San%20Jose&address_street=123%20any%20street&business=seller%40paypalsandbox.com&" \
          "receiver_email=seller%40paypalsandbox.com&receiver_id=seller%40paypalsandbox.com&residence_country=US&item_name=something&item_number=AK-1234&quantity=1&" \
          "shipping=3.04&tax=2.02&mc_currency=USD&mc_fee=0.44&mc_gross=12.34&mc_gross1=12.34&txn_type=web_accept&txn_id=995288809&notify_version=2.1&parent_txn_id=SOMEPRIORTXNID002&" \
          "reason_code=chargeback&receipt_ID=3012-5109-3782-6103&custom=xyz123&test_ipn=1&verify_sign=AFcWxV21C7fd0v3bYYYRCpSSRl31A4SYxlXZ9IdB.iATdIIByT4aW.Qa"

        @payload = Rack::Utils.parse_nested_query(raw_payload)
      end
      it "does not process it and raises an error" do
        expect do
          described_class.handle_paypal_event(@payload)
        end.to raise_error(RuntimeError)
      end
    end

    describe "payment event" do
      before do
        @purchase = create(:purchase_with_balance, id: 1001)
        allow_any_instance_of(Purchase).to receive(:fight_chargeback).and_return(true)
        allow_any_instance_of(Purchase).to receive(:secure_external_id).and_return("sample-secure-id")
        allow(Purchase).to receive(:find_by_external_id).and_return(@purchase)
        allow(DisputeEvidence).to receive(:create_from_dispute!).and_return nil
      end

      describe "reversal and reversal cancelled events" do
        describe "reversal event" do
          before do
            raw_payload =
              "payment_type=echeck&payment_date=Sun%20May%2024%202015%2014%3A32%3A31%20GMT-0700%20%28PDT%29&payment_status=Reversed&" \
              "payer_status=verified&first_name=John&last_name=Smith&payer_email=buyer%40paypalsandbox.com&payer_id=TESTBUYERID01&address_name=John%20Smith&address_country=United%20States&" \
              "address_country_code=US&address_zip=95131&address_state=CA&address_city=San%20Jose&address_street=123%20any%20street&business=seller%40paypalsandbox.com&" \
              "receiver_email=seller%40paypalsandbox.com&receiver_id=seller%40paypalsandbox.com&residence_country=US&item_name=something&item_number=AK-1234&quantity=1&" \
              "shipping=-3.04&tax=-2.02&mc_currency=USD&mc_fee=-0.44&mc_gross=-12.34&mc_gross1=-12.34&txn_type=web_accept&txn_id=995288809&notify_version=2.1&parent_txn_id=SOMEPRIORTXNID002&" \
              "reason_code=chargeback&receipt_ID=3012-5109-3782-6103&custom=xyz123&invoice=D7lNKK8L-urz8D3awchsUA%3D%3D&test_ipn=1&verify_sign=AFcWxV21C7fd0v3bYYYRCpSSRl31A4SYxlXZ9IdB.iATdIIByT4aW.Qa"

            @payload = Rack::Utils.parse_nested_query(raw_payload)
          end

          it "handles a chargeback message form PayPal" do
            expect(@purchase.chargeback_date).to be(nil)

            described_class.handle_paypal_event(@payload)

            @purchase.reload
            expect(@purchase.chargeback_date).to_not be(nil)
            expect(@purchase.chargeback_reversed).to be(false)
            expect(@purchase.chargeback_date).to eq(@payload["payment_date"])
          end

          it "tells the charge processor that a dispute was created" do
            original_handle_event = ChargeProcessor.method(:handle_event)
            expect(ChargeProcessor).to(receive(:handle_event) do |charge_event|
              expect(charge_event).to be_a(ChargeEvent)
              expect(charge_event.type).to eq(ChargeEvent::TYPE_DISPUTE_FORMALIZED)
              expect(charge_event.flow_of_funds).to be(nil)
              original_handle_event.call(charge_event)
            end)
            described_class.handle_paypal_event(@payload)
          end
        end

        describe "reversal cancelled event" do
          let(:paypal_payment_info) do
            paypal_payment_info = PayPal::SDK::Merchant::DataTypes::PaymentInfoType.new
            paypal_payment_info.PaymentStatus = PaypalApiPaymentStatus::REFUNDED
            paypal_payment_info.GrossAmount.value = "10.00"
            paypal_payment_info.GrossAmount.currencyID = "USD"
            paypal_payment_info.FeeAmount.value = "1.00"
            paypal_payment_info.FeeAmount.currencyID = "USD"
            paypal_payment_info
          end

          let(:paypal_payer_info) do
            paypal_payer_info = PayPal::SDK::Merchant::DataTypes::PayerInfoType.new
            paypal_payer_info.Payer = "paypal-buyer@gumroad.com"
            paypal_payer_info.PayerID = "sample-fingerprint-source"
            paypal_payer_info.PayerCountry = Compliance::Countries::USA.alpha2
            paypal_payer_info
          end

          before do
            raw_payload =
              "payment_type=instant&payment_date=Sun%20May%2024%202015%2015%3A04%3A11%20GMT-0700%20%28PDT%29&payment_status=Canceled_Reversal&" \
              "address_status=confirmed&payer_status=verified&first_name=John&last_name=Smith&payer_email=buyer%40paypalsandbox.com&payer_id=TESTBUYERID01&" \
              "address_name=John%20Smith&address_country=United%20States&address_country_code=US&address_zip=95131&address_state=CA&address_city=San%20Jose&" \
              "address_street=123%20any%20street&business=seller%40paypalsandbox.com&receiver_email=seller%40paypalsandbox.com&receiver_id=seller%40paypalsandbox.com&residence_country=US&" \
              "item_name=something&item_number=AK-1234&quantity=1&shipping=3.04&tax=2.02&mc_currency=USD&mc_fee=0.44&mc_gross=12.34&mc_gross1=12.34&txn_type=web_accept&txn_id=694541630&" \
              "notify_version=2.1&parent_txn_id=PARENT_TXN_ID&reason_code=other&custom=xyz123&invoice=D7lNKK8L-urz8D3awchsUA%3D%3D&test_ipn=1&" \
              "verify_sign=AFcWxV21C7fd0v3bYYYRCpSSRl31A48M..jE7GasP8rDsyMNp6bZuihz"

            @payload = Rack::Utils.parse_nested_query(raw_payload)

            @purchase.chargeback_date = Time.current
            @purchase.save!
          end

          before(:each) do
            @mock_paypal_charge = PaypalCharge.new(paypal_transaction_id: "5SP884803B810025T",
                                                   order_api_used: false,
                                                   payment_details: {
                                                     paypal_payment_info:,
                                                     paypal_payer_info:
                                                   })
          end

          describe "reversal cancelled event" do
            describe "no transaction found for parent transaction ID" do
              it "raises a NoMethodError exception" do
                expect_any_instance_of(described_class).to receive(:get_charge).and_return(nil)

                expect do
                  described_class.handle_paypal_event(@payload)
                end.to raise_error(NoMethodError)
              end
            end

            describe "the dispute was resolved in our favor" do
              before(:each) do
                @mock_paypal_charge.paypal_payment_status = PaypalApiPaymentStatus::COMPLETED
                expect_any_instance_of(described_class).to receive(:get_charge).and_return(@mock_paypal_charge)
              end

              it "handles a chargeback reversed message form PayPal" do
                expect(@purchase.chargeback_date).to_not be(nil)

                described_class.handle_paypal_event(@payload)

                @purchase.reload
                expect(@purchase.chargeback_date).to_not be(nil)
                expect(@purchase.chargeback_reversed).to be(true)
              end

              it "tells the charge processor that a dispute was won" do
                original_handle_event = ChargeProcessor.method(:handle_event)
                expect(ChargeProcessor).to(receive(:handle_event) do |charge_event|
                                             expect(charge_event).to be_a(ChargeEvent)
                                             expect(charge_event.type).to eq(ChargeEvent::TYPE_DISPUTE_WON)
                                             expect(charge_event.flow_of_funds).to be(nil)
                                             original_handle_event.call(charge_event)
                                           end)
                described_class.handle_paypal_event(@payload)
              end
            end

            describe "the dispute was resolved in the buyers favor" do
              before(:each) do
                @mock_paypal_charge.paypal_payment_status = PaypalApiPaymentStatus::REVERSED
                expect_any_instance_of(described_class).to receive(:get_charge).and_return(@mock_paypal_charge)
              end

              it "does not send any events and do nothing" do
                expect(ChargeProcessor).to_not receive(:handle_event)
                described_class.handle_paypal_event(@payload)
              end
            end
          end
        end
      end

      describe "payment completion event" do
        before do
          raw_payload =
            "mc_gross=13.45&invoice=D7lNKK8L-urz8D3awchsUA==&auth_exp=17:15:30 Jul 23, 2015 PDT&protection_eligibility=Ineligible&payer_id=VPMPQMFE9ZCUC&" \
            "tax=0.00&payment_date=17:15:32 Jun 23, 2015 PDT&payment_status=Completed&charset=UTF-8&first_name=Jane&transaction_entity=payment&mc_fee=0.56&notify_version=3.8&" \
            "custom=&payer_status=verified&quantity=1&verify_sign=ANjcFFL6thfg3pfU8XyZ4HGhsY0wAmacmdU9K4DVg7jf-Oll2FinOurH&payer_email=travelerpalm@sbcglobal.net&" \
            "parent_txn_id=8KL149495L527372S&txn_id=2EX735004Y601032C&payment_type=instant&remaining_settle=0&auth_id=8KL149495L527372S&last_name=Wong&receiver_email=support@gumroad.com&" \
            "auth_amount=13.45&payment_fee=0.56&receiver_id=VYZJQAA368WRW&txn_type=cart&item_name=&mc_currency=USD&item_number=&residence_country=US&handling_amount=0.00&transaction_subject=&" \
            "payment_gross=13.45&auth_status=Completed&shipping=0.00&ipn_track_id=72e28fc50c6fa"

          @payload = Rack::Utils.parse_nested_query(raw_payload)
        end

        it "creates a informational charge event with the fee information" do
          @purchase.fee_cents = 0
          @purchase.save!

          described_class.handle_paypal_event(@payload)

          @purchase.reload
          expect(@purchase.chargeback_date).to be(nil)
          expect(@purchase.processor_fee_cents).to eq(56)
        end
      end

      describe "other non-completion payment event" do
        before do
          raw_payload =
            "payment_type=instant&payment_date=Tue%20May%2026%202015%2019%3A31%3A02%20GMT-0700%20%28PDT%29&payment_status=Inflight&payer_status=verified&first_name=John&" \
            "last_name=Smith&payer_email=buyer%40paypalsandbox.com&payer_id=TESTBUYERID01&address_name=John%20Smith&address_country=United%20States&address_country_code=US&" \
            "address_zip=95131&address_state=CA&address_city=San%20Jose&address_street=123%20any%20street&business=seller%40paypalsandbox.com&receiver_email=seller%40paypalsandbox.com&" \
            "receiver_id=seller%40paypalsandbox.com&residence_country=US&item_name1=something&item_number1=AK-1234&quantity=1&shipping=3.04&tax=2.02&mc_currency=USD&mc_fee=0.44&mc_gross=12.34&" \
            "mc_gross1=12.34&mc_handling=2.06&mc_handling1=1.67&mc_shipping=3.02&mc_shipping1=1.02&txn_type=cart&txn_id=899327589&notify_version=2.4&custom=xyz123&invoice=random_external_id%3D%3D&" \
            "test_ipn=1&verify_sign=AFcWxV21C7fd0v3bYYYRCpSSRl31AbXPdTVhBcCUUizimR553bDXp-Fg"

          @payload = Rack::Utils.parse_nested_query(raw_payload)
        end

        it "does not do anything" do
          expect(ActiveSupport::Notifications).to_not receive(:instrument)

          described_class.handle_paypal_event(@payload)
        end
      end

      describe "on combined charges" do
        it "creates a informational charge event with the fee information" do
          charge = create(:charge, processor_fee_cents: nil)
          charge.purchases << create(:purchase)
          expect(charge.processor_fee_cents).to be nil
          expect(charge.purchases.last.stripe_status).to be nil

          raw_payload =
            "mc_gross=13.45&invoice=#{charge.reference_id_for_charge_processors}&auth_exp=17:15:30 Jul 23, 2015 PDT&protection_eligibility=Ineligible&payer_id=VPMPQMFE9ZCUC&" \
            "tax=0.00&payment_date=17:15:32 Jun 23, 2015 PDT&payment_status=Completed&charset=UTF-8&first_name=Jane&transaction_entity=payment&mc_fee=0.56&notify_version=3.8&" \
            "custom=&payer_status=verified&quantity=1&verify_sign=ANjcFFL6thfg3pfU8XyZ4HGhsY0wAmacmdU9K4DVg7jf-Oll2FinOurH&payer_email=travelerpalm@sbcglobal.net&" \
            "parent_txn_id=8KL149495L527372S&txn_id=2EX735004Y601032C&payment_type=instant&remaining_settle=0&auth_id=8KL149495L527372S&last_name=Wong&receiver_email=support@gumroad.com&" \
            "auth_amount=13.45&payment_fee=0.56&receiver_id=VYZJQAA368WRW&txn_type=cart&item_name=&mc_currency=USD&item_number=&residence_country=US&handling_amount=0.00&transaction_subject=&" \
            "payment_gross=13.45&auth_status=Completed&shipping=0.00&ipn_track_id=72e28fc50c6fa"
          payload = Rack::Utils.parse_nested_query(raw_payload)

          described_class.handle_paypal_event(payload)

          expect(charge.reload.processor_fee_cents).to eq(56)
          expect(charge.purchases.last.stripe_status).to eq("Completed")
        end
      end
    end
  end

  describe ".handle_order_events" do
    def paypal_dispute_event(event_type, dispute_outcome: :none)
      resource = {
        "dispute_id" => "PP-D-4805",
        "create_time" => "2017-10-10T14:07:23.000Z",
        "update_time" => "2017-10-17T01:25:10.000Z",
        "disputed_transactions" => [{ "seller_transaction_id" => "6Y199803HH2987814" }],
        "reason" => "CREDIT_NOT_PROCESSED",
        "status" => event_type == "CUSTOMER.DISPUTE.RESOLVED" ? "RESOLVED" : "UNDER_REVIEW",
        "dispute_amount" => { "currency_code" => "USD", "value" => "6.43" }
      }
      resource["dispute_outcome"] = dispute_outcome unless dispute_outcome == :none
      { "event_type" => event_type, "resource_type" => "dispute", "resource" => resource }
    end

    context "when event type is CUSTOMER.DISPUTE.CREATED" do
      it "sets chargeback details on purchase" do
        event_info = { "id" => "WH-3TW20315YE525782H-3BD552601T418134F", "event_version" => "1.0", "create_time" => "2017-10-10T14:09:01.129Z", "resource_type" => "dispute", "event_type" => "CUSTOMER.DISPUTE.CREATED", "summary" => "A new dispute opened with Case # PP-D-4805PP-D-4805", "resource" => { "dispute_id" => "PP-D-4805", "create_time" => "2017-10-10T14:07:23.000Z", "update_time" => "2017-10-10T14:08:06.000Z", "disputed_transactions" => [{ "seller_transaction_id" => "6Y199803HH2987814", "seller" => { "name" => "facilitator account's Test Store" }, "items" => [{ "item_id" => "uF" }], "seller_protection_eligible" => true }], "reason" => "CREDIT_NOT_PROCESSED", "status" => "UNDER_REVIEW", "dispute_amount" => { "currency_code" => "[FILTERED]", "value" => "6.43" }, "offer" => { "buyer_requested_amount" => { "currency_code" => "[FILTERED]", "value" => "6.43" } }, "links" => [{ "href" => "https://api.sandbox.paypal.com/v1/customer/disputes/PP-D-4805", "rel" => "self", "method" => "GET" }] }, "links" => [{ "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-3TW20315YE525782H-3BD552601T418134F", "rel" => "self", "method" => "GET" }, { "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-3TW20315YE525782H-3BD552601T418134F/resend", "rel" => "resend", "method" => "POST" }], "foreign_webhook" => { "id" => "WH-3TW20315YE525782H-3BD552601T418134F", "event_version" => "1.0", "create_time" => "2017-10-10T14:09:01.129Z", "resource_type" => "dispute", "event_type" => "CUSTOMER.DISPUTE.CREATED", "summary" => "A new dispute opened with Case # PP-D-4805PP-D-4805", "resource" => { "dispute_id" => "PP-D-4805", "create_time" => "2017-10-10T14:07:23.000Z", "update_time" => "2017-10-10T14:08:06.000Z", "disputed_transactions" => [{ "seller_transaction_id" => "6Y199803HH2987814", "seller" => { "name" => "facilitator account's Test Store" }, "items" => [{ "item_id" => "uF" }], "seller_protection_eligible" => true }], "reason" => "CREDIT_NOT_PROCESSED", "status" => "UNDER_REVIEW", "dispute_amount" => { "currency_code" => "[FILTERED]", "value" => "6.43" }, "offer" => { "buyer_requested_amount" => { "currency_code" => "[FILTERED]", "value" => "6.43" } }, "links" => [{ "href" => "https://api.sandbox.paypal.com/v1/customer/disputes/PP-D-4805", "rel" => "self", "method" => "GET" }] }, "links" => [{ "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-3TW20315YE525782H-3BD552601T418134F", "rel" => "self", "method" => "GET" }, { "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-3TW20315YE525782H-3BD552601T418134F/resend", "rel" => "resend", "method" => "POST" }] } }
        purchase = create(:purchase_with_balance, id: 1001, stripe_transaction_id: "6Y199803HH2987814")
        allow_any_instance_of(Purchase).to receive(:fight_chargeback).and_return(true)

        expect(purchase.chargeback_date).to be(nil)

        described_class.handle_order_events(event_info)

        purchase.reload
        expect(purchase.chargeback_date).to_not be(nil)
        expect(purchase.chargeback_reversed).to be(false)
        expect(purchase.chargeback_date).to eq(DateTime.parse(event_info["resource"]["create_time"]))
      end

      it "raises `ChargeProcessorError` on error" do
        event_info = { "event_type" => "CUSTOMER.DISPUTE.CREATED" }
        create(:purchase_with_balance, id: 1001, stripe_transaction_id: "6Y199803HH2987814")

        expect do
          described_class.handle_order_events(event_info)
        end.to raise_error(ChargeProcessorError)
      end
    end

    context "when event type is CUSTOMER.DISPUTE.RESOLVED" do
      it "marks dispute as WON when seller wins the dispute" do
        %w[RESOLVED_SELLER_FAVOUR CANCELED_BY_BUYER DENIED].each do |dispute_outcome|
          event_info = { "id" => "WH-6TU580349K989084X-4AH939136E356570T", "event_version" => "1.0", "create_time" => "2017-10-17T01:26:40.120Z", "resource_type" => "dispute", "event_type" => "CUSTOMER.DISPUTE.RESOLVED", "summary" => "A dispute was resolved with case # PP-D-4805PP-D-4805", "resource" => { "dispute_id" => "PP-D-4805", "create_time" => "2017-10-10T14:07:23.000Z", "update_time" => "2017-10-17T01:25:10.000Z", "disputed_transactions" => [{ "seller_transaction_id" => "6Y199803HH2987814", "seller" => { "name" => "facilitator account's Test Store" }, "items" => [{ "item_id" => "uF" }], "seller_protection_eligible" => true }], "reason" => "CREDIT_NOT_PROCESSED", "status" => "RESOLVED", "dispute_amount" => { "currency_code" => "USD", "value" => "6.43" }, "dispute_outcome" => { "outcome_code" => dispute_outcome }, "offer" => { "buyer_requested_amount" => { "currency_code" => "USD", "value" => "6.43" } }, "links" => [{ "href" => "https://api.sandbox.paypal.com/v1/customer/disputes/PP-D-4805", "rel" => "self", "method" => "GET" }] }, "links" => [{ "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-6TU580349K989084X-4AH939136E356570T", "rel" => "self", "method" => "GET" }, { "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-6TU580349K989084X-4AH939136E356570T/resend", "rel" => "resend", "method" => "POST" }], "controller" => "foreign_webhooks", "action" => "paypal", "foreign_webhook" => { "id" => "WH-6TU580349K989084X-4AH939136E356570T", "event_version" => "1.0", "create_time" => "2017-10-17T01:26:40.120Z", "resource_type" => "dispute", "event_type" => "CUSTOMER.DISPUTE.RESOLVED", "summary" => "A dispute was resolved with case # PP-D-4805PP-D-4805", "resource" => { "dispute_id" => "PP-D-4805", "create_time" => "2017-10-10T14:07:23.000Z", "update_time" => "2017-10-17T01:25:10.000Z", "disputed_transactions" => [{ "seller_transaction_id" => "6Y199803HH2987814", "seller" => { "name" => "facilitator account's Test Store" }, "items" => [{ "item_id" => "uF" }], "seller_protection_eligible" => true }], "reason" => "CREDIT_NOT_PROCESSED", "status" => "RESOLVED", "dispute_amount" => { "currency_code" => "USD", "value" => "6.43" }, "dispute_outcome" => { "outcome_code" => "CANCELED_BY_BUYER" }, "offer" => { "buyer_requested_amount" => { "currency_code" => "USD", "value" => "6.43" } }, "links" => [{ "href" => "https://api.sandbox.paypal.com/v1/customer/disputes/PP-D-4805", "rel" => "self", "method" => "GET" }] }, "links" => [{ "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-6TU580349K989084X-4AH939136E356570T", "rel" => "self", "method" => "GET" }, { "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-6TU580349K989084X-4AH939136E356570T/resend", "rel" => "resend", "method" => "POST" }] } }
          purchase = create(:purchase_with_balance, stripe_transaction_id: "6Y199803HH2987814")
          purchase.update_attribute(:chargeback_date, Time.current)

          described_class.handle_order_events(event_info)
          purchase.reload
          expect(purchase.chargeback_reversed).to be(true)
          expect(purchase.dispute.won?).to be(true)
        end
      end

      it "marks dispute as LOST when seller loses the dispute" do
        event_info = { "id" => "WH-6TU580349K989084X-4AH939136E356570T", "event_version" => "1.0", "create_time" => "2017-10-17T01:26:40.120Z", "resource_type" => "dispute", "event_type" => "CUSTOMER.DISPUTE.RESOLVED", "summary" => "A dispute was resolved with case # PP-D-4805PP-D-4805", "resource" => { "dispute_id" => "PP-D-4805", "create_time" => "2017-10-10T14:07:23.000Z", "update_time" => "2017-10-17T01:25:10.000Z", "disputed_transactions" => [{ "seller_transaction_id" => "6Y199803HH2987814", "seller" => { "name" => "facilitator account's Test Store" }, "items" => [{ "item_id" => "uF" }], "seller_protection_eligible" => true }], "reason" => "CREDIT_NOT_PROCESSED", "status" => "RESOLVED", "dispute_amount" => { "currency_code" => "USD", "value" => "6.43" }, "dispute_outcome" => { "outcome_code" => "RESOLVED_BUYER_FAVOUR" }, "offer" => { "buyer_requested_amount" => { "currency_code" => "USD", "value" => "6.43" } }, "links" => [{ "href" => "https://api.sandbox.paypal.com/v1/customer/disputes/PP-D-4805", "rel" => "self", "method" => "GET" }] }, "links" => [{ "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-6TU580349K989084X-4AH939136E356570T", "rel" => "self", "method" => "GET" }, { "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-6TU580349K989084X-4AH939136E356570T/resend", "rel" => "resend", "method" => "POST" }], "controller" => "foreign_webhooks", "action" => "paypal", "foreign_webhook" => { "id" => "WH-6TU580349K989084X-4AH939136E356570T", "event_version" => "1.0", "create_time" => "2017-10-17T01:26:40.120Z", "resource_type" => "dispute", "event_type" => "CUSTOMER.DISPUTE.RESOLVED", "summary" => "A dispute was resolved with case # PP-D-4805PP-D-4805", "resource" => { "dispute_id" => "PP-D-4805", "create_time" => "2017-10-10T14:07:23.000Z", "update_time" => "2017-10-17T01:25:10.000Z", "disputed_transactions" => [{ "seller_transaction_id" => "6Y199803HH2987814", "seller" => { "name" => "facilitator account's Test Store" }, "items" => [{ "item_id" => "uF" }], "seller_protection_eligible" => true }], "reason" => "CREDIT_NOT_PROCESSED", "status" => "RESOLVED", "dispute_amount" => { "currency_code" => "USD", "value" => "6.43" }, "dispute_outcome" => { "outcome_code" => "CANCELED_BY_BUYER" }, "offer" => { "buyer_requested_amount" => { "currency_code" => "USD", "value" => "6.43" } }, "links" => [{ "href" => "https://api.sandbox.paypal.com/v1/customer/disputes/PP-D-4805", "rel" => "self", "method" => "GET" }] }, "links" => [{ "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-6TU580349K989084X-4AH939136E356570T", "rel" => "self", "method" => "GET" }, { "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-6TU580349K989084X-4AH939136E356570T/resend", "rel" => "resend", "method" => "POST" }] } }

        purchase = create(:purchase_with_balance, stripe_transaction_id: "6Y199803HH2987814")

        described_class.handle_order_events(event_info)
        purchase.reload
        expect(purchase.dispute.lost?).to be(true)
      end

      it "raises `ChargeProcessorError` on error" do
        event_info = { "event_type" => "CUSTOMER.DISPUTE.RESOLVED" }
        create(:purchase_with_balance, stripe_transaction_id: "6Y199803HH2987814")

        expect do
          described_class.handle_order_events(event_info)
        end.to raise_error(ChargeProcessorError)
      end

      # PayPal sends an empty outcome for an undecided case. Without the blank guard this fell
      # through determine_resolved_dispute_event_type's else branch and marked the dispute LOST.
      [nil, "", { "outcome_code" => nil }, { "outcome_code" => "" }].each do |outcome|
        it "leaves the dispute unresolved when dispute_outcome is #{outcome.inspect}" do
          purchase = create(:purchase_with_balance, stripe_transaction_id: "6Y199803HH2987814")
          purchase.update_attribute(:chargeback_date, Time.current)
          described_class.handle_order_events(paypal_dispute_event("CUSTOMER.DISPUTE.CREATED"))
          expect(purchase.reload.dispute.formalized?).to be(true)

          event_info = paypal_dispute_event("CUSTOMER.DISPUTE.RESOLVED", dispute_outcome: outcome)

          expect(ErrorNotifier).to receive(:notify).with(
            /no outcome_code/,
            hash_including(paypal_dispute_id: "PP-D-4805", dispute_status: "RESOLVED")
          )

          expect do
            described_class.handle_order_events(event_info)
          end.to_not raise_error

          dispute = purchase.reload.dispute
          expect(dispute.formalized?).to be(true)
          expect(dispute.lost?).to be(false)
          expect(dispute.won?).to be(false)
          expect(purchase.chargeback_reversed).to be_falsey
        end
      end

      # A non-blank code outside PayPal's documented set — a malformed value like an integer,
      # or an outcome type PayPal adds later — must not fall through to LOST either.
      [{ "outcome_code" => 7 }, { "outcome_code" => "SOMETHING_UNDOCUMENTED" }].each do |outcome|
        it "leaves the dispute unresolved when dispute_outcome is #{outcome.inspect}" do
          purchase = create(:purchase_with_balance, stripe_transaction_id: "6Y199803HH2987814")
          purchase.update_attribute(:chargeback_date, Time.current)
          described_class.handle_order_events(paypal_dispute_event("CUSTOMER.DISPUTE.CREATED"))
          expect(purchase.reload.dispute.formalized?).to be(true)

          event_info = paypal_dispute_event("CUSTOMER.DISPUTE.RESOLVED", dispute_outcome: outcome)

          expect(ErrorNotifier).to receive(:notify).with(
            /unrecognized outcome_code/,
            hash_including(paypal_dispute_id: "PP-D-4805", outcome_code: outcome["outcome_code"])
          )

          expect do
            described_class.handle_order_events(event_info)
          end.to_not raise_error

          dispute = purchase.reload.dispute
          expect(dispute.formalized?).to be(true)
          expect(dispute.lost?).to be(false)
          expect(dispute.won?).to be(false)
          expect(purchase.chargeback_reversed).to be_falsey
        end
      end

      # NONE is in PayPal's documented outcome set: the case closed without a decision. It
      # takes the same leave-formalized path, but must not be reported as unrecognized —
      # that would bury a real unknown-code alert in expected noise.
      it "leaves the dispute unresolved when outcome_code is NONE without reporting it as unrecognized" do
        purchase = create(:purchase_with_balance, stripe_transaction_id: "6Y199803HH2987814")
        purchase.update_attribute(:chargeback_date, Time.current)
        described_class.handle_order_events(paypal_dispute_event("CUSTOMER.DISPUTE.CREATED"))
        expect(purchase.reload.dispute.formalized?).to be(true)

        event_info = paypal_dispute_event("CUSTOMER.DISPUTE.RESOLVED", dispute_outcome: { "outcome_code" => "NONE" })

        expect(ErrorNotifier).to receive(:notify).with(
          /closed without a decision/,
          hash_including(paypal_dispute_id: "PP-D-4805", outcome_code: "NONE")
        )

        expect do
          described_class.handle_order_events(event_info)
        end.to_not raise_error

        dispute = purchase.reload.dispute
        expect(dispute.formalized?).to be(true)
        expect(dispute.lost?).to be(false)
        expect(dispute.won?).to be(false)
        expect(purchase.chargeback_reversed).to be_falsey
      end

      it "marks dispute as LOST for the other documented buyer-favour outcome codes" do
        %w[RESOLVED_WITH_PAYOUT ACCEPTED].each do |outcome_code|
          purchase = create(:purchase_with_balance, stripe_transaction_id: "6Y199803HH2987814")
          purchase.update_attribute(:chargeback_date, Time.current)

          described_class.handle_order_events(
            paypal_dispute_event("CUSTOMER.DISPUTE.RESOLVED", dispute_outcome: { "outcome_code" => outcome_code })
          )

          expect(purchase.reload.dispute.lost?).to be(true)
        end
      end

      it "still resolves the dispute when dispute_outcome is present" do
        purchase = create(:purchase_with_balance, stripe_transaction_id: "6Y199803HH2987814")
        purchase.update_attribute(:chargeback_date, Time.current)

        described_class.handle_order_events(
          paypal_dispute_event("CUSTOMER.DISPUTE.RESOLVED", dispute_outcome: { "outcome_code" => "RESOLVED_BUYER_FAVOUR" })
        )

        expect(purchase.reload.dispute.lost?).to be(true)
      end

      # The guard's justification is that a skipped dispute stays resolvable. Pin that, or
      # "leave it formalized" is an assertion no test defends.
      it "can still resolve a dispute a blank outcome left formalized" do
        purchase = create(:purchase_with_balance, stripe_transaction_id: "6Y199803HH2987814")
        purchase.update_attribute(:chargeback_date, Time.current)
        described_class.handle_order_events(paypal_dispute_event("CUSTOMER.DISPUTE.CREATED"))

        allow(ErrorNotifier).to receive(:notify)
        described_class.handle_order_events(paypal_dispute_event("CUSTOMER.DISPUTE.RESOLVED"))
        expect(purchase.reload.dispute.formalized?).to be(true)

        described_class.handle_order_events(
          paypal_dispute_event("CUSTOMER.DISPUTE.RESOLVED", dispute_outcome: { "outcome_code" => "RESOLVED_BUYER_FAVOUR" })
        )

        expect(purchase.reload.dispute.lost?).to be(true)
      end
    end

    context "when event type is PAYMENT.CAPTURE.COMPLETED" do
      it "updates the processor fee for the purchase" do
        purchase = create(:purchase, stripe_transaction_id: "5B223658W54364539",
                                     processor_fee_cents: nil, processor_fee_cents_currency: nil)

        event_info = { "id" => "WH-2C707249AJ963352S-8WR62076K2971640M", "event_version" => "1.0", "create_time" => "2021-01-08T14:10:09.452Z", "resource_type" => "capture", "resource_version" => "2.0", "event_type" => "PAYMENT.CAPTURE.COMPLETED", "summary" => "Payment completed for GBP 1.31 GBP", "resource" => { "disbursement_mode" => "INSTANT", "amount" => { "value" => "1.31", "currency_code" => "GBP" }, "seller_protection" => { "dispute_categories" => ["ITEM_NOT_RECEIVED", "UNAUTHORIZED_TRANSACTION"], "status" => "ELIGIBLE" }, "update_time" => "2021-01-08T14:09:45Z", "create_time" => "2021-01-08T14:09:45Z", "final_capture" => true, "seller_receivable_breakdown" => { "platform_fees" => [{ "payee" => { "merchant_id" => "HU29XVVCZXNFN" }, "amount" => { "value" => "0.08", "currency_code" => "GBP" } }], "paypal_fee" => { "value" => "0.25", "currency_code" => "GBP" }, "gross_amount" => { "value" => "1.31", "currency_code" => "GBP" }, "net_amount" => { "value" => "0.98", "currency_code" => "GBP" } }, "links" => [{ "method" => "GET", "rel" => "self", "href" => "https://api.sandbox.paypal.com/v2/payments/captures/5B223658W54364539" }, { "method" => "POST", "rel" => "refund", "href" => "https://api.sandbox.paypal.com/v2/payments/captures/5B223658W54364539/refund" }, { "method" => "GET", "rel" => "up", "href" => "https://api.sandbox.paypal.com/v2/checkout/orders/0PF373004F060160X" }], "id" => "5B223658W54364539", "status" => "COMPLETED" }, "links" => [{ "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-2C707249AJ963352S-8WR62076K2971640M", "rel" => "self", "method" => "GET" }, { "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-2C707249AJ963352S-8WR62076K2971640M/resend", "rel" => "resend", "method" => "POST" }], "foreign_webhook" => { "id" => "WH-2C707249AJ963352S-8WR62076K2971640M", "event_version" => "1.0", "create_time" => "2021-01-08T14:10:09.452Z", "resource_type" => "capture", "resource_version" => "2.0", "event_type" => "PAYMENT.CAPTURE.COMPLETED", "summary" => "Payment completed for GBP 1.31 GBP", "resource" => { "disbursement_mode" => "INSTANT", "amount" => { "value" => "1.31", "currency_code" => "GBP" }, "seller_protection" => { "dispute_categories" => ["ITEM_NOT_RECEIVED", "UNAUTHORIZED_TRANSACTION"], "status" => "ELIGIBLE" }, "update_time" => "2021-01-08T14:09:45Z", "create_time" => "2021-01-08T14:09:45Z", "final_capture" => true, "seller_receivable_breakdown" => { "platform_fees" => [{ "payee" => { "merchant_id" => "HU29XVVCZXNFN" }, "amount" => { "value" => "0.08", "currency_code" => "GBP" } }], "paypal_fee" => { "value" => "0.25", "currency_code" => "GBP" }, "gross_amount" => { "value" => "1.31", "currency_code" => "GBP" }, "net_amount" => { "value" => "0.98", "currency_code" => "GBP" } }, "links" => [{ "method" => "GET", "rel" => "self", "href" => "https://api.sandbox.paypal.com/v2/payments/captures/5B223658W54364539" }, { "method" => "POST", "rel" => "refund", "href" => "https://api.sandbox.paypal.com/v2/payments/captures/5B223658W54364539/refund" }, { "method" => "GET", "rel" => "up", "href" => "https://api.sandbox.paypal.com/v2/checkout/orders/0PF373004F060160X" }], "id" => "5B223658W54364539", "status" => "COMPLETED" }, "links" => [{ "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-2C707249AJ963352S-8WR62076K2971640M", "rel" => "self", "method" => "GET" }, { "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-2C707249AJ963352S-8WR62076K2971640M/resend", "rel" => "resend", "method" => "POST" }] } }

        described_class.handle_order_events(event_info)

        purchase.reload
        expect(purchase.processor_fee_cents).to eq(25)
        expect(purchase.processor_fee_cents_currency).to eq("GBP")
      end

      it "keeps a decimal PayPal fee in exact minor units" do
        purchase = instance_double(Purchase)
        successful_purchases = instance_double(ActiveRecord::Relation)
        allow(Purchase).to receive(:successful).and_return(successful_purchases)
        allow(successful_purchases).to receive(:find_by).with(stripe_transaction_id: "capture-id").and_return(purchase)
        expect(purchase).to receive(:processor_fee_cents_currency=).with("USD")
        allow(purchase).to receive(:processor_fee_cents_currency).and_return("USD")
        expect(purchase).to receive(:processor_fee_cents=).with(115)
        expect(purchase).to receive(:save!)

        described_class.handle_order_events(
          "event_type" => PaypalEventType::PAYMENT_CAPTURE_COMPLETED,
          "resource" => {
            "id" => "capture-id",
            "seller_receivable_breakdown" => { "paypal_fee" => { "value" => "1.15", "currency_code" => "USD" } }
          }
        )
      end

      it "persists an exact decimal PayPal fee" do
        purchase = build(:purchase, purchase_state: "successful", stripe_transaction_id: "capture-id", processor_fee_cents: nil, processor_fee_cents_currency: nil)
        purchase.save!(validate: false)
        allow(purchase).to receive(:save!).and_wrap_original { |original| original.call(validate: false) }
        successful_purchases = instance_double(ActiveRecord::Relation)
        allow(Purchase).to receive(:successful).and_return(successful_purchases)
        allow(successful_purchases).to receive(:find_by).with(stripe_transaction_id: "capture-id").and_return(purchase)

        described_class.handle_order_events(
          "event_type" => PaypalEventType::PAYMENT_CAPTURE_COMPLETED,
          "resource" => {
            "id" => "capture-id",
            "seller_receivable_breakdown" => { "paypal_fee" => { "value" => "1.15", "currency_code" => "USD" } }
          }
        )

        expect(purchase.reload).to have_attributes(processor_fee_cents: 115, processor_fee_cents_currency: "USD")
      end

      it "skips and reports a PayPal fee with unsupported precision" do
        create(:purchase, stripe_transaction_id: "capture-id", processor_fee_cents: nil, processor_fee_cents_currency: nil)
        allow(ErrorNotifier).to receive(:notify)

        described_class.handle_order_events(
          "id" => "event-id",
          "event_type" => PaypalEventType::PAYMENT_CAPTURE_COMPLETED,
          "resource" => {
            "id" => "capture-id",
            "seller_receivable_breakdown" => { "paypal_fee" => { "value" => "1.151", "currency_code" => "TND" } }
          }
        )

        expect(ErrorNotifier).to have_received(:notify).with(
          "PayPal capture completed webhook: fee has unsupported precision; skipping fee update",
          capture_id: "capture-id",
          fee_currency: "TND",
          fee_value: "1.151",
          webhook_event_id: "event-id"
        )
      end

      it "does not report an unsupported precision fee when no successful purchase matches the capture" do
        allow(ErrorNotifier).to receive(:notify)

        described_class.handle_order_events(
          "id" => "event-id",
          "event_type" => PaypalEventType::PAYMENT_CAPTURE_COMPLETED,
          "resource" => {
            "id" => "unmatched-capture-id",
            "seller_receivable_breakdown" => { "paypal_fee" => { "value" => "1.151", "currency_code" => "TND" } }
          }
        )

        expect(ErrorNotifier).not_to have_received(:notify)
      end

      it "does not report an unsupported precision fee when the matching purchase is not successful" do
        create(:purchase, purchase_state: "failed", stripe_transaction_id: "capture-id",
                          processor_fee_cents: nil, processor_fee_cents_currency: nil)
        allow(ErrorNotifier).to receive(:notify)

        described_class.handle_order_events(
          "id" => "event-id",
          "event_type" => PaypalEventType::PAYMENT_CAPTURE_COMPLETED,
          "resource" => {
            "id" => "capture-id",
            "seller_receivable_breakdown" => { "paypal_fee" => { "value" => "1.151", "currency_code" => "TND" } }
          }
        )

        expect(ErrorNotifier).not_to have_received(:notify)
      end

      it "does nothing if seller_receivable_breakdown is absent" do
        purchase = create(:purchase, stripe_transaction_id: "5B223658W54364539",
                                     processor_fee_cents: nil, processor_fee_cents_currency: nil)

        event_info = { "id" => "WH-2C707249AJ963352S-8WR62076K2971640M", "event_version" => "1.0", "create_time" => "2021-01-08T14:10:09.452Z", "resource_type" => "capture", "resource_version" => "2.0", "event_type" => "PAYMENT.CAPTURE.COMPLETED", "summary" => "Payment completed for GBP 1.31 GBP", "resource" => { "disbursement_mode" => "INSTANT", "amount" => { "value" => "1.31", "currency_code" => "GBP" }, "seller_protection" => { "dispute_categories" => ["ITEM_NOT_RECEIVED", "UNAUTHORIZED_TRANSACTION"], "status" => "ELIGIBLE" }, "update_time" => "2021-01-08T14:09:45Z", "create_time" => "2021-01-08T14:09:45Z", "final_capture" => true, "links" => [{ "method" => "GET", "rel" => "self", "href" => "https://api.sandbox.paypal.com/v2/payments/captures/5B223658W54364539" }, { "method" => "POST", "rel" => "refund", "href" => "https://api.sandbox.paypal.com/v2/payments/captures/5B223658W54364539/refund" }, { "method" => "GET", "rel" => "up", "href" => "https://api.sandbox.paypal.com/v2/checkout/orders/0PF373004F060160X" }], "id" => "5B223658W54364539", "status" => "COMPLETED" }, "links" => [{ "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-2C707249AJ963352S-8WR62076K2971640M", "rel" => "self", "method" => "GET" }, { "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-2C707249AJ963352S-8WR62076K2971640M/resend", "rel" => "resend", "method" => "POST" }], "foreign_webhook" => { "id" => "WH-2C707249AJ963352S-8WR62076K2971640M", "event_version" => "1.0", "create_time" => "2021-01-08T14:10:09.452Z", "resource_type" => "capture", "resource_version" => "2.0", "event_type" => "PAYMENT.CAPTURE.COMPLETED", "summary" => "Payment completed for GBP 1.31 GBP", "resource" => { "disbursement_mode" => "INSTANT", "amount" => { "value" => "1.31", "currency_code" => "GBP" }, "seller_protection" => { "dispute_categories" => ["ITEM_NOT_RECEIVED", "UNAUTHORIZED_TRANSACTION"], "status" => "ELIGIBLE" }, "update_time" => "2021-01-08T14:09:45Z", "create_time" => "2021-01-08T14:09:45Z", "final_capture" => true, "seller_receivable_breakdown" => { "platform_fees" => [{ "payee" => { "merchant_id" => "HU29XVVCZXNFN" }, "amount" => { "value" => "0.08", "currency_code" => "GBP" } }], "paypal_fee" => { "value" => "0.25", "currency_code" => "GBP" }, "gross_amount" => { "value" => "1.31", "currency_code" => "GBP" }, "net_amount" => { "value" => "0.98", "currency_code" => "GBP" } }, "links" => [{ "method" => "GET", "rel" => "self", "href" => "https://api.sandbox.paypal.com/v2/payments/captures/5B223658W54364539" }, { "method" => "POST", "rel" => "refund", "href" => "https://api.sandbox.paypal.com/v2/payments/captures/5B223658W54364539/refund" }, { "method" => "GET", "rel" => "up", "href" => "https://api.sandbox.paypal.com/v2/checkout/orders/0PF373004F060160X" }], "id" => "5B223658W54364539", "status" => "COMPLETED" }, "links" => [{ "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-2C707249AJ963352S-8WR62076K2971640M", "rel" => "self", "method" => "GET" }, { "href" => "https://api.sandbox.paypal.com/v1/notifications/webhooks-events/WH-2C707249AJ963352S-8WR62076K2971640M/resend", "rel" => "resend", "method" => "POST" }] } }

        expect do
          described_class.handle_order_events(event_info)
        end.not_to raise_error

        purchase.reload
        expect(purchase.processor_fee_cents).to be_nil
      end
    end

    context "when event is for payment capture failure" do
      before do
        allow_any_instance_of(Purchase).to receive(:charged_using_gumroad_merchant_account?).and_return(false)

        product = create(:product, price_cents: 10_00)
        @affiliate_user = create(:affiliate_user)
        direct_affiliate = create(:direct_affiliate, affiliate_user: @affiliate_user, seller: product.user,
                                                     affiliate_basis_points: 2500, products: [product])

        @purchase = create(:purchase,
                           purchase_state: "in_progress",
                           link: product,
                           affiliate: direct_affiliate,
                           affiliate_credit_cents: 2_50,
                           charge_processor_id: PaypalChargeProcessor.charge_processor_id,
                           stripe_transaction_id: "0TL01106E48692646")
        @purchase.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::USD,
                                                                         @purchase.total_transaction_cents)
        @purchase.update_balance_and_mark_successful!

        expect(@purchase.successful?).to be(true)
        expect(@purchase.balance_transactions.count).to eq(1)
        expect(@purchase.balance_transactions.last.user_id).to eq(@affiliate_user.id)
        expect(@purchase.balance_transactions.last.holding_amount_net_cents).to eq(@purchase.affiliate_credit_cents)
      end

      def verify_purchase_refunded
        @purchase.reload
        expect(@purchase.stripe_refunded).to be(true)
        expect(@purchase.refunds.count).to eq(1)
        expect(@purchase.refunds.last.amount_cents).to eq(@purchase.price_cents)
        expect(@purchase.refunds.last.balance_transactions.count).to eq(1)
        expect(@purchase.refunds.last.balance_transactions.last.user_id).to eq(@affiliate_user.id)
        expect(@purchase.refunds.last.balance_transactions.last.holding_amount_net_cents).to(
          eq(-@purchase.affiliate_credit_cents))
      end

      def paypal_refund_event(refund_id:, capture_id:, amount:, total_refunded_amount:, currency_code: "USD")
        {
          "id" => "WEBHOOK-#{refund_id}",
          "event_type" => "PAYMENT.CAPTURE.REFUNDED",
          "resource_type" => "refund",
          "resource" => {
            "id" => refund_id,
            "status" => "COMPLETED",
            "amount" => { "currency_code" => currency_code, "value" => amount },
            "seller_payable_breakdown" => {
              "gross_amount" => { "currency_code" => currency_code, "value" => amount },
              "total_refunded_amount" => { "currency_code" => currency_code, "value" => total_refunded_amount },
            },
            "links" => [
              { "href" => "https://api.paypal.com/v2/payments/captures/#{capture_id}", "rel" => "up", "method" => "GET" },
            ],
          },
        }
      end

      it "refunds the purchase and reverts associated affiliate balance when event type is PAYMENT.CAPTURE.DENIED" do
        @purchase.update!(stripe_transaction_id: "7NW873794T343360M")

        event_info = { "id" => "WH-4SW78779LY2325805-07E03580SX1414828", "create_time" => "2019-02-14T22:20:08.370Z", "resource_type" => "capture", "event_type" => "PAYMENT.CAPTURE.DENIED", "summary" => "A AUD 2.51 AUD capture payment was denied", "resource" => { "amount" => { "currency_code" => "AUD", "value" => "2.51" }, "seller_protection" => { "status" => "ELIGIBLE", "dispute_categories" => ["ITEM_NOT_RECEIVED", "UNAUTHORIZED_TRANSACTION"] }, "update_time" => "2019-02-14T22:20:01Z", "create_time" => "2019-02-14T22:18:14Z", "final_capture" => true, "seller_receivable_breakdown" => { "gross_amount" => { "currency_code" => "AUD", "value" => "2.51" }, "net_amount" => { "currency_code" => "AUD", "value" => "2.51" } }, "links" => [{ "href" => "https://api.paypal.com/v2/payments/captures/7NW873794T343360M", "rel" => "self", "method" => "GET" }, { "href" => "https://api.paypal.com/v2/payments/captures/7NW873794T343360M/refund", "rel" => "refund", "method" => "POST" }, { "href" => "https://api.paypal.com/v2/payments/authorizations/2W543679LP5841156", "rel" => "up", "method" => "GET" }], "id" => "7NW873794T343360M", "status" => "DECLINED" }, "links" => [{ "href" => "https://api.paypal.com/v1/notifications/webhooks-events/WH-4SW78779LY2325805-07E03580SX1414828", "rel" => "self", "method" => "GET", "encType" => "application/json" }, { "href" => "https://api.paypal.com/v1/notifications/webhooks-events/WH-4SW78779LY2325805-07E03580SX1414828/resend", "rel" => "resend", "method" => "POST", "encType" => "application/json" }], "event_version" => "1.0", "resource_version" => "2.0" }

        described_class.handle_order_events(event_info)

        verify_purchase_refunded
      end

      it "refunds the purchase and reverts associated affiliate balance when event type is PAYMENT.CAPTURE.REVERSED" do
        @purchase.update!(stripe_transaction_id: "4L335234718889942")

        event_info = { "id" => "WH-6F207351SC284371F-0KX52201050121307", "create_time" => "2018-08-15T21:30:35.780Z", "resource_type" => "refund", "event_type" => "PAYMENT.CAPTURE.REVERSED", "summary" => "A $ 2.51 USD capture payment was reversed", "resource" => { "seller_payable_breakdown" => { "gross_amount" => { "currency_code" => "USD", "value" => "2.51" }, "paypal_fee" => { "currency_code" => "USD", "value" => "0.00" }, "net_amount" => { "currency_code" => "USD", "value" => "2.51" }, "total_refunded_amount" => { "currency_code" => "GBP", "value" => "7.00" } }, "amount" => { "currency_code" => "USD", "value" => "2.51" }, "update_time" => "2018-08-15T14:30:10-07:00", "create_time" => "2018-08-15T14:30:10-07:00", "links" => [{ "href" => "https://api.paypal.com/v2/payments/refunds/09E71677NS257044M", "rel" => "self", "method" => "GET" }, { "href" => "https://api.paypal.com/v2/payments/captures/4L335234718889942", "rel" => "up", "method" => "GET" }], "id" => "09E71677NS257044M", "note_to_payer" => "Payment reversed", "status" => "COMPLETED" }, "links" => [{ "href" => "https://api.paypal.com/v1/notifications/webhooks-events/WH-6F207351SC284371F-0KX52201050121307", "rel" => "self", "method" => "GET", "encType" => "application/json" }, { "href" => "https://api.paypal.com/v1/notifications/webhooks-events/WH-6F207351SC284371F-0KX52201050121307/resend", "rel" => "resend", "method" => "POST", "encType" => "application/json" }], "event_version" => "1.0", "resource_version" => "2.0" }
        described_class.handle_order_events(event_info)

        verify_purchase_refunded
      end

      it "sets the processor_refund_id and status on the refund record" do
        @purchase.update!(stripe_transaction_id: "0JF852973C016714D")

        event_info = paypal_refund_event(
          refund_id: "1Y107995YT783435V",
          capture_id: "0JF852973C016714D",
          amount: "0.99",
          total_refunded_amount: "0.99"
        )

        described_class.handle_order_events(event_info)

        expect(@purchase.refunds.where(processor_refund_id: "1Y107995YT783435V").where(status: "COMPLETED").count).to(
          eq(1))
      end

      it "does not do anything if there is already a refund with same processor_refund_id" do
        @purchase.update!(stripe_transaction_id: "0JF852973C016714D")
        create(:refund, purchase: @purchase, processor_refund_id: "1Y107995YT783435V", amount_cents: 10)
        expect(@purchase.refunds.count).to eq(1)

        event_info = { "id" => "WH-1GE84257G0350133W-6RW800890C634293G", "create_time" => "2018-08-15T19:14:04.543Z", "resource_type" => "refund", "event_type" => "PAYMENT.CAPTURE.REFUNDED", "summary" => "A $ 0.99 USD capture payment was refunded", "resource" => { "seller_payable_breakdown" => { "gross_amount" => { "currency_code" => "USD", "value" => "0.99" }, "paypal_fee" => { "currency_code" => "USD", "value" => "0.02" }, "net_amount" => { "currency_code" => "USD", "value" => "0.97" }, "total_refunded_amount" => { "currency_code" => "USD", "value" => "10.00" } }, "amount" => { "currency_code" => "USD", "value" => "0.99" }, "update_time" => "2018-08-15T12:13:29-07:00", "create_time" => "2018-08-15T12:13:29-07:00", "links" => [{ "href" => "https://api.paypal.com/v2/payments/refunds/1Y107995YT783435V", "rel" => "self", "method" => "GET" }, { "href" => "https://api.paypal.com/v2/payments/captures/0JF852973C016714D", "rel" => "up", "method" => "GET" }], "id" => "1Y107995YT783435V", "status" => "COMPLETED" }, "links" => [{ "href" => "https://api.paypal.com/v1/notifications/webhooks-events/WH-1GE84257G0350133W-6RW800890C634293G", "rel" => "self", "method" => "GET", "encType" => "application/json" }, { "href" => "https://api.paypal.com/v1/notifications/webhooks-events/WH-1GE84257G0350133W-6RW800890C634293G/resend", "rel" => "resend", "method" => "POST", "encType" => "application/json" }], "event_version" => "1.0", "resource_version" => "2.0" }

        described_class.handle_order_events(event_info)

        expect(@purchase.refunds.count).to eq(1)
      end

      it "does not re-record a refund that becomes visible while waiting for the purchase lock" do
        capture_id = "0JF852973C016714D"
        refund_id = "PAYPAL-CONCURRENT-REFUND"
        @purchase.update!(stripe_transaction_id: capture_id, stripe_partially_refunded: true)
        existing_refund = create(
          :refund,
          purchase: @purchase,
          processor_refund_id: refund_id,
          amount_cents: 2_00,
          total_transaction_cents: 2_00,
          status: "COMPLETED"
        )
        event_info = paypal_refund_event(
          refund_id:,
          capture_id:,
          amount: "2.00",
          total_refunded_amount: "2.00"
        )

        # Model the webhook's first read before another transaction commits; later
        # reads see the row after the purchase lock becomes available.
        calls = 0
        purchase_lock_held = false
        allow_any_instance_of(Purchase).to receive(:with_lock).and_wrap_original do |method, *args, **kwargs, &block|
          method.call(*args, **kwargs) do
            purchase_lock_held = true
            block.call
          ensure
            purchase_lock_held = false
          end
        end
        allow(Refund).to receive(:where).and_wrap_original do |method, *args, **kwargs|
          if args == [{ processor_refund_id: refund_id }] || kwargs == { processor_refund_id: refund_id }
            calls += 1
            next Refund.none if calls == 1

            expect(purchase_lock_held).to be(true)
          end
          method.call(*args, **kwargs)
        end

        balance_transaction_count = BalanceTransaction.joins(:refund)
                                                      .where(refunds: { processor_refund_id: refund_id })
                                                      .count
        expect(CustomerMailer).not_to receive(:partial_refund)

        expect do
          described_class.handle_order_events(event_info)
        end.not_to change { @purchase.reload.refunds.count }

        expect(@purchase.refunds).to contain_exactly(existing_refund)
        expect(
          BalanceTransaction.joins(:refund).where(refunds: { processor_refund_id: refund_id }).count
        ).to eq(balance_transaction_count)
        expect(calls).to be >= 2
      end

      it "creates refund if there is already a refund associated with the purchase but with different " \
         "processor_refund_id" do
        @purchase.update!(stripe_transaction_id: "0JF852973C016714D")
        create(:refund, purchase: @purchase, processor_refund_id: "refund-id", amount_cents: 10)
        expect(@purchase.refunds.count).to eq(1)

        event_info = { "id" => "WH-1GE84257G0350133W-6RW800890C634293G", "create_time" => "2018-08-15T19:14:04.543Z", "resource_type" => "refund", "event_type" => "PAYMENT.CAPTURE.REFUNDED", "summary" => "A $ 0.99 USD capture payment was refunded", "resource" => { "seller_payable_breakdown" => { "gross_amount" => { "currency_code" => "USD", "value" => "0.99" }, "paypal_fee" => { "currency_code" => "USD", "value" => "0.02" }, "net_amount" => { "currency_code" => "USD", "value" => "0.97" }, "total_refunded_amount" => { "currency_code" => "USD", "value" => "10.00" } }, "amount" => { "currency_code" => "USD", "value" => "0.99" }, "update_time" => "2018-08-15T12:13:29-07:00", "create_time" => "2018-08-15T12:13:29-07:00", "links" => [{ "href" => "https://api.paypal.com/v2/payments/refunds/1Y107995YT783435V", "rel" => "self", "method" => "GET" }, { "href" => "https://api.paypal.com/v2/payments/captures/0JF852973C016714D", "rel" => "up", "method" => "GET" }], "id" => "1Y107995YT783435V", "status" => "COMPLETED" }, "links" => [{ "href" => "https://api.paypal.com/v1/notifications/webhooks-events/WH-1GE84257G0350133W-6RW800890C634293G", "rel" => "self", "method" => "GET", "encType" => "application/json" }, { "href" => "https://api.paypal.com/v1/notifications/webhooks-events/WH-1GE84257G0350133W-6RW800890C634293G/resend", "rel" => "resend", "method" => "POST", "encType" => "application/json" }], "event_version" => "1.0", "resource_version" => "2.0" }

        described_class.handle_order_events(event_info)

        expect(@purchase.refunds.where(processor_refund_id: "1Y107995YT783435V").where(status: "COMPLETED").count).to(
          eq(1))
        expect(@purchase.reload.refunds.count).to eq(2)
      end

      it "refunds the purchase and reverts associated affiliate balance when event type is PAYMENT.CAPTURE.REFUNDED" do
        @purchase.update!(stripe_transaction_id: "0JF852973C016714D")

        event_info = paypal_refund_event(
          refund_id: "1Y107995YT783435V",
          capture_id: "0JF852973C016714D",
          amount: "10.00",
          total_refunded_amount: "10.00"
        )
        described_class.handle_order_events(event_info)

        verify_purchase_refunded
      end

      it "does nothing if purchase is already fully refunded" do
        @purchase.update!(stripe_transaction_id: "0JF852973C016714D")
        create(:refund, purchase: @purchase, amount_cents: @purchase.price_cents)
        expect(@purchase.refunds.count).to eq(1)

        event_info = { "id" => "WH-1GE84257G0350133W-6RW800890C634293G", "create_time" => "2018-08-15T19:14:04.543Z", "resource_type" => "refund", "event_type" => "PAYMENT.CAPTURE.REFUNDED", "summary" => "A $ 0.99 USD capture payment was refunded", "resource" => { "seller_payable_breakdown" => { "gross_amount" => { "currency_code" => "USD", "value" => "0.99" }, "paypal_fee" => { "currency_code" => "USD", "value" => "0.02" }, "net_amount" => { "currency_code" => "USD", "value" => "0.97" }, "total_refunded_amount" => { "currency_code" => "USD", "value" => "1.98" } }, "amount" => { "currency_code" => "USD", "value" => "0.99" }, "update_time" => "2018-08-15T12:13:29-07:00", "create_time" => "2018-08-15T12:13:29-07:00", "links" => [{ "href" => "https://api.paypal.com/v2/payments/refunds/1Y107995YT783435V", "rel" => "self", "method" => "GET" }, { "href" => "https://api.paypal.com/v2/payments/captures/0JF852973C016714D", "rel" => "up", "method" => "GET" }], "id" => "1Y107995YT783435V", "status" => "COMPLETED" }, "links" => [{ "href" => "https://api.paypal.com/v1/notifications/webhooks-events/WH-1GE84257G0350133W-6RW800890C634293G", "rel" => "self", "method" => "GET", "encType" => "application/json" }, { "href" => "https://api.paypal.com/v1/notifications/webhooks-events/WH-1GE84257G0350133W-6RW800890C634293G/resend", "rel" => "resend", "method" => "POST", "encType" => "application/json" }], "event_version" => "1.0", "resource_version" => "2.0" }

        described_class.handle_order_events(event_info)

        expect(@purchase.refunds.count).to eq(1)
      end

      it "records the refund but does not debit the seller's balance again when the purchase is already chargedback" do
        @purchase.update!(stripe_transaction_id: "0JF852973C016714D", chargeback_date: 1.day.ago)
        expect(@purchase.chargedback_not_reversed?).to be(true)

        event_info = paypal_refund_event(
          refund_id: "1Y107995YT783435V",
          capture_id: "0JF852973C016714D",
          amount: "0.99",
          total_refunded_amount: "0.99"
        )
        expect_any_instance_of(Purchase).not_to receive(:decrement_balance_for_refund_or_chargeback!)

        described_class.handle_order_events(event_info)

        expect(@purchase.reload.refunds.where(processor_refund_id: "1Y107995YT783435V").count).to eq(1)
      end

      it "records the partial refund amount when the purchase already has a refund" do
        @purchase.update!(stripe_transaction_id: "0JF852973C016714D")
        create(:refund, purchase: @purchase, amount_cents: @purchase.price_cents / 2)
        expect(@purchase.refunds.count).to eq(1)
        expect(@purchase.refunds.last.amount_cents).to eq(@purchase.price_cents / 2)

        event_info = { "id" => "WH-1GE84257G0350133W-6RW800890C634293G", "create_time" => "2018-08-15T19:14:04.543Z", "resource_type" => "refund", "event_type" => "PAYMENT.CAPTURE.REFUNDED", "summary" => "A $ 0.99 USD capture payment was refunded", "resource" => { "seller_payable_breakdown" => { "gross_amount" => { "currency_code" => "USD", "value" => "0.99" }, "paypal_fee" => { "currency_code" => "USD", "value" => "0.02" }, "net_amount" => { "currency_code" => "USD", "value" => "0.97" }, "total_refunded_amount" => { "currency_code" => "USD", "value" => "10.00" } }, "amount" => { "currency_code" => "USD", "value" => "0.99" }, "update_time" => "2018-08-15T12:13:29-07:00", "create_time" => "2018-08-15T12:13:29-07:00", "links" => [{ "href" => "https://api.paypal.com/v2/payments/refunds/1Y107995YT783435V", "rel" => "self", "method" => "GET" }, { "href" => "https://api.paypal.com/v2/payments/captures/0JF852973C016714D", "rel" => "up", "method" => "GET" }], "id" => "1Y107995YT783435V", "status" => "COMPLETED" }, "links" => [{ "href" => "https://api.paypal.com/v1/notifications/webhooks-events/WH-1GE84257G0350133W-6RW800890C634293G", "rel" => "self", "method" => "GET", "encType" => "application/json" }, { "href" => "https://api.paypal.com/v1/notifications/webhooks-events/WH-1GE84257G0350133W-6RW800890C634293G/resend", "rel" => "resend", "method" => "POST", "encType" => "application/json" }], "event_version" => "1.0", "resource_version" => "2.0" }
        described_class.handle_order_events(event_info)

        expect(@purchase.refunds.count).to eq(2)
        expect(@purchase.refunds.first.amount_cents).to eq(@purchase.price_cents / 2)
        expect(@purchase.refunds.last.amount_cents).to eq(99)
      end

      it "uses the current refund amount instead of PayPal's cumulative total" do
        @purchase.update!(stripe_transaction_id: "0JF852973C016714D")

        event_info = { "id" => "WH-1GE84257G0350133W-6RW800890C634293G", "create_time" => "2018-08-15T19:14:04.543Z", "resource_type" => "refund", "event_type" => "PAYMENT.CAPTURE.REFUNDED", "summary" => "A $ 0.99 USD capture payment was refunded", "resource" => { "seller_payable_breakdown" => { "gross_amount" => { "currency_code" => "USD", "value" => "0.99" }, "paypal_fee" => { "currency_code" => "USD", "value" => "0.02" }, "net_amount" => { "currency_code" => "USD", "value" => "0.97" }, "total_refunded_amount" => { "currency_code" => "USD", "value" => "1.98" } }, "amount" => { "currency_code" => "USD", "value" => "0.99" }, "update_time" => "2018-08-15T12:13:29-07:00", "create_time" => "2018-08-15T12:13:29-07:00", "links" => [{ "href" => "https://api.paypal.com/v2/payments/refunds/1Y107995YT783435V", "rel" => "self", "method" => "GET" }, { "href" => "https://api.paypal.com/v2/payments/captures/0JF852973C016714D", "rel" => "up", "method" => "GET" }], "id" => "1Y107995YT783435V", "status" => "COMPLETED" }, "links" => [{ "href" => "https://api.paypal.com/v1/notifications/webhooks-events/WH-1GE84257G0350133W-6RW800890C634293G", "rel" => "self", "method" => "GET", "encType" => "application/json" }, { "href" => "https://api.paypal.com/v1/notifications/webhooks-events/WH-1GE84257G0350133W-6RW800890C634293G/resend", "rel" => "resend", "method" => "POST", "encType" => "application/json" }], "event_version" => "1.0", "resource_version" => "2.0" }

        described_class.handle_order_events(event_info)

        expect(@purchase.refunds.count).to eq(1)
        expect(@purchase.refunds.last.amount_cents).to eq(99)
      end

      it "records each partial refund amount instead of repeatedly recording PayPal's cumulative total" do
        capture_id = "0JF852973C016714D"
        @purchase.update!(stripe_transaction_id: capture_id)
        first_refund = paypal_refund_event(
          refund_id: "PAYPAL-REFUND-1",
          capture_id:,
          amount: "2.00",
          total_refunded_amount: "2.00"
        )
        second_refund = paypal_refund_event(
          refund_id: "PAYPAL-REFUND-2",
          capture_id:,
          amount: "3.00",
          total_refunded_amount: "5.00"
        )

        described_class.handle_order_events(first_refund)
        described_class.handle_order_events(second_refund)
        described_class.handle_order_events(second_refund)

        expect(@purchase.reload.refunds.order(:id).pluck(:processor_refund_id, :amount_cents)).to eq(
          [["PAYPAL-REFUND-1", 200], ["PAYPAL-REFUND-2", 300]]
        )
        expect(@purchase.refunds.sum(:amount_cents)).to eq(500)
        expect(@purchase.gross_amount_refundable_cents).to eq(500)
        expect(@purchase.stripe_refunded?).to be(false)
        expect(@purchase.refunds.order(:id).flat_map { |refund| refund.balance_transactions.pluck(:holding_amount_net_cents) }).to(
          eq([-43, -64])
        )
      end

      it "skips automatic processing and alerts when the current refund amount is missing" do
        capture_id = "0JF852973C016714D"
        @purchase.update!(stripe_transaction_id: capture_id)
        event_info = paypal_refund_event(
          refund_id: "PAYPAL-REFUND-WITHOUT-AMOUNT",
          capture_id:,
          amount: "2.00",
          total_refunded_amount: "5.00"
        )
        event_info["resource"].delete("amount")

        expect(ErrorNotifier).to receive(:notify).with(
          "PayPal refund webhook: current refund amount is missing; skipping automatic refund",
          capture_id:,
          processor_refund_id: "PAYPAL-REFUND-WITHOUT-AMOUNT",
          refund_currency: nil,
          refund_value: nil,
          webhook_event_id: "WEBHOOK-PAYPAL-REFUND-WITHOUT-AMOUNT",
          webhook_event_type: "PAYMENT.CAPTURE.REFUNDED"
        )

        described_class.handle_order_events(event_info)

        expect(@purchase.reload.refunds).to be_empty
        expect(@purchase.balance_transactions.count).to eq(1)
      end

      it "skips automatic processing and alerts when the current refund amount is invalid" do
        capture_id = "0JF852973C016714D"
        @purchase.update!(stripe_transaction_id: capture_id)
        event_info = paypal_refund_event(
          refund_id: "PAYPAL-REFUND-WITH-INVALID-AMOUNT",
          capture_id:,
          amount: "not-a-number",
          total_refunded_amount: "5.00"
        )

        expect(ErrorNotifier).to receive(:notify).with(
          "PayPal refund webhook: current refund amount is invalid; skipping automatic refund",
          capture_id:,
          processor_refund_id: "PAYPAL-REFUND-WITH-INVALID-AMOUNT",
          refund_currency: "USD",
          refund_value: "not-a-number",
          webhook_event_id: "WEBHOOK-PAYPAL-REFUND-WITH-INVALID-AMOUNT",
          webhook_event_type: "PAYMENT.CAPTURE.REFUNDED"
        )

        described_class.handle_order_events(event_info)

        expect(@purchase.reload.refunds).to be_empty
        expect(@purchase.balance_transactions.count).to eq(1)
      end

      it "skips automatic processing and alerts when the current refund amount is non-finite" do
        capture_id = "0JF852973C016714D"
        @purchase.update!(stripe_transaction_id: capture_id)
        event_info = paypal_refund_event(
          refund_id: "PAYPAL-REFUND-WITH-NON-FINITE-AMOUNT",
          capture_id:,
          amount: "NaN",
          total_refunded_amount: "5.00"
        )

        expect(ErrorNotifier).to receive(:notify).with(
          "PayPal refund webhook: current refund amount is invalid; skipping automatic refund",
          capture_id:,
          processor_refund_id: "PAYPAL-REFUND-WITH-NON-FINITE-AMOUNT",
          refund_currency: "USD",
          refund_value: "NaN",
          webhook_event_id: "WEBHOOK-PAYPAL-REFUND-WITH-NON-FINITE-AMOUNT",
          webhook_event_type: "PAYMENT.CAPTURE.REFUNDED"
        )

        described_class.handle_order_events(event_info)

        expect(@purchase.reload.refunds).to be_empty
        expect(@purchase.balance_transactions.count).to eq(1)
      end

      it "records a refund settled in a currency Gumroad does not price products in" do
        capture_id = "0JF852973C016714D"
        @purchase.update!(stripe_transaction_id: capture_id)
        expect(CURRENCY_CHOICES).not_to have_key("pen")
        allow(described_class).to receive(:get_rate).with("pen").and_return("20.0")
        event_info = paypal_refund_event(
          refund_id: "PAYPAL-REFUND-PEN",
          capture_id:,
          amount: "40.00",
          total_refunded_amount: "40.00",
          currency_code: "PEN"
        )

        expect(ErrorNotifier).not_to receive(:notify)

        described_class.handle_order_events(event_info)

        expect(@purchase.reload.refunds.pluck(:processor_refund_id, :amount_cents)).to eq(
          [["PAYPAL-REFUND-PEN", 200]]
        )
      end

      it "skips automatic processing and alerts when the refund currency has no usable USD rate" do
        capture_id = "0JF852973C016714D"
        @purchase.update!(stripe_transaction_id: capture_id)
        allow(described_class).to receive(:get_rate).with("zzz").and_return("0.0")
        event_info = paypal_refund_event(
          refund_id: "PAYPAL-REFUND-NO-RATE",
          capture_id:,
          amount: "2.00",
          total_refunded_amount: "2.00",
          currency_code: "ZZZ"
        )

        expect(ErrorNotifier).to receive(:notify).with(
          "PayPal refund webhook: current refund amount is invalid; skipping automatic refund",
          capture_id:,
          processor_refund_id: "PAYPAL-REFUND-NO-RATE",
          refund_currency: "ZZZ",
          refund_value: "2.00",
          webhook_event_id: "WEBHOOK-PAYPAL-REFUND-NO-RATE",
          webhook_event_type: "PAYMENT.CAPTURE.REFUNDED"
        )

        described_class.handle_order_events(event_info)

        expect(@purchase.reload.refunds).to be_empty
      end

      it "alerts instead of silently skipping when the purchase has nothing left to refund" do
        capture_id = "0JF852973C016714D"
        @purchase.update!(stripe_transaction_id: capture_id)
        create(:refund, purchase: @purchase, amount_cents: @purchase.price_cents)
        expect(@purchase.reload.gross_amount_refundable_cents).to eq(0)
        event_info = paypal_refund_event(
          refund_id: "PAYPAL-REFUND-NOTHING-LEFT",
          capture_id:,
          amount: "1.00",
          total_refunded_amount: "11.00"
        )

        expect(ErrorNotifier).to receive(:notify).with(
          "PayPal refund webhook: purchase has nothing left to refund; skipping automatic refund",
          capture_id:,
          purchase_id: @purchase.id,
          usd_amount_cents: 100,
          processor_refund_id: "PAYPAL-REFUND-NOTHING-LEFT"
        )

        expect do
          described_class.handle_order_events(event_info)
        end.not_to change { @purchase.reload.refunds.count }
      end

      it "stays silent when a DENIED capture lands on a purchase with nothing left to refund" do
        capture_id = "0JF852973C016714D"
        @purchase.update!(stripe_transaction_id: capture_id)
        create(:refund, purchase: @purchase, amount_cents: @purchase.price_cents)
        expect(@purchase.reload.gross_amount_refundable_cents).to eq(0)
        # DENIED carries no amount: PayPal never moved money, so both sides already agree.
        event_info = {
          "id" => "WEBHOOK-DENIED-NOTHING-LEFT",
          "event_type" => "PAYMENT.CAPTURE.DENIED",
          "resource" => { "id" => capture_id }
        }

        expect(ErrorNotifier).not_to receive(:notify)

        expect do
          described_class.handle_order_events(event_info)
        end.not_to change { @purchase.reload.refunds.count }
      end

      it "skips automatic processing and alerts for nonpositive or over-precise amounts" do
        capture_id = "0JF852973C016714D"
        @purchase.update!(stripe_transaction_id: capture_id)
        invalid_amounts = [
          ["ZERO-AMOUNT", "0.00", "USD"],
          ["NEGATIVE-AMOUNT", "-1.00", "USD"],
          ["EXCESS-PRECISION", "0.009", "USD"],
        ]

        invalid_amounts.each do |refund_id, amount, currency_code|
          event_info = paypal_refund_event(
            refund_id:,
            capture_id:,
            amount:,
            total_refunded_amount: "5.00",
            currency_code:
          )
          expect(ErrorNotifier).to receive(:notify).with(
            "PayPal refund webhook: current refund amount is invalid; skipping automatic refund",
            capture_id:,
            processor_refund_id: refund_id,
            refund_currency: currency_code,
            refund_value: amount,
            webhook_event_id: "WEBHOOK-#{refund_id}",
            webhook_event_type: "PAYMENT.CAPTURE.REFUNDED"
          )

          described_class.handle_order_events(event_info)
        end

        expect(@purchase.reload.refunds).to be_empty
        expect(@purchase.balance_transactions.count).to eq(1)
      end

      it "refunds the correct amount for single unit currency refunds" do
        @purchase.update!(stripe_transaction_id: "0JF852973C016714D")

        event_info = { "id" => "WH-1GE84257G0350133W-6RW800890C634293G", "create_time" => "2018-08-15T19:14:04.543Z", "resource_type" => "refund", "event_type" => "PAYMENT.CAPTURE.REFUNDED", "summary" => "A 198 JPY capture payment was refunded", "resource" => { "seller_payable_breakdown" => { "gross_amount" => { "currency_code" => "JPY", "value" => "198" }, "paypal_fee" => { "currency_code" => "JPY", "value" => "4" }, "net_amount" => { "currency_code" => "JPY", "value" => "194" }, "total_refunded_amount" => { "currency_code" => "JPY", "value" => "198" } }, "amount" => { "currency_code" => "JPY", "value" => "198" }, "update_time" => "2018-08-15T12:13:29-07:00", "create_time" => "2018-08-15T12:13:29-07:00", "links" => [{ "href" => "https://api.paypal.com/v2/payments/refunds/1Y107995YT783435V", "rel" => "self", "method" => "GET" }, { "href" => "https://api.paypal.com/v2/payments/captures/0JF852973C016714D", "rel" => "up", "method" => "GET" }], "id" => "1Y107995YT783435V", "status" => "COMPLETED" }, "links" => [{ "href" => "https://api.paypal.com/v1/notifications/webhooks-events/WH-1GE84257G0350133W-6RW800890C634293G", "rel" => "self", "method" => "GET", "encType" => "application/json" }, { "href" => "https://api.paypal.com/v1/notifications/webhooks-events/WH-1GE84257G0350133W-6RW800890C634293G/resend", "rel" => "resend", "method" => "POST", "encType" => "application/json" }], "event_version" => "1.0", "resource_version" => "2.0" }

        described_class.handle_order_events(event_info)

        expect(@purchase.refunds.count).to eq(1)
        expect(@purchase.refunds.last.amount_cents).to eq(253)
      end

      context "when the capture is shared by multiple purchases (multi-item cart)" do
        let(:refund_event_info) do
          { "id" => "WH-1GE84257G0350133W-6RW800890C634293G", "create_time" => "2018-08-15T19:14:04.543Z", "resource_type" => "refund", "event_type" => "PAYMENT.CAPTURE.REFUNDED", "summary" => "A $ 0.99 USD capture payment was refunded", "resource" => { "seller_payable_breakdown" => { "gross_amount" => { "currency_code" => "USD", "value" => "0.99" }, "paypal_fee" => { "currency_code" => "USD", "value" => "0.02" }, "net_amount" => { "currency_code" => "USD", "value" => "0.97" }, "total_refunded_amount" => { "currency_code" => "USD", "value" => "10.00" } }, "amount" => { "currency_code" => "USD", "value" => "0.99" }, "update_time" => "2018-08-15T12:13:29-07:00", "create_time" => "2018-08-15T12:13:29-07:00", "links" => [{ "href" => "https://api.paypal.com/v2/payments/refunds/1Y107995YT783435V", "rel" => "self", "method" => "GET" }, { "href" => "https://api.paypal.com/v2/payments/captures/0JF852973C016714D", "rel" => "up", "method" => "GET" }], "id" => "1Y107995YT783435V", "status" => "COMPLETED" }, "links" => [], "event_version" => "1.0", "resource_version" => "2.0" }
        end

        it "does not refund and notifies when a failed sibling purchase shares the same PayPal order" do
          # Regression test for a real incident: a partial refund issued for two failed
          # (undelivered) items in a 3-item cart was recorded against the cart's one
          # successful purchase, marking it fully refunded and revoking Library access.
          @purchase.update!(stripe_transaction_id: "0JF852973C016714D", paypal_order_id: "5O190127TN364715T")
          create(:failed_purchase, link: @purchase.link, paypal_order_id: "5O190127TN364715T",
                                   stripe_transaction_id: nil,
                                   charge_processor_id: PaypalChargeProcessor.charge_processor_id)

          expect(ErrorNotifier).to receive(:notify).with(
            "PayPal refund webhook: capture is shared by multiple purchases; skipping automatic refund attribution",
            hash_including(capture_id: "0JF852973C016714D", resolved_purchase_id: @purchase.id)
          )

          described_class.handle_order_events(refund_event_info)

          expect(@purchase.reload.refunds.count).to eq(0)
          expect(@purchase.stripe_refunded?).to be(false)
        end

        it "does not refund and notifies when another purchase carries the same capture id" do
          @purchase.update!(stripe_transaction_id: "0JF852973C016714D")
          sibling = create(:purchase, link: @purchase.link,
                                      charge_processor_id: PaypalChargeProcessor.charge_processor_id)
          sibling.update_column(:stripe_transaction_id, "0JF852973C016714D")

          expect(ErrorNotifier).to receive(:notify)

          described_class.handle_order_events(refund_event_info)

          expect(@purchase.reload.refunds.count).to eq(0)
        end

        it "does not refund and notifies when a same-order sibling has a NULL price" do
          # price_cents is a nullable column. A NULL price tells us nothing about whether
          # money moved for that sibling, so the guard must treat the capture as ambiguous
          # and fail toward manual review instead of auto-applying the refund.
          @purchase.update!(stripe_transaction_id: "0JF852973C016714D", paypal_order_id: "5O190127TN364715T")
          sibling = create(:failed_purchase, link: @purchase.link, paypal_order_id: "5O190127TN364715T",
                                             stripe_transaction_id: nil,
                                             charge_processor_id: PaypalChargeProcessor.charge_processor_id)
          sibling.update_column(:price_cents, nil)

          expect(ErrorNotifier).to receive(:notify).with(
            "PayPal refund webhook: capture is shared by multiple purchases; skipping automatic refund attribution",
            hash_including(capture_id: "0JF852973C016714D", resolved_purchase_id: @purchase.id)
          )

          described_class.handle_order_events(refund_event_info)

          expect(@purchase.reload.refunds.count).to eq(0)
        end

        it "still refunds when same-order siblings carry their own different capture ids (multi-seller cart)" do
          @purchase.update!(stripe_transaction_id: "0JF852973C016714D", paypal_order_id: "5O190127TN364715T")
          create(:purchase, link: @purchase.link, paypal_order_id: "5O190127TN364715T",
                            stripe_transaction_id: "9XA12345BB678901C",
                            charge_processor_id: PaypalChargeProcessor.charge_processor_id)

          expect(ErrorNotifier).not_to receive(:notify)

          described_class.handle_order_events(refund_event_info)

          expect(@purchase.reload.refunds.count).to eq(1)
        end

        it "still refunds when the only same-order sibling is a free purchase" do
          @purchase.update!(stripe_transaction_id: "0JF852973C016714D", paypal_order_id: "5O190127TN364715T")
          free_product = create(:product, price_cents: 0)
          create(:free_purchase, link: free_product, paypal_order_id: "5O190127TN364715T")

          expect(ErrorNotifier).not_to receive(:notify)

          described_class.handle_order_events(refund_event_info)

          expect(@purchase.reload.refunds.count).to eq(1)
        end

        it "also blocks PAYMENT.CAPTURE.REVERSED and notifies when the capture is shared" do
          # Reversals still reach the shared attribution guard, so a shared capture must also
          # defer to human review.
          @purchase.update!(stripe_transaction_id: "0JF852973C016714D", paypal_order_id: "5O190127TN364715T")
          create(:failed_purchase, link: @purchase.link, paypal_order_id: "5O190127TN364715T",
                                   stripe_transaction_id: nil,
                                   charge_processor_id: PaypalChargeProcessor.charge_processor_id)

          reversed_event_info = refund_event_info.merge("event_type" => "PAYMENT.CAPTURE.REVERSED")

          expect(ErrorNotifier).to receive(:notify).with(
            "PayPal refund webhook: capture is shared by multiple purchases; skipping automatic refund attribution",
            hash_including(capture_id: "0JF852973C016714D", resolved_purchase_id: @purchase.id)
          )

          described_class.handle_order_events(reversed_event_info)

          expect(@purchase.reload.refunds.count).to eq(0)
          expect(@purchase.stripe_refunded?).to be(false)
        end

        it "still unwinds PAYMENT.CAPTURE.DENIED even when the capture is shared" do
          # A denied capture means the WHOLE capture failed, so the shared-capture ambiguity
          # guard must not block it — only item-level refund webhooks opt into the skip.
          @purchase.update!(stripe_transaction_id: "0JF852973C016714D", paypal_order_id: "5O190127TN364715T")
          create(:failed_purchase, link: @purchase.link, paypal_order_id: "5O190127TN364715T",
                                   stripe_transaction_id: nil,
                                   charge_processor_id: PaypalChargeProcessor.charge_processor_id)

          denied_event_info = { "id" => "WH-4SW78779LY2325805-07E03580SX1414828", "create_time" => "2019-02-14T22:20:08.370Z", "resource_type" => "capture", "event_type" => "PAYMENT.CAPTURE.DENIED", "summary" => "A capture payment was denied", "resource" => { "amount" => { "currency_code" => "USD", "value" => "0.99" }, "final_capture" => true, "links" => [{ "href" => "https://api.paypal.com/v2/payments/captures/0JF852973C016714D", "rel" => "self", "method" => "GET" }], "id" => "0JF852973C016714D", "status" => "DECLINED" }, "links" => [], "event_version" => "1.0", "resource_version" => "2.0" }

          expect(ErrorNotifier).not_to receive(:notify)

          described_class.handle_order_events(denied_event_info)

          verify_purchase_refunded
        end
      end
    end
  end

  describe "#get_chargeable_for_params" do
    context "when billing agreement id is passed in arguments" do
      let(:params) { { billing_agreement_id: "B-38D505255T217912K" } }
      it "returns object of PaypalChargeable with billing agreement id set as fingerptint" do
        chargeable = PaypalChargeProcessor.new.get_chargeable_for_params(params, nil)
        expect(chargeable.class).to eq(PaypalChargeable)
        expect(chargeable.billing_agreement_id).to eq(params[:billing_agreement_id])
      end
    end

    context "when paypal order id is passed in arguments" do
      let(:params) { { paypal_order_id: "B-38D505255T217912K" } }
      it "returns object of PaypalApprovedOrderChargeable with paypal order id set as fingerptint" do
        chargeable = PaypalChargeProcessor.new.get_chargeable_for_params(params, nil)
        expect(chargeable.class).to eq(PaypalApprovedOrderChargeable)
        expect(chargeable.fingerprint).to eq(params[:paypal_order_id])
      end
    end

    context "when neither billing agreement id nor paypal order id are passed in arguments" do
      it "returns nil" do
        chargeable = PaypalChargeProcessor.new.get_chargeable_for_params({}, nil)
        expect(chargeable).to eq(nil)
      end
    end
  end

  describe "#get_chargeable_for_data" do
    it "returns object of PaypalChargeable with billing agreement id set as fingerptint" do
      chargeable = subject.get_chargeable_for_data("B-38D505255T217912K", nil, "B-38D505255T217912K",
                                                   nil, nil, nil, nil, nil,
                                                   "paypal-gr-integspecs@gumroad.com", nil, nil, CardType::PAYPAL, nil)
      expect(chargeable.class).to eq(PaypalChargeable)
      expect(chargeable.billing_agreement_id).to eq("B-38D505255T217912K")
    end
  end

  describe "#get_charge" do
    context "when purchase is created from order API" do
      let(:purchase_of_order_api) do
        create(:purchase, paypal_order_id: "426572068V1934255",
                          stripe_transaction_id: "58003532R80972514",
                          charge_processor_id: PaypalChargeProcessor.charge_processor_id)
      end
      let(:paypal_order_api_charge) { subject.get_charge(purchase_of_order_api.stripe_transaction_id) }

      it "fetches order and returns paypal charge" do
        expect(PaypalChargeProcessor).to receive(:fetch_order).with(order_id: purchase_of_order_api.paypal_order_id)
                                                              .and_call_original
        expect(paypal_order_api_charge.class).to eq(PaypalCharge)
      end
    end

    context "when purchase is not created from order API" do
      describe "successful transaction" do
        it "retrieves the charge successfully" do
          paypal_charge = subject.get_charge("0MK73950Y39198240")
          expect(paypal_charge).to_not be(nil)
          expect(paypal_charge.refunded).to be(false)
          expect(paypal_charge.card_fingerprint).to eq("paypal_92SVVJSWYT72E")
          expect(paypal_charge.card_country).to eq(Compliance::Countries::USA.alpha2)
        end
      end

      describe "refunded transaction" do
        it "retrieves the charge successfully" do
          paypal_charge = subject.get_charge("5333763431520331H")
          expect(paypal_charge).to_not be(nil)
          expect(paypal_charge.refunded).to be(true)
          expect(paypal_charge.card_fingerprint).to eq("paypal_92SVVJSWYT72E")
          expect(paypal_charge.card_country).to eq(Compliance::Countries::USA.alpha2)
        end
      end

      describe "invalid / non-existant transaction" do
        it "raises an exception" do
          expect do
            subject.get_charge("invalid_charge_id")
          end.to raise_error(ChargeProcessorInvalidRequestError)
        end
      end
    end
  end

  describe "#create_payment_intent_or_charge!" do
    let(:purchase) { create(:purchase) }
    context "when billing_agreement id is present in chargeable" do
      let(:valid_paypal_chargeable) do
        PaypalChargeable.new("B-38D505255T217912K", "paypal-gr-integspecs@gumroad.com", "US")
      end

      it "creates new paypal order and charges it and returns PaypalChargeIntent" do
        expect(PaypalChargeProcessor).to receive(:create_order).and_call_original
        expect_any_instance_of(PaypalChargeProcessor).to receive(:capture_order)
                                                           .with(order_id: an_instance_of(String),
                                                                 billing_agreement_id: "B-38D505255T217912K")
                                                           .and_call_original

        charge_intent = subject.create_payment_intent_or_charge!(
          create(:merchant_account_paypal,
                 user: purchase.seller), valid_paypal_chargeable, 0, 0, purchase.external_id, "")
        expect(charge_intent.class).to eq(PaypalChargeIntent)
      end

      it "does not raise error and returns PaypalCharge when transaction is complete" do
        paypal_auth_token =
          "Bearer A21AAIW-mWqtYFHC_juLm6Ded4UvrZmFdAprGbqIsnyf9Tjay2qdeZqLzZnjGJfNAcQvdNS4Rx0Hgbyu2ukMDARwWHEEBdh1Q"
        allow_any_instance_of(PaypalPartnerRestCredentials).to receive(:auth_token).and_return(paypal_auth_token)

        charge_intent = subject.create_payment_intent_or_charge!(
          create(:merchant_account_paypal, user: purchase.seller, charge_processor_merchant_id: "B66YJBBNCRW6L"),
          valid_paypal_chargeable, 5000, 300, purchase.external_id, "")
        charge = charge_intent.charge

        expect(charge.class).to eq(PaypalCharge)
        expect(charge.paypal_payment_status.downcase).to eq(PaypalApiPaymentStatus::COMPLETED.downcase)
      end

      it "does not raise error and returns PaypalCharge when transaction is pending review" do
        paypal_auth_token =
          "Bearer A21AAIW-mWqtYFHC_juLm6Ded4UvrZmFdAprGbqIsnyf9Tjay2qdeZqLzZnjGJfNAcQvdNS4Rx0Hgbyu2ukMDARwWHEEBdh1Q"
        allow_any_instance_of(PaypalPartnerRestCredentials).to receive(:auth_token).and_return(paypal_auth_token)

        allow(PaypalChargeProcessor).to receive(:create_order).and_return("80T882348N361143U")
        capture_response = JSON.parse(
          { id: "80T882348N361143U", intent: "CAPTURE", status: "COMPLETED",
            purchase_units: [{ reference_id: "JrkmJ574Xk5Nqz1Bv9cLOA==", amount: { currency_code: "USD", value: "29.00", breakdown: { item_total: { currency_code: "USD", value: "29.00" }, shipping: { currency_code: "USD", value: "0.00" }, handling: { currency_code: "USD", value: "0.00" }, tax_total: { currency_code: "USD", value: "0.00" }, insurance: { currency_code: "USD", value: "0.00" }, shipping_discount: { currency_code: "USD", value: "0.00" }, discount: { currency_code: "USD", value: "0.00" } } }, payee: { email_address: "jingsketch@gmail.com", merchant_id: "F8Z2DAMTCQ7R8" }, payment_instruction: { platform_fees: [{ amount: { currency_code: "USD", value: "0.29" }, payee: { email_address: "paypal-api@gumroad.com", merchant_id: "Y9TEHAMRZ4T7L" } }] }, description: "Jingsketch All Access+", items: [{ name: "Jingsketch All Access+", unit_amount: { currency_code: "USD", value: "29.00" }, tax: { currency_code: "USD", value: "0.00" }, quantity: "1", sku: "rnPNZ" }], shipping: { name: { full_name: "Jordan Hager" }, address: {} }, payments: { captures: [{ id: "79740133TG6557546", status: "PENDING", status_details: { reason: "PENDING_REVIEW" }, amount: { currency_code: "USD", value: "29.00" }, final_capture: true, disbursement_mode: "INSTANT", seller_protection: { status: "NOT_ELIGIBLE" }, links: [{ href: "https://api.paypal.com/v2/payments/captures/79740133TG6557546", rel: "self", method: "GET" }, { href: "https://api.paypal.com/v2/payments/captures/79740133TG6557546/refund", rel: "refund", method: "POST" }, { href: "https://api.paypal.com/v2/checkout/orders/80T882348N361143U", rel: "up", method: "GET" }], create_time: "2021-01-04T03:38:43Z", update_time: "2021-01-04T03:38:43Z" }] } }], payer: { name: { given_name: "Jordan", surname: "Hager" }, email_address: "Hirasuni.XBL@gmail.com", payer_id: "6U8QW4SGE3UDQ", phone: { phone_number: { national_number: "5733379177" } }, address: { country_code: "US" } }, update_time: "2021-01-04T03:38:43Z", links: [{ href: "https://api.paypal.com/v2/checkout/orders/80T882348N361143U", rel: "self", method: "GET" }] }.to_json, object_class: OpenStruct)
        allow(PaypalChargeProcessor).to receive(:capture).and_return(capture_response)

        charge_intent = subject.create_payment_intent_or_charge!(
          create(:merchant_account_paypal, user: purchase.seller, charge_processor_merchant_id: "B66YJBBNCRW6L"),
          valid_paypal_chargeable, 5000, 300, purchase.external_id, "")
        charge = charge_intent.charge

        expect(charge.class).to eq(PaypalCharge)
        expect(charge.paypal_payment_status.downcase).to eq(PaypalApiPaymentStatus::PENDING.downcase)
      end

      it "refunds the transaction on paypal and raises error when it is an echeck payment" do
        merchant_account = create(:merchant_account_paypal, charge_processor_merchant_id: "F8Z2DAMTCQ7R8")

        allow(PaypalChargeProcessor).to receive(:create_order).and_return("80T882348N361143U")
        capture_response = JSON.parse(
          { id: "80T882348N361143U", intent: "CAPTURE", status: "COMPLETED",
            purchase_units: [{ reference_id: "JrkmJ574Xk5Nqz1Bv9cLOA==", amount: { currency_code: "USD", value: "29.00", breakdown: { item_total: { currency_code: "USD", value: "29.00" }, shipping: { currency_code: "USD", value: "0.00" }, handling: { currency_code: "USD", value: "0.00" }, tax_total: { currency_code: "USD", value: "0.00" }, insurance: { currency_code: "USD", value: "0.00" }, shipping_discount: { currency_code: "USD", value: "0.00" }, discount: { currency_code: "USD", value: "0.00" } } }, payee: { email_address: "jingsketch@gmail.com", merchant_id: "F8Z2DAMTCQ7R8" }, payment_instruction: { platform_fees: [{ amount: { currency_code: "USD", value: "0.29" }, payee: { email_address: "paypal-api@gumroad.com", merchant_id: "Y9TEHAMRZ4T7L" } }] }, description: "Jingsketch All Access+", items: [{ name: "Jingsketch All Access+", unit_amount: { currency_code: "USD", value: "29.00" }, tax: { currency_code: "USD", value: "0.00" }, quantity: "1", sku: "rnPNZ" }], shipping: { name: { full_name: "Jordan Hager" }, address: {} }, payments: { captures: [{ id: "79740133TG6557546", status: "PENDING", status_details: { reason: "ECHECK" }, amount: { currency_code: "USD", value: "29.00" }, final_capture: true, disbursement_mode: "INSTANT", seller_protection: { status: "NOT_ELIGIBLE" }, links: [{ href: "https://api.paypal.com/v2/payments/captures/79740133TG6557546", rel: "self", method: "GET" }, { href: "https://api.paypal.com/v2/payments/captures/79740133TG6557546/refund", rel: "refund", method: "POST" }, { href: "https://api.paypal.com/v2/checkout/orders/80T882348N361143U", rel: "up", method: "GET" }], create_time: "2021-01-04T03:38:43Z", update_time: "2021-01-04T03:38:43Z" }] } }], payer: { name: { given_name: "Jordan", surname: "Hager" }, email_address: "Hirasuni.XBL@gmail.com", payer_id: "6U8QW4SGE3UDQ", phone: { phone_number: { national_number: "5733379177" } }, address: { country_code: "US" } }, update_time: "2021-01-04T03:38:43Z", links: [{ href: "https://api.paypal.com/v2/checkout/orders/80T882348N361143U", rel: "self", method: "GET" }] }.to_json, object_class: OpenStruct)
        allow(PaypalChargeProcessor).to receive(:capture).and_return(capture_response)

        expect(subject).to receive(:refund!).with("79740133TG6557546", merchant_account:,
                                                                       paypal_order_purchase_unit_refund: true)
        expect do
          subject.create_payment_intent_or_charge!(
            create(:merchant_account_paypal, user: purchase.seller, charge_processor_merchant_id: "F8Z2DAMTCQ7R8"),
            valid_paypal_chargeable, 5000, 300, purchase.external_id, "")
        end.to raise_error(ChargeProcessorCardError)
      end
    end

    context "when paypal order id is present in chargeable" do
      it "charges already approved order without creating a new order and returns PaypalCharge" do
        purchase = create(:purchase, paypal_order_id: "5AF67588T4374172W", price_cents: 10_00)
        chargeable = PaypalApprovedOrderChargeable.new(purchase.paypal_order_id, "paypal-gr-integspecs@gumroad.com",
                                                       "US")

        stub_const("PAYPAL_PARTNER_ID", "PLATFORM")
        fee = PaypalChargeProcessor.paypal_order_info(purchase).fetch(:fee)
        captured_order = JSON.parse({
          purchase_units: [{
            invoice_id: purchase.external_id,
            payee: { merchant_id: "GSQ5PDPXZCWGW" },
            items: [{ sku: purchase.link.unique_permalink, quantity: "1" }],
            payments: { captures: [{
              id: "70836846T1450305X", status: PaypalApiPaymentStatus::COMPLETED,
              amount: { currency_code: "USD", value: "10.00" },
              seller_receivable_breakdown: { platform_fees: [{ amount: { currency_code: "USD", value: fee.to_s }, payee: { merchant_id: PAYPAL_PARTNER_ID } }] }
            }] }
          }]
        }.to_json, object_class: OpenStruct)
        allow(PaypalChargeProcessor).to receive(:capture).and_return(captured_order)
        allow(PaypalCharge).to receive(:new).and_return(OpenStruct.new(processor_transaction_id: "70836846T1450305X"))

        expect_any_instance_of(PaypalChargeProcessor).not_to receive(:create_order)
        expect_any_instance_of(PaypalChargeProcessor).to receive(:update_invoice_id).and_call_original
        expect_any_instance_of(PaypalChargeProcessor).to receive(:capture_order)
                                                           .with(order_id: purchase.paypal_order_id,
                                                                 expected_purchase_unit_info: hash_including(currency: "usd"))
                                                           .and_call_original

        charge = subject.create_payment_intent_or_charge!(create(:merchant_account_paypal, user: purchase.seller),
                                                          chargeable, 0, 0, purchase.external_id, "")

        expect(charge.class).to eq(PaypalChargeIntent)
      end
    end

    context "when billing agreement id is not present in chargeable" do
      let(:invalid_paypal_chargeable) { PaypalChargeable.new(nil, nil, nil) }

      it "raises error" do
        expect do
          subject.create_payment_intent_or_charge!(create(:merchant_account_paypal, user: purchase.seller),
                                                   invalid_paypal_chargeable, 0, 0, purchase.external_id, "")
        end.to raise_error(ChargeProcessorInvalidRequestError)
      end
    end


    context "when one combined charge is created for multiple purchases" do
      before do
        seller = create(:user)
        merchant_account = create(:merchant_account_paypal, user: seller, charge_processor_merchant_id: "B66YJBBNCRW6L")
        @charge = create(:charge, seller:, merchant_account:)
        @charge.purchases << create(:purchase)
        @charge.purchases << create(:purchase)
        paypal_auth_token =
          "Bearer A21AAIwPw4niCFO4ziUTNt46mLva8lrt4cmMackDZFvFNVqEIpkEMzh6z-tt5cb2Sw6YcPsT1kVfuBdsVkAnZcAx9XFiMiGIw"
        allow_any_instance_of(PaypalPartnerRestCredentials).to receive(:auth_token).and_return(paypal_auth_token)
      end

      context "when billing_agreement id is present in chargeable" do
        let(:valid_paypal_chargeable) do
          PaypalChargeable.new("B-38D505255T217912K", "paypal-gr-integspecs@gumroad.com", "US")
        end

        it "creates new paypal order and charges it and returns PaypalChargeIntent" do
          expect(PaypalChargeProcessor).to receive(:paypal_order_info_from_charge).and_call_original
          expect(PaypalChargeProcessor).to receive(:create_order).and_call_original
          expect_any_instance_of(PaypalChargeProcessor).to receive(:capture_order)
                                                             .with(order_id: an_instance_of(String),
                                                                   billing_agreement_id: "B-38D505255T217912K")
                                                             .and_call_original

          charge_intent = subject.create_payment_intent_or_charge!(@charge.merchant_account, valid_paypal_chargeable,
                                                                   10_00, 1_00, "CH-#{@charge.external_id}", "")
          paypal_charge = charge_intent.charge
          expect(charge_intent.class).to eq(PaypalChargeIntent)
          expect(paypal_charge.class).to eq(PaypalCharge)
          expect(paypal_charge.paypal_payment_status.downcase).to eq(PaypalApiPaymentStatus::COMPLETED.downcase)
        end
      end

      context "when billing agreement id is not present in chargeable" do
        let(:invalid_paypal_chargeable) { PaypalChargeable.new(nil, nil, nil) }

        it "raises error" do
          expect do
            subject.create_payment_intent_or_charge!(@charge.merchant_account, invalid_paypal_chargeable,
                                                     10_00, 1_00, "CH-#{@charge.external_id}", "")
          end.to raise_error(ChargeProcessorInvalidRequestError)
        end
      end
    end
  end

  describe "#capture_order" do
    def paypal_capture_response(total: "13.50", currency: "USD", status: PaypalApiPaymentStatus::COMPLETED, merchant_id: "MN7CSWD6RCNJ8", items: [], platform_fee: nil)
      stub_const("PAYPAL_PARTNER_ID", "PLATFORM")
      fee = OpenStruct.new(amount: OpenStruct.new(currency_code: currency, value: platform_fee), payee: OpenStruct.new(merchant_id: PAYPAL_PARTNER_ID))
      capture = OpenStruct.new(
        seller_receivable_breakdown: OpenStruct.new(platform_fees: platform_fee.nil? ? [] : [fee]),
        id: "79740133TG6557546",
        status:,
        amount: OpenStruct.new(currency_code: currency, value: total),
        status_details: OpenStruct.new(reason: nil)
      )
      OpenStruct.new(
        purchase_units: [OpenStruct.new(
          payments: OpenStruct.new(captures: [capture]),
          payee: OpenStruct.new(merchant_id:),
          items: items.map { |sku| OpenStruct.new(sku:, quantity: "1") }
        )]
      )
    end

    let(:expected_purchase_unit_info) { { currency: "usd", total: BigDecimal("13.50") } }

    it "returns a charge intent when the captured amount matches Gumroad's expected order total" do
      allow(PaypalChargeProcessor).to receive(:capture).and_return(paypal_capture_response(total: "13.50"))
      allow(PaypalCharge).to receive(:new).and_return(OpenStruct.new(processor_transaction_id: "79740133TG6557546"))

      charge_intent = subject.capture_order(order_id: "80T882348N361143U", expected_purchase_unit_info:)

      expect(charge_intent).to be_a(PaypalChargeIntent)
      expect(charge_intent.charge.processor_transaction_id).to eq("79740133TG6557546")
    end

    it "rejects a completed PayPal capture below Gumroad's expected order total" do
      allow(PaypalChargeProcessor).to receive(:capture).and_return(paypal_capture_response(total: "6.75"))

      expect do
        subject.capture_order(order_id: "80T882348N361143U", expected_purchase_unit_info:)
      end.to raise_error(ChargeProcessorError, /captured amount does not match/)
    end

    it "refunds a mismatched capture instead of leaving the underpayment settled" do
      merchant_account = create(:merchant_account_paypal, charge_processor_merchant_id: "MN7CSWD6RCNJ8")
      allow(PaypalChargeProcessor).to receive(:capture).and_return(paypal_capture_response(total: "6.75"))
      expect(subject).to receive(:refund!).with(
        "79740133TG6557546",
        merchant_account:,
        paypal_order_purchase_unit_refund: true
      )

      expect do
        subject.capture_order(order_id: "80T882348N361143U", expected_purchase_unit_info:)
      end.to raise_error(ChargeProcessorError, /captured amount does not match/)
    end

    it "rejects a capture whose payee is not the seller being charged" do
      create(:merchant_account_paypal, charge_processor_merchant_id: "SELLER1MERCHANT")
      allow(PaypalChargeProcessor).to receive(:capture).and_return(paypal_capture_response(merchant_id: "SOMEONEELSES"))

      expect do
        subject.capture_order(
          order_id: "80T882348N361143U",
          expected_purchase_unit_info: expected_purchase_unit_info.merge(merchant_id: "SELLER1MERCHANT")
        )
      end.to raise_error(ChargeProcessorError, /payee does not match/)
    end

    it "rejects a capture whose platform fee is not the one the purchase expects" do
      # The order was created for a direct sale, but the purchase records an affiliate commission:
      # the fee Gumroad collected cannot cover what the purchase pays out.
      allow(PaypalChargeProcessor).to receive(:capture).and_return(paypal_capture_response(platform_fee: "1.00"))

      expect do
        subject.capture_order(
          order_id: "80T882348N361143U",
          expected_purchase_unit_info: expected_purchase_unit_info.merge(fee: "2.50")
        )
      end.to raise_error(ChargeProcessorError, /platform fee does not match/)
    end

    context "when PayPal's own fee leaves less than the platform fee" do
      let(:low_price_unit_info) { { currency: "usd", total: BigDecimal("1.00"), fee: BigDecimal("0.60") } }

      def low_price_capture(received: "0.46", paypal_fee: "0.54", net: "0.00", currency: "USD", payee: "PLATFORM")
        paypal_capture_response(total: "1.00", platform_fee: received).tap do |response|
          breakdown = response.purchase_units[0].payments.captures[0].seller_receivable_breakdown
          breakdown.platform_fees[0].payee.merchant_id = payee
          breakdown.platform_fees[0].amount.currency_code = currency
          breakdown.paypal_fee = OpenStruct.new(currency_code: currency, value: paypal_fee)
          breakdown.net_amount = OpenStruct.new(currency_code: currency, value: net)
        end
      end

      it "accepts the capture when PayPal pays us everything that remains" do
        allow(PaypalChargeProcessor).to receive(:capture).and_return(low_price_capture)
        allow(PaypalCharge).to receive(:new).and_return(OpenStruct.new(processor_transaction_id: "79740133TG6557546"))
        expect(subject).not_to receive(:refund!)

        expect(subject.capture_order(order_id: "ORDER", expected_purchase_unit_info: low_price_unit_info)).to be_a(PaypalChargeIntent)
      end

      {
        "the seller keeps money that belongs to the platform fee" => { received: "0.40", net: "0.06" },
        "the amounts do not add up to the sale" => { received: "0.40" },
        "the platform fee is higher than expected" => { received: "0.65", paypal_fee: "0.35" },
        "the platform fee goes to another account" => { payee: "SOMEONEELSE" },
        "the settlement is in another currency" => { currency: "EUR" },
      }.each do |reason, overrides|
        it "refunds and rejects the capture when #{reason}" do
          allow(PaypalChargeProcessor).to receive(:capture).and_return(low_price_capture(**overrides))
          expect(subject).to receive(:refund!)

          expect { subject.capture_order(order_id: "ORDER", expected_purchase_unit_info: low_price_unit_info) }
            .to raise_error(ChargeProcessorError, /platform fee does not match/)
        end
      end
    end

    it "rejects a completed capture without the expected settlement fee" do
      allow(PaypalChargeProcessor).to receive(:capture).and_return(paypal_capture_response)
      expect(subject).to receive(:refund!)

      expect { subject.capture_order(order_id: "ORDER", expected_purchase_unit_info: expected_purchase_unit_info.merge(fee: BigDecimal("2.50"))) }
        .to raise_error(ChargeProcessorError, /platform fee/)
    end

    it "checks the quantity of every combined checkout item" do
      allow(PaypalChargeProcessor).to receive(:capture).and_return(paypal_capture_response(items: ["theproduct"]))
      expect(subject).to receive(:refund!)

      expect { subject.capture_order(order_id: "ORDER", expected_purchase_unit_info: expected_purchase_unit_info.merge(items: [{ sku: "theproduct", quantity: 2 }])) }
        .to raise_error(ChargeProcessorError, /items do not match/)
    end

    it "accepts a capture whose platform fee matches the purchase" do
      allow(PaypalChargeProcessor).to receive(:capture).and_return(paypal_capture_response(platform_fee: "2.50"))
      allow(PaypalCharge).to receive(:new).and_return(OpenStruct.new(processor_transaction_id: "79740133TG6557546"))

      charge_intent = subject.capture_order(
        order_id: "80T882348N361143U",
        expected_purchase_unit_info: expected_purchase_unit_info.merge(fee: "2.50")
      )

      expect(charge_intent).to be_a(PaypalChargeIntent)
    end

    it "rejects a capture whose item is not the product being purchased" do
      allow(PaypalChargeProcessor).to receive(:capture).and_return(paypal_capture_response(items: ["otherproduct"]))

      expect do
        subject.capture_order(
          order_id: "80T882348N361143U",
          expected_purchase_unit_info: expected_purchase_unit_info.merge(product_permalink: "theproduct", quantity: 1)
        )
      end.to raise_error(ChargeProcessorError, /items do not match/)
    end

    it "accepts the order when the payee and the item are the ones being charged" do
      allow(PaypalChargeProcessor).to receive(:capture).and_return(paypal_capture_response(merchant_id: "SELLER1MERCHANT", items: ["theproduct"]))
      allow(PaypalCharge).to receive(:new).and_return(OpenStruct.new(processor_transaction_id: "79740133TG6557546"))

      charge_intent = subject.capture_order(
        order_id: "80T882348N361143U",
        expected_purchase_unit_info: expected_purchase_unit_info.merge(merchant_id: "SELLER1MERCHANT", product_permalink: "theproduct", quantity: 1)
      )

      expect(charge_intent).to be_a(PaypalChargeIntent)
    end

    it "still raises the amount-mismatch error even if reversing the capture fails" do
      create(:merchant_account_paypal, charge_processor_merchant_id: "MN7CSWD6RCNJ8")
      allow(PaypalChargeProcessor).to receive(:capture).and_return(paypal_capture_response(total: "6.75"))
      allow(subject).to receive(:refund!).and_raise(ChargeProcessorInvalidRequestError, "boom")
      expect(ErrorNotifier).to receive(:notify).with(instance_of(ChargeProcessorInvalidRequestError), hash_including(reason: "mismatched_capture_refund_failed"))

      expect do
        subject.capture_order(order_id: "80T882348N361143U", expected_purchase_unit_info:)
      end.to raise_error(ChargeProcessorError, /captured amount does not match/)
    end
  end

  describe "#refund!" do
    let(:merchant_account) { create(:merchant_account_paypal) }
    context "when refund is for order api" do
      context "when it is a partial refund" do
        let(:partial_refund_response) do
          subject.refund!("3R951669WT495394B",
                          amount_cents: 200,
                          merchant_account:,
                          paypal_order_purchase_unit_refund: true)
        end

        it "refunds the specified amount" do
          expect_any_instance_of(PaypalRestApi).to receive(:refund).with(capture_id: "3R951669WT495394B",
                                                                         merchant_account:, amount: 2.0)
                                                                   .and_call_original
          expect(partial_refund_response.class).to eq(PaypalOrderRefund)
          expect(partial_refund_response.charge_id).to eq("3R951669WT495394B")
        end

        context "when invalid capture id is passed" do
          it "raises ChargeProcessorInvalidRequestError error" do
            expect do
              subject.refund!("invalid_capture_id",
                              amount_cents: 200,
                              merchant_account:,
                              paypal_order_purchase_unit_refund: true)
            end.to raise_error(ChargeProcessorInvalidRequestError)
          end
        end

        context "when purchase unit is already refunded" do
          it "raises ChargeProcessorInvalidRequestError error" do
            error_pattern = /The capture has already been fully refunded/
            expect do
              subject.refund!("1F993023VT0037447",
                              amount_cents: 200,
                              merchant_account:,
                              paypal_order_purchase_unit_refund: true)
            end.to raise_error(ChargeProcessorAlreadyRefundedError).with_message(error_pattern)
          end
        end

        context "when refund amount is greater than the remaining amount" do
          it "raises ChargeProcessorInvalidRequestError error" do
            error_pattern =
              /The refund amount must be less than or equal to the capture amount that has not yet been refunded/
            expect do
              subject.refund!("3R951669WT495394B",
                              amount_cents: 10_000,
                              merchant_account:,
                              paypal_order_purchase_unit_refund: true)
            end.to raise_error(ChargeProcessorInvalidRequestError).with_message(error_pattern)
          end
        end
      end

      context "when PayPal omits error details" do
        it "raises the mapped invalid-request error instead of crashing while building the message" do
          api_response = JSON.parse({ result: { name: "UNPROCESSABLE_ENTITY" } }.to_json, object_class: OpenStruct)
          paypal_rest_api = instance_double(PaypalRestApi)
          allow(PaypalRestApi).to receive(:new).and_return(paypal_rest_api)
          allow(paypal_rest_api).to receive(:refund).with(capture_id: "capture-without-details",
                                                          merchant_account:, amount: 2.0).and_return(api_response)
          allow(paypal_rest_api).to receive(:successful_response?).with(api_response).and_return(false)

          expect do
            subject.refund!("capture-without-details",
                            amount_cents: 200,
                            merchant_account:,
                            paypal_order_purchase_unit_refund: true)
          end.to raise_error(ChargeProcessorInvalidRequestError, /Failed refund capture id - capture-without-details/)
        end
      end

      context "when it is a full refund" do
        it "refunds entire amount" do
          expect_any_instance_of(PaypalRestApi).to receive(:refund).with(capture_id: "2CL11631PW424125C",
                                                                         merchant_account:, amount: 0.0)
                                                                   .and_call_original

          full_refund_response = subject.refund!("2CL11631PW424125C", paypal_order_purchase_unit_refund: true,
                                                                      merchant_account:)

          expect(full_refund_response.class).to eq(PaypalOrderRefund)
          expect(full_refund_response.charge_id).to eq("2CL11631PW424125C")
        end

        it "refunds entire amount if currency is not usd" do
          merchant_account = create(:merchant_account_paypal, currency: "gbp",
                                                              charge_processor_merchant_id: "MV9KWAJWMZ722")
          expect_any_instance_of(PaypalRestApi).to receive(:refund).with(capture_id: "9XP40559459729230",
                                                                         merchant_account:, amount: 0.0)
                                                                   .and_call_original

          full_refund_response = subject.refund!("9XP40559459729230", paypal_order_purchase_unit_refund: true,
                                                                      merchant_account:)

          expect(full_refund_response.class).to eq(PaypalOrderRefund)
          expect(full_refund_response.charge_id).to eq("9XP40559459729230")
        end

        context "when invalid capture id is passed" do
          it "raises ChargeProcessorInvalidRequestError error" do
            expect do
              subject.refund!("invalid_capture_id", paypal_order_purchase_unit_refund: true, merchant_account:)
            end.to raise_error(ChargeProcessorInvalidRequestError)
          end
        end

        context "when purchase unit is already refunded" do
          it "raises ChargeProcessorAlreadyRefundedError error" do
            expect do
              subject.refund!("2CL11631PW424125C", paypal_order_purchase_unit_refund: true, merchant_account:)
            end.to raise_error(ChargeProcessorAlreadyRefundedError).
              with_message(/The capture has already been fully refunded/)
          end
        end
      end

      it "raises ChargeProcessorUnavailableError when refund API is not working" do
        allow_any_instance_of(PaypalRestApi).to receive(:refund).and_raise(ChargeProcessorUnavailableError)
        expect do
          subject.refund!("2CL11631PW424125C", paypal_order_purchase_unit_refund: true, merchant_account:)
        end.to raise_error(ChargeProcessorUnavailableError)
      end

      context "when a purchase context is provided (multi-currency combined-charge refund path)" do
        let(:gbp_merchant_account) { create(:merchant_account_paypal, currency: "gbp", charge_processor_merchant_id: "MV9KWAJWMZ722") }
        let(:capture_id) { "5NN998541F917793D" }
        let(:paypal_order_id) { "0YJ20781U8414554V" }
        let(:purchase) do
          double("Purchase",
                 paypal_order_id:,
                 price_cents: 1346,
                 total_transaction_cents: 1427,
                 is_part_of_combined_charge?: true,
                 link: double("Link", unique_permalink: "zmuYY"))
        end

        let(:fake_order) do
          OpenStruct.new(
            purchase_units: [
              OpenStruct.new(
                items: [
                  OpenStruct.new(name: "Plating Generator", unit_amount: OpenStruct.new(value: "22.29", currency_code: "GBP"), quantity: 1, sku: "BalZT"),
                  OpenStruct.new(name: "3D Shape Generator", unit_amount: OpenStruct.new(value: "10.00", currency_code: "GBP"), quantity: 1, sku: "zmuYY"),
                ],
                amount: OpenStruct.new(
                  currency_code: "GBP",
                  value: "34.23",
                  breakdown: OpenStruct.new(tax_total: OpenStruct.new(value: "1.94", currency_code: "GBP"))
                ),
                payments: OpenStruct.new(
                  captures: [OpenStruct.new(id: capture_id, amount: OpenStruct.new(value: "34.23", currency_code: "GBP"))],
                  refunds: [OpenStruct.new(id: "PRIOR_USD_REFUND", amount: OpenStruct.new(value: "23.64", currency_code: "GBP"))]
                )
              )
            ]
          )
        end

        before do
          allow_any_instance_of(PaypalRestApi).to receive(:fetch_order)
            .with(order_id: paypal_order_id)
            .and_return(OpenStruct.new(status_code: 200, result: fake_order))
        end

        it "uses the PayPal-recorded item amount instead of USD→GBP conversion" do
          expect_any_instance_of(PaypalRestApi).to receive(:refund)
            .with(capture_id:, merchant_account: gbp_merchant_account, amount: 10.59)
            .and_return(OpenStruct.new(status_code: 201,
                                       result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

          subject.refund!(capture_id,
                          amount_cents: 1427,
                          merchant_account: gbp_merchant_account,
                          paypal_order_purchase_unit_refund: true,
                          purchase:)
        end

        it "caps the refund amount at the capture's remaining balance" do
          allow(fake_order.purchase_units.first.items[1]).to receive(:unit_amount)
            .and_return(OpenStruct.new(value: "11.00", currency_code: "GBP"))

          expect_any_instance_of(PaypalRestApi).to receive(:refund)
            .with(capture_id:, merchant_account: gbp_merchant_account, amount: 10.59)
            .and_return(OpenStruct.new(status_code: 201,
                                       result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

          subject.refund!(capture_id,
                          amount_cents: 1427,
                          merchant_account: gbp_merchant_account,
                          paypal_order_purchase_unit_refund: true,
                          purchase:)
        end

        [[401, "AUTHENTICATION_FAILURE"], [401, "LOOKUP_FAILED"], [503, "LOOKUP_FAILED"]].each do |status, name|
          it "waits for the order after HTTP #{status} #{name} before it saves or sends a shared refund" do
            account = gbp_merchant_account
            allow_any_instance_of(PaypalRestApi).to receive(:fetch_order).and_call_original
            credentials = PaypalPartnerRestCredentials
            allow_any_instance_of(credentials).to receive(:auth_token).and_call_original
            credentials::REDIS_KEY_STORAGE_NS.set(credentials::TOKEN_KEY, "Bearer initial")
            allow(credentials).to receive(:post).and_return("token_type" => "Bearer", "access_token" => "fresh", "expires_in" => 300)
            http = instance_double(PayPal::PayPalHttpClient)
            allow(PayPal::PayPalHttpClient).to receive(:new).and_return(http)
            responses = [
              OpenStruct.new(status_code: status, result: OpenStruct.new(name:)),
              OpenStruct.new(status_code: 200, result: fake_order)
            ]
            headers = []
            allow(http).to receive(:execute) do |request|
              headers << request.headers.fetch("Authorization")
              responses.shift
            end
            sent = []
            allow_any_instance_of(PaypalRestApi).to receive(:refund) do |_, **args|
              sent << args
              OpenStruct.new(status_code: 201, result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED"))
            end
            refund = lambda do
              subject.refund!(capture_id, amount_cents: 1427, merchant_account: account,
                                          paypal_order_purchase_unit_refund: true, purchase:, paypal_request_id: "fraud-lookup")
            end

            expect { refund.call }.to raise_error(ChargeProcessorUnavailableError)
            expect(sent).to be_empty
            expect($redis.get("paypal:refund:#{capture_id}:fraud-lookup")).to be_nil

            expect(refund.call.id).to eq("REFUND_ID")
            expect(sent.sole).to include(amount: 10.59, request_id: "fraud-lookup")
            expect(headers).to eq(["Bearer initial", name == "AUTHENTICATION_FAILURE" ? "Bearer fresh" : "Bearer initial"])
          end
        end

        it "still sends a full refund for a one-purchase cart after a permalink change" do
          fake_order.purchase_units.first.items.pop
          allow(purchase).to receive(:charge).and_return(double(purchases: [purchase]))
          expect_any_instance_of(PaypalRestApi).to receive(:refund)
            .with(capture_id:, merchant_account: gbp_merchant_account, amount: 0, request_id: "fraud-sole")
            .and_return(OpenStruct.new(status_code: 201, result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

          subject.refund!(capture_id, amount_cents: nil, merchant_account: gbp_merchant_account,
                                      paypal_order_purchase_unit_refund: true, purchase:, paypal_request_id: "fraud-sole")
        end

        context "with a known USD capture and no unique SKU" do
          let(:account) { create(:merchant_account_paypal, currency: "usd") }

          before do
            allow(purchase).to receive_messages(charge: double(processor_transaction_id: capture_id), quantity: 1,
                                                shipping_cents: 0, was_tax_excluded_from_price: false,
                                                was_priced_tax_inclusive?: false)
            unit = fake_order.purchase_units.first
            unit.items.first.sku = purchase.link.unique_permalink
            unit.items.last.unit_amount.value = "13.46"
            unit.items.each { |item| item.unit_amount.currency_code = "USD" }
            unit.amount.currency_code = "USD"
            unit.amount.value = "37.69"
            unit.payments.captures.first.amount = unit.amount
            unit.payments.captures.first.status = "COMPLETED"
            unit.payments.refunds.clear
          end

          def refund_usd(amount_cents = 1427)
            subject.refund!(capture_id, amount_cents:, merchant_account: account,
                                        paypal_order_purchase_unit_refund: true, purchase:, paypal_request_id: "fraud-usd")
          end

          context "when PayPal no longer has the order" do
            let(:http) { instance_double(PayPal::PayPalHttpClient) }
            let(:capture) { fake_order.purchase_units.first.payments.captures.first }
            let(:response) { OpenStruct.new(status_code: 200, result: capture) }

            before do
              capture.supplementary_data = OpenStruct.new(related_ids: OpenStruct.new(order_id: paypal_order_id))
              missing = OpenStruct.new(status_code: 404, result: OpenStruct.new(name: "RESOURCE_NOT_FOUND"))
              allow_any_instance_of(PaypalRestApi).to receive(:fetch_order).and_return(missing)
              allow(PayPal::PayPalHttpClient).to receive(:new).and_return(http)
              allow_any_instance_of(PaypalPartnerRestCredentials).to receive(:auth_token).and_return("Bearer test-token")
              expect(http).to receive(:execute) do |request|
                expect(request.verb).to eq("GET")
                expect(request.path).to eq("/v2/payments/captures/#{capture_id}")
                expect(request.headers.fetch("Paypal-Auth-Assertion")).to be_present
                response
              end
            end

            it "uses exact USD cents when PayPal confirms an untouched capture" do
              expect_any_instance_of(PaypalRestApi).to receive(:refund)
                .with(capture_id:, merchant_account: account, amount: 14.27, request_id: "fraud-usd")
                .and_return(OpenStruct.new(status_code: 201, result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

              refund_usd
            end

            it "does not refund a capture for a different order" do
              capture.supplementary_data.related_ids.order_id = "OTHER"
              expect_any_instance_of(PaypalRestApi).not_to receive(:refund)

              expect { refund_usd }.to raise_error(PaypalChargeProcessor::RefundOrderMismatch)
            end

            it "does not refund a shared capture twice after a direct PayPal refund" do
              capture.status = "PARTIALLY_REFUNDED"
              expect_any_instance_of(PaypalRestApi).not_to receive(:refund)

              expect { refund_usd }.to raise_error(PaypalChargeProcessor::RefundOrderMismatch)
            end

            it "retries if PayPal cannot confirm the capture" do
              response.status_code = 503
              expect_any_instance_of(PaypalRestApi).not_to receive(:refund)

              expect { refund_usd }.to raise_error(ChargeProcessorUnavailableError)
            end

            it "does not use USD when the capture shows a different currency" do
              capture.amount.currency_code = "GBP"
              expect_any_instance_of(PaypalRestApi).not_to receive(:refund)

              expect { refund_usd }.to raise_error(PaypalChargeProcessor::RefundOrderMismatch)
            end
          end

          it "uses the confirmed price when two paid items match and no prior refund exists" do
            expect_any_instance_of(PaypalRestApi).to receive(:refund)
              .with(capture_id:, merchant_account: account, amount: 14.27, request_id: "fraud-usd")
              .and_return(OpenStruct.new(status_code: 201, result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

            refund_usd
          end

          it "does not use a different product at the same price" do
            fake_order.purchase_units.first.items.each { |item| item.sku = "another-product" }
            expect_any_instance_of(PaypalRestApi).not_to receive(:refund)

            expect { refund_usd }.to raise_error(PaypalChargeProcessor::RefundOrderMismatch)
          end

          it "does not choose between identical paid lines" do
            fake_order.purchase_units.first.items.first.unit_amount.value = "13.46"
            expect_any_instance_of(PaypalRestApi).not_to receive(:refund)

            expect { refund_usd }.to raise_error(PaypalChargeProcessor::RefundOrderMismatch)
          end

          it "does not override a different capture on an available order" do
            fake_order.purchase_units.first.payments.captures.first.id = "OTHER"
            expect_any_instance_of(PaypalRestApi).not_to receive(:fetch_capture)
            expect_any_instance_of(PaypalRestApi).not_to receive(:refund)

            expect { refund_usd }.to raise_error(PaypalChargeProcessor::RefundOrderMismatch)
          end

          it "ignores previous attempts that did not move money" do
            fake_order.purchase_units.first.payments.refunds = %w[FAILED CANCELLED].map { |status| OpenStruct.new(status:) }
            expect_any_instance_of(PaypalRestApi).to receive(:refund)
              .with(capture_id:, merchant_account: account, amount: 14.27, request_id: "fraud-usd")
              .and_return(OpenStruct.new(status_code: 201, result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

            refund_usd
          end

          it "does not guess which of two items received the previous refund" do
            fake_order.purchase_units.first.payments.refunds << OpenStruct.new(amount: OpenStruct.new(value: "14.27", currency_code: "USD"))
            expect_any_instance_of(PaypalRestApi).not_to receive(:refund)

            expect { refund_usd }.to raise_error(PaypalChargeProcessor::RefundOrderMismatch)
          end

          it "does not take the rounding difference from another purchase" do
            allow(purchase).to receive_messages(price_cents: 1001, quantity: 3, total_transaction_cents: 1001)
            item = fake_order.purchase_units.first.items.last
            item.quantity = 3
            item.unit_amount.value = "3.33"
            expect_any_instance_of(PaypalRestApi).not_to receive(:refund)

            expect { refund_usd(1001) }.to raise_error(PaypalChargeProcessor::RefundOrderMismatch)
          end

          it "refunds all copies of a sale whose listed price included tax" do
            allow(purchase).to receive_messages(price_cents: 1001, quantity: 3, total_transaction_cents: 1201, was_priced_tax_inclusive?: true)
            fake_order.purchase_units.first.items.last.unit_amount.value = "10.01"
            expect_any_instance_of(PaypalRestApi).to receive(:refund)
              .with(capture_id:, merchant_account: account, amount: 12.01, request_id: "fraud-usd")
              .and_return(OpenStruct.new(status_code: 201, result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

            refund_usd(1201)
          end

          it "does not use local cents when neither paid line matches the purchase price" do
            fake_order.purchase_units.first.items.last.unit_amount.value = "12.00"
            expect_any_instance_of(PaypalRestApi).not_to receive(:refund)

            expect { refund_usd }.to raise_error(PaypalChargeProcessor::RefundOrderMismatch)
          end
        end

        it "does not send an estimated refund when two paid lines match a fraud refund" do
          fake_order.purchase_units.first.items.first.sku = purchase.link.unique_permalink
          expect_any_instance_of(PaypalRestApi).not_to receive(:refund)
          expect do
            subject.refund!(capture_id, amount_cents: 1427, merchant_account: gbp_merchant_account,
                                        paypal_order_purchase_unit_refund: true, purchase:, paypal_request_id: "fraud-ambiguous")
          end.to raise_error(PaypalChargeProcessor::RefundOrderMismatch)
          expect($redis.get("paypal:refund:#{capture_id}:fraud-ambiguous")).to be_nil
        end

        it "replays a timed-out fraud refund after it consumes the last of the capture" do
          requests = []
          allow_any_instance_of(PaypalRestApi).to receive(:refund) do |_, **args|
            requests << args
            raise Net::ReadTimeout if requests.one?

            OpenStruct.new(status_code: 200, result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED"))
          end

          refund = lambda do
            subject.refund!(capture_id, amount_cents: 1427, merchant_account: gbp_merchant_account,
                                        paypal_order_purchase_unit_refund: true, purchase:, paypal_request_id: "fraud-job")
          end
          expect { refund.call }.to raise_error(ChargeProcessorUnavailableError)
          key = "paypal:refund:#{capture_id}:fraud-job"
          $redis.expire(key, 60)
          fake_order.purchase_units.first.payments.refunds <<
            OpenStruct.new(id: "REFUND_ID", amount: OpenStruct.new(value: "10.59", currency_code: "GBP"))

          expect(refund.call.id).to eq("REFUND_ID")
          expect(requests.size).to eq(2)
          expect(requests.first).to include(amount: 10.59, request_id: "fraud-job")
          expect(requests.last).to eq(requests.first)
          expect($redis.ttl(key)).to be > 45.days.to_i
        end

        it "raises ChargeProcessorAlreadyRefundedError when the capture is fully exhausted" do
          fake_order.purchase_units.first.payments.refunds <<
            OpenStruct.new(id: "EXHAUSTING", amount: OpenStruct.new(value: "10.59", currency_code: "GBP"))

          expect do
            subject.refund!(capture_id,
                            amount_cents: 1427,
                            merchant_account: gbp_merchant_account,
                            paypal_order_purchase_unit_refund: true,
                            purchase:)
          end.to raise_error(ChargeProcessorAlreadyRefundedError, /no remaining balance/)
        end

        it "scales by the refund ratio (over gross purchase total) for partial refunds" do
          half_gross_amount_cents = 713

          expect_any_instance_of(PaypalRestApi).to receive(:refund)
            .with(capture_id:, merchant_account: gbp_merchant_account, amount: 5.29)
            .and_return(OpenStruct.new(status_code: 201,
                                       result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

          subject.refund!(capture_id,
                          amount_cents: half_gross_amount_cents,
                          merchant_account: gbp_merchant_account,
                          paypal_order_purchase_unit_refund: true,
                          purchase:)
        end

        it "treats nil amount_cents as a full refund of the item (does not raise TypeError)" do
          fake_order.purchase_units.first.payments.refunds.clear

          expect_any_instance_of(PaypalRestApi).to receive(:refund)
            .with(capture_id:, merchant_account: gbp_merchant_account, amount: 10.60)
            .and_return(OpenStruct.new(status_code: 201,
                                       result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

          expect do
            subject.refund!(capture_id,
                            amount_cents: nil,
                            merchant_account: gbp_merchant_account,
                            paypal_order_purchase_unit_refund: true,
                            purchase:)
          end.not_to raise_error
        end

        it "multiplies unit_amount by quantity when scoring item values" do
          quantity_two_order = OpenStruct.new(
            purchase_units: [OpenStruct.new(
              items: [OpenStruct.new(unit_amount: OpenStruct.new(value: "10.00", currency_code: "GBP"), quantity: 2, sku: "zmuYY")],
              amount: OpenStruct.new(currency_code: "GBP", value: "20.00", breakdown: nil),
              payments: OpenStruct.new(
                captures: [OpenStruct.new(id: capture_id, amount: OpenStruct.new(value: "20.00", currency_code: "GBP"))],
                refunds: []
              )
            )]
          )
          allow_any_instance_of(PaypalRestApi).to receive(:fetch_order)
            .with(order_id: paypal_order_id)
            .and_return(OpenStruct.new(result: quantity_two_order))

          expect_any_instance_of(PaypalRestApi).to receive(:refund)
            .with(capture_id:, merchant_account: gbp_merchant_account, amount: 20.00)
            .and_return(OpenStruct.new(status_code: 201,
                                       result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

          subject.refund!(capture_id,
                          amount_cents: nil,
                          merchant_account: gbp_merchant_account,
                          paypal_order_purchase_unit_refund: true,
                          purchase:)
        end

        context "when the order lists the same sku twice with a zero-value line (free sibling purchase of the same product)" do
          let(:duplicate_sku_order) do
            OpenStruct.new(
              purchase_units: [OpenStruct.new(
                items: [
                  OpenStruct.new(unit_amount: OpenStruct.new(value: "0.00", currency_code: "GBP"), quantity: 1, sku: "zmuYY"),
                  OpenStruct.new(unit_amount: OpenStruct.new(value: "10.00", currency_code: "GBP"), quantity: 1, sku: "zmuYY"),
                ],
                amount: OpenStruct.new(currency_code: "GBP", value: "10.00", breakdown: nil),
                payments: OpenStruct.new(
                  captures: [OpenStruct.new(id: capture_id, amount: OpenStruct.new(value: "10.00", currency_code: "GBP"))],
                  refunds: []
                )
              )]
            )
          end

          before do
            allow_any_instance_of(PaypalRestApi).to receive(:fetch_order)
              .with(order_id: paypal_order_id)
              .and_return(OpenStruct.new(result: duplicate_sku_order))
          end

          it "ignores the zero-value line and refunds the paid item's amount" do
            expect_any_instance_of(PaypalRestApi).to receive(:refund)
              .with(capture_id:, merchant_account: gbp_merchant_account, amount: 10.00)
              .and_return(OpenStruct.new(status_code: 201,
                                         result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

            expect do
              subject.refund!(capture_id,
                              amount_cents: 1427,
                              merchant_account: gbp_merchant_account,
                              paypal_order_purchase_unit_refund: true,
                              purchase:)
            end.not_to raise_error
          end

          it "falls back to format_money_floored when the sku matches multiple paid lines" do
            duplicate_sku_order.purchase_units.first.items[0] =
              OpenStruct.new(unit_amount: OpenStruct.new(value: "5.00", currency_code: "GBP"), quantity: 1, sku: "zmuYY")
            allow(PaypalChargeProcessor).to receive(:get_rate).with("gbp").and_return("0.7426")

            expect_any_instance_of(PaypalRestApi).to receive(:refund)
              .with(capture_id:, merchant_account: gbp_merchant_account, amount: 10.59)
              .and_return(OpenStruct.new(status_code: 201,
                                         result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

            subject.refund!(capture_id,
                            amount_cents: 1427,
                            merchant_account: gbp_merchant_account,
                            paypal_order_purchase_unit_refund: true,
                            purchase:)
          end
        end

        it "does not count FAILED or CANCELLED refunds against the capture's remaining balance" do
          fake_order.purchase_units.first.payments.refunds.clear
          # 30.00 is large enough that counting it would shrink the remaining balance below
          # the item's 10.60 value and change the refund amount — proving it was excluded.
          fake_order.purchase_units.first.payments.refunds <<
            OpenStruct.new(id: "FAILED_REFUND", status: "FAILED", amount: OpenStruct.new(value: "30.00", currency_code: "GBP")) <<
            OpenStruct.new(id: "CANCELLED_REFUND", status: "CANCELLED", amount: OpenStruct.new(value: "4.23", currency_code: "GBP"))

          expect_any_instance_of(PaypalRestApi).to receive(:refund)
            .with(capture_id:, merchant_account: gbp_merchant_account, amount: 10.60)
            .and_return(OpenStruct.new(status_code: 201,
                                       result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

          expect do
            subject.refund!(capture_id,
                            amount_cents: 1427,
                            merchant_account: gbp_merchant_account,
                            paypal_order_purchase_unit_refund: true,
                            purchase:)
          end.not_to raise_error
        end

        it "falls back to format_money_floored when fetch_order returns no result (HTTP error)" do
          allow_any_instance_of(PaypalRestApi).to receive(:fetch_order)
            .with(order_id: paypal_order_id)
            .and_return(OpenStruct.new(status_code: 500, result: nil))
          allow(PaypalChargeProcessor).to receive(:get_rate).with("gbp").and_return("0.7426")

          expect_any_instance_of(PaypalRestApi).to receive(:refund)
            .with(capture_id:, merchant_account: gbp_merchant_account, amount: 10.59)
            .and_return(OpenStruct.new(status_code: 201,
                                       result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

          expect do
            subject.refund!(capture_id,
                            amount_cents: 1427,
                            merchant_account: gbp_merchant_account,
                            paypal_order_purchase_unit_refund: true,
                            purchase:)
          end.not_to raise_error
        end

        context "when the purchase's link is nil" do
          let(:purchase) do
            double("Purchase",
                   paypal_order_id:,
                   price_cents: 1346,
                   total_transaction_cents: 1427,
                   is_part_of_combined_charge?: true,
                   link: nil)
          end

          it "falls back to format_money_floored without raising" do
            allow(PaypalChargeProcessor).to receive(:get_rate).with("gbp").and_return("0.7426")

            expect_any_instance_of(PaypalRestApi).to receive(:refund)
              .with(capture_id:, merchant_account: gbp_merchant_account, amount: 10.59)
              .and_return(OpenStruct.new(status_code: 201,
                                         result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

            expect do
              subject.refund!(capture_id,
                              amount_cents: 1427,
                              merchant_account: gbp_merchant_account,
                              paypal_order_purchase_unit_refund: true,
                              purchase:)
            end.not_to raise_error
          end
        end

        context "when the purchase_unit has shipping and handling on top of items+tax" do
          let(:order_with_shipping) do
            OpenStruct.new(
              purchase_units: [OpenStruct.new(
                items: [
                  OpenStruct.new(unit_amount: OpenStruct.new(value: "22.29", currency_code: "GBP"), quantity: 1, sku: "BalZT"),
                  OpenStruct.new(unit_amount: OpenStruct.new(value: "10.00", currency_code: "GBP"), quantity: 1, sku: "zmuYY"),
                ],
                amount: OpenStruct.new(
                  currency_code: "GBP",
                  value: "37.23",
                  breakdown: OpenStruct.new(
                    tax_total: OpenStruct.new(value: "1.94", currency_code: "GBP"),
                    shipping: OpenStruct.new(value: "2.00", currency_code: "GBP"),
                    handling: OpenStruct.new(value: "1.00", currency_code: "GBP"),
                    discount: OpenStruct.new(value: "0.00", currency_code: "GBP")
                  )
                ),
                payments: OpenStruct.new(
                  captures: [OpenStruct.new(id: capture_id, amount: OpenStruct.new(value: "37.23", currency_code: "GBP"))],
                  refunds: []
                )
              )]
            )
          end

          before do
            allow_any_instance_of(PaypalRestApi).to receive(:fetch_order)
              .with(order_id: paypal_order_id)
              .and_return(OpenStruct.new(result: order_with_shipping))
          end

          it "includes the item's proportional share of shipping, handling, and discount in the refund amount" do
            expect_any_instance_of(PaypalRestApi).to receive(:refund)
              .with(capture_id:, merchant_account: gbp_merchant_account, amount: 11.52)
              .and_return(OpenStruct.new(status_code: 201,
                                         result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

            subject.refund!(capture_id,
                            amount_cents: nil,
                            merchant_account: gbp_merchant_account,
                            paypal_order_purchase_unit_refund: true,
                            purchase:)
          end
        end

        context "when the purchase_unit has multiple captures with their own refunds" do
          let(:other_capture_id) { "OTHER_CAPTURE_XYZ" }
          let(:multi_capture_order) do
            OpenStruct.new(
              purchase_units: [OpenStruct.new(
                items: [OpenStruct.new(unit_amount: OpenStruct.new(value: "10.00", currency_code: "GBP"), quantity: 1, sku: "zmuYY")],
                amount: OpenStruct.new(currency_code: "GBP", value: "20.00", breakdown: nil),
                payments: OpenStruct.new(
                  captures: [
                    OpenStruct.new(id: capture_id, amount: OpenStruct.new(value: "10.00", currency_code: "GBP")),
                    OpenStruct.new(id: other_capture_id, amount: OpenStruct.new(value: "10.00", currency_code: "GBP")),
                  ],
                  refunds: [
                    OpenStruct.new(
                      id: "REFUND_OF_OTHER_CAPTURE",
                      amount: OpenStruct.new(value: "9.99", currency_code: "GBP"),
                      links: [OpenStruct.new(rel: "up", href: "https://api.paypal.com/v2/payments/captures/#{other_capture_id}")]
                    ),
                  ]
                )
              )]
            )
          end

          before do
            allow_any_instance_of(PaypalRestApi).to receive(:fetch_order)
              .with(order_id: paypal_order_id)
              .and_return(OpenStruct.new(result: multi_capture_order))
          end

          it "does not subtract refunds belonging to a different capture from this capture's remaining balance" do
            expect_any_instance_of(PaypalRestApi).to receive(:refund)
              .with(capture_id:, merchant_account: gbp_merchant_account, amount: 10.00)
              .and_return(OpenStruct.new(status_code: 201,
                                         result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

            subject.refund!(capture_id,
                            amount_cents: nil,
                            merchant_account: gbp_merchant_account,
                            paypal_order_purchase_unit_refund: true,
                            purchase:)
          end
        end

        context "when the capture is in a zero-decimal currency (e.g. JPY)" do
          let(:jpy_merchant_account) { create(:merchant_account_paypal, currency: "jpy", charge_processor_merchant_id: "JPY_MERCHANT") }
          let(:jpy_capture_id) { "JPY_CAPTURE" }
          let(:jpy_order) do
            OpenStruct.new(
              purchase_units: [OpenStruct.new(
                items: [OpenStruct.new(unit_amount: OpenStruct.new(value: "2141", currency_code: "JPY"), quantity: 1, sku: "jpY01")],
                amount: OpenStruct.new(currency_code: "JPY", value: "2141", breakdown: nil),
                payments: OpenStruct.new(
                  captures: [OpenStruct.new(id: jpy_capture_id, amount: OpenStruct.new(value: "2141", currency_code: "JPY"))],
                  refunds: []
                )
              )]
            )
          end
          let(:jpy_purchase) do
            double("Purchase",
                   paypal_order_id: "JPY_ORDER",
                   price_cents: 1500,
                   total_transaction_cents: 1500,
                   is_part_of_combined_charge?: true,
                   link: double("Link", unique_permalink: "jpY01"))
          end

          before do
            allow_any_instance_of(PaypalRestApi).to receive(:fetch_order)
              .with(order_id: "JPY_ORDER")
              .and_return(OpenStruct.new(result: jpy_order))
          end

          it "treats the PayPal value as already-in-unit (does not multiply by 100)" do
            expect_any_instance_of(PaypalRestApi).to receive(:refund)
              .with(capture_id: jpy_capture_id, merchant_account: jpy_merchant_account, amount: 2141)
              .and_return(OpenStruct.new(status_code: 201,
                                         result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

            subject.refund!(jpy_capture_id,
                            amount_cents: nil,
                            merchant_account: jpy_merchant_account,
                            paypal_order_purchase_unit_refund: true,
                            purchase: jpy_purchase)
          end
        end

        context "when the purchase's product has no matching item in the PayPal order" do
          let(:purchase) do
            double("Purchase",
                   paypal_order_id:,
                   price_cents: 1346,
                   total_transaction_cents: 1427,
                   is_part_of_combined_charge?: true,
                   link: double("Link", unique_permalink: "no-match"))
          end

          it "falls back to USD→GBP conversion with floor (preventing overshoot)" do
            allow(PaypalChargeProcessor).to receive(:get_rate).with("gbp").and_return("0.7426")

            expect_any_instance_of(PaypalRestApi).to receive(:refund)
              .with(capture_id:, merchant_account: gbp_merchant_account, amount: 10.59)
              .and_return(OpenStruct.new(status_code: 201,
                                         result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED")))

            subject.refund!(capture_id,
                            amount_cents: 1427,
                            merchant_account: gbp_merchant_account,
                            paypal_order_purchase_unit_refund: true,
                            purchase:)
          end
        end
      end
    end
  end

  describe ".format_money_floored" do
    it "returns 0 for blank input" do
      expect(PaypalChargeProcessor.format_money_floored(nil, "gbp")).to eq(0)
      expect(PaypalChargeProcessor.format_money_floored("", "gbp")).to eq(0)
    end

    it "passes through USD cents unchanged" do
      expect(PaypalChargeProcessor.format_money_floored(1427, "usd")).to eq(1427)
    end

    it "rounds down when converting to non-USD" do
      allow(PaypalChargeProcessor).to receive(:get_rate).with("gbp").and_return("0.7426")
      expect(PaypalChargeProcessor.format_money_floored(1427, "gbp")).to eq(1059)
    end

    it "differs from format_money (.round) on conversions that would round up" do
      allow(PaypalChargeProcessor).to receive(:get_rate).with("gbp").and_return("0.7435")
      expect(PaypalChargeProcessor.format_money_floored(1427, "gbp")).to eq(1060)
      expect(PaypalChargeProcessor.format_money(1427, "gbp")).to eq(10.61)
    end

    it "divides by 100 for single-unit currencies (matches usd_cents_to_currency for JPY/TWD/HUF)" do
      allow(PaypalChargeProcessor).to receive(:get_rate).with("jpy").and_return("150.0")
      expect(PaypalChargeProcessor.format_money_floored(1427, "jpy")).to eq(2140)
    end
  end

  describe ".create_order" do
    let(:link) { create(:product) }
    let(:purchase) do
      create(:purchase, link:, shipping_cents: 0, price_cents: 500, tax_cents: 0, quantity: 1)
    end

    before do
      allow_any_instance_of(PaypalRestApi).to receive(:timestamp).and_return("1574057788")
      create(:merchant_account_paypal, user: purchase.seller)
    end

    context "when valid inputs are passed" do
      before do
        @response = PaypalChargeProcessor.create_order(PaypalChargeProcessor.paypal_order_info(purchase))
      end

      it "returns order_id" do
        expect(@response).to_not be(nil)
      end
    end

    context "when invalid inputs are passed" do
      it "raises proper error" do
        purchase.quantity = 0
        expect do
          PaypalChargeProcessor.create_order(PaypalChargeProcessor.paypal_order_info(purchase))
        end.to raise_error(ZeroDivisionError)
      end

      it "notifies error tracker" do
        expect(ErrorNotifier).to receive(:notify).exactly(:once)
        begin
          PaypalChargeProcessor.create_order(nil)
        rescue StandardError
          nil
        end
      end

      context "when `purchase` is empty" do
        it "notifies error tracker and raises the exception" do
          expect(ErrorNotifier).to receive(:notify).exactly(:once)
          expect { PaypalChargeProcessor.create_order(nil) }.to raise_error(ChargeProcessorError)
        end
      end
    end
  end

  describe ".capture" do
    context "when valid order_id is passed" do
      let(:capture_order_response) do
        PaypalChargeProcessor.capture(order_id: "0T022567XC990424P", billing_agreement_id: nil)
      end

      it "returns a valid order id" do
        expect(capture_order_response.id).to eq("0T022567XC990424P")
      end
    end

    context "when invalid order_id is passed" do
      it "raises ChargeProcessorError error" do
        expect do
          PaypalChargeProcessor.capture(order_id: "invalid_order_id", billing_agreement_id: nil)
        end.to raise_error(ChargeProcessorError)
      end
    end

    it "raises ChargeProcessorPayerCancelledBillingAgreementError error if paypal returns billing agreement cancelled" \
       " error" do
      error_response = JSON.parse({ result: {
        name: "UNPROCESSABLE_ENTITY",
        details: [issue: "AGREEMENT_ALREADY_CANCELLED",
                  description: "The requested agreement is already canceled."] } }.to_json, object_class: OpenStruct)

      allow_any_instance_of(PaypalRestApi).to receive(:capture).and_return(error_response)

      expect do
        PaypalChargeProcessor.capture(order_id: "0T022567XC990424P", billing_agreement_id: "B-38D505255T217912K")
      end.to raise_error(ChargeProcessorPayerCancelledBillingAgreementError)
    end

    it "raises ChargeProcessorUnavailableError error if paypal returns internal error" do
      error_response = JSON.parse({ result: {
        name: "INTERNAL_ERROR",
        details: [issue: "INTERNAL_ERROR"] } }.to_json, object_class: OpenStruct)

      allow_any_instance_of(PaypalRestApi).to receive(:capture).and_return(error_response)

      expect do
        PaypalChargeProcessor.capture(order_id: "0T022567XC990424P", billing_agreement_id: "B-38D505255T217912K")
      end.to raise_error(ChargeProcessorUnavailableError)
    end

    it "raises ChargeProcessorPaymentDeclinedByPayerAccountError error if paypal returns transaction declined error" do
      error_response = JSON.parse({ result: {
        name: "UNPROCESSABLE_ENTITY",
        details: [issue: "TRANSACTION_REFUSED"] } }.to_json, object_class: OpenStruct)

      allow_any_instance_of(PaypalRestApi).to receive(:capture).and_return(error_response)

      expect do
        PaypalChargeProcessor.capture(order_id: "0T022567XC990424P", billing_agreement_id: "B-38D505255T217912K")
      end.to raise_error(ChargeProcessorPaymentDeclinedByPayerAccountError)
    end

    it "raises ChargeProcessorPayeeAccountRestrictedError error if paypal returns problem with payee account" do
      error_response = JSON.parse({ result: {
        name: "UNPROCESSABLE_ENTITY",
        details: [issue: "PAYEE_ACCOUNT_RESTRICTED"] } }.to_json, object_class: OpenStruct)

      allow_any_instance_of(PaypalRestApi).to receive(:capture).and_return(error_response)

      expect do
        PaypalChargeProcessor.capture(order_id: "0T022567XC990424P", billing_agreement_id: "B-38D505255T217912K")
      end.to raise_error(ChargeProcessorPayeeAccountRestrictedError)
    end

    it "raises ChargeProcessorPaymentDeclinedByPayerAccountError error if paypal returns a problem stating the payer " \
       "cannot pay" do
      error_response = JSON.parse({ result: {
        name: "UNPROCESSABLE_ENTITY",
        details: [issue: "PAYER_CANNOT_PAY"] } }.to_json, object_class: OpenStruct)

      allow_any_instance_of(PaypalRestApi).to receive(:capture).and_return(error_response)

      expect do
        PaypalChargeProcessor.capture(order_id: "0T022567XC990424P", billing_agreement_id: "B-38D505255T217912K")
      end.to raise_error(ChargeProcessorPaymentDeclinedByPayerAccountError)
    end
  end

  describe ".fetch_order" do
    context "when valid order_id is passed" do
      let(:fetch_order_response) { PaypalChargeProcessor.fetch_order(order_id: "0T022567XC990424P") }

      it "returns order information" do
        expect(fetch_order_response["id"]).to eq("0T022567XC990424P")
        expect(fetch_order_response["status"]).to eq("COMPLETED")
        expect(fetch_order_response["purchase_units"].size).to eq(1)
        expect(fetch_order_response["purchase_units"][0]["amount"]["value"]).to eq("5.00")
      end
    end

    context "when invalid order_id is passed" do
      it "raises ChargeProcessorError error" do
        expect { PaypalChargeProcessor.fetch_order(order_id: "invalid_order_id") }
          .to raise_error(ChargeProcessorError, /\A404\|.*RESOURCE_NOT_FOUND/m)
      end
    end
  end

  describe "billing agreement error messages" do
    let(:paypal_rest_api) { instance_double(PaypalRestApi) }
    let(:api_response) { OpenStruct.new(status_code: 401, result: OpenStruct.new(name: "AUTHENTICATION_FAILURE")) }

    before do
      allow(PaypalRestApi).to receive(:new).and_return(paypal_rest_api)
      allow(paypal_rest_api).to receive(:successful_response?).with(api_response).and_return(false)
    end

    it "reports PayPal's status code and response body for a failed agreement token" do
      allow(paypal_rest_api).to receive(:generate_billing_agreement_token).with(shipping: false).and_return(api_response)

      expect { described_class.generate_billing_agreement_token }
        .to raise_error(ChargeProcessorError, /\A401\|.*AUTHENTICATION_FAILURE/m)
    end

    it "reports PayPal's status code and response body for a failed agreement" do
      allow(paypal_rest_api).to receive(:create_billing_agreement).with(billing_agreement_token_id: "token-id").and_return(api_response)

      expect { described_class.create_billing_agreement(billing_agreement_token_id: "token-id") }
        .to raise_error(ChargeProcessorError, /\A401\|.*AUTHENTICATION_FAILURE/m)
    end
  end

  describe ".fetch_refund_status" do
    let(:merchant_account) { create(:merchant_account_paypal, charge_processor_merchant_id: "MN7CSWD6RCNJ8") }
    let(:api_response) { OpenStruct.new(status_code: 200, result: OpenStruct.new(status: "FAILED")) }
    let(:paypal_rest_api) { instance_double(PaypalRestApi) }

    before do
      allow(PaypalRestApi).to receive(:new).and_return(paypal_rest_api)
      allow(paypal_rest_api).to receive(:fetch_refund)
        .with(refund_id: "8SL48586NM399494P", merchant_account:)
        .and_return(api_response)
      allow(paypal_rest_api).to receive(:successful_response?).with(api_response).and_return(true)
    end

    it "returns the status PayPal reports for the refund" do
      expect(described_class.fetch_refund_status(processor_refund_id: "8SL48586NM399494P", merchant_account:)).to eq("FAILED")
    end

    [
      { name: "NOT_AUTHORIZED", details: [{ issue: "closed_user" }], expected: "closed_user" },
      { name: "PERMISSION_DENIED", expected: "PERMISSION_DENIED" },
      { error: "locked_user", expected: "locked_user" },
      { name: "OTHER", message: "closed_user", expected: "OTHER" }
    ].each do |body|
      it "preserves the structured refund read issue #{body[:expected]}" do
        expected = body[:expected]
        result = JSON.parse(body.except(:expected).to_json, object_class: OpenStruct)
        api_response.result = result
        api_response.status_code = 403
        allow(paypal_rest_api).to receive(:successful_response?).with(api_response).and_return(false)

        expect do
          described_class.fetch_refund_status(processor_refund_id: "8SL48586NM399494P", merchant_account:)
        end.to raise_error(ChargeProcessorInvalidRequestError) { |error| expect(error.processor_error_code).to eq(expected) }
      end
    end

    it "raises rather than reporting a status when PayPal does not return the refund" do
      allow(paypal_rest_api).to receive(:successful_response?).with(api_response).and_return(false)

      expect do
        described_class.fetch_refund_status(processor_refund_id: "8SL48586NM399494P", merchant_account:)
      end.to raise_error(ChargeProcessorError)
    end
  end

  describe ".log_paypal_api_response" do
    it "logs the response in a format we desire" do
      api_response = OpenStruct.new(headers: { "server" => ["Apache"], "content-length" => ["708"] },
                                    parsed_response: { "success" => "true", "resource_id" => "100" })

      expect(Rails.logger).to receive(:info).with("Some API (123) headers => #{api_response.headers.inspect}")
      expect(Rails.logger).to receive(:info).with("Some API (123) body => #{api_response.inspect}")

      PaypalChargeProcessor.log_paypal_api_response("Some API", 123, api_response)
    end
  end

  describe ".paypal_order_info" do
    before do
      @creator = create(:user)
      product_name = "🚧 MDE.TV High-Roller Paywall 🚧 (INCLUDES ALL NEW 🍖 VIDEO CONTENT & NICK ROCHEFORT) and you " \
                     "also get......... 💥 THE GREAT WAR!!! 💥 Your Favourite!!!"
      @product = create(:product, user: @creator, name: product_name)
      paypal_merchant_account = create(:merchant_account_paypal, charge_processor_merchant_id: "CJS32DZ7NDN5L",
                                                                 user: @creator, country: "GB", currency: "gbp")
      @purchase = create(:purchase, link: @product, charge_processor_id: PaypalChargeProcessor.charge_processor_id,
                                    merchant_account: paypal_merchant_account, price_cents: 11_00,
                                    gumroad_tax_cents: 2_00, shipping_cents: 1_50, fee_cents: 60,
                                    total_transaction_cents: 13_00, quantity: 2)
    end

    it "returns the info required to create paypal order for a given purchase" do
      paypal_order_info = {
        invoice_id: @purchase.external_id,
        product_permalink: @purchase.link.unique_permalink,
        item_name: "MDE.TV HighRoller Paywall  INCLUDES ALL NEW  VIDEO CONTENT  NICK ROCHEFORT and you also " \
                   "get.........  THE GREAT WAR  Your Favou",
        currency: @purchase.merchant_account.currency,
        merchant_id: @purchase.merchant_account.charge_processor_merchant_id,
        quantity: @purchase.quantity,
        descriptor: @purchase.statement_description,
        price: PaypalChargeProcessor.format_money(@purchase.price_cents - @purchase.shipping_cents,
                                                  @purchase.merchant_account.currency),
        shipping: PaypalChargeProcessor.format_money(@purchase.shipping_cents, @purchase.merchant_account.currency),
        tax: PaypalChargeProcessor.format_money(@purchase.gumroad_tax_cents, @purchase.merchant_account.currency),
        fee: PaypalChargeProcessor.format_money(@purchase.fee_cents + @purchase.gumroad_tax_cents,
                                                @purchase.merchant_account.currency),
        total: PaypalChargeProcessor.format_money(@purchase.price_cents - @purchase.shipping_cents,
                                                  @purchase.merchant_account.currency) +
               PaypalChargeProcessor.format_money(@purchase.shipping_cents,
                                                  @purchase.merchant_account.currency) +
               PaypalChargeProcessor.format_money(@purchase.gumroad_tax_cents,
                                                  @purchase.merchant_account.currency),
        unit_price:
          PaypalChargeProcessor.format_money((@purchase.price_cents - @purchase.shipping_cents) / @purchase.quantity,
                                             @purchase.merchant_account.currency)
      }
      expect(PaypalChargeProcessor.paypal_order_info(@purchase)).to eq(paypal_order_info)
    end

    it "sets the item name as product's custom_permalink if product's name becomes empty on sanitization" do
      @product.name = "🚧 🚧 🍖 💥 💥"
      @product.custom_permalink = "custom"
      @product.save!

      paypal_order_info = {
        invoice_id: @purchase.external_id,
        product_permalink: @purchase.link.unique_permalink,
        item_name: "custom",
        currency: @purchase.merchant_account.currency,
        merchant_id: @purchase.merchant_account.charge_processor_merchant_id,
        quantity: @purchase.quantity,
        descriptor: @purchase.statement_description,
        price: PaypalChargeProcessor.format_money(@purchase.price_cents - @purchase.shipping_cents,
                                                  @purchase.merchant_account.currency),
        shipping: PaypalChargeProcessor.format_money(@purchase.shipping_cents, @purchase.merchant_account.currency),
        tax: PaypalChargeProcessor.format_money(@purchase.gumroad_tax_cents, @purchase.merchant_account.currency),
        fee: PaypalChargeProcessor.format_money(@purchase.fee_cents + @purchase.gumroad_tax_cents,
                                                @purchase.merchant_account.currency),
        total: PaypalChargeProcessor.format_money(@purchase.price_cents - @purchase.shipping_cents,
                                                  @purchase.merchant_account.currency) +
               PaypalChargeProcessor.format_money(@purchase.shipping_cents,
                                                  @purchase.merchant_account.currency) +
               PaypalChargeProcessor.format_money(@purchase.gumroad_tax_cents,
                                                  @purchase.merchant_account.currency),
        unit_price:
          PaypalChargeProcessor.format_money((@purchase.price_cents - @purchase.shipping_cents) / @purchase.quantity,
                                             @purchase.merchant_account.currency)
      }

      expect(PaypalChargeProcessor.paypal_order_info(@purchase)).to eq(paypal_order_info)
    end

    it "sets the item name as product's unique_permalink if the product's name becomes empty on sanitization and " \
       "there's no custom_permalink" do
      @product.name = "🚧 🚧 🍖 💥 💥"
      @product.save!

      paypal_order_info = {
        invoice_id: @purchase.external_id,
        product_permalink: @purchase.link.unique_permalink,
        item_name: @product.unique_permalink,
        currency: @purchase.merchant_account.currency,
        merchant_id: @purchase.merchant_account.charge_processor_merchant_id,
        quantity: @purchase.quantity,
        descriptor: @purchase.statement_description,
        price: PaypalChargeProcessor.format_money(@purchase.price_cents - @purchase.shipping_cents,
                                                  @purchase.merchant_account.currency),
        shipping: PaypalChargeProcessor.format_money(@purchase.shipping_cents, @purchase.merchant_account.currency),
        tax: PaypalChargeProcessor.format_money(@purchase.gumroad_tax_cents, @purchase.merchant_account.currency),
        fee: PaypalChargeProcessor.format_money(@purchase.fee_cents + @purchase.gumroad_tax_cents,
                                                @purchase.merchant_account.currency),
        total: PaypalChargeProcessor.format_money(@purchase.price_cents - @purchase.shipping_cents,
                                                  @purchase.merchant_account.currency) +
               PaypalChargeProcessor.format_money(@purchase.shipping_cents,
                                                  @purchase.merchant_account.currency) +
               PaypalChargeProcessor.format_money(@purchase.gumroad_tax_cents,
                                                  @purchase.merchant_account.currency),
        unit_price:
          PaypalChargeProcessor.format_money((@purchase.price_cents - @purchase.shipping_cents) / @purchase.quantity,
                                             @purchase.merchant_account.currency)
      }

      expect(PaypalChargeProcessor.paypal_order_info(@purchase)).to eq(paypal_order_info)
    end

    context "when the listed price includes tax" do
      before do
        @purchase.update!(was_priced_tax_inclusive: true, price_cents: 8_33, gumroad_tax_cents: 1_67, shipping_cents: 0,
                          total_transaction_cents: 10_00, quantity: 3)
      end

      it "asks for exactly the listed price and tax when the quantity does not divide the price without tax" do
        @purchase.merchant_account.update!(currency: "usd")

        expect(PaypalChargeProcessor.paypal_order_info(@purchase)).to include(quantity: 1, unit_price: 8.33, price: 8.33, tax: 1.67, total: 10)
      end

      it "says how many copies the item stands for, within PayPal's limit for a name" do
        item_name = PaypalChargeProcessor.paypal_order_info(@purchase)[:item_name]

        expect(item_name).to start_with("3 x MDE.TV HighRoller Paywall")
        expect(item_name.length).to eq(PaypalChargeProcessor::MAXIMUM_ITEM_NAME_LENGTH)
      end

      it "asks for exactly the listed price in the currency of the PayPal account" do
        listed_price = PaypalChargeProcessor.format_money(10_00, "gbp")

        info = PaypalChargeProcessor.paypal_order_info(@purchase)

        expect(info).to include(total: listed_price)
        expect(info[:price] + info[:tax]).to eq(listed_price)
      end

      it "asks a business with a valid tax ID for exactly the listed price without the tax" do
        @purchase.merchant_account.update!(currency: "usd")
        @purchase.update!(gumroad_tax_cents: 0, business_tax_removed_cents: 1_67, business_tax_removed_rate: "0.2", total_transaction_cents: 8_33)

        expect(PaypalChargeProcessor.paypal_order_info(@purchase)).to include(quantity: 1, unit_price: 8.33, price: 8.33, tax: 0, total: 8.33)
      end
    end
  end

  describe ".paypal_order_info_from_charge" do
    let(:seller) { create(:user) }
    let(:merchant_account) { create(:merchant_account_paypal, user: seller, country: "GB", currency: "gbp") }

    def charge_for(tax_inclusive:, price_cents:, gumroad_tax_cents:)
      purchases = [1, 3].map do |quantity|
        create(:purchase, link: create(:product, user: seller), charge_processor_id: PaypalChargeProcessor.charge_processor_id,
                          merchant_account:, price_cents:, gumroad_tax_cents:, was_priced_tax_inclusive: tax_inclusive,
                          total_transaction_cents: price_cents + gumroad_tax_cents, quantity:)
      end
      create(:charge, seller:, merchant_account:, purchases:)
    end

    it "asks for the sum of the listed prices when they include tax" do
      info = PaypalChargeProcessor.paypal_order_info_from_charge(charge_for(tax_inclusive: true, price_cents: 8_33, gumroad_tax_cents: 1_67))

      expect(info[:total]).to eq(PaypalChargeProcessor.format_money(20_00, "gbp"))
      expect(info[:tax]).to eq(info[:total] - info[:price])
    end

    it "asks a business with a valid tax ID for the sum of the listed prices without the tax" do
      merchant_account.update!(currency: "usd")

      info = PaypalChargeProcessor.paypal_order_info_from_charge(charge_for(tax_inclusive: true, price_cents: 8_33, gumroad_tax_cents: 0))

      expect(info[:items].map { |item| [item[:name], item[:quantity], item[:unit_amount][:value]] })
        .to eq([["The Works of Edgar Gumstein", 1, 8.33], ["3 x The Works of Edgar Gumstein", 1, 8.33]])
      expect(info).to include(price: 16.66, tax: 0, total: 16.66)
    end

    it "adds the tax to the items when it is on top of the price" do
      info = PaypalChargeProcessor.paypal_order_info_from_charge(charge_for(tax_inclusive: false, price_cents: 10_00, gumroad_tax_cents: 2_00))

      expect(info[:tax]).to eq(PaypalChargeProcessor.format_money(4_00, "gbp"))
      expect(info[:total]).to eq(info[:price] + info[:tax])
    end
  end

  describe ".create_order_from_purchase" do
    it "creates a new paypal order for the purchase" do
      creator = create(:user)
      product = create(:product, user: creator)
      paypal_merchant_account = create(:merchant_account_paypal, charge_processor_merchant_id: "CJS32DZ7NDN5L",
                                                                 user: creator, country: "GB", currency: "gbp")
      purchase = create(:purchase, link: product, charge_processor_id: PaypalChargeProcessor.charge_processor_id,
                                   merchant_account: paypal_merchant_account, price_cents: 10_00,
                                   gumroad_tax_cents: 2_00, shipping_cents: 1_50, fee_cents: 60,
                                   total_transaction_cents: 12_00, quantity: 3)

      paypal_order_id = PaypalChargeProcessor.create_order_from_purchase(purchase)
      expect(paypal_order_id).to be_present
    end
  end

  describe "#update_invoice_id" do
    it "updates the invoice id for paypal order" do
      creator = create(:user)
      product = create(:product, user: creator, price_currency_type: "gbp", is_physical: true, require_shipping: true,
                                 shipping_destinations: [ShippingDestination.new(country_code: "GB", one_item_rate_cents: 1_00, multiple_items_rate_cents: 50)])
      paypal_merchant_account = create(:merchant_account_paypal, charge_processor_merchant_id: "CJS32DZ7NDN5L",
                                                                 user: creator, country: "GB", currency: "gbp")

      purchase_unit_info = PaypalChargeProcessor.create_purchase_unit_info(
        permalink: product.unique_permalink,
        item_name: product.name,
        currency: paypal_merchant_account.currency,
        merchant_id: paypal_merchant_account.charge_processor_merchant_id,
        descriptor: product.statement_description,
        price_cents_usd: 10_00,
        shipping_cents_usd: 1_50,
        tax_cents_usd: 2_00,
        fee_cents_usd: 1_50,
        total_cents_usd: 13_50,
        quantity: 2,
      )

      paypal_order_id = PaypalChargeProcessor.create_order(purchase_unit_info)
      expect(paypal_order_id).to be_present

      paypal_order = PaypalChargeProcessor.fetch_order(order_id: paypal_order_id)
      expect(paypal_order["id"]).to eq(paypal_order_id)
      expect(paypal_order["invoice_id"]).to be(nil)

      PaypalChargeProcessor.new.update_invoice_id(order_id: paypal_order_id, invoice_id: "updated-invoice-id")

      paypal_order = PaypalChargeProcessor.fetch_order(order_id: paypal_order_id)
      expect(paypal_order["id"]).to eq(paypal_order_id)
      expect(paypal_order["purchase_units"][0]["invoice_id"]).to eq("updated-invoice-id")
    end

    it "raises ChargeProcessorUnavailableError error if paypal api call fails with INTERNAL_ERROR" do
      error_response = JSON.parse({ result: { name: "INTERNAL_ERROR" } }.to_json, object_class: OpenStruct)

      expect_any_instance_of(PaypalRestApi).to receive(:update_invoice_id).and_return(error_response)

      expect { subject.update_invoice_id(order_id: 1, invoice_id: 1) }.to raise_error(ChargeProcessorUnavailableError)
    end

    it "raises ChargeProcessorInvalidRequestError error if paypal api call fails with any other error than " \
       "INTERNAL_ERROR" do
      error_response = JSON.parse({ result: { name: "UNPROCESSABLE_ENTITY" } }.to_json, object_class: OpenStruct)

      expect_any_instance_of(PaypalRestApi).to receive(:update_invoice_id).and_return(error_response)

      expect do
        subject.update_invoice_id(order_id: 1, invoice_id: 1)
      end.to raise_error(ChargeProcessorInvalidRequestError)
    end
  end

  describe "#get_charge_for_order_api" do
    let(:paypal_order_id) { "35R447743K110460F" }

    it "returns a PayPal charge object with details of the given paypal capture id and order id" do
      charge = subject.send(:get_charge_for_order_api, "0PU60443CD7008232", paypal_order_id)

      expect(charge).to be_a(PaypalCharge)
      expect(charge.id).to eq("0PU60443CD7008232")
      expect(charge.status).to eq("completed")
    end

    it "returns a PayPal charge object with details of the paypal capture even if only the order id is provided" do
      charge = subject.send(:get_charge_for_order_api, nil, paypal_order_id)

      expect(charge).to be_a(PaypalCharge)
      expect(charge.id).to eq("0PU60443CD7008232")
      expect(charge.status).to eq("completed")
    end
  end

  describe "#search_charge" do
    let(:purchase) { create(:purchase, paypal_order_id: "35R447743K110460F") }

    it "returns a PayPal charge object with details of the paypal order attached to the given purchase" do
      charge = subject.search_charge(purchase:)

      expect(charge).to be_a(PaypalCharge)
      expect(charge.id).to eq("0PU60443CD7008232")
      expect(charge.status).to eq("completed")
    end

    it "returns nil if no paypal order is found for the given purchase" do
      expect(subject.search_charge(purchase: create(:purchase))).to be(nil)
    end
  end

  describe ".formatted_amount_for_paypal" do
    it "returns decimal values for currencies other than TWD, HUF, and JPY" do
      expect(PaypalChargeProcessor.formatted_amount_for_paypal(1644, "usd")).to eq(16.44) # unit to subunit is 100
      expect(PaypalChargeProcessor.formatted_amount_for_paypal(1644, "usd").class).to eq(BigDecimal)
      expect(PaypalChargeProcessor.formatted_amount_for_paypal(1644, "gbp")).to eq(16.44) # unit to subunit is 100
      expect(PaypalChargeProcessor.formatted_amount_for_paypal(1644, "gbp").class).to eq(BigDecimal)
      expect(PaypalChargeProcessor.formatted_amount_for_paypal(1644, "inr")).to eq(16.44) # unit to subunit is 100
      expect(PaypalChargeProcessor.formatted_amount_for_paypal(1644, "inr").class).to eq(BigDecimal)
      expect(PaypalChargeProcessor.formatted_amount_for_paypal(1644, "clp")).to eq(1644.0) # unit to subunit is 1
      expect(PaypalChargeProcessor.formatted_amount_for_paypal(1644, "clp").class).to eq(BigDecimal)
    end

    it "returns integer values for TWD, HUF, and JPY currencies" do
      expect(PaypalChargeProcessor.formatted_amount_for_paypal(1644, "twd")).to eq(16) # unit to subunit is 100
      expect(PaypalChargeProcessor.formatted_amount_for_paypal(1644, "twd").class).to eq(Integer)
      expect(PaypalChargeProcessor.formatted_amount_for_paypal(1644, "huf")).to eq(16) # unit to subunit is 100
      expect(PaypalChargeProcessor.formatted_amount_for_paypal(1644, "huf").class).to eq(Integer)
      expect(PaypalChargeProcessor.formatted_amount_for_paypal(1644, "jpy")).to eq(1644) # unit to subunit is 1
      expect(PaypalChargeProcessor.formatted_amount_for_paypal(1644, "jpy").class).to eq(Integer)
    end
  end

  describe "#determine_refund_order_error" do
    # Refund error classification drives the user-facing insufficient-funds
    # message: only ChargeProcessorInsufficientFundsError is translated into
    # "your PayPal account lacks funds" upstream, so PayPal's specific issue code
    # must map to exactly that class and not the generic invalid-request error.
    def refund_error_response(name:, issue: "SOMETHING_ELSE")
      double(status_code: 422, result: double(name:, details: [double(issue:)]))
    end

    it "classifies REFUND_FAILED_INSUFFICIENT_FUNDS as an insufficient-funds error" do
      response = refund_error_response(name: "UNPROCESSABLE_ENTITY", issue: "REFUND_FAILED_INSUFFICIENT_FUNDS")

      expect(subject.send(:determine_refund_order_error, response)).to eq(ChargeProcessorInsufficientFundsError)
    end

    it "classifies CAPTURE_FULLY_REFUNDED as already refunded" do
      response = refund_error_response(name: "UNPROCESSABLE_ENTITY", issue: "CAPTURE_FULLY_REFUNDED")

      expect(subject.send(:determine_refund_order_error, response)).to eq(ChargeProcessorAlreadyRefundedError)
    end

    it "classifies INTERNAL_ERROR as processor unavailability and everything else as invalid request" do
      expect(subject.send(:determine_refund_order_error, refund_error_response(name: "INTERNAL_ERROR")))
        .to eq(ChargeProcessorUnavailableError)
      expect(subject.send(:determine_refund_order_error, refund_error_response(name: "UNPROCESSABLE_ENTITY")))
        .to eq(ChargeProcessorInvalidRequestError)
    end
  end
end
