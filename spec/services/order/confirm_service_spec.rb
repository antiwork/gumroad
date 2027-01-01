# frozen_string_literal: false

describe Order::ConfirmService, :vcr do
  describe "#perform" do
    let(:seller) { create(:user) }
    let(:product_1) { create(:product, user: seller, price_cents: 5_00) }
    let(:product_2) { create(:product, user: seller, price_cents: 10_00) }

    before do
      MerchantAccount.find_or_create_by!(user_id: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id) do |ma|
        ma.charge_processor_alive_at = Time.current
      end
    end
    let(:browser_guid) { SecureRandom.uuid }

    let(:common_order_params_without_payment) do
      {
        email: "buyer@gumroad.com",
        cc_zipcode: "12345",
        purchase: {
          full_name: "Edgar Gumstein",
          street_address: "123 Gum Road",
          country: "US",
          state: "CA",
          city: "San Francisco",
          zip_code: "94117"
        },
        browser_guid:,
        ip_address: "0.0.0.0",
        session_id: "a107d0b7ab5ab3c1eeb7d3aaf9792977",
        is_mobile: false,
      }
    end

    let(:sca_payment_params) { StripePaymentMethodHelper.success_with_sca.to_stripejs_params }

    let(:params) do
      {
        line_items: [
          {
            uid: "unique-id-0",
            permalink: product_1.unique_permalink,
            perceived_price_cents: product_1.price_cents,
            quantity: 1
          },
          {
            uid: "unique-id-1",
            permalink: product_2.unique_permalink,
            perceived_price_cents: product_2.price_cents,
            quantity: 1
          }
        ]
      }.merge!(common_order_params_without_payment).merge!(sca_payment_params)
    end

    it "calls Purchase::ConfirmService#perform for all purchases in the order" do
      expect(Purchase::ConfirmService).to receive(:new).exactly(2).times.and_call_original
      allow_any_instance_of(Purchase).to receive(:confirm_charge_intent!).and_return(nil)
      allow_any_instance_of(Purchase).to receive(:increment_sellers_balance!).and_return(nil)
      allow_any_instance_of(Purchase).to receive(:financial_transaction_validation).and_return(nil)

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(2)

      charge_responses = Order::ChargeService.new(order:, params:).perform
      expect(order.purchases.in_progress.count).to eq(2)
      expect(charge_responses.size).to eq(2)
      expect(charge_responses[charge_responses.keys[0]]).to include(success: true, requires_card_action: true, client_secret: anything)
      expect(Order.find_by_secure_external_id(charge_responses[charge_responses.keys[0]][:order][:id], scope: "confirm")).to eq(order)
      expect(charge_responses[charge_responses.keys[1]]).to include(success: true, requires_card_action: true, client_secret: anything)
      expect(Order.find_by_secure_external_id(charge_responses[charge_responses.keys[1]][:order][:id], scope: "confirm")).to eq(order)

      client_secret = charge_responses[charge_responses.keys[0]][:client_secret]
      confirmation_params = { client_secret:, stripe_error: nil }
      responses, _ = Order::ConfirmService.new(order:, params: confirmation_params).perform

      expect(order.purchases.successful.count).to eq(2)
      expect(responses.size).to eq(2)
      expect(responses[responses.keys[0]]).to eq(Purchase.find(responses.keys[0]).purchase_response)
      expect(responses[responses.keys[1]]).to eq(Purchase.find(responses.keys[1]).purchase_response)
    end

    it "returns error responses for all purchases in case of SCA failure" do
      expect(Purchase::ConfirmService).to receive(:new).exactly(2).times.and_call_original

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(2)

      charge_responses = Order::ChargeService.new(order:, params:).perform
      expect(order.purchases.in_progress.count).to eq(2)
      expect(charge_responses.size).to eq(2)
      expect(charge_responses[charge_responses.keys[0]]).to include(success: true, requires_card_action: true, client_secret: anything)
      expect(Order.find_by_secure_external_id(charge_responses[charge_responses.keys[0]][:order][:id], scope: "confirm")).to eq(order)
      expect(charge_responses[charge_responses.keys[1]]).to include(success: true, requires_card_action: true, client_secret: anything)
      expect(Order.find_by_secure_external_id(charge_responses[charge_responses.keys[1]][:order][:id], scope: "confirm")).to eq(order)

      client_secret = charge_responses[charge_responses.keys[0]][:client_secret]
      confirmation_params = { client_secret:, stripe_error: {
        code: "invalid_request_error",
        message: "We are unable to authenticate your payment method."
      }
      }
      responses, _ = Order::ConfirmService.new(order:, params: confirmation_params).perform

      expect(order.purchases.failed.count).to eq(2)
      order.purchases.each { |purchase| expect(responses.fetch(purchase.id)).to include(id: purchase.external_id) }
      expect(responses.size).to eq(2)
      expect(responses[responses.keys[0]]).to include({ success: false, error_message: "We are unable to authenticate your payment method." })
      expect(responses[responses.keys[1]]).to include({ success: false, error_message: "We are unable to authenticate your payment method." })
    end

    it "returns purchase error responses and offer codes in case of SCA failure with offer codes applied" do
      # The once-per-cart allocation breaks ties by permalink; pin them so product_1's line wins.
      product_1.update_column(:unique_permalink, "a_product")
      product_2.update_column(:unique_permalink, "b_product")
      offer_code = create(:offer_code, user: seller, products: [product_1, product_2], once_per_cart: true)
      params[:line_items].each { _1[:discount_code] = offer_code.code }
      params[:line_items].first[:perceived_price_cents] -= 100

      expect(Purchase::ConfirmService).to receive(:new).exactly(2).times.and_call_original

      order, _ = Order::CreateService.new(params:).perform
      expect(order.purchases.in_progress.count).to eq(2)
      expect(order.purchases.order(:id).map(&:offer_code_id)).to eq([offer_code.id, nil])

      charge_responses = Order::ChargeService.new(order:, params:).perform
      expect(order.purchases.in_progress.count).to eq(2)
      expect(charge_responses.size).to eq(2)
      expect(charge_responses[charge_responses.keys[0]]).to include(success: true, requires_card_action: true, client_secret: anything)
      expect(Order.find_by_secure_external_id(charge_responses[charge_responses.keys[0]][:order][:id], scope: "confirm")).to eq(order)
      expect(charge_responses[charge_responses.keys[1]]).to include(success: true, requires_card_action: true, client_secret: anything)
      expect(Order.find_by_secure_external_id(charge_responses[charge_responses.keys[1]][:order][:id], scope: "confirm")).to eq(order)

      client_secret = charge_responses[charge_responses.keys[0]][:client_secret]
      confirmation_params = { client_secret:, stripe_error: {
        code: "invalid_request_error",
        message: "We are unable to authenticate your payment method."
      }
      }
      responses, offer_code_responses = Order::ConfirmService.new(order:, params: confirmation_params).perform

      expect(order.purchases.failed.count).to eq(2)
      expect(responses.size).to eq(2)
      expect(responses[responses.keys[0]]).to include({ success: false, error_message: "We are unable to authenticate your payment method." })
      expect(responses[responses.keys[1]]).to include({ success: false, error_message: "We are unable to authenticate your payment method." })
      expect(offer_code_responses.size).to eq(1)
      expect(offer_code_responses[0][:code]).to eq(offer_code.code)
      expect(offer_code_responses[0][:products].size).to eq(2)
      expect(offer_code_responses[0][:products].keys).to match_array([product_1.unique_permalink, product_2.unique_permalink])
    end

    it "revalidates retry codes for lines outside the persisted order" do
      order = create(:order)
      offer_code = create(:offer_code, user: seller, products: [product_1], once_per_cart: true)
      retry_offer_codes = [{
        code: offer_code.code,
        products: {
          "failed-line" => { permalink: product_1.unique_permalink, quantity: 1 },
        },
      }]

      _, offer_code_responses = Order::ConfirmService.new(order:, params: { retry_offer_codes: }).perform

      expect(offer_code_responses).to contain_exactly(
        hash_including(code: offer_code.code.downcase, products: hash_including(product_1.unique_permalink))
      )

      offer_code.update!(max_purchase_count: 0)
      _, sold_out_responses = Order::ConfirmService.new(order:, params: { retry_offer_codes: }).perform

      expect(sold_out_responses).to be_empty
    end

    it "rejects retry-code payloads above the work limits" do
      order = create(:order)
      too_many_codes = Array.new(Order::OfferCodeRecoveryService::MAX_RETRY_OFFER_CODES + 1) do |index|
        { code: "SAVE#{index}", products: {} }
      end
      too_many_products = [{
        code: "SAVE",
        products: (Order::OfferCodeRecoveryService::MAX_RETRY_OFFER_CODE_PRODUCTS + 1).times.to_h do |index|
          [index.to_s, { permalink: product_1.unique_permalink, quantity: 1 }]
        end,
      }]

      expect(OfferCodeDiscountComputingService).not_to receive(:new)

      _, code_responses = Order::ConfirmService.new(order:, params: { retry_offer_codes: too_many_codes }).perform
      _, product_responses = Order::ConfirmService.new(order:, params: { retry_offer_codes: too_many_products }).perform

      expect(code_responses).to be_empty
      expect(product_responses).to be_empty
    end

    it "accepts one retry code for every product allowed in the cart" do
      candidates = Array.new(Cart::MAX_ALLOWED_CART_PRODUCTS) do |index|
        {
          code: "SAVE#{index}",
          products: {
            index.to_s => { permalink: "product-#{index}", quantity: 1 },
          },
        }
      end

      expect(Order::OfferCodeRecoveryService.sanitize_retry_candidates(candidates).size)
        .to eq(Cart::MAX_ALLOWED_CART_PRODUCTS)
    end

    it "discards malformed retry-code payloads before confirming purchases" do
      order = create(:order)

      expect(Purchase::ConfirmService).not_to receive(:new)
      expect do
        _, responses = Order::ConfirmService.new(order:, params: { retry_offer_codes: ["invalid"] }).perform
        expect(responses).to be_empty
      end.not_to raise_error
    end

    context "when a multi-seller India cart paused at a SetupIntent" do
      let(:india_card) do
        CreditCard.create!(
          charge_processor_id: StripeChargeProcessor.charge_processor_id,
          stripe_customer_id: "cus_confirm_india",
          processor_payment_method_id: "pm_confirm_india",
          stripe_fingerprint: "confirm_india_fingerprint",
          visual: "**** **** **** 4242",
          card_type: CardType::VISA,
          card_country: Compliance::Countries::IND.alpha2,
          expiry_month: 12,
          expiry_year: 2030
        )
      end
      let(:merchant_account) do
        MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) ||
          create(
            :merchant_account,
            user: nil,
            charge_processor_id: StripeChargeProcessor.charge_processor_id,
            charge_processor_merchant_id: nil
          )
      end
      let(:order) { create(:order) }
      let(:charge) { create(:charge, order:, seller:, merchant_account:, stripe_setup_intent_id: "seti_confirm_india") }
      let!(:purchases) do
        [product_1, product_2].map do |product|
          # :purchase stamps a fake stripe_transaction_id; clear it so the group is
          # awaiting_charge_after_setup? (not misclassified as already charged).
          purchase = create(:purchase_in_progress,
                            link: product,
                            seller:,
                            merchant_account:,
                            credit_card: india_card,
                            is_multi_buy: true,
                            processor_setup_intent_id: "seti_confirm_india",
                            stripe_transaction_id: nil)
          charge.purchases << purchase
          order.purchases << purchase
          purchase
        end
      end

      before do
        # Stripe rejects confirming a `processing` intent whose India debit is already
        # scheduled — the setup-charge path must always finalize from a retrieve-only intent.
        allow_any_instance_of(Purchase).to receive(:confirm_charge_intent!)
          .and_raise("confirm_charge_intent! must not be called for setup-charged groups")
        allow_any_instance_of(Purchase).to receive(:increment_sellers_balance!)
        allow_any_instance_of(Purchase).to receive(:financial_transaction_validation)
      end

      context "when the SetupIntent's mandate is still pending" do
        let(:setup_intent) { instance_double(StripeSetupIntent, succeeded?: true, mandate: "mandate_pending") }

        before do
          allow(ChargeProcessor).to receive(:get_setup_intent).and_return(setup_intent)
        end

        it "holds the groups in progress, does not create a charge, and schedules the retry job" do
          allow(ChargeProcessor).to receive(:get_mandate).with(merchant_account, "mandate_pending").and_return(double(status: "pending"))
          expect(Charge::CreateService).not_to receive(:new)

          responses, = Order::ConfirmService.new(order:, params: { buyer_currency_quote: "quote-token" }).perform

          purchases.each do |purchase|
            expect(purchase.reload.purchase_state).to eq("in_progress")
            expect(responses[purchase.id]).to eq(success: true, processing: true, permalink: purchase.link.unique_permalink)
          end
          expect(RetryPendingMandateChargeJob.jobs.size).to eq(1)
          expect(RetryPendingMandateChargeJob.jobs.first["args"]).to eq([order.id, "quote-token"])
        end

        it "charges the groups once the mandate is active" do
          allow(ChargeProcessor).to receive(:get_mandate).and_return(double(status: "active"))
          create_service = instance_double(Charge::CreateService, perform: charge, processor_outcome_unknown: false)
          expect(Charge::CreateService).to receive(:new).once.and_return(create_service)

          Order::ConfirmService.new(order:, params: {}).perform

          expect(RetryPendingMandateChargeJob.jobs).to be_empty
        end

        it "charges anyway when the mandate cannot be read" do
          allow(ChargeProcessor).to receive(:get_mandate).and_raise(ChargeProcessorError)
          create_service = instance_double(Charge::CreateService, perform: charge, processor_outcome_unknown: false)
          expect(Charge::CreateService).to receive(:new).once.and_return(create_service)

          Order::ConfirmService.new(order:, params: {}).perform
        end
      end

      context "when the seller matches the chargeback-ring signal with enforcement on" do
        before do
          # Seeded before the flags so the history itself isn't evaluated.
          ring_product = create(:product, user: seller, price_cents: 2200)
          5.times { |i| create(:purchase, link: ring_product, seller:, card_country: "IN", ip_address: "151.240.1.#{i + 1}") }
          purchases.each { _1.update!(card_country: "IN", ip_address: "151.240.7.7") }
          Feature.activate_user(Purchase::ChargebackRingSignal::FEATURE_FLAG, seller)
          Feature.activate_user(Purchase::ChargebackRingSignal::ENFORCE_FLAG, seller)
          allow(ErrorNotifier).to receive(:notify)
          allow(ChargeProcessor).to receive(:get_setup_intent).and_return(instance_double(StripeSetupIntent, succeeded?: true))
        end

        it "refuses the resumed debit even though the purchases were loaded without their checkout-time verdict" do
          expect(ChargeProcessor).not_to receive(:create_payment_intent_or_charge!)

          responses, = Order::ConfirmService.new(order: Order.find(order.id), params: {}).perform

          purchases.each do |purchase|
            purchase.reload
            expect(purchase).to be_failed
            expect(purchase.error_code).to eq(PurchaseErrorCode::CHARGEBACK_RING_SIGNAL)
            expect(responses[purchase.id][:success]).to eq(false)
          end
        end
      end

      # Checkout ran with the signal on while the seller was below the volume floor, so nothing was
      # recorded at creation; later ring sales cross the floor before the buyer finishes the mandate.
      context "when the seller crosses the ring threshold between checkout and the mandate resume" do
        let(:ring_product) { create(:product, user: seller, price_cents: 2200) }
        let!(:purchases) do
          create(:purchase, link: ring_product, seller:, card_country: "IN", ip_address: "151.240.1.1")
          Feature.activate_user(Purchase::ChargebackRingSignal::FEATURE_FLAG, seller)
          Feature.activate_user(Purchase::ChargebackRingSignal::ENFORCE_FLAG, seller)
          super().each { _1.update!(card_country: "IN", ip_address: "151.240.7.7") }
        end

        before do
          allow(ErrorNotifier).to receive(:notify)
          allow(ChargeProcessor).to receive(:get_setup_intent).and_return(instance_double(StripeSetupIntent, succeeded?: true))
        end

        it "refuses the resumed debit and durably records the new hit and seller containment" do
          2.times { |i| create(:purchase, link: ring_product, seller:, card_country: "IN", ip_address: "151.240.2.#{i + 1}") }
          expect(ChargebackRingSignal.where(seller_id: seller.id)).to be_empty
          expect(seller.reload.payouts_paused_internally?).to be(false)
          travel(Purchase::ChargebackRingSignal::CACHE_TTL + 1.minute)
          expect(ChargeProcessor).not_to receive(:create_payment_intent_or_charge!)

          responses, = Order::ConfirmService.new(order: Order.find(order.id), params: {}).perform

          purchases.each do |purchase|
            purchase.reload
            expect(purchase).to be_failed
            expect(purchase.error_code).to eq(PurchaseErrorCode::CHARGEBACK_RING_SIGNAL)
            expect(responses[purchase.id][:success]).to eq(false)
          end
          rows = ChargebackRingSignal.where(seller_id: seller.id)
          expect(rows.pluck(:decision)).to eq(["blocked"])
          expect(rows.pluck(:purchase_id)).to all(be_in(purchases.map(&:id)))
          seller.reload
          expect(seller.payouts_paused_for_chargeback_ring_signal?).to be(true)
          expect(seller.flagged_for_fraud?).to be(true)
        end
      end

      it "creates one combined off-session charge and reports the group's processing debit as pending" do
        setup_intent = instance_double(StripeSetupIntent, succeeded?: true)
        expect(ChargeProcessor).to receive(:get_setup_intent).with(merchant_account, "seti_confirm_india").once.and_return(setup_intent)
        charge_intent = StripeChargeIntent.new(
          payment_intent: Stripe::PaymentIntent.construct_from(id: "pi_confirm_india", status: StripeIntentStatus::PROCESSING)
        )
        captured_kwargs = nil
        create_service = instance_double(Charge::CreateService)
        expect(Charge::CreateService).to receive(:new).once do |**kwargs|
          captured_kwargs = kwargs
          create_service
        end
        allow(create_service).to receive(:perform) do
          charge.charge_intent = charge_intent
          charge
        end
        expect(Purchase::FinalizeConfirmedChargeService).to receive(:new).twice.and_call_original

        responses, = Order::ConfirmService.new(order:, params: { buyer_currency_quote: "quote-token" }).perform

        expect(captured_kwargs[:purchases]).to match_array(order.purchases.to_a)
        expect(captured_kwargs[:off_session]).to eq(true)
        expect(captured_kwargs[:setup_future_charges]).to eq(false)
        expect(captured_kwargs[:mandate_options]).to be_nil
        # The pause happened before the group's original charge, so the resume charge is the
        # first (and only) one that can lock the checkout's buyer-currency quote.
        expect(captured_kwargs[:params]).to eq(buyer_currency_quote: "quote-token", setup_confirmed_resume: true)
        expect(captured_kwargs[:amount_cents]).to eq(order.purchases.sum(&:total_transaction_cents))
        expect(captured_kwargs[:merchant_account]).to eq(merchant_account)
        # Built via CreditCard#to_chargeable: a real StripeChargeableCreditCard must carry the
        # confirmed SetupIntent into the charge, which is what resolves the e-mandate.
        expect(captured_kwargs[:chargeable]).to be_a(Chargeable)
        expect(captured_kwargs[:chargeable].stripe_setup_intent_id).to eq("seti_confirm_india")

        purchases.each do |purchase|
          purchase.reload
          expect(purchase.processor_payment_intent.intent_id).to eq("pi_confirm_india")
          # The debit stays scheduled at Stripe for up to 26h; the purchase must not be marked
          # successful (or failed) until the payment_intent webhooks resolve it.
          expect(purchase.purchase_state).to eq("in_progress")
          expect(purchase.stripe_status).to eq(StripeIntentStatus::PROCESSING)
          expect(responses[purchase.id]).to eq(success: true, processing: true, permalink: purchase.link.unique_permalink)
        end
        expect(india_card.reload.stripe_payment_intent_id).to eq("pi_confirm_india")
        # The buyer may never retry the confirm; client_confirmed is what routes the intent's
        # payment_intent.succeeded / payment_failed webhooks into the async finalize/fail rails.
        expect(charge.reload.client_confirmed?).to be(true)
      end

      it "finalizes each purchase through FinalizeConfirmedChargeService when the charge succeeds synchronously" do
        setup_intent = instance_double(StripeSetupIntent, succeeded?: true)
        allow(ChargeProcessor).to receive(:get_setup_intent).and_return(setup_intent)
        stripe_charge = instance_double(StripeCharge)
        allow_any_instance_of(StripeChargeProcessor).to receive(:get_charge).with("ch_confirm_india", merchant_account: nil).and_return(stripe_charge)
        created_charge_intent = StripeChargeIntent.new(
          payment_intent: Stripe::PaymentIntent.construct_from(
            id: "pi_confirm_india",
            status: StripeIntentStatus::SUCCESS,
            latest_charge: "ch_confirm_india"
          )
        )
        create_service = instance_double(Charge::CreateService)
        allow(Charge::CreateService).to receive(:new).and_return(create_service)
        allow(create_service).to receive(:perform) do
          charge.charge_intent = created_charge_intent
          charge
        end
        finalized_purchase_ids = []
        allow(Purchase::FinalizeConfirmedChargeService).to receive(:new) do |purchase:, charge_intent:|
          expect(charge_intent).to eq(created_charge_intent)
          finalized_purchase_ids << purchase.id
          instance_double(Purchase::FinalizeConfirmedChargeService, perform: nil)
        end

        responses, = Order::ConfirmService.new(order:, params: {}).perform

        expect(finalized_purchase_ids).to match_array(purchases.map(&:id))
        purchases.each do |purchase|
          expect(purchase.reload.processor_payment_intent.intent_id).to eq("pi_confirm_india")
          expect(responses[purchase.id]).to eq(purchase.purchase_response)
        end
      end

      it "charges a Stripe Connect group with the SetupIntent's connected-account payment method instead of cloning a new one" do
        connect_account = create(:merchant_account_stripe_connect, user: seller)
        purchases.each { |purchase| purchase.update!(merchant_account: connect_account) }
        setup_intent = instance_double(StripeSetupIntent, succeeded?: true, payment_method_id: "pm_on_connect_account")
        expect(ChargeProcessor).to receive(:get_setup_intent).with(connect_account, "seti_confirm_india").once.and_return(setup_intent)
        allow(Stripe::SetupIntent).to receive(:retrieve).and_return(
          Stripe::SetupIntent.construct_from(id: "seti_confirm_india", payment_method: "pm_on_connect_account")
        )
        allow(Stripe::PaymentMethod).to receive(:retrieve).and_return(
          Stripe::PaymentMethod.construct_from(id: "pm_on_connect_account", customer: "cus_on_connect")
        )
        # The mandate is bound to the payment method the SetupIntent was confirmed with; a
        # fresh clone would be a different, mandate-less method.
        expect(Stripe::PaymentMethod).not_to receive(:create)
        charge_intent = StripeChargeIntent.new(
          payment_intent: Stripe::PaymentIntent.construct_from(id: "pi_confirm_india", status: StripeIntentStatus::PROCESSING)
        )
        captured_kwargs = nil
        create_service = instance_double(Charge::CreateService)
        allow(Charge::CreateService).to receive(:new) do |**kwargs|
          captured_kwargs = kwargs
          create_service
        end
        allow(create_service).to receive(:perform) do
          charge.charge_intent = charge_intent
          charge
        end

        responses, = Order::ConfirmService.new(order:, params: {}).perform

        stripe_chargeable = captured_kwargs[:chargeable].get_chargeable_for(StripeChargeProcessor.charge_processor_id)
        expect(stripe_chargeable.stripe_charge_params).to eq(payment_method: "pm_on_connect_account", customer: "cus_on_connect")
        purchases.each do |purchase|
          expect(responses[purchase.id]).to eq(success: true, processing: true, permalink: purchase.link.unique_permalink)
        end
      end

      it "finalizes an already-charged group from a retrieved intent instead of re-confirming it" do
        purchases.each do |purchase|
          purchase.create_processor_payment_intent!(intent_id: "pi_confirm_india")
          purchase.update!(stripe_status: StripeIntentStatus::PROCESSING)
        end
        charge_intent = StripeChargeIntent.new(
          payment_intent: Stripe::PaymentIntent.construct_from(id: "pi_confirm_india", status: StripeIntentStatus::PROCESSING)
        )
        expect(ChargeProcessor).to receive(:get_charge_intent).with(merchant_account, "pi_confirm_india").once.and_return(charge_intent)
        expect(ChargeProcessor).not_to receive(:get_setup_intent)
        expect(Charge::CreateService).not_to receive(:new)

        responses, = Order::ConfirmService.new(order:, params: {}).perform

        purchases.each do |purchase|
          expect(purchase.reload.purchase_state).to eq("in_progress")
          expect(responses[purchase.id]).to eq(success: true, processing: true, permalink: purchase.link.unique_permalink)
        end
      end

      it "finalizes an immediately-charged processing group with no SetupIntent pause from a retrieved intent" do
        # A saved-mandate card is charged synchronously inside Order::ChargeService, which
        # records the intent and stripe_status but never sets processor_setup_intent_id. A later
        # confirm on the same order must not hand these purchases to Purchase::ConfirmService,
        # which would re-confirm the processing intent Stripe already scheduled the debit for.
        purchases.each do |purchase|
          purchase.create_processor_payment_intent!(intent_id: "pi_confirm_india")
          purchase.update!(processor_setup_intent_id: nil, stripe_status: StripeIntentStatus::PROCESSING)
        end
        charge_intent = StripeChargeIntent.new(
          payment_intent: Stripe::PaymentIntent.construct_from(id: "pi_confirm_india", status: StripeIntentStatus::PROCESSING)
        )
        expect(ChargeProcessor).to receive(:get_charge_intent).with(merchant_account, "pi_confirm_india").once.and_return(charge_intent)
        expect(Charge::CreateService).not_to receive(:new)

        responses, = Order::ConfirmService.new(order:, params: {}).perform

        purchases.each do |purchase|
          expect(purchase.reload.purchase_state).to eq("in_progress")
          expect(responses[purchase.id]).to eq(success: true, processing: true, permalink: purchase.link.unique_permalink)
        end
      end

      it "reloads the whole group when a concurrent confirm finalized it before the lock was acquired" do
        # The loaded group is stale: another request charged and finalized these purchases
        # between load and lock. Without reloading the siblings, Purchase::ConfirmService's
        # setup-only guard fails purchases whose money already moved.
        order.purchases.load
        purchases.each do |purchase|
          Purchase.find(purchase.id).update_columns(purchase_state: "successful", stripe_transaction_id: "ch_confirm_india")
        end
        expect(ChargeProcessor).not_to receive(:get_setup_intent)
        expect(ChargeProcessor).not_to receive(:get_charge_intent)
        expect(Charge::CreateService).not_to receive(:new)

        responses, = Order::ConfirmService.new(order:, params: {}).perform

        purchases.each do |purchase|
          expect(purchase.reload.purchase_state).to eq("successful")
          expect(responses[purchase.id]).to eq(purchase.purchase_response)
        end
      end

      it "fails the group without charging when the SetupIntent did not succeed" do
        setup_intent = instance_double(StripeSetupIntent, succeeded?: false, requires_action?: false)
        allow(ChargeProcessor).to receive(:get_setup_intent).and_return(setup_intent)
        expect(Charge::CreateService).not_to receive(:new)

        responses, = Order::ConfirmService.new(order:, params: {}).perform

        purchases.each do |purchase|
          expect(purchase.reload.purchase_state).to eq("failed")
        end
        expect(responses.values).to all(
          include(success: false, error_message: "We couldn't authorize your card for this payment. Please try again or use a different payment method.")
        )
      end

      it "returns requires_card_setup for groups whose SetupIntent still requires action" do
        still_pending = instance_double(
          StripeSetupIntent,
          succeeded?: false,
          requires_action?: true,
          client_secret: "seti_confirm_india_secret_abc"
        )
        allow(ChargeProcessor).to receive(:get_setup_intent).and_return(still_pending)
        expect(Charge::CreateService).not_to receive(:new)

        responses, = Order::ConfirmService.new(order:, params: {}).perform

        purchases.each do |purchase|
          expect(purchase.reload.purchase_state).to eq("in_progress")
          expect(responses[purchase.id]).to include(
            success: true,
            requires_card_setup: true,
            client_secret: "seti_confirm_india_secret_abc",
            intent_id: "seti_confirm_india",
            intent_type: "setup"
          )
        end
      end

      it "does not finalize a paid purchase whose group charge could not be created" do
        setup_intent = instance_double(StripeSetupIntent, succeeded?: true)
        allow(ChargeProcessor).to receive(:get_setup_intent).and_return(setup_intent)
        # A definitive rescued outcome (Stripe rejected the request as malformed): no intent was
        # created, so Charge::CreateService leaves processor_outcome_unknown false and returns the
        # charge with buyer-facing errors on each purchase.
        create_service = instance_double(Charge::CreateService, processor_outcome_unknown: false)
        charged_purchases = nil
        allow(Charge::CreateService).to receive(:new) do |**kwargs|
          charged_purchases = kwargs[:purchases]
          create_service
        end
        allow(create_service).to receive(:perform) do
          charged_purchases.each do |purchase|
            purchase.errors.add(:base, "There is a temporary problem, please try again (your card was not charged).")
            purchase.error_code = PurchaseErrorCode::PROCESSOR_INVALID_REQUEST
          end
          charge.charge_intent = nil
          charge
        end

        responses, = Order::ConfirmService.new(order:, params: {}).perform

        purchases.each do |purchase|
          expect(purchase.reload.purchase_state).to eq("failed")
          expect(purchase.processor_payment_intent).to be_nil
        end
        expect(responses.values).to all(include(success: false))
        # No intent exists for webhooks to resolve, so the charge must not be flagged for
        # the async client-confirm finalize rails.
        expect(charge.reload.client_confirmed?).to be(false)
      end

      it "does not charge when the browser reported a card authentication error" do
        expect(ChargeProcessor).not_to receive(:get_setup_intent)
        expect(Charge::CreateService).not_to receive(:new)

        confirmation_params = {
          stripe_error: {
            code: "invalid_request_error",
            message: "We are unable to authenticate your payment method."
          }
        }
        responses, = Order::ConfirmService.new(order:, params: confirmation_params).perform

        purchases.each do |purchase|
          expect(purchase.reload.purchase_state).to eq("failed")
        end
        expect(responses.values).to all(include(success: false))
      end
    end
  end
end
