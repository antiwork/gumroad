# frozen_string_literal: true

require "spec_helper"

describe Charge::Disputable, :vcr do
  include_context "without the weekend window extension"

  let(:stripe_purchase) do
    create(:purchase,
           charge_processor_id: StripeChargeProcessor.charge_processor_id,
           stripe_transaction_id: "ch_12345",
           total_transaction_cents: 10_00,
           succeeded_at: Date.new(2024, 2, 27))
  end

  let(:paypal_purchase) do
    create(:purchase,
           charge_processor_id: PaypalChargeProcessor.charge_processor_id,
           stripe_transaction_id: "pp_12345",
           total_transaction_cents: 20_00,
           succeeded_at: Date.new(2024, 2, 28))
  end

  let(:braintree_purchase) do
    create(:purchase,
           charge_processor_id: BraintreeChargeProcessor.charge_processor_id,
           stripe_transaction_id: "bt_12345",
           total_transaction_cents: 30_00,
           succeeded_at: Date.new(2024, 2, 29))
  end

  let(:stripe_charge) do
    create(:charge,
           processor: StripeChargeProcessor.charge_processor_id,
           processor_transaction_id: "ch_12345",
           amount_cents: 10_00)
  end

  let(:paypal_charge) do
    create(:charge,
           processor: PaypalChargeProcessor.charge_processor_id,
           processor_transaction_id: "pp_12345",
           amount_cents: 20_00)
  end

  let(:braintree_charge) do
    create(:charge,
           processor: BraintreeChargeProcessor.charge_processor_id,
           processor_transaction_id: "bt_12345",
           amount_cents: 30_00)
  end

  describe "#charge_processor" do
    it "returns the charge processor id of the purchase" do
      expect(stripe_purchase.charge_processor).to eq("stripe")
      expect(paypal_purchase.charge_processor).to eq("paypal")
      expect(braintree_purchase.charge_processor).to eq("braintree")
    end

    it "returns the processor of the charge" do
      expect(stripe_charge.charge_processor).to eq("stripe")
      expect(paypal_charge.charge_processor).to eq("paypal")
      expect(braintree_charge.charge_processor).to eq("braintree")
    end
  end

  describe "#charge_processor_transaction_id" do
    it "returns the Stripe/PayPal transaction id of the purchase" do
      expect(stripe_purchase.charge_processor_transaction_id).to eq("ch_12345")
      expect(paypal_purchase.charge_processor_transaction_id).to eq("pp_12345")
      expect(braintree_purchase.charge_processor_transaction_id).to eq("bt_12345")
    end

    it "returns the Stripe/PayPal transaction id of the charge" do
      expect(stripe_charge.charge_processor_transaction_id).to eq("ch_12345")
      expect(paypal_charge.charge_processor_transaction_id).to eq("pp_12345")
      expect(braintree_charge.charge_processor_transaction_id).to eq("bt_12345")
    end

    context "when the Charge has no processor_transaction_id" do
      let(:charge_without_processor_txn) do
        create(:charge,
               processor: StripeChargeProcessor.charge_processor_id,
               processor_transaction_id: nil)
      end

      it "falls back to the single underlying purchase's stripe_transaction_id" do
        charge_without_processor_txn.purchases << stripe_purchase
        expect(charge_without_processor_txn.charge_processor_transaction_id).to eq("ch_12345")
      end

      it "returns nil when multiple underlying purchases are present" do
        charge_without_processor_txn.purchases << stripe_purchase
        charge_without_processor_txn.purchases << create(:purchase, stripe_transaction_id: "ch_67890")
        expect(charge_without_processor_txn.charge_processor_transaction_id).to be_nil
      end
    end
  end

  describe "#purchase_for_dispute_evidence" do
    it "returns the purchase object itself" do
      expect(stripe_purchase.purchase_for_dispute_evidence).to eq(stripe_purchase)
      expect(paypal_purchase.purchase_for_dispute_evidence).to eq(paypal_purchase)
      expect(braintree_purchase.purchase_for_dispute_evidence).to eq(braintree_purchase)
    end

    describe "for a Charge" do
      let!(:charge) { create(:charge) }

      context "includes a subscription purchase with a refund policy" do
        before do
          membership_product = create(:membership_product)
          @membership_purchase_with_refund_policy = create(:membership_purchase, total_transaction_cents: 10_00, link: membership_product)
          @membership_purchase_with_refund_policy.create_purchase_refund_policy!(title: ProductRefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS[30], max_refund_period_in_days: 30)
          product = create(:product)
          regular_purchase = create(:purchase, total_transaction_cents: 150_00, link: product)
          regular_purchase.create_purchase_refund_policy!(title: ProductRefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS[30], max_refund_period_in_days: 30)

          charge.purchases << create(:membership_purchase, total_transaction_cents: 100_00)
          charge.purchases << @membership_purchase_with_refund_policy
          charge.purchases << regular_purchase
        end

        it "returns it" do
          expect(charge.purchase_for_dispute_evidence).to eq @membership_purchase_with_refund_policy
        end

        it "returns the purchase with highest total amount if there are multiple" do
          membership_product = create(:membership_product)
          membership_purchase_with_refund_policy = create(:membership_purchase, total_transaction_cents: 15_00, link: membership_product)
          membership_purchase_with_refund_policy.create_purchase_refund_policy!(title: ProductRefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS[30], max_refund_period_in_days: 30)
          charge.purchases << membership_purchase_with_refund_policy

          expect(charge.purchase_for_dispute_evidence).to eq membership_purchase_with_refund_policy
        end
      end

      context "includes a regular purchase with a refund policy" do
        before do
          product = create(:product)
          @regular_purchase_with_refund_policy = create(:purchase, total_transaction_cents: 10_00, link: product)
          @regular_purchase_with_refund_policy.create_purchase_refund_policy!(title: ProductRefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS[30], max_refund_period_in_days: 30)

          charge.purchases << create(:purchase, total_transaction_cents: 100_00, link: product)
          charge.purchases << @regular_purchase_with_refund_policy
        end

        it "returns it if dispute reason is not subscription canceled" do
          expect(charge.purchase_for_dispute_evidence).to eq @regular_purchase_with_refund_policy
        end

        it "returns the purchase with highest total amount if there are multiple" do
          product = create(:product)
          regular_purchase_with_refund_policy = create(:purchase, total_transaction_cents: 15_00, link: product)
          regular_purchase_with_refund_policy.create_purchase_refund_policy!(title: ProductRefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS[30], max_refund_period_in_days: 30)
          charge.purchases << regular_purchase_with_refund_policy

          expect(charge.purchase_for_dispute_evidence).to eq regular_purchase_with_refund_policy
        end
      end

      context "includes a subscription purchase without a refund policy" do
        before do
          create(:dispute_on_charge, charge:, reason: Dispute::REASON_SUBSCRIPTION_CANCELED)
          @membership_purchase = create(:membership_purchase, total_transaction_cents: 10_00)
          charge.purchases << @membership_purchase
          regular_purchase_with_refund_policy = create(:purchase, total_transaction_cents: 100_00)
          regular_purchase_with_refund_policy.create_purchase_refund_policy!(title: ProductRefundPolicy::ALLOWED_REFUND_PERIODS_IN_DAYS[30], max_refund_period_in_days: 30)
          charge.purchases << regular_purchase_with_refund_policy
        end

        it "returns it if dispute reason is subscription canceled" do
          expect(charge.purchase_for_dispute_evidence).to eq @membership_purchase
        end

        it "returns it if PayPal's dispute reason is a canceled recurring payment" do
          charge.dispute.update!(reason: "CANCELED_RECURRING_BILLING")

          expect(charge.purchase_for_dispute_evidence).to eq @membership_purchase
        end

        it "returns the purchase with highest total amount if there are multiple" do
          membership_purchase = create(:membership_purchase, total_transaction_cents: 15_00)
          charge.purchases << membership_purchase

          expect(charge.purchase_for_dispute_evidence).to eq membership_purchase
        end
      end

      context "includes a regular purchase without a refund policy" do
        before do
          @regular_purchase = create(:purchase, total_transaction_cents: 15_00)
          charge.purchases << @regular_purchase
          charge.purchases << create(:purchase, total_transaction_cents: 10_00)
        end

        it "returns the purchase with highest total amount if there are multiple" do
          expect(charge.purchase_for_dispute_evidence).to eq @regular_purchase
        end
      end

      context "when two purchases tie at the highest amount" do
        before do
          @first = create(:purchase, total_transaction_cents: 15_00)
          @second = create(:purchase, total_transaction_cents: 15_00)
          charge.purchases << @second
          charge.purchases << @first
        end

        # Both orders are asserted against the SAME expected row, because that is the property:
        # `disputed_purchases` comes off an unordered `purchases.to_a`, so whichever order MySQL
        # happens to return must not change which purchase's facts go to the card network.
        [:as_inserted, :reversed].each do |ordering|
          it "resolves to the lowest id at the maximum (#{ordering})" do
            constituents = [@second, @first]
            constituents = constituents.reverse if ordering == :reversed
            subject_charge = Charge.find(charge.id)
            allow(subject_charge).to receive(:disputed_purchases).and_return(constituents)

            expect(subject_charge.purchase_for_dispute_evidence).to eq [@first, @second].min_by(&:id)
          end
        end
      end
    end
  end

  describe "#first_product_without_refund_policy" do
    it "returns the product associated with the purchase object" do
      expect(stripe_purchase.first_product_without_refund_policy).to eq(stripe_purchase.link)
      expect(paypal_purchase.first_product_without_refund_policy).to eq(paypal_purchase.link)
      expect(braintree_purchase.first_product_without_refund_policy).to eq(braintree_purchase.link)
    end

    describe "for a Charge" do
      it "returns a purchase that does not have a refund policy" do
        charge = create(:charge)

        purchase_with_refund_policy = create(:purchase)
        create(:product_refund_policy, seller: purchase_with_refund_policy.seller, product: purchase_with_refund_policy.link)
        purchase_with_refund_policy.link.update!(product_refund_policy_enabled: true)

        purchase_without_refund_policy = create(:purchase, link: create(:product, user: purchase_with_refund_policy.seller))

        charge.purchases << purchase_without_refund_policy
        charge.purchases << purchase_with_refund_policy

        expect(charge.first_product_without_refund_policy).to eq(purchase_without_refund_policy.link)
      end
    end
  end

  describe "#disputed_amount_cents" do
    it "returns the total transaction cents of the purchase" do
      expect(stripe_purchase.disputed_amount_cents).to eq(10_00)
      expect(paypal_purchase.disputed_amount_cents).to eq(20_00)
      expect(braintree_purchase.disputed_amount_cents).to eq(30_00)
    end

    it "returns the amount_cents of the Charge" do
      expect(stripe_charge.disputed_amount_cents).to eq(10_00)
      expect(paypal_charge.disputed_amount_cents).to eq(20_00)
      expect(braintree_charge.disputed_amount_cents).to eq(30_00)
    end
  end

  describe "#formatted_disputed_amount" do
    it "returns the total transaction cents of the purchase" do
      expect(stripe_purchase.formatted_disputed_amount).to eq("$10")
      expect(paypal_purchase.formatted_disputed_amount).to eq("$20")
      expect(braintree_purchase.formatted_disputed_amount).to eq("$30")
    end

    it "returns the amount_cents of the Charge" do
      expect(stripe_charge.formatted_disputed_amount).to eq("$10")
      expect(paypal_charge.formatted_disputed_amount).to eq("$20")
      expect(braintree_charge.formatted_disputed_amount).to eq("$30")
    end

    # gumroad-private#1328 A5. The card network and the issuing bank hold the transaction in the
    # currency the buyer was charged, as does the buyer's own statement. Submitting only our
    # canonical USD figure invites a reviewer to read the amounts as mismatched, in a document
    # whose whole purpose is winning the money back.
    context "for a buyer-currency presentment charge" do
      it "leads with the presentment amount and keeps the canonical figure alongside it" do
        create(:purchase_presentment,
               purchase: stripe_purchase,
               presentment_currency: Currency::CAD,
               presentment_price_cents: 13_50,
               presentment_gumroad_tax_cents: 0,
               presentment_total_cents: 13_50)
        stripe_purchase.association(:purchase_presentment).reset

        expect(stripe_purchase.formatted_disputed_amount).to eq("CAD$13.50 ($10)")
      end

      it "uses the charge's own presentment snapshot for a combined charge" do
        create(:charge_presentment,
               charge: stripe_charge,
               presentment_currency: Currency::EUR,
               presentment_total_cents: 9_25)
        stripe_charge.association(:charge_presentment).reset

        expect(stripe_charge.formatted_disputed_amount).to eq("€9.25 ($10)")
      end

      it "falls back to the canonical amount when there is no presentment snapshot" do
        expect(stripe_purchase.formatted_disputed_amount).to eq("$10")
      end
    end
  end

  describe "#formatted_processor_dispute_amount" do
    it "is nil when the processor's amount is unrecorded or is the sale's own" do
      expect(stripe_purchase.formatted_processor_dispute_amount).to be_nil

      create(:dispute, purchase: stripe_purchase, processor_amount_cents: 10_00, processor_currency: Currency::USD)
      expect(stripe_purchase.reload.formatted_processor_dispute_amount).to be_nil
    end

    it "returns the amount of a partial dispute" do
      create(:dispute, purchase: stripe_purchase, processor_amount_cents: 4_00, processor_currency: Currency::USD)

      expect(stripe_purchase.reload.formatted_processor_dispute_amount).to eq("$4")
    end

    it "leads with the presentment amount, like the sale's own" do
      create(:purchase_presentment,
             purchase: stripe_purchase,
             presentment_currency: Currency::CAD,
             presentment_price_cents: 13_50,
             presentment_gumroad_tax_cents: 0,
             presentment_total_cents: 13_50)
      create(:dispute, purchase: stripe_purchase, processor_amount_cents: 6_75, processor_currency: Currency::CAD)

      expect(stripe_purchase.reload.formatted_processor_dispute_amount).to eq("CAD$6.75 ($5)")
    end
  end

  describe "#customer_email" do
    it "returns the email of the Purchase" do
      expect(stripe_purchase.customer_email).to eq(stripe_purchase.email)
      expect(paypal_purchase.customer_email).to eq(paypal_purchase.email)
      expect(braintree_purchase.customer_email).to eq(braintree_purchase.email)
    end

    it "returns the email of the Purchase selected for dispute evidence for a Charge" do
      stripe_charge.purchases << stripe_purchase
      expect(stripe_charge.customer_email).to eq(stripe_purchase.email)

      paypal_charge.purchases << paypal_purchase
      expect(paypal_charge.customer_email).to eq(paypal_purchase.email)

      braintree_charge.purchases << braintree_purchase
      expect(braintree_charge.customer_email).to eq(braintree_purchase.email)
    end
  end

  describe "#disputed_purchases" do
    it "returns an array containing the purchase object" do
      expect(stripe_purchase.disputed_purchases).to eq([stripe_purchase])
      expect(paypal_purchase.disputed_purchases).to eq([paypal_purchase])
      expect(braintree_purchase.disputed_purchases).to eq([braintree_purchase])
    end
  end

  describe "#dispute_balance_date" do
    it "returns the succeeded date of the purchase" do
      expect(stripe_purchase.dispute_balance_date).to eq(Date.new(2024, 2, 27))
      expect(paypal_purchase.dispute_balance_date).to eq(Date.new(2024, 2, 28))
      expect(braintree_purchase.dispute_balance_date).to eq(Date.new(2024, 2, 29))
    end
  end

  describe "handles dispute events" do
    describe "dispute formalized" do
      let(:initial_balance) { 200 }
      let(:seller) { create(:user, unpaid_balance_cents: initial_balance) }
      let(:product) { create(:product, user: seller) }
      let!(:purchase) do
        create(:purchase, link: product, seller: product.user, stripe_transaction_id: "ch_zitkxbhds3zqlt", price_cents: 100,
                          total_transaction_cents: 100, fee_cents: 30)
      end
      let(:event) { build(:charge_event_dispute_formalized, charge_id: "ch_zitkxbhds3zqlt") }

      before do
        sample_image = File.read(Rails.root.join("spec", "support", "fixtures", "test-small.jpg"))
        allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform).with(purchase).and_return(sample_image)
      end

      it "doesn't deduct Gumroad fees from the seller's balance" do
        Purchase.handle_charge_event(event)
        purchase.reload
        seller.reload
        expect(seller.unpaid_balance_cents).to eq initial_balance - purchase.payment_cents
        expect(FightDisputeJob).to have_enqueued_sidekiq_job(purchase.dispute.id)
      end

      it "records the amount the processor disputed, which need not be the sale's" do
        event.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, -40)

        Purchase.handle_charge_event(event)

        expect(purchase.reload.dispute).to have_attributes(processor_amount_cents: 40, processor_currency: Currency::USD)
      end

      context "when the product is a subscription" do
        let(:product) { create(:subscription_product, user: seller) }
        let!(:purchase) do
          subscription = create(:subscription, link: product, cancelled_at: nil)
          purchase = create(:purchase, link: product, is_original_subscription_purchase: true, subscription:, stripe_transaction_id: "ch_zitkxbhds3zqlt")
          purchase.update(is_original_subscription_purchase: true, subscription:)
          purchase
        end

        it "cancels the subscription if the product is a subscription" do
          Purchase.handle_charge_event(event)
          purchase.reload
          expect(purchase.subscription.cancelled_at).to_not be(nil)
          expect(FightDisputeJob).to have_enqueued_sidekiq_job(purchase.dispute.id)
        end

        context "when the seller has since converted the product away from a membership" do
          before do
            # A seller can turn a membership product into a one-off product after the sale.
            # The subscription bought under the old type is still live and still billing, so
            # the chargeback must still cancel it.
            product.is_recurring_billing = false
            product.native_type = Link::NATIVE_TYPE_COURSE
            product.save!(validate: false)
          end

          it "still cancels the subscription" do
            Purchase.handle_charge_event(event)

            expect(purchase.reload.subscription.cancelled_at).to be_present
          end
        end
      end

      context "when the purchase is an installment plan" do
        let(:product) { create(:product, :with_installment_plan, user: seller) }
        let!(:purchase) do
          subscription = create(:subscription, link: product, is_installment_plan: true, cancelled_at: nil)
          purchase = create(:purchase, link: product, stripe_transaction_id: "ch_zitkxbhds3zqlt")
          purchase.update!(is_original_subscription_purchase: true, subscription:)
          purchase
        end

        # The model rejects a by_buyer cancel on an installment plan, so cancelling here would
        # raise mid-side-effects and strand the payout pause and dispute evidence on every retry.
        it "leaves the plan alone and still runs the rest of the side effects" do
          expect { Purchase.handle_charge_event(event) }.to_not raise_error

          expect(purchase.reload.subscription.cancelled_at).to be_nil
          expect(purchase.chargeback_date).to be_present
          expect(FightDisputeJob).to have_enqueued_sidekiq_job(purchase.dispute.id)
        end
      end

      it "sends emails to admin, creator, and customer" do
        mail = double("mail")
        expect(mail).to receive(:deliver_later).exactly(3).times
        expect(AdminMailer).to receive(:chargeback_notify).and_return(mail)
        expect(ContactingCreatorMailer).to receive(:chargeback_notice).and_return(mail)
        expect(CustomerLowPriorityMailer).to receive(:chargeback_notice_to_customer).and_return(mail)
        Purchase.handle_charge_event(event)
        expect(FightDisputeJob).to have_enqueued_sidekiq_job(purchase.dispute.id)
      end

      it "enqueues the post to ping job for 'dispute' resource" do
        Purchase.handle_charge_event(event)
        expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(purchase.id, nil, ResourceSubscription::DISPUTE_RESOURCE_NAME)
        expect(FightDisputeJob).to have_enqueued_sidekiq_job(purchase.dispute.id)
      end

      it "does not enqueue the PayPal delivery record job for a Stripe dispute" do
        Purchase.handle_charge_event(event)

        expect(SubmitPaypalDisputeEvidenceJob.jobs).to be_empty
      end

      context "when the purchase was made with PayPal Connect" do
        before { purchase.update_columns(charge_processor_id: PaypalChargeProcessor.charge_processor_id) }

        it "opens the seller's evidence window when we may respond for them" do
          allow_any_instance_of(PaypalDisputeCase).to receive(:can_respond?).and_return(true)
          Purchase.handle_charge_event(event)

          expect(purchase.reload.dispute.dispute_evidence.seller_contacted_at).to be_present
        end

        it "leaves the dispute to the seller when we may not respond for them" do
          allow_any_instance_of(PaypalDisputeCase).to receive(:can_respond?).and_return(false)
          Purchase.handle_charge_event(event)

          expect(purchase.reload.dispute.dispute_evidence).to be_nil
        end

        it "records no processor amount" do
          Purchase.handle_charge_event(event)

          expect(purchase.reload.dispute.processor_amount_cents).to be_nil
        end

        it "enqueues the PayPal delivery record job 10 minutes and 7 days out, once per delivery" do
          Purchase.handle_charge_event(event)

          dispute_id = purchase.reload.dispute.id
          expect(SubmitPaypalDisputeEvidenceJob.jobs.map { |j| j["args"] }).to eq([[dispute_id], [dispute_id]])
          delays = SubmitPaypalDisputeEvidenceJob.jobs.map { |j| j["at"] - Time.current.to_f }
          expect(delays).to contain_exactly(be_within(60).of(600), be_within(60).of(604_800))

          Purchase.handle_charge_event(event)
          expect(SubmitPaypalDisputeEvidenceJob.jobs.size).to eq 2
        end
      end

      it "checks the seller's payout gate" do
        expect_any_instance_of(Purchase).to receive(:pause_payouts_for_seller_based_on_chargeback_rate!)
        Purchase.handle_charge_event(event)
        expect(FightDisputeJob).to have_enqueued_sidekiq_job(purchase.dispute.id)
      end

      context "when the charge covers several purchases" do
        let!(:charge) do
          charge = create(:charge,
                          seller:,
                          processor: StripeChargeProcessor.charge_processor_id,
                          processor_transaction_id: "ch_zitkxbhds3zqlt",
                          amount_cents: 10_00)
          charge.purchases << create(:purchase, link: create(:product, user: seller), total_transaction_cents: 2_50)
          charge.purchases << create(:purchase, link: create(:product, user: seller), total_transaction_cents: 5_00)
          charge
        end

        before do
          # The evidence receipt renders for whichever purchase the charge selects, not the
          # outer stub's single purchase.
          allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform)
            .and_return(File.read(Rails.root.join("spec", "support", "fixtures", "test-small.jpg")))
        end

        it "checks the seller once, after the whole charge is marked charged back" do
          marked_when_checked = []
          # Below the pause threshold: an above-threshold rate pauses the seller, and a later
          # check would short-circuit on the pause source instead of reading the ratio.
          allow_any_instance_of(User).to receive(:lost_chargebacks_for_payout_gate) do
            marked_when_checked << charge.purchases.reload.count { _1.chargeback_date.present? }
            { volume: "0.5%", count: "0.5%" }
          end

          Purchase.handle_charge_event(event)

          expect(marked_when_checked).to eq([2])
        end

        it "checks the seller once when a purchase's side effects raise partway" do
          checks = 0
          allow_any_instance_of(Purchase).to receive(:pause_payouts_for_seller_based_on_chargeback_rate!).and_wrap_original do |original|
            checks += 1
            original.call
          end
          allow_any_instance_of(User).to receive(:lost_chargebacks_for_payout_gate).and_return({ volume: "0.5%", count: "0.5%" })
          allow_any_instance_of(Purchase).to receive(:mark_product_purchases_as_chargedback!).and_raise("marking failed")

          expect { Purchase.handle_charge_event(event) }.to raise_error("marking failed")
          expect(checks).to eq(1)
        end

        it "pauses payouts when a later purchase fails and does not repeat the pause on replay" do
          checks = 0
          allow_any_instance_of(User).to receive(:lost_chargebacks_for_payout_gate) do
            checks += 1
            { volume: "2.0%", count: "2.0%" }
          end
          blocks = 0
          allow_any_instance_of(Purchase).to receive(:block_buyer_based_on_chargeback_count!) do
            blocks += 1
            raise "buyer-block failure" if blocks == 2
          end

          expect { Purchase.handle_charge_event(event) }.to raise_error("buyer-block failure")
          expect(checks).to eq(1)
          expect(seller.reload.payouts_paused_internally).to be(true)
          expect(seller.comments.where(author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate]).count).to eq(1)
          expect(charge.reload.dispute.formalized_side_effects_finished_at).to be_nil

          Purchase.handle_charge_event(event)
          expect(charge.reload.dispute.formalized_side_effects_finished_at).to be_present
          expect(seller.comments.where(author_name: User::SYSTEM_PAYOUT_PAUSE_COMMENT_AUTHORS[:high_chargeback_rate]).count).to eq(1)
        end
      end

      it "enqueues EnforceRefundPolicyForSellerJob for each purchase" do
        Purchase.handle_charge_event(event)
        expect(EnforceRefundPolicyForSellerJob).to have_enqueued_sidekiq_job(purchase.id)
        expect(FightDisputeJob).to have_enqueued_sidekiq_job(purchase.dispute.id)
      end

      it "calls block_buyer_based_on_chargeback_count! for each purchase" do
        expect_any_instance_of(Purchase).to receive(:block_buyer_based_on_chargeback_count!)
        Purchase.handle_charge_event(event)
      end

      describe "buyer-presentment purchases" do
        let(:event) do
          event = build(:charge_event_dispute_formalized, charge_id: "ch_zitkxbhds3zqlt")
          # Stripe pulls the disputed amount in the buyer's (charge) currency.
          event.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::CAD, -135)
          event
        end

        before do
          create(:purchase_presentment, purchase:, presentment_total_cents: 135, presentment_price_cents: 135, presentment_gumroad_tax_cents: 0)
          purchase.association(:purchase_presentment).reset
        end

        it "books the dispute balance debit in canonical USD, not the buyer currency" do
          Purchase.handle_charge_event(event)
          purchase.reload

          balance_transaction = BalanceTransaction.where(dispute: purchase.dispute).last
          expect(balance_transaction).to be_present
          expect(balance_transaction.issued_amount_currency).to eq(Currency::USD)
          expect(balance_transaction.issued_amount_gross_cents).to eq(-purchase.gross_amount_refundable_cents)
          expect(seller.reload.unpaid_balance_cents).to eq initial_balance - purchase.payment_cents
        end

        it "records the disputed amount in the currency the processor pulled it in" do
          Purchase.handle_charge_event(event)

          expect(purchase.reload.dispute).to have_attributes(processor_amount_cents: 135, processor_currency: Currency::CAD)
        end

        it "snapshots the canonical gross the debit booked so the dispute-won re-credit can reuse it" do
          Purchase.handle_charge_event(event)
          purchase.reload

          balance_transaction = BalanceTransaction.where(dispute: purchase.dispute).last
          expect(purchase.presentment_dispute_debited_gross_cents).to eq(-balance_transaction.issued_amount_gross_cents)
        end
      end

      describe "purchase involves an affiliate" do
        let(:merchant_account) { create(:merchant_account, user: seller) }
        let(:affiliate_user) { create(:affiliate_user) }
        let(:direct_affiliate) { create(:direct_affiliate, affiliate_user:, seller:, affiliate_basis_points: 2000, products: [product]) }
        let(:purchase) do
          issued_amount = FlowOfFunds::Amount.new(currency: Currency::USD, cents: 100)
          settled_amount = FlowOfFunds::Amount.new(currency: Currency::CAD, cents: 110)
          gumroad_amount = FlowOfFunds::Amount.new(currency: Currency::USD, cents: 30)
          merchant_account_gross_amount = FlowOfFunds::Amount.new(currency: Currency::CAD, cents: 110)
          merchant_account_net_amount = FlowOfFunds::Amount.new(currency: Currency::CAD, cents: 80)
          create(
              :purchase_with_balance,
              link: product, seller:, stripe_transaction_id: "ch_zitkxbhds3zqlt", merchant_account:,
              total_transaction_cents: 100, fee_cents: 30,
              affiliate: direct_affiliate,
              flow_of_funds: FlowOfFunds.new(
                  issued_amount:,
                  settled_amount:,
                  gumroad_amount:,
                  merchant_account_gross_amount:,
                  merchant_account_net_amount:
                  )
          )
        end
        let(:event_flow_of_funds) do
          issued_amount = FlowOfFunds::Amount.new(currency: Currency::USD, cents: -100)
          settled_amount = FlowOfFunds::Amount.new(currency: Currency::CAD, cents: -110)
          gumroad_amount = FlowOfFunds::Amount.new(currency: Currency::USD, cents: -30)
          merchant_account_gross_amount = FlowOfFunds::Amount.new(currency: Currency::CAD, cents: -110)
          merchant_account_net_amount = FlowOfFunds::Amount.new(currency: Currency::CAD, cents: -80)
          FlowOfFunds.new(
              issued_amount:,
              settled_amount:,
              gumroad_amount:,
              merchant_account_gross_amount:,
              merchant_account_net_amount:
              )
        end
        let(:event) { build(:charge_event_dispute_formalized, charge_id: "ch_zitkxbhds3zqlt", flow_of_funds: event_flow_of_funds) }

        before do
          purchase.reload

          expect(purchase.purchase_success_balance.amount_cents).to eq(6) # 100c - 20c (affiliate fees) + 19c (affiliate's share of Gumroad fee) - 10c (10% flat fee) -50c (fixed fee) - 3c (2.9% cc fee) - (30c fixed cc fee)
          expect(purchase.affiliate_credit.affiliate_credit_success_balance.amount_cents).to eq(1)
          allow_any_instance_of(Purchase).to receive(:fight_chargeback).and_return(true)

          Purchase.handle_charge_event(event)
          purchase.reload
        end

        it "updates the balance of the creator" do
          expect(purchase.purchase_chargeback_balance).to eq(purchase.purchase_success_balance)
          expect(purchase.purchase_chargeback_balance.amount_cents).to eq(0)
          expect(purchase.purchase_chargeback_balance.merchant_account_id).to eq(purchase.merchant_account_id)
          expect(purchase.purchase_chargeback_balance.merchant_account_id).to eq(purchase.purchase_success_balance.merchant_account_id)
        end

        it "updates the balance of the affiliate" do
          expect(purchase.affiliate_credit.affiliate_credit_chargeback_balance).to eq(purchase.affiliate_credit.affiliate_credit_success_balance)
          expect(purchase.affiliate_credit.affiliate_credit_chargeback_balance.amount_cents).to eq(0)
          expect(purchase.affiliate_credit.affiliate_credit_chargeback_balance.merchant_account_id).to eq(MerchantAccount.gumroad(purchase.charge_processor_id).id)
          expect(purchase.affiliate_credit.affiliate_credit_chargeback_balance.merchant_account_id).to eq(purchase.affiliate_credit.affiliate_credit_success_balance.merchant_account_id)
        end

        it "creates two balance transactions for the dispute formalized" do
          balance_transaction_1, balance_transaction_2 = BalanceTransaction.last(2)

          expect(balance_transaction_1.user).to eq(affiliate_user)
          expect(balance_transaction_1.merchant_account).to eq(purchase.affiliate_merchant_account)
          expect(balance_transaction_1.merchant_account).to eq(MerchantAccount.gumroad(purchase.charge_processor_id))
          expect(balance_transaction_1.refund).to eq(purchase.refunds.last)
          expect(balance_transaction_1.issued_amount_currency).to eq(Currency::USD)
          expect(balance_transaction_1.issued_amount_gross_cents).to eq(-1 * purchase.affiliate_credit_cents)
          expect(balance_transaction_1.issued_amount_net_cents).to eq(-1 * purchase.affiliate_credit_cents)
          expect(balance_transaction_1.holding_amount_currency).to eq(Currency::USD)
          expect(balance_transaction_1.holding_amount_gross_cents).to eq(-1 * purchase.affiliate_credit_cents)
          expect(balance_transaction_1.holding_amount_net_cents).to eq(-1 * purchase.affiliate_credit_cents)

          expect(balance_transaction_2.user).to eq(seller)
          expect(balance_transaction_2.merchant_account).to eq(purchase.merchant_account)
          expect(balance_transaction_2.merchant_account).to eq(merchant_account)
          expect(balance_transaction_2.refund).to eq(purchase.refunds.last)
          expect(balance_transaction_2.issued_amount_currency).to eq(Currency::USD)
          expect(balance_transaction_2.issued_amount_currency).to eq(event_flow_of_funds.issued_amount.currency)
          expect(balance_transaction_2.issued_amount_gross_cents).to eq(-1 * purchase.total_transaction_cents)
          expect(balance_transaction_2.issued_amount_gross_cents).to eq(event_flow_of_funds.issued_amount.cents)
          expect(balance_transaction_2.issued_amount_net_cents).to eq(-1 * (purchase.payment_cents - purchase.affiliate_credit_cents))
          expect(balance_transaction_2.holding_amount_currency).to eq(Currency::CAD)
          expect(balance_transaction_2.holding_amount_currency).to eq(event_flow_of_funds.merchant_account_gross_amount.currency)
          expect(balance_transaction_2.holding_amount_currency).to eq(event_flow_of_funds.merchant_account_net_amount.currency)
          expect(balance_transaction_2.holding_amount_gross_cents).to eq(event_flow_of_funds.merchant_account_gross_amount.cents)
          expect(balance_transaction_2.holding_amount_net_cents).to eq(event_flow_of_funds.merchant_account_net_amount.cents)
        end
      end

      describe "dispute object" do
        let!(:purchase) { create(:purchase, link: product, seller: product.user, stripe_transaction_id: "1", price_cents: 100, fee_cents: 30, total_transaction_cents: 100) }
        let(:event) { build(:charge_event_dispute_formalized, charge_id: "1", extras: { reason: "fraud", charge_processor_dispute_id: "2" }) }
        let(:frozen_time) { Time.zone.local(2015, 9, 8, 4, 57) }

        describe "dispute object already exists for purchase" do
          describe "existing disput object has formalized state" do
            before do
              Purchase.handle_charge_event(event)
              purchase.dispute.state = :formalized
              purchase.dispute.save!
              travel_to(frozen_time) do
                Purchase.handle_charge_event(event)
              end
            end

            it "does not decrement the seller's balance" do
              expect(purchase).to_not receive(:decrement_balance_for_refund_or_chargeback!)
            end

            it "still enqueues EnforceRefundPolicyForSellerJob so a lost enqueue on the first attempt is recovered" do
              expect(EnforceRefundPolicyForSellerJob).to have_enqueued_sidekiq_job(purchase.id)
            end
          end

          context "when the purchase has a dispute in created state" do
            before do
              Purchase.handle_charge_event(event)
              purchase.dispute.state = :created
              purchase.dispute.save!
            end

            it "does not create a new dispute" do
              travel_to(frozen_time) do
                Purchase.handle_charge_event(event)
              end
              expect(FightDisputeJob).to have_enqueued_sidekiq_job(purchase.dispute.id)
              expect(Dispute.where(purchase_id: purchase.id).count).to eq(1)
            end

            it "does not mark the dispute as formalized" do
              travel_to(frozen_time) do
                Purchase.handle_charge_event(event)
              end
              expect(FightDisputeJob).to have_enqueued_sidekiq_job(purchase.dispute.id)
              purchase.reload
              expect(purchase.dispute.state).to eq("formalized")
              expect(purchase.dispute.formalized_at).to eq(frozen_time)
            end
          end
        end

        context "when the purchase doesn't have a dispute" do
          before do
            Purchase.handle_charge_event(event)
          end

          it "creates a dispute" do
            expect(purchase.dispute).to be_a(Dispute)
          end

          it "sets the dispute's event creation time from the event" do
            expect(purchase.dispute.event_created_at.iso8601(6)).to eq(event.created_at.in_time_zone.iso8601(6))
          end

          it "sets the disputes reason from the event" do
            expect(purchase.dispute.reason).to eq(event.extras[:reason])
          end

          it "sets the disputes charge processor id from the purchase" do
            expect(purchase.dispute.charge_processor_id).to eq(purchase.charge_processor_id)
          end

          it "sets the dipsutes charge processor dispute id from the event" do
            expect(purchase.dispute.charge_processor_dispute_id).to eq(event.extras[:charge_processor_dispute_id])
          end

          it "marks the dispute as formalized" do
            expect(purchase.dispute.state).to eq("formalized")
            expect(purchase.dispute.formalized_at).not_to be(nil)
          end
        end
      end

      context "when the purchase is partially refunded" do
        before do
          purchase.refund_and_save!(product.user.id, amount_cents: 50)
        end

        it "deducts only remaining balance" do
          Purchase.handle_charge_event(event)
          expect(seller.reload.unpaid_balance_cents).to eq initial_balance - purchase.reload.payment_cents
        end
      end

      describe "the seller's notice against what formalization and a win actually book" do
        let(:won_event) { build(:charge_event_dispute_won, charge_id: "ch_zitkxbhds3zqlt") }

        # Formalizing records a $1 dispute, below FightDisputeJob's minimum; these examples cover a dispute we contest.
        before { allow(FightDisputeJob).to receive(:below_contest_minimum?).and_return(false) }

        def refund_before_dispute(refunded_purchase, amount_cents)
          refunded_purchase.refund_purchase!(FlowOfFunds.build_simple_flow_of_funds(Currency::USD, -amount_cents), seller.id)
        end

        def notice_body(disputable)
          ContactingCreatorMailer.chargeback_notice(disputable.reload.dispute.id).body.encoded
        end

        it "claims the full debit and full re-credit it books for an unrefunded sale" do
          Purchase.handle_charge_event(event)

          expect(seller.reload.unpaid_balance_cents).to eq initial_balance - purchase.payment_cents
          body = notice_body(purchase)
          expect(body).to include "We have taken what you earned from this sale back out of your balance, and are looking into it for you."
          expect(body).to include "If we succeed, we will automatically add what we deducted back to your balance."

          Purchase.handle_charge_event(won_event)
          expect(seller.reload.unpaid_balance_cents).to eq initial_balance
        end

        it "books the re-credit when the win is delivered again after a failed first run" do
          Purchase.handle_charge_event(event)
          attempts = 0
          allow_any_instance_of(Purchase).to receive(:create_credit_for_dispute_won!).and_wrap_original do |original, *args|
            attempts += 1
            raise "database went away" if attempts == 1
            original.call(*args)
          end

          expect { Purchase.handle_charge_event(won_event) }.to raise_error("database went away")
          expect(purchase.reload.dispute).to be_formalized
          expect(purchase.chargeback_reversed).to be(false)
          expect(seller.reload.unpaid_balance_cents).to eq initial_balance - purchase.payment_cents

          Purchase.handle_charge_event(won_event)
          expect(purchase.reload.dispute).to be_won
          expect(purchase.chargeback_reversed).to be(true)
          expect(seller.reload.unpaid_balance_cents).to eq initial_balance
          expect(Credit.where(chargebacked_purchase_id: purchase.id).count).to eq 1
        end

        context "when the sale was refunded in full before the dispute" do
          before { refund_before_dispute(purchase, purchase.total_transaction_cents) }

          it "claims no debit or re-credit, and neither formalization nor the win books one" do
            balance_after_refund = seller.reload.unpaid_balance_cents

            Purchase.handle_charge_event(event)

            expect(seller.reload.unpaid_balance_cents).to eq balance_after_refund
            body = notice_body(purchase)
            expect(body).to include "This sale was already refunded in full, so nothing has been deducted from your balance."
            expect(body).to include "winning the dispute will not change your balance."
            expect(body).not_to include "back out of your balance"
            expect(body).not_to include "add what we deducted back"
            # handle_event_dispute_won! sends no won email for a sale refunded in full.
            expect(body).not_to include "another notification once we have won"

            expect { Purchase.handle_charge_event(won_event) }.not_to change { seller.reload.unpaid_balance_cents }
            expect(Credit.where(chargebacked_purchase_id: purchase.id)).to be_empty
          end
        end

        context "when the sale was partially refunded before the dispute" do
          before { refund_before_dispute(purchase, purchase.price_cents / 2) }

          it "claims only the unrefunded part, which is what the win credits back" do
            balance_before_dispute = seller.reload.unpaid_balance_cents

            Purchase.handle_charge_event(event)

            debited_cents = balance_before_dispute - seller.reload.unpaid_balance_cents
            expect(debited_cents).to be_between(1, purchase.payment_cents - 1)
            body = notice_body(purchase)
            expect(body).to include "We have taken what you earned from the unrefunded part of this sale back out of your balance, and are looking into it for you."
            expect(body).to include "If we succeed, we will automatically add what we deducted back to your balance."
            expect(body).not_to include "what you earned from this sale"

            Purchase.handle_charge_event(won_event)
            expect(seller.reload.unpaid_balance_cents).to eq balance_before_dispute
          end
        end

        context "when the sale was paid into a Stripe Connect account" do
          before { purchase.update!(merchant_account: create(:merchant_account_stripe_connect, user: seller)) }

          it "claims no Gumroad debit and says we fight it on the connected account, and neither event moves the balance" do
            expect { Purchase.handle_charge_event(event) }.not_to change { seller.reload.unpaid_balance_cents }

            body = notice_body(purchase)
            expect(body).to include "This sale was paid into your connected Stripe account, so nothing has been deducted from your Gumroad balance."
            expect(body).to include "We fight every dispute and submit the evidence through your connected Stripe account. If we win, the disputed amount is released back to that account."
            expect(body).not_to include "already refunded"
            expect(body).not_to include "back out of your balance"
            expect(body).not_to include "add what we deducted back"
            expect(FightDisputeJob).to have_enqueued_sidekiq_job(purchase.reload.dispute.id)

            expect { Purchase.handle_charge_event(won_event) }.not_to change { seller.reload.unpaid_balance_cents }
          end
        end

        context "when a refund that skipped the seller balance left the sale refunded in full" do
          before do
            purchase.refund_purchase!(FlowOfFunds.build_simple_flow_of_funds(Currency::USD, -purchase.total_transaction_cents), seller.id, gumroad_funded: true)
          end

          it "claims the full debit it books but no re-credit, and the win credits nothing" do
            balance_before_dispute = seller.reload.unpaid_balance_cents

            Purchase.handle_charge_event(event)

            expect(seller.reload.unpaid_balance_cents).to eq balance_before_dispute - purchase.payment_cents
            body = notice_body(purchase)
            expect(body).to include "We have taken what you earned from this sale back out of your balance, and are looking into it for you."
            expect(body).not_to include "add what we deducted back"
            expect(body).not_to include "another notification once we have won"

            expect { Purchase.handle_charge_event(won_event) }.not_to change { seller.reload.unpaid_balance_cents }
            expect(Credit.where(chargebacked_purchase_id: purchase.id)).to be_empty
          end
        end

        context "when the purchase was made with PayPal Connect" do
          before do
            purchase.update!(charge_processor_id: PaypalChargeProcessor.charge_processor_id,
                             merchant_account: create(:merchant_account_paypal, user: seller))
          end

          it "books no Gumroad debit and the notice claims none" do
            expect { Purchase.handle_charge_event(event) }.not_to change { seller.reload.unpaid_balance_cents }

            body = notice_body(purchase)
            expect(body).to include "The dispute is handled in your PayPal account"
            expect(body).not_to include "deducted"
            expect(body).not_to include "add what we deducted back"
          end
        end

        context "when a charge mixes unrefunded, partially refunded, and fully refunded sales" do
          let!(:charge) do
            charge = create(:charge, seller:, processor: StripeChargeProcessor.charge_processor_id,
                                     processor_transaction_id: "ch_zitkxbhds3zqlt", amount_cents: 3_00)
            3.times do
              charge.purchases << create(:purchase, link: create(:product, user: seller), seller:, email: "buyer@example.com",
                                                    price_cents: 100, total_transaction_cents: 100, fee_cents: 30)
            end
            charge
          end

          before do
            allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform)
              .and_return(File.read(Rails.root.join("spec", "support", "fixtures", "test-small.jpg")))
            fully_refunded, partially_refunded, _unrefunded = charge.purchases.sort_by(&:id)
            refund_before_dispute(fully_refunded, fully_refunded.total_transaction_cents)
            refund_before_dispute(partially_refunded, partially_refunded.price_cents / 2)
          end

          it "claims only the unrefunded part, which is what the win credits back" do
            balance_before_dispute = seller.reload.unpaid_balance_cents

            Purchase.handle_charge_event(event)

            expect(charge.purchases.reload.sort_by(&:id).map(&:purchase_chargeback_balance_id).map(&:present?)).to eq [false, true, true]
            expect(seller.reload.unpaid_balance_cents).to be < balance_before_dispute
            body = notice_body(charge)
            expect(body).to include "We have taken what you earned from the unrefunded part of this sale back out of your balance, and are looking into it for you."
            expect(body).to include "If we succeed, we will automatically add what we deducted back to your balance."
            expect(body).not_to include "already refunded in full"

            Purchase.handle_charge_event(won_event)
            expect(seller.reload.unpaid_balance_cents).to eq balance_before_dispute
          end
        end

        context "when a charge carries a free item from the same cart" do
          let!(:charge) do
            charge = create(:charge, seller:, processor: StripeChargeProcessor.charge_processor_id,
                                     processor_transaction_id: "ch_zitkxbhds3zqlt", amount_cents: 1_00)
            charge.purchases << create(:purchase, link: create(:product, user: seller), seller:, email: "buyer@example.com",
                                                  price_cents: 100, total_transaction_cents: 100, fee_cents: 30)
            charge.purchases << create(:free_purchase, link: create(:product, user: seller, price_cents: 0), seller:, email: "buyer@example.com")
            charge
          end

          before do
            allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform)
              .and_return(File.read(Rails.root.join("spec", "support", "fixtures", "test-small.jpg")))
          end

          it "claims the full debit and re-credit it books for the paid item" do
            balance_before_dispute = seller.reload.unpaid_balance_cents

            Purchase.handle_charge_event(event)

            expect(charge.purchases.reload.map { [_1.free_purchase?, _1.purchase_chargeback_balance_id.present?] }).to contain_exactly([false, true], [true, false])
            body = notice_body(charge)
            expect(body).to include "We have taken what you earned from this sale back out of your balance, and are looking into it for you."
            expect(body).to include "If we succeed, we will automatically add what we deducted back to your balance."

            Purchase.handle_charge_event(won_event)
            expect(seller.reload.unpaid_balance_cents).to eq balance_before_dispute
          end
        end

        context "when a charge carries a free trial from the same cart" do
          let!(:charge) do
            charge = create(:charge, seller:, processor: StripeChargeProcessor.charge_processor_id,
                                     processor_transaction_id: "ch_zitkxbhds3zqlt", amount_cents: 1_00)
            charge.purchases << create(:purchase, link: create(:product, user: seller), seller:, email: "buyer@example.com",
                                                  price_cents: 100, total_transaction_cents: 100, fee_cents: 30)
            free_trial = create(:purchase, link: create(:product, user: seller), seller:, email: "buyer@example.com",
                                           price_cents: 500, total_transaction_cents: 500, fee_cents: 80)
            free_trial.update_columns(purchase_state: "not_charged", flags: free_trial.flags | Purchase.flag_mapping["flags"][:is_free_trial_purchase])
            charge.purchases << free_trial
            charge
          end

          before do
            allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform)
              .and_return(File.read(Rails.root.join("spec", "support", "fixtures", "test-small.jpg")))
          end

          it "debits and re-credits the seller only for the purchase the buyer paid for" do
            paid, free_trial = charge.purchases.sort_by { _1.price_cents }
            balance_before_dispute = seller.reload.unpaid_balance_cents

            Purchase.handle_charge_event(event)

            expect(seller.reload.unpaid_balance_cents).to eq(balance_before_dispute - paid.payment_cents)
            expect(paid.reload.purchase_chargeback_balance_id).to be_present
            expect(free_trial.reload.purchase_chargeback_balance_id).to be_nil
            expect(free_trial.chargeback_date).to be_present

            Purchase.handle_charge_event(won_event)

            expect(seller.reload.unpaid_balance_cents).to eq balance_before_dispute
            expect(free_trial.reload.chargeback_reversed).to be(true)
          end
        end
      end

      context "when the close was handled before the withdrawal" do
        # Discover takes the funds only when the dispute is lost, so Stripe sends the close and
        # the withdrawal together and the close can be handled first.
        before do
          Purchase.handle_charge_event(build(:charge_event_dispute_lost, charge_id: "ch_zitkxbhds3zqlt"))
          expect(purchase.reload.dispute).to be_lost
          expect(seller.reload.unpaid_balance_cents).to eq(initial_balance)
        end

        it "still debits the seller and flags the sale" do
          Purchase.handle_charge_event(event)

          expect(seller.reload.unpaid_balance_cents).to eq(initial_balance - purchase.payment_cents)
          purchase.reload
          expect(purchase.chargeback_date).to be_present
          expect(purchase.purchase_chargeback_balance).to be_present
          dispute = purchase.dispute
          expect(dispute).to be_lost
          expect(dispute.formalized_at).to be_present
          expect(dispute.formalized_side_effects_finished_at).to be_present
        end

        it "does not open evidence or contest a closed case" do
          expect do
            Purchase.handle_charge_event(event)
          end.not_to have_enqueued_mail(ContactingCreatorMailer, :chargeback_notice)

          expect(purchase.reload.dispute.dispute_evidence).to be_nil
          expect(FightDisputeJob.jobs).to be_empty
        end

        it "debits once when the withdrawal is delivered again" do
          Purchase.handle_charge_event(event)
          balance_after_first_delivery = seller.reload.unpaid_balance_cents

          Purchase.handle_charge_event(event)

          expect(seller.reload.unpaid_balance_cents).to eq(balance_after_first_delivery)
        end
      end

      describe "webhook replay safety" do
        let!(:purchase_event) { create(:event, event_name: "purchase", purchase_id: purchase.id, link_id: product.id) }

        context "when the first delivery crashes partway through the side effects" do
          before do
            # Simulate a crash on a late step: the creator notification raises on the first
            # delivery only, leaving the dispute formalized with unfinished side effects.
            call_count = 0
            allow(ContactingCreatorMailer).to receive(:chargeback_notice).and_wrap_original do |original, *args|
              call_count += 1
              raise "simulated crash" if call_count == 1
              original.call(*args)
            end
          end

          it "resumes and completes the side effects on replay without applying them twice" do
            expect { Purchase.handle_charge_event(event) }.to raise_error("simulated crash")

            dispute = purchase.reload.dispute
            expect(dispute.state).to eq("formalized")
            expect(dispute.formalized_side_effects_finished_at).to be_nil
            seller_contacted_at_after_crash = dispute.dispute_evidence.seller_contacted_at
            expect(seller_contacted_at_after_crash).to be_present

            expect { Purchase.handle_charge_event(event) }.not_to raise_error

            dispute.reload
            purchase.reload
            seller.reload
            expect(dispute.formalized_side_effects_finished_at).to be_present
            # Balance decremented exactly once across both deliveries.
            expect(seller.unpaid_balance_cents).to eq initial_balance - purchase.payment_cents
            expect(purchase.purchase_chargeback_balance).to be_present
            expect(Event.where(purchase_id: purchase.id, event_name: "chargeback").count).to eq(1)
            # The replay must not move the evidence-submission window.
            expect(dispute.dispute_evidence.reload.seller_contacted_at).to eq(seller_contacted_at_after_crash)
            expect(FightDisputeJob).to have_enqueued_sidekiq_job(dispute.id)
          end

          it "still asks the seller for their side, on the window the crashed delivery opened" do
            expect { Purchase.handle_charge_event(event) }.to raise_error("simulated crash")

            # The replay loses the window claim to its own crashed attempt, and the notice that
            # attempt was raising on never reached the seller. Suppressing the send on a lost
            # claim would therefore lose the only request for evidence this dispute ever gets.
            expect { Purchase.handle_charge_event(event) }
              .to have_enqueued_mail(ContactingCreatorMailer, :chargeback_notice)

            evidence = purchase.reload.dispute.dispute_evidence
            expect(evidence.hours_left_to_submit_evidence).to be_positive
          end

          context "when the product is a subscription" do
            let(:product) { create(:subscription_product, user: seller) }
            let!(:purchase) do
              subscription = create(:subscription, link: product, cancelled_at: nil)
              purchase = create(:purchase, link: product, is_original_subscription_purchase: true, subscription:, stripe_transaction_id: "ch_zitkxbhds3zqlt")
              purchase.update(is_original_subscription_purchase: true, subscription:)
              purchase
            end

            it "does not cancel the already-deactivated subscription again on replay" do
              expect { Purchase.handle_charge_event(event) }.to raise_error("simulated crash")

              subscription = purchase.reload.subscription
              deactivated_at_after_crash = subscription.deactivated_at
              expect(deactivated_at_after_crash).to be_present

              expect_any_instance_of(Subscription).not_to receive(:cancel_effective_immediately!)
              expect { Purchase.handle_charge_event(event) }.not_to raise_error

              expect(subscription.reload.deactivated_at).to eq(deactivated_at_after_crash)
              expect(purchase.reload.dispute.formalized_side_effects_finished_at).to be_present
            end
          end
        end

        context "when the first delivery fully succeeded" do
          before do
            Purchase.handle_charge_event(event)
          end

          it "does not re-run the side effects but still enqueues the enforcement job" do
            purchase.reload
            seller.reload
            dispute = purchase.dispute
            expect(dispute.formalized_side_effects_finished_at).to be_present
            balance_after_first_delivery = seller.unpaid_balance_cents
            seller_contacted_at_after_first_delivery = dispute.dispute_evidence.seller_contacted_at
            marker_after_first_delivery = dispute.formalized_side_effects_finished_at

            expect(ContactingCreatorMailer).not_to receive(:chargeback_notice)
            expect(AdminMailer).not_to receive(:chargeback_notify)
            expect_any_instance_of(Purchase).not_to receive(:decrement_balance_for_refund_or_chargeback!)

            EnforceRefundPolicyForSellerJob.jobs.clear
            Purchase.handle_charge_event(event)

            expect(seller.reload.unpaid_balance_cents).to eq(balance_after_first_delivery)
            expect(Event.where(purchase_id: purchase.id, event_name: "chargeback").count).to eq(1)
            dispute.reload
            expect(dispute.dispute_evidence.seller_contacted_at).to eq(seller_contacted_at_after_first_delivery)
            expect(dispute.formalized_side_effects_finished_at).to eq(marker_after_first_delivery)
            expect(EnforceRefundPolicyForSellerJob).to have_enqueued_sidekiq_job(purchase.id)
          end

          it "keeps the enqueue-only replay behavior once the dispute has been won" do
            purchase.reload.dispute.update!(state: "won")

            expect_any_instance_of(Purchase).not_to receive(:decrement_balance_for_refund_or_chargeback!)

            EnforceRefundPolicyForSellerJob.jobs.clear
            Purchase.handle_charge_event(event)

            expect(EnforceRefundPolicyForSellerJob).to have_enqueued_sidekiq_job(purchase.id)
          end
        end

        context "when CreateMissingDisputeEvidenceJob already opened an elapsed window" do
          # The sweep backdates seller_contacted_at past its own end when the processor's cutoff
          # leaves no usable time, then submits without asking. A formalization arriving after that
          # loses the claim and must not send a notice against the window it lost.
          let(:elapsed_stamp) { (DisputeEvidence::SUBMIT_EVIDENCE_WINDOW_DURATION_IN_HOURS + 8).hours.ago }

          before do
            allow_any_instance_of(Purchase).to receive(:create_dispute_evidence_if_needed!).and_wrap_original do |original|
              evidence = original.call
              DisputeEvidence.where(id: evidence.id).update_all(seller_contacted_at: elapsed_stamp) if evidence
              evidence
            end
          end

          it "does not ask the seller for information the window no longer accepts" do
            expect(ContactingCreatorMailer).not_to receive(:chargeback_notice)

            Purchase.handle_charge_event(event)

            evidence = purchase.reload.dispute.dispute_evidence
            # The sweep's window is kept, not replaced with a fresh full-length one.
            expect(evidence.seller_contacted_at).to be_within(1.second).of(elapsed_stamp)
            expect(evidence.hours_left_to_submit_evidence).not_to be_positive
          end

          it "still notifies admin and hands the dispute to FightDisputeJob" do
            expect { Purchase.handle_charge_event(event) }
              .to have_enqueued_mail(AdminMailer, :chargeback_notify)

            dispute = purchase.reload.dispute
            expect(FightDisputeJob).to have_enqueued_sidekiq_job(dispute.id)
            expect(dispute.formalized_side_effects_finished_at).to be_present
          end
        end

        # Between 71.5h and 72h the window is open by exact arithmetic while the rounded hour
        # count reads 0. The gate here asks window_open? and sends; the mailer recomputes hours at
        # render and drops the evidence ask (see contacting_creator_mailer_spec), so the seller
        # still learns of the dispute without ever being quoted "0 hours".
        context "when rounding has taken the window to its last half hour" do
          let(:boundary_stamp) { (DisputeEvidence::SUBMIT_EVIDENCE_WINDOW_DURATION_IN_HOURS - 0.4).hours.ago }

          before do
            allow_any_instance_of(Purchase).to receive(:create_dispute_evidence_if_needed!).and_wrap_original do |original|
              evidence = original.call
              DisputeEvidence.where(id: evidence.id).update_all(seller_contacted_at: boundary_stamp) if evidence
              evidence
            end
          end

          it "still sends the notice, leaving the zero-hours copy to the mailer's render-time gate" do
            expect { Purchase.handle_charge_event(event) }
              .to have_enqueued_mail(ContactingCreatorMailer, :chargeback_notice)

            evidence = purchase.reload.dispute.dispute_evidence
            # Open by exact arithmetic even though the rounded hour count reads 0 — the band where
            # a rounded gate here would have silenced the notice entirely.
            expect(Time.current - evidence.seller_contacted_at)
              .to be < DisputeEvidence::SUBMIT_EVIDENCE_WINDOW_DURATION_IN_HOURS.hours
            expect(evidence.hours_left_to_submit_evidence).to eq(0)
          end
        end

        context "when the seller already saved a response but the window is still open" do
          # This example used to assert silence, which was right when a save spent the one Stripe
          # submission. It no longer does: nothing is forwarded until the deadline, so a saved
          # statement is a draft the seller may keep revising, and the notice's link is still live.
          # Resolution is the only state that closes the form — covered by the context below.
          before do
            allow_any_instance_of(Purchase).to receive(:create_dispute_evidence_if_needed!).and_wrap_original do |original|
              evidence = original.call
              if evidence
                DisputeEvidence.where(id: evidence.id)
                               .update_all(seller_contacted_at: 2.hours.ago, seller_submitted_at: 1.hour.ago)
              end
              evidence
            end
          end

          it "still links the seller back to the form they can keep revising" do
            expect { Purchase.handle_charge_event(event) }
              .to have_enqueued_mail(ContactingCreatorMailer, :chargeback_notice)

            evidence = purchase.reload.dispute.dispute_evidence
            expect(evidence.seller_submitted?).to be(true)
            expect(evidence.accepting_evidence?).to be(true)
          end
        end

        # A dispute with no evidence surface at all (PayPal) never gets a window, and the plain
        # notice is the only one it will ever receive — the notice gate must not require a stamp the
        # way the ask does.
        context "when the dispute has no evidence record at all" do
          before do
            allow_any_instance_of(Purchase).to receive(:create_dispute_evidence_if_needed!).and_return(nil)
          end

          it "still sends the seller the plain chargeback notice" do
            expect(ContactingCreatorMailer).to receive(:chargeback_notice).with(anything).and_call_original

            Purchase.handle_charge_event(event)

            expect(purchase.reload.dispute.dispute_evidence).to be_nil
          end
        end

        context "when the evidence has already been submitted to the processor" do
          before do
            allow_any_instance_of(Purchase).to receive(:create_dispute_evidence_if_needed!).and_wrap_original do |original|
              evidence = original.call
              if evidence
                DisputeEvidence.where(id: evidence.id).update_all(
                  seller_contacted_at: 2.hours.ago,
                  resolved_at: 1.hour.ago,
                  resolution: DisputeEvidence::RESOLUTION_SUBMITTED
                )
              end
              evidence
            end
          end

          it "does not send a notice linking a form that no longer accepts anything" do
            expect(ContactingCreatorMailer).not_to receive(:chargeback_notice)

            Purchase.handle_charge_event(event)

            expect(purchase.reload.dispute.dispute_evidence.resolved?).to be(true)
          end
        end

        context "when the seller's window is still open" do
          it "asks the seller for their side of the dispute" do
            expect { Purchase.handle_charge_event(event) }
              .to have_enqueued_mail(ContactingCreatorMailer, :chargeback_notice)

            evidence = purchase.reload.dispute.dispute_evidence
            expect(evidence.hours_left_to_submit_evidence).to be_positive
            expect(DisputeEvidenceDueSoonReminderJob)
              .to have_enqueued_sidekiq_job(purchase.dispute.id)
              .at(evidence.seller_response_due_at - DisputeEvidence::EVIDENCE_REMINDER_LEAD_TIME)
          end
        end

        context "for a charge" do
          let(:transaction_id) { "ch_charge_884" }
          let!(:charge_purchase) do
            create(:purchase, link: product, seller:, stripe_transaction_id: transaction_id, price_cents: 100,
                              total_transaction_cents: 100, fee_cents: 30)
          end
          let!(:charge) { create(:charge, seller:, processor_transaction_id: transaction_id, amount_cents: 100, purchases: [charge_purchase]) }
          let!(:charge_purchase_event) { create(:event, event_name: "purchase", purchase_id: charge_purchase.id, link_id: product.id) }
          let(:charge_event) { build(:charge_event_dispute_formalized, charge_id: transaction_id) }

          before do
            sample_image = File.read(Rails.root.join("spec", "support", "fixtures", "test-small.jpg"))
            allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform).and_return(sample_image)
          end

          it "resumes unfinished side effects on replay without double-applying them" do
            call_count = 0
            allow(ContactingCreatorMailer).to receive(:chargeback_notice).and_wrap_original do |original, *args|
              call_count += 1
              raise "simulated crash" if call_count == 1
              original.call(*args)
            end

            expect { charge.handle_event(charge_event) }.to raise_error("simulated crash")

            dispute = charge.reload.dispute
            expect(dispute.state).to eq("formalized")
            expect(dispute.formalized_side_effects_finished_at).to be_nil

            expect { charge.handle_event(charge_event) }.not_to raise_error

            expect(dispute.reload.formalized_side_effects_finished_at).to be_present
            expect(charge_purchase.reload.purchase_chargeback_balance).to be_present
            expect(seller.reload.unpaid_balance_cents).to eq initial_balance - charge_purchase.payment_cents
            expect(Event.where(purchase_id: charge_purchase.id, event_name: "chargeback").count).to eq(1)
          end

          it "does not re-run the side effects when replayed after a fully successful delivery" do
            charge.handle_event(charge_event)
            balance_after_first_delivery = seller.reload.unpaid_balance_cents
            expect(charge.reload.dispute.formalized_side_effects_finished_at).to be_present

            expect_any_instance_of(Purchase).not_to receive(:decrement_balance_for_refund_or_chargeback!)

            EnforceRefundPolicyForSellerJob.jobs.clear
            charge.handle_event(charge_event)

            expect(seller.reload.unpaid_balance_cents).to eq(balance_after_first_delivery)
            expect(Event.where(purchase_id: charge_purchase.id, event_name: "chargeback").count).to eq(1)
            expect(EnforceRefundPolicyForSellerJob).to have_enqueued_sidekiq_job(charge_purchase.id)
          end
        end
      end
    end

    describe "dispute closed" do
      describe "dispute won" do
        before do
          @initial_balance = 200
          @u = create(:user, unpaid_balance_cents: @initial_balance)
          @l = create(:product, user: @u)
          @p = create(:purchase, link: @l, seller: @l.user, stripe_transaction_id: "ch_zitkxbhds3zqlt", price_cents: 100,
                                 total_transaction_cents: 100, fee_cents: 30, chargeback_date: Date.today - 10)
          @e = build(:charge_event_dispute_won, charge_id: "ch_zitkxbhds3zqlt")
        end

        describe "purchase is partially refunded" do
          let(:refund_flow_of_funds) { FlowOfFunds.build_simple_flow_of_funds(Currency::USD, -50) }

          before do
            unpaid_balance_before = @u.unpaid_balance_cents
            @p.refund_purchase!(refund_flow_of_funds, nil)
            @p.reload
            @difference_cents = unpaid_balance_before - @u.unpaid_balance_cents
          end

          it "credits only remaining balance" do
            Purchase.handle_charge_event(@e)
            @u.reload
            expect(Credit.last.user).to eq @p.seller
            expect(Credit.last.amount_cents).to eq 4
            expect(Credit.last.chargebacked_purchase_id).to eq @p.id
          end
        end

        it "credits the creator" do
          count = Credit.all.count

          Purchase.handle_charge_event(@e)
          expect(Credit.last.user).to eq @p.seller
          expect(Credit.last.amount_cents).to eq @p.payment_cents
          expect(Credit.last.chargebacked_purchase_id).to eq @p.id
          expect(Credit.all.count).to eq count + 1
        end

        it "emails the creator" do
          mail_double = double
          allow(mail_double).to receive(:deliver_later)
          expect(ContactingCreatorMailer).to receive(:chargeback_won).and_return(mail_double)
          expect(ContactingCreatorMailer).to_not receive(:credit_notification).with(@u.id, 100)
          Purchase.handle_charge_event(@e)
        end

        it "enqueues the post to ping job for 'dispute_won' resource" do
          Purchase.handle_charge_event(@e)
          expect(PostToPingEndpointsWorker).to have_enqueued_sidekiq_job(@p.id, nil, ResourceSubscription::DISPUTE_WON_RESOURCE_NAME)
        end

        it "sets the chargeback reversed flag" do
          Purchase.handle_charge_event(@e)
          expect(@p.reload.chargeback_reversed).to be(true)
        end

        describe "buyer-presentment purchases" do
          before do
            create(:purchase_presentment, purchase: @p, presentment_total_cents: 135, presentment_price_cents: 135, presentment_gumroad_tax_cents: 0)
            @p.association(:purchase_presentment).reset
            # Stripe returns the disputed amount in the buyer's (charge) currency.
            @e.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::CAD, 135)
          end

          it "books the dispute-won re-credit from the snapshotted debit gross in canonical USD, not the buyer currency" do
            # The dispute debit snapshots the canonical gross right before it books.
            @p.update!(presentment_dispute_debited_gross_cents: @p.gross_amount_refundable_cents)

            Purchase.handle_charge_event(@e)
            @p.reload

            expect(Credit.last.user).to eq @p.seller
            expect(Credit.last.amount_cents).to eq @p.payment_cents
            balance_transaction = Credit.last.balance_transaction
            expect(balance_transaction.issued_amount_currency).to eq(Currency::USD)
            expect(balance_transaction.issued_amount_gross_cents).to eq(@p.gross_amount_refundable_cents)
          end

          # The holding fields are the ones that decide whether the seller can be paid: both
          # payout processors refuse a Gumroad-held balance that is not USD, one by failing the
          # seller's whole payment and one by silently dropping the row. The examples above asserted
          # only the issued fields, so this re-credit could have booked the buyer's currency into
          # holding_* without any of them noticing.
          it "books the re-credit's holding fields in USD against the Gumroad-held account" do
            @p.update!(presentment_dispute_debited_gross_cents: @p.gross_amount_refundable_cents)
            expect(@p.merchant_account.holder_of_funds).to eq(HolderOfFunds::GUMROAD)

            Purchase.handle_charge_event(@e)
            @p.reload

            balance_transaction = Credit.last.balance_transaction
            expect(balance_transaction.holding_amount_currency).to eq(Currency::USD)
            expect(balance_transaction.holding_amount_gross_cents).to eq(@p.gross_amount_refundable_cents)
            # Explicitly not the buyer's figure, which is what the flow of funds carries.
            expect(balance_transaction.holding_amount_currency).to_not eq(Currency::CAD)

            # The label keys the balance, so a CAD leg would open a second, unpayable balance
            # alongside the seller's USD one rather than crediting the one they get paid from.
            expect(balance_transaction.balance.holding_currency).to eq(Currency::USD)
          end

          it "books the re-credit from the snapshotted debit gross when a refund lands after the debit" do
            create(:dispute_formalized, purchase: @p, formalized_at: 1.day.ago)
            # The debit snapshotted the gross it booked. A refund webhook arriving while
            # the dispute is active then creates a refund row (no balance decrement) and
            # shrinks gross_amount_refundable_cents — the re-credit must not follow it.
            @p.update!(presentment_dispute_debited_gross_cents: 135)
            create(:refund, purchase: @p, amount_cents: 30, total_transaction_cents: 30, creator_tax_cents: 0, gumroad_tax_cents: 0)
            @p.update!(stripe_partially_refunded: true)

            Purchase.handle_charge_event(@e)
            @p.reload

            balance_transaction = Credit.last.balance_transaction
            expect(balance_transaction.issued_amount_currency).to eq(Currency::USD)
            expect(balance_transaction.issued_amount_gross_cents).to eq(135)
            expect(balance_transaction.issued_amount_gross_cents).not_to eq(@p.gross_amount_refundable_cents)
          end

          it "settles a mid-dispute refund by crediting the reduced seller net, not the full debited split" do
            create(:dispute_formalized, purchase: @p, formalized_at: 1.day.ago)
            @p.update!(presentment_dispute_debited_gross_cents: 135)
            # A briefly-shipped version of the dispute debit also snapshotted the
            # seller/affiliate split into json_data so the win could reuse it. Seed those
            # keys the way that code left them to pin that they are ignored: reusing the
            # split would over-credit the seller (see below).
            @p.json_data["presentment_dispute_debited_seller_cents"] = @p.payment_cents
            @p.json_data["presentment_dispute_debited_affiliate_cents"] = 0
            @p.save!
            # A refund webhook arriving while the dispute is active creates the refund row
            # but skips the seller balance debit (the dispute debit already took the full
            # amount). The dispute-won credit settles that skipped debit by recomputing the
            # seller net from the reduced refundable amount: crediting the full split the
            # loss debited would leave the seller whole while the buyer also keeps the
            # refund, over-crediting the seller by the refund's net share.
            create(:refund, purchase: @p, amount_cents: 30, total_transaction_cents: 30, creator_tax_cents: 0, gumroad_tax_cents: 0)
            @p.update!(stripe_partially_refunded: true)

            Purchase.handle_charge_event(@e)
            @p.reload

            expect(Credit.last.user).to eq @p.seller
            # amount_refundable_cents (70) minus its proportional fee share, same as the
            # non-presentment settlement above ("credits only remaining balance").
            expect(Credit.last.amount_cents).to eq 5
            expect(Credit.last.amount_cents).to be < @p.payment_cents
            # The canonical gross still mirrors the debit's snapshot; only the net settles
            # the skipped refund decrement.
            balance_transaction = Credit.last.balance_transaction
            expect(balance_transaction.issued_amount_currency).to eq(Currency::USD)
            expect(balance_transaction.issued_amount_gross_cents).to eq(135)
          end

          it "mirrors the processor flow of funds when the dispute predates the debit snapshot" do
            # Disputes debited before the snapshot existed had their debit booked straight
            # from the processor flow of funds, so the re-credit must mirror the same flow
            # of funds — reconstructing a canonical amount could diverge from what was
            # actually debited (e.g. when a refund landed after formalization but before
            # the debit read the refundable gross).
            dispute = create(:dispute_formalized, purchase: @p, formalized_at: 1.day.ago)
            create(:refund, purchase: @p, amount_cents: 30, total_transaction_cents: 30, creator_tax_cents: 0, gumroad_tax_cents: 0)
            @p.update!(stripe_partially_refunded: true)
            expect(@p.presentment_dispute_debited_gross_cents).to be_nil

            Purchase.handle_charge_event(@e)
            @p.reload

            expect(dispute.reload.state).to eq("won")
            balance_transaction = Credit.last.balance_transaction
            expect(balance_transaction.issued_amount_currency).to eq(Currency::CAD)
            expect(balance_transaction.issued_amount_gross_cents).to eq(135)
          end
        end

        describe "purchase involves an affiliate" do
          let(:user) { @u }
          let(:merchant_account) { create(:merchant_account, user:) }
          let(:link) { @l }
          let(:affiliate_user) { create(:affiliate_user) }
          let(:direct_affiliate) { create(:direct_affiliate, affiliate_user:, seller: user, affiliate_basis_points: 2000, products: [link]) }
          let(:purchase) do
            issued_amount = FlowOfFunds::Amount.new(currency: Currency::USD, cents: 100)
            settled_amount = FlowOfFunds::Amount.new(currency: Currency::CAD, cents: 110)
            gumroad_amount = FlowOfFunds::Amount.new(currency: Currency::USD, cents: 30)
            merchant_account_gross_amount = FlowOfFunds::Amount.new(currency: Currency::CAD, cents: 110)
            merchant_account_net_amount = FlowOfFunds::Amount.new(currency: Currency::CAD, cents: 80)
            create(
                :purchase_with_balance,
                link:, seller: user, stripe_transaction_id: "ch_zitkxbhds3zqlt", merchant_account:,
                total_transaction_cents: 100, fee_cents: 30,
                affiliate: direct_affiliate,
                flow_of_funds: FlowOfFunds.new(
                    issued_amount:,
                    settled_amount:,
                    gumroad_amount:,
                    merchant_account_gross_amount:,
                    merchant_account_net_amount:
                    )
            )
          end
          let(:event_1_flow_of_funds) do
            issued_amount = FlowOfFunds::Amount.new(currency: Currency::USD, cents: -100)
            settled_amount = FlowOfFunds::Amount.new(currency: Currency::CAD, cents: -110)
            gumroad_amount = FlowOfFunds::Amount.new(currency: Currency::USD, cents: -30)
            merchant_account_gross_amount = FlowOfFunds::Amount.new(currency: Currency::CAD, cents: -110)
            merchant_account_net_amount = FlowOfFunds::Amount.new(currency: Currency::CAD, cents: -80)
            FlowOfFunds.new(
                issued_amount:,
                settled_amount:,
                gumroad_amount:,
                merchant_account_gross_amount:,
                merchant_account_net_amount:
                )
          end
          let(:event_1) { build(:charge_event_dispute_formalized, charge_id: "ch_zitkxbhds3zqlt", flow_of_funds: event_1_flow_of_funds) }
          let(:event_2_flow_of_funds) do
            issued_amount = FlowOfFunds::Amount.new(currency: Currency::USD, cents: 100)
            settled_amount = FlowOfFunds::Amount.new(currency: Currency::CAD, cents: 110)
            gumroad_amount = FlowOfFunds::Amount.new(currency: Currency::USD, cents: 30)
            merchant_account_gross_amount = FlowOfFunds::Amount.new(currency: Currency::CAD, cents: 110)
            merchant_account_net_amount = FlowOfFunds::Amount.new(currency: Currency::CAD, cents: 80)
            FlowOfFunds.new(
                issued_amount:,
                settled_amount:,
                gumroad_amount:,
                merchant_account_gross_amount:,
                merchant_account_net_amount:
                )
          end
          let(:event_2) { build(:charge_event_dispute_won, charge_id: "ch_zitkxbhds3zqlt", flow_of_funds: event_2_flow_of_funds) }

          before do
            purchase.reload
            expect(purchase.purchase_success_balance.amount_cents).to eq(6) # 100c - 20c (affiliate fees) + 19c (affiliate's share of Gumroad fee) - 10c (10% flat fee) - 50c - 3c (2.9% cc fee) - (30c fixed cc fee)
            expect(purchase.affiliate_credit.affiliate_credit_success_balance.amount_cents).to eq(1)
            allow_any_instance_of(Purchase).to receive(:fight_chargeback).and_return(true)
            Purchase.handle_charge_event(event_1)
            purchase.reload
            expect(purchase.purchase_chargeback_balance.amount_cents).to eq(0)
            expect(purchase.affiliate_credit.affiliate_credit_chargeback_balance.amount_cents).to eq(0)
          end

          it "creates two credits" do
            expect { Purchase.handle_charge_event(event_2) }.to change { Credit.count }.by(2)
          end

          it "credits the creator" do
            Purchase.handle_charge_event(event_2)
            expect(purchase.seller.credits.last.amount_cents).to eq(purchase.payment_cents - purchase.affiliate_credit_cents)
            expect(purchase.seller.credits.last.chargebacked_purchase_id).to eq(purchase.id)
            expect(purchase.seller.credits.last.merchant_account_id).to eq(purchase.merchant_account_id)
          end

          it "credits the affiliate" do
            Purchase.handle_charge_event(event_2)
            expect(purchase.affiliate_credit.affiliate_user.credits.last.amount_cents).to eq(purchase.affiliate_credit_cents)
            expect(purchase.affiliate_credit.affiliate_user.credits.last.chargebacked_purchase_id).to eq purchase.id
            expect(purchase.affiliate_credit.affiliate_user.credits.last.merchant_account_id).to eq(MerchantAccount.gumroad(purchase.charge_processor_id).id)
          end

          it "updates the balance of the creator" do
            Purchase.handle_charge_event(event_2)
            expect(purchase.seller.credits.last.balance.amount_cents).to eq(6) # 100c - 20c (affiliate fees) + 19c (affiliate's share of Gumroad fee) - 10c (10% flat fee) -50c - 3c (2.9% cc fee) - (30c fixed cc fee)
            expect(purchase.seller.credits.last.balance.merchant_account_id).to eq(purchase.merchant_account_id)
            expect(purchase.seller.credits.last.balance.merchant_account_id).to eq(purchase.purchase_success_balance.merchant_account_id)
          end

          it "updates the balance of the affiliate" do
            Purchase.handle_charge_event(event_2)
            expect(purchase.affiliate_credit.affiliate_user.credits.last.balance.amount_cents).to eq(1)
            expect(purchase.affiliate_credit.affiliate_user.credits.last.balance.merchant_account_id).to eq(MerchantAccount.gumroad(purchase.charge_processor_id).id)
            expect(purchase.affiliate_credit.affiliate_user.credits.last.balance.merchant_account_id).to eq(purchase.affiliate_credit.affiliate_credit_success_balance.merchant_account_id)
          end

          context "when the money could not be sent to the seller's Stripe account" do
            let(:event_2_flow_of_funds) do
              FlowOfFunds.new(
                issued_amount: FlowOfFunds::Amount.new(currency: Currency::USD, cents: 100),
                settled_amount: FlowOfFunds::Amount.new(currency: Currency::USD, cents: 100),
                gumroad_amount: FlowOfFunds::Amount.new(currency: Currency::USD, cents: 30)
              )
            end

            it "credits the seller on the balance that Gumroad holds, in USD" do
              Purchase.handle_charge_event(event_2)

              seller_share = purchase.payment_cents - purchase.affiliate_credit_cents
              credit = user.credits.last
              expect(purchase.reload.dispute.state).to eq("won")
              expect(credit.amount_cents).to eq(seller_share)
              expect(credit.merchant_account).to eq(MerchantAccount.gumroad(purchase.charge_processor_id))
              expect(credit.balance_transaction.balance.merchant_account).to eq(MerchantAccount.gumroad(purchase.charge_processor_id))
              expect(credit.balance_transaction.holding_amount_currency).to eq(Currency::USD)
              expect(credit.balance_transaction.holding_amount_net_cents).to eq(seller_share)
              expect(affiliate_user.credits.last.amount_cents).to eq(purchase.affiliate_credit_cents)
            end
          end

          it "creates two balance transactions for the dispute won" do
            Purchase.handle_charge_event(event_2)
            balance_transaction_1, balance_transaction_2 = BalanceTransaction.last(2)

            expect(balance_transaction_1.user).to eq(affiliate_user)
            expect(balance_transaction_1.merchant_account).to eq(purchase.affiliate_merchant_account)
            expect(balance_transaction_1.refund).to eq(purchase.refunds.last)
            expect(balance_transaction_1.issued_amount_currency).to eq(Currency::USD)
            expect(balance_transaction_1.issued_amount_gross_cents).to eq(purchase.affiliate_credit_cents)
            expect(balance_transaction_1.issued_amount_net_cents).to eq(purchase.affiliate_credit_cents)
            expect(balance_transaction_1.holding_amount_currency).to eq(Currency::USD)
            expect(balance_transaction_1.holding_amount_gross_cents).to eq(purchase.affiliate_credit_cents)
            expect(balance_transaction_1.holding_amount_net_cents).to eq(purchase.affiliate_credit_cents)

            expect(balance_transaction_2.user).to eq(user)
            expect(balance_transaction_2.merchant_account).to eq(purchase.merchant_account)
            expect(balance_transaction_2.refund).to eq(purchase.refunds.last)
            expect(balance_transaction_2.issued_amount_currency).to eq(Currency::USD)
            expect(balance_transaction_2.issued_amount_currency).to eq(event_2_flow_of_funds.issued_amount.currency)
            expect(balance_transaction_2.issued_amount_gross_cents).to eq(purchase.total_transaction_cents)
            expect(balance_transaction_2.issued_amount_gross_cents).to eq(event_2_flow_of_funds.issued_amount.cents)
            expect(balance_transaction_2.issued_amount_net_cents).to eq((purchase.payment_cents - purchase.affiliate_credit_cents))
            expect(balance_transaction_2.holding_amount_currency).to eq(Currency::CAD)
            expect(balance_transaction_2.holding_amount_currency).to eq(event_2_flow_of_funds.merchant_account_gross_amount.currency)
            expect(balance_transaction_2.holding_amount_currency).to eq(event_2_flow_of_funds.merchant_account_net_amount.currency)
            expect(balance_transaction_2.holding_amount_gross_cents).to eq(event_2_flow_of_funds.merchant_account_gross_amount.cents)
            expect(balance_transaction_2.holding_amount_net_cents).to eq(event_2_flow_of_funds.merchant_account_net_amount.cents)
          end
        end

        context "for a subscription purchase" do
          before do
            transaction_id = "ch_zitkxbhds3zqlt"
            purchase = create(:membership_purchase, stripe_transaction_id: transaction_id,
                                                    price_cents: 100, chargeback_date: Date.today - 10.days)
            @subscription = purchase.subscription
            @subscription.cancel_effective_immediately!(by_buyer: true)
            expect(@subscription.reload).not_to be_alive

            @event = build(:charge_event_dispute_won, charge_id: transaction_id)
          end

          it "restarts the subscription" do
            Purchase.handle_charge_event(@event)

            @subscription.reload
            expect(@subscription).to be_alive
            expect(@subscription.cancelled_at).to be_nil
            expect(@subscription.user_requested_cancellation_at).to be_nil
          end

          it "notifies the customer with a custom message" do
            mail_double = double
            allow(mail_double).to receive(:deliver_later)
            allow(CustomerMailer).to receive(:subscription_restarted).and_return(mail_double)

            Purchase.handle_charge_event(@event)

            expect(CustomerMailer).to have_received(:subscription_restarted).with(@subscription.id, Subscription::ResubscriptionReason::PAYMENT_ISSUE_RESOLVED)
          end

          context "when the seller has since converted the product away from a membership" do
            before do
              product = @subscription.link
              product.is_recurring_billing = false
              product.native_type = Link::NATIVE_TYPE_COURSE
              product.save!(validate: false)
            end

            it "still restarts the subscription" do
              Purchase.handle_charge_event(@event)

              expect(@subscription.reload).to be_alive
              expect(@subscription.cancelled_at).to be_nil
            end
          end

          context "when the subscription has already ended" do
            before do
              @subscription.update!(ended_at: 1.day.ago)
            end

            # resubscribe! never clears ended_at, so restarting an ended subscription would tell
            # the buyer and seller it is back while alive? still returns false.
            it "leaves it ended and sends no restart notification" do
              mail_double = double
              allow(mail_double).to receive(:deliver_later)
              allow(CustomerMailer).to receive(:subscription_restarted).and_return(mail_double)

              Purchase.handle_charge_event(@event)

              expect(@subscription.reload.ended_at).to be_present
              expect(@subscription).not_to be_alive
              expect(CustomerMailer).not_to have_received(:subscription_restarted)
            end
          end
        end

        context "for a gift purchase" do
          before do
            product = create(:product, price_cents: 600)
            gifter_email = "gifter@foo.com"
            giftee_email = "giftee@foo.com"
            transaction_id = "ch_12345"
            gift = create(:gift, gifter_email:, giftee_email:, link: product)
            @gifter_purchase = create(:purchase, link: product, price_cents: product.price_cents, email: gifter_email,
                                                 chargeback_date: Date.today - 10.days, stripe_transaction_id: transaction_id)
            gift.gifter_purchase = @gifter_purchase
            @gifter_purchase.is_gift_sender_purchase = true
            @gifter_purchase.save!
            @giftee_purchase = gift.giftee_purchase = create(:purchase, link: product, email: giftee_email, price_cents: 0,
                                                                        stripe_transaction_id: nil, stripe_fingerprint: nil, chargeback_date: Date.today - 10.days,
                                                                        is_gift_receiver_purchase: true, purchase_state: "gift_receiver_purchase_successful")
            gift.mark_successful
            gift.save!

            @event = build(:charge_event_dispute_won, charge_id: transaction_id)
          end

          it "marks both gifter and giftee purchases as chargeback reversed" do
            expect(@gifter_purchase.chargedback?).to be true
            expect(@giftee_purchase.chargedback?).to be true
            expect(@gifter_purchase.chargeback_reversed?).to be false
            expect(@giftee_purchase.chargeback_reversed?).to be false

            Purchase.handle_charge_event(@event)

            expect(@gifter_purchase.reload.chargeback_reversed?).to be true
            expect(@giftee_purchase.reload.chargeback_reversed?).to be true
          end
        end

        describe "dispute object" do
          let!(:purchase) { create(:purchase, link: @l, seller: @l.user, stripe_transaction_id: "1", price_cents: 100, fee_cents: 30, total_transaction_cents: 100, chargeback_date: Time.current) }
          let(:event) { build(:charge_event_dispute_won, charge_id: "1", extras: { charge_processor_dispute_id: "2" }) }
          let(:frozen_time) { Time.zone.local(2015, 9, 8, 4, 57) }

          describe "dispute object already exists for purchase" do
            describe "existing dispute object has won state already" do
              before do
                Purchase.handle_charge_event(event)
              end

              it "raises an error because the dispute cannot be transitioned into won twice" do
                expect { Purchase.handle_charge_event(event) }.to raise_error(StateMachines::InvalidTransition)
              end
            end

            it "raises instead of crediting twice when another event wins the dispute first" do
              create(:dispute_formalized, purchase:, charge_processor_id: "stripe", charge_processor_dispute_id: "2")
              stale_purchase = Purchase.find(purchase.id)
              stale_purchase.dispute
              Purchase.handle_charge_event(event)

              expect { stale_purchase.handle_event_dispute_won!(event) }.to raise_error(StateMachines::InvalidTransition)
              expect(Credit.where(dispute: purchase.reload.dispute).count).to eq(1)
            end

            describe "existing dispute object has lost state already" do
              before do
                Purchase.handle_charge_event(event)
                purchase.dispute.state = :lost
                purchase.dispute.save!
                travel_to(frozen_time) do
                  Purchase.handle_charge_event(event)
                end
              end

              it "marks the dispute as won" do
                expect { Purchase.handle_charge_event(event) }.to raise_error(StateMachines::InvalidTransition)
                purchase.reload
                expect(purchase.dispute.state).to eq("won")
                expect(purchase.dispute.won_at).to eq(frozen_time)
              end
            end

            describe "existing dispute object has created state" do
              before do
                Purchase.handle_charge_event(event)
                purchase.reload
                purchase.dispute.state = :created
                purchase.dispute.save!
                travel_to(frozen_time) do
                  Purchase.handle_charge_event(event)
                end
                purchase.reload
              end

              it "does not create a new dispute" do
                expect(Dispute.where(purchase_id: purchase.id).count).to eq(1)
              end

              it "marks the dispute as won" do
                purchase.reload
                expect(purchase.dispute.state).to eq("won")
                expect(purchase.dispute.won_at).to eq(frozen_time)
              end

              it "references the dispute on the credit" do
                purchase.reload
                expect(Credit.last.dispute).to eq(purchase.dispute)
              end
            end
          end

          describe "dispute object doesn't yet exist for purchase" do
            before do
              travel_to(frozen_time) do
                Purchase.handle_charge_event(event)
              end
              purchase.reload
            end

            it "creates a dispute" do
              expect(purchase.dispute).to be_a(Dispute)
            end

            it "sets the disputes charge processor id from the purchase" do
              expect(purchase.dispute.charge_processor_id).to eq(purchase.charge_processor_id)
            end

            it "sets the dipsutes charge processor dispute id from the event" do
              expect(purchase.dispute.charge_processor_dispute_id).to eq(event.extras[:charge_processor_dispute_id])
            end

            it "marks the dispute as won" do
              expect(purchase.dispute.state).to eq("won")
              expect(purchase.dispute.won_at).to eq(frozen_time)
            end

            it "references the dispute on the credit" do
              purchase.reload
              expect(Credit.last.dispute).to eq(purchase.dispute)
            end
          end
        end

        describe "already refunded" do
          let(:refund_flow_of_funds) { FlowOfFunds.build_simple_flow_of_funds(Currency::USD, -100) }

          before do
            @p.refund_purchase!(refund_flow_of_funds, nil)
          end

          it "does not credit the creator" do
            count = Credit.all.count

            Purchase.handle_charge_event(@e)
            expect(Credit.all.count).to eq(count)
          end

          it "does not email the creator" do
            mail_double = double
            allow(mail_double).to receive(:deliver_later)
            expect(ContactingCreatorMailer).to_not receive(:chargeback_won)
            expect(ContactingCreatorMailer).to_not receive(:credit_notification)
            Purchase.handle_charge_event(@e)
          end

          it "sets chargeback reversed flag" do
            Purchase.handle_charge_event(@e)
            expect(@p.reload.chargeback_reversed).to be(true)
          end
        end

        describe "was never chargedback in the first place" do
          before do
            @p.chargeback_date = nil
            @p.save!
          end

          it "notifies error tracker" do
            expect(ErrorNotifier).to receive(:notify).with("Invalid charge event received for successful Purchase #{@p.external_id} - " \
                                                     "received reversal won notification with ID #{@e.charge_event_id} but was not disputed.")
            Purchase.handle_charge_event(@e)
          end

          describe "should do none of the normal things that happen on this event to the purchase" do
            it "does not credit the creator" do
              count = Credit.all.count

              Purchase.handle_charge_event(@e)
              expect(Credit.all.count).to eq(count)
            end

            it "does not email the creator" do
              mail_double = double
              allow(mail_double).to receive(:deliver_later)
              expect(ContactingCreatorMailer).to_not receive(:chargeback_won)
              expect(ContactingCreatorMailer).to_not receive(:credit_notification)
              Purchase.handle_charge_event(@e)
            end

            it "does not set chargeback reversed flag" do
              Purchase.handle_charge_event(@e)
              expect(@p.reload.chargeback_reversed).to be(false)
            end
          end
        end
      end

      context "when dispute won for a charge" do
        let(:user) { create(:user) }
        let(:product) { create(:product, user:) }
        let(:transaction_id) { "ch_charge_123" }
        let!(:purchase) { create(:purchase, link: product, stripe_transaction_id: transaction_id, chargeback_date: 10.days.ago) }
        let!(:charge) { create(:charge, processor_transaction_id: transaction_id, amount_cents: 111, disputed_at: 10.days.ago, purchases: [purchase]) }

        let(:event) { build(:charge_event_dispute_won, charge_id: transaction_id) }

        it "persists chargeback_reversed flag on the disputed purchases" do
          expect do
            charge.handle_event(event)
          end.to change { charge.reload.dispute_reversed_at }.from(nil).to(be_present)
             .and change { purchase.reload.chargeback_reversed }.from(false).to(true)
        end
      end

      # gumroad-private#1705: the chargeable resolver returns the Charge before the Purchase for a
      # shared processor transaction id, so a case formalized at purchase grain and closed at
      # charge grain used to build a SECOND dispute row and leave the original `formalized`
      # forever. The close must land on the row the case already owns.
      context "when a close event resolves to the charge but the case is already recorded on a purchase" do
        let(:seller) { create(:user) }
        let(:product) { create(:product, user: seller) }
        let(:transaction_id) { "ch_mixed_grain_1705" }
        let(:processor_dispute_id) { "PP-D-1705" }
        let!(:purchase) do
          create(:purchase, link: product, seller:, stripe_transaction_id: transaction_id,
                            price_cents: 100, total_transaction_cents: 100, fee_cents: 30,
                            chargeback_date: 10.days.ago)
        end
        let!(:charge) do
          create(:charge, processor_transaction_id: transaction_id, amount_cents: 100,
                          disputed_at: 10.days.ago, purchases: [purchase],
                          merchant_account: create(:merchant_account, user: create(:user), charge_processor_merchant_id: "acct_1705_#{SecureRandom.hex(6)}"))
        end
        let!(:existing_dispute) do
          create(:dispute_formalized, purchase:, charge_processor_id: StripeChargeProcessor.charge_processor_id,
                                      charge_processor_dispute_id: processor_dispute_id)
        end
        let(:event) do
          build(:charge_event_dispute_lost, charge_id: transaction_id,
                                            extras: { charge_processor_dispute_id: processor_dispute_id })
        end

        it "closes the existing purchase-grain dispute instead of building a second row" do
          expect { charge.handle_event(event) }.not_to change { Dispute.count }

          expect(existing_dispute.reload.state).to eq("lost")
          expect(Dispute.where(charge_processor_dispute_id: processor_dispute_id).count).to eq(1)
        end

        it "does not reparent the dispute onto the charge" do
          charge.handle_event(event)
          expect(existing_dispute.reload.purchase_id).to eq(purchase.id)
          expect(existing_dispute.charge_id).to be_nil
        end

        context "when the close is a win" do
          let(:event) do
            build(:charge_event_dispute_won, charge_id: transaction_id,
                                             extras: { charge_processor_dispute_id: processor_dispute_id })
          end

          it "closes the existing row and reverses the chargeback on the purchase" do
            expect { charge.handle_event(event) }.not_to change { Dispute.count }
            expect(existing_dispute.reload.state).to eq("won")
            expect(purchase.reload.chargeback_reversed).to be(true)
          end
        end

        context "when a formalization replays at the other grain" do
          let(:event) do
            build(:charge_event_dispute_formalized, charge_id: transaction_id,
                                                    extras: { reason: "fraud", charge_processor_dispute_id: processor_dispute_id })
          end

          it "is a no-op rather than a second formalization with its own side-effect marker" do
            expect { charge.handle_event(event) }.not_to change { Dispute.count }
            expect(existing_dispute.reload.state).to eq("formalized")
          end
        end

        context "when the processor dispute id is blank" do
          let!(:existing_dispute) do
            create(:dispute_formalized, purchase:, charge_processor_id: StripeChargeProcessor.charge_processor_id,
                                        charge_processor_dispute_id: nil)
          end
          let(:event) { build(:charge_event_dispute_lost, charge_id: transaction_id) }

          it "cannot form a case key and falls back to the has_one, as before" do
            charge.handle_event(event)
            expect(charge.reload.dispute).to be_present
          end
        end
      end

      describe "dispute lost" do
        let(:initial_balance) { 200 }
        let(:seller) { create(:user, unpaid_balance_cents: initial_balance) }
        let(:product) { create(:product, user: seller) }
        let!(:purchase) do
          create(
              :purchase,
              link: product,
              seller:,
              stripe_transaction_id: "ch_zitkxbhds3zqlt",
              price_cents: 100,
              total_transaction_cents: 100,
              fee_cents: 30
          )
        end
        let(:event) { build(:charge_event_dispute_lost, charge_id: "ch_zitkxbhds3zqlt") }

        it "doesn't affect seller balance" do
          Purchase.handle_charge_event(event)
          purchase.reload
          seller.reload
          expect(seller.unpaid_balance_cents).to eq initial_balance
        end

        it "updates purchase current status" do
          Purchase.handle_charge_event(event)
          expect(purchase.reload.stripe_status).to eq event.comment
        end

        context "when the product doesn't have refund policy enabled" do
          it "sends an email to the seller" do
            mail_double = double
            allow(mail_double).to receive(:deliver_later)
            expect(ContactingCreatorMailer).to receive(:chargeback_lost_no_refund_policy).and_return(mail_double)
            Purchase.handle_charge_event(event)
          end
        end

        context "when the product has a refund policy enabled" do
          let!(:refund_policy) { create(:product_refund_policy, seller:, product:) }

          before do
            product.update!(product_refund_policy_enabled: true)
          end

          it "doesn't send an email to the seller" do
            mail_double = double
            allow(mail_double).to receive(:deliver_later)
            expect(ContactingCreatorMailer).to_not receive(:chargeback_lost_no_refund_policy)
            Purchase.handle_charge_event(event)
          end
        end

        context "when the lost dispute email is on for the seller" do
          before { Feature.activate_user(:lost_dispute_email, seller) }

          it "emails the seller once when the product has no refund policy" do
            expect(ContactingCreatorMailer).not_to receive(:chargeback_lost_no_refund_policy)
            expect { Purchase.handle_charge_event(event) }
              .to have_enqueued_mail(ContactingCreatorMailer, :chargeback_lost).once.with { |id| expect(id).to eq(purchase.reload.dispute.id) }
          end

          it "emails the seller when the product has a refund policy" do
            create(:product_refund_policy, seller:, product:)
            product.update!(product_refund_policy_enabled: true)

            expect { Purchase.handle_charge_event(event) }.to have_enqueued_mail(ContactingCreatorMailer, :chargeback_lost).once
          end
        end

        context "with an unsubmitted dispute evidence on the purchase" do
          let!(:dispute) { create(:dispute_formalized, purchase:) }
          let!(:dispute_evidence) { create(:dispute_evidence, dispute:) }

          it "resolves the dispute evidence as rejected" do
            Purchase.handle_charge_event(event)
            expect(dispute_evidence.reload.resolved?).to eq(true)
            expect(dispute_evidence.resolution).to eq(DisputeEvidence::RESOLUTION_REJECTED)
            expect(dispute_evidence.error_message).to include("Dispute closed (lost)")
          end
        end

        describe "dispute object" do
          let!(:purchase) { create(:purchase, link: product, seller:, stripe_transaction_id: "1", price_cents: 100, fee_cents: 30, total_transaction_cents: 100, chargeback_date: Time.current) }
          let(:event) { build(:charge_event_dispute_lost, charge_id: "1", extras: { charge_processor_dispute_id: "2" }) }
          let(:frozen_time) { Time.zone.local(2015, 9, 8, 4, 57) }

          describe "dispute object already exists for purchase" do
            describe "existing dispute object has lost state already" do
              before do
                Purchase.handle_charge_event(event)
              end

              it "raises an error because the dispute cannot be transitioned into lost twice" do
                expect { Purchase.handle_charge_event(event) }.to raise_error(StateMachines::InvalidTransition)
              end
            end

            describe "existing dispute object has won state already" do
              before do
                Purchase.handle_charge_event(event)
                purchase.dispute.state = :won
                purchase.dispute.save!
                travel_to(frozen_time) do
                  Purchase.handle_charge_event(event)
                end
              end

              it "marks the dispute as lost" do
                expect { Purchase.handle_charge_event(event) }.to raise_error(StateMachines::InvalidTransition)
                purchase.reload
                expect(purchase.dispute.state).to eq("lost")
                expect(purchase.dispute.lost_at).to eq(frozen_time)
              end
            end

            describe "existing dispute object has created state" do
              before do
                Purchase.handle_charge_event(event)
                purchase.dispute.state = :created
                purchase.dispute.save!
                travel_to(frozen_time) do
                  Purchase.handle_charge_event(event)
                end
              end

              it "does not create a new dispute" do
                expect(Dispute.where(purchase_id: purchase.id).count).to eq(1)
              end

              it "marks the dispute as lost" do
                purchase.reload
                expect(purchase.dispute.state).to eq("lost")
                expect(purchase.dispute.lost_at).to eq(frozen_time)
              end
            end
          end

          describe "dispute object doesn't yet exist for purchase" do
            before do
              travel_to(frozen_time) do
                Purchase.handle_charge_event(event)
              end
            end

            it "creates a dispute" do
              expect(purchase.dispute).to be_a(Dispute)
            end

            it "sets the disputes charge processor id from the purchase" do
              expect(purchase.dispute.charge_processor_id).to eq(purchase.charge_processor_id)
            end

            it "sets the dipsutes charge processor dispute id from the event" do
              expect(purchase.dispute.charge_processor_dispute_id).to eq(event.extras[:charge_processor_dispute_id])
            end

            it "marks the dispute as lost" do
              expect(purchase.dispute.state).to eq("lost")
              expect(purchase.dispute.lost_at).to eq(frozen_time)
            end
          end
        end

        context "when the purchase is partially refunded and not fully reversed" do
          let!(:partially_refunded_purchase) do
            create(
              :purchase,
              link: product,
              seller:,
              stripe_transaction_id: "ch_partial_refund_lost",
              price_cents: 100,
              total_transaction_cents: 100,
              fee_cents: 30,
              chargeback_date: 1.day.ago,
              stripe_partially_refunded: true,
              stripe_refunded: false,
              charge_processor_id: PaypalChargeProcessor.charge_processor_id,
            )
          end
          let(:partial_refund_event) { build(:charge_event_dispute_lost, charge_id: "ch_partial_refund_lost") }

          it "restores access by setting chargeback_reversed" do
            expect do
              Purchase.handle_charge_event(partial_refund_event)
            end.to change { partially_refunded_purchase.reload.chargeback_reversed }.from(false).to(true)
          end

          it "marks the dispute as lost" do
            Purchase.handle_charge_event(partial_refund_event)
            expect(partially_refunded_purchase.reload.dispute.state).to eq("lost")
          end

          it "does not credit the seller's balance" do
            expect do
              Purchase.handle_charge_event(partial_refund_event)
            end.not_to change { Credit.count }
          end
        end

        context "when the purchase is fully refunded" do
          let!(:fully_refunded_purchase) do
            create(
              :purchase,
              link: product,
              seller:,
              stripe_transaction_id: "ch_fully_refunded_lost",
              price_cents: 100,
              total_transaction_cents: 100,
              fee_cents: 30,
              chargeback_date: 1.day.ago,
              stripe_partially_refunded: false,
              stripe_refunded: true,
              charge_processor_id: PaypalChargeProcessor.charge_processor_id,
            )
          end
          let(:fully_refunded_event) { build(:charge_event_dispute_lost, charge_id: "ch_fully_refunded_lost") }

          it "does not restore access" do
            expect do
              Purchase.handle_charge_event(fully_refunded_event)
            end.not_to change { fully_refunded_purchase.reload.chargeback_reversed }
          end
        end

        context "when there is no refund at all" do
          let!(:unrefunded_purchase) do
            create(
              :purchase,
              link: product,
              seller:,
              stripe_transaction_id: "ch_unrefunded_lost",
              price_cents: 100,
              total_transaction_cents: 100,
              fee_cents: 30,
              chargeback_date: 1.day.ago,
              stripe_partially_refunded: false,
              stripe_refunded: false,
              charge_processor_id: PaypalChargeProcessor.charge_processor_id,
            )
          end
          let(:unrefunded_event) { build(:charge_event_dispute_lost, charge_id: "ch_unrefunded_lost") }

          it "does not restore access" do
            expect do
              Purchase.handle_charge_event(unrefunded_event)
            end.not_to change { unrefunded_purchase.reload.chargeback_reversed }
          end
        end

        context "when a Stripe purchase is partially refunded and the dispute is lost" do
          let!(:stripe_partially_refunded_purchase) do
            create(
              :purchase,
              link: product,
              seller:,
              stripe_transaction_id: "ch_stripe_partial_refund_lost",
              price_cents: 100,
              total_transaction_cents: 100,
              fee_cents: 30,
              chargeback_date: 1.day.ago,
              stripe_partially_refunded: true,
              stripe_refunded: false,
              charge_processor_id: StripeChargeProcessor.charge_processor_id,
            )
          end
          let(:stripe_event) { build(:charge_event_dispute_lost, charge_id: "ch_stripe_partial_refund_lost") }

          it "does not restore access (Stripe-lost disputes pull funds via the bank)" do
            expect do
              Purchase.handle_charge_event(stripe_event)
            end.not_to change { stripe_partially_refunded_purchase.reload.chargeback_reversed }
          end
        end

        context "when the dispute was previously won (won => lost flip)" do
          let!(:flipped_purchase) do
            create(
              :purchase,
              link: product,
              seller:,
              stripe_transaction_id: "ch_won_then_lost",
              price_cents: 100,
              total_transaction_cents: 100,
              fee_cents: 30,
              chargeback_date: 2.days.ago,
              chargeback_reversed: true,
              charge_processor_id: StripeChargeProcessor.charge_processor_id,
            )
          end
          let(:flip_event) { build(:charge_event_dispute_lost, charge_id: "ch_won_then_lost") }

          before do
            create(:dispute_formalized, purchase: flipped_purchase, state: "won", won_at: 1.day.ago)
          end

          it "clears chargeback_reversed so the buyer loses access again" do
            expect do
              Purchase.handle_charge_event(flip_event)
            end.to change { flipped_purchase.reload.chargeback_reversed }.from(true).to(false)
          end

          it "marks the dispute lost" do
            Purchase.handle_charge_event(flip_event)
            expect(flipped_purchase.reload.dispute.reload.state).to eq("lost")
          end

          it "restores the seller's payout chargeback gate" do
            payout = ScheduledPayout.new(user: seller)
            expect(payout.user_has_active_chargebacks?).to be(false)

            Purchase.handle_charge_event(flip_event)

            expect(payout.user_has_active_chargebacks?).to be(true)
          end

          it "keeps the buyer out of their library" do
            Purchase.handle_charge_event(flip_event)
            expect(Purchase.for_library.where(id: flipped_purchase.id)).to be_empty
          end
        end

        context "when a won => lost flip involves a gift" do
          let!(:gifter_purchase) do
            create(
              :purchase,
              link: product,
              seller:,
              stripe_transaction_id: "ch_gift_won_then_lost",
              price_cents: 100,
              total_transaction_cents: 100,
              fee_cents: 30,
              chargeback_date: 2.days.ago,
              chargeback_reversed: true,
              is_gift_sender_purchase: true,
              charge_processor_id: StripeChargeProcessor.charge_processor_id,
            )
          end
          let!(:giftee_purchase) do
            create(:purchase, link: product, seller:, is_gift_receiver_purchase: true, chargeback_reversed: true)
          end
          let(:gift_event) { build(:charge_event_dispute_lost, charge_id: "ch_gift_won_then_lost") }

          before do
            create(:gift, gifter_purchase:, giftee_purchase:, link: product)
            create(:dispute_formalized, purchase: gifter_purchase, state: "won", won_at: 1.day.ago)
          end

          it "clears the flag on the giftee purchase too" do
            expect do
              Purchase.handle_charge_event(gift_event)
            end.to change { giftee_purchase.reload.chargeback_reversed }.from(true).to(false)
          end
        end

        context "when a won => lost flip arrives at charge grain" do
          let(:charge_transaction_id) { "ch_charge_won_then_lost" }
          let!(:first_purchase) do
            create(:purchase, link: product, seller:, stripe_transaction_id: charge_transaction_id,
                              chargeback_date: 10.days.ago, chargeback_reversed: true)
          end
          let!(:second_purchase) do
            create(:purchase, link: product, seller:, stripe_transaction_id: charge_transaction_id,
                              chargeback_date: 10.days.ago, chargeback_reversed: true)
          end
          let!(:charge) do
            create(:charge, processor_transaction_id: charge_transaction_id, amount_cents: 222,
                            disputed_at: 10.days.ago, dispute_reversed_at: 1.day.ago,
                            merchant_account: create(:merchant_account, charge_processor_merchant_id: "acct_flip_#{SecureRandom.hex(6)}"),
                            purchases: [first_purchase, second_purchase])
          end
          let(:charge_flip_event) { build(:charge_event_dispute_lost, charge_id: charge_transaction_id) }

          before { create(:dispute, charge:, purchase: nil, state: "won", won_at: 1.day.ago) }

          it "clears dispute_reversed_at on the charge" do
            expect do
              charge.handle_event(charge_flip_event)
            end.to change { charge.reload.dispute_reversed_at }.from(be_present).to(nil)
          end

          it "clears the flag on every purchase in the charge" do
            charge.handle_event(charge_flip_event)

            expect(first_purchase.reload.chargeback_reversed).to be(false)
            expect(second_purchase.reload.chargeback_reversed).to be(false)
          end

          it "rolls back the lost transition when a purchase write raises, so a redelivery can retry it" do
            allow_any_instance_of(Purchase).to receive(:mark_product_purchases_as_not_chargeback_reversed!) do |purchase|
              raise ActiveRecord::RecordInvalid.new(purchase) if purchase.id == second_purchase.id
            end

            expect { charge.handle_event(charge_flip_event) }.to raise_error(ActiveRecord::RecordInvalid)

            expect(charge.reload.dispute.state).to eq("won")
            expect(first_purchase.reload.chargeback_reversed).to be(true)
            expect(charge.dispute_reversed_at).to be_present

            allow_any_instance_of(Purchase).to receive(:mark_product_purchases_as_not_chargeback_reversed!).and_call_original
            charge.handle_event(charge_flip_event)

            expect(charge.reload.dispute.state).to eq("lost")
            expect(first_purchase.reload.chargeback_reversed).to be(false)
            expect(second_purchase.reload.chargeback_reversed).to be(false)
            expect(charge.dispute_reversed_at).to be_nil
          end
        end
      end
    end

    describe "bundle purchase" do
      let!(:purchase) { create(:purchase, link: create(:product, :bundle), stripe_transaction_id: "ch_12345") }

      before do
        purchase.create_artifacts_and_send_receipt!
      end

      describe "chargeback" do
        it "marks all bundle product purchases as chargedback" do
          expect_any_instance_of(Purchase).to receive(:mark_product_purchases_as_chargedback!)
          Purchase.handle_charge_event(build(:charge_event_dispute_formalized, charge_id: purchase.stripe_transaction_id))
        end
      end

      describe "chargeback reversed" do
        before { purchase.update!(chargeback_date: 1.day.ago) }

        it "marks all bundle product purchases as chargeback reversed" do
          expect_any_instance_of(Purchase).to receive(:mark_product_purchases_as_chargeback_reversed!)
          Purchase.handle_charge_event(build(:charge_event_dispute_won, charge_id: purchase.stripe_transaction_id))
        end
      end

      describe "chargeback reversed via partial-refund dispute lost" do
        before do
          purchase.update!(
            chargeback_date: 1.day.ago,
            stripe_partially_refunded: true,
            charge_processor_id: PaypalChargeProcessor.charge_processor_id,
          )
        end

        it "marks all bundle product purchases as chargeback reversed" do
          expect_any_instance_of(Purchase).to receive(:mark_product_purchases_as_chargeback_reversed!)
          Purchase.handle_charge_event(build(:charge_event_dispute_lost, charge_id: purchase.stripe_transaction_id))
        end
      end
    end
  end

  describe "#create_dispute_evidence_if_needed!" do
    let(:disputed_purchase) do create(:disputed_purchase, full_name: "John Example", street_address: "123 Sample St",
                                                          city: "San Francisco", state: "CA", country: "United States",
                                                          zip_code: "12343", ip_state: "California", ip_country: "United States",
                                                          credit_card_zipcode: "1234",  link: create(:physical_product),
                                                          url_redirect: create(:url_redirect)) end
    let!(:shipment) do create(:shipment, carrier: "UPS", tracking_number: "123456", purchase: disputed_purchase,
                                         ship_state: "shipped", shipped_at: DateTime.parse("2023-02-10 14:55:32")) end

    before do
      create_list(:purchase, 2, email: disputed_purchase.email)
      create(:dispute_formalized, purchase: disputed_purchase)
    end

    context "when purchase is not eligible" do
      before do
        allow_any_instance_of(Purchase).to receive(:eligible_for_dispute_evidence?).and_return(false)
      end

      it "does nothing" do
        expect(DisputeEvidence).not_to receive(:create_from_dispute!)
        expect(disputed_purchase.create_dispute_evidence_if_needed!).to be nil
      end
    end

    context "when the purchase is not charged back" do
      before do
        expect(disputed_purchase).to receive(:disputed?).and_return(false)
      end

      it "does nothing" do
        expect(DisputeEvidence).not_to receive(:create_from_dispute!)
        expect(disputed_purchase.create_dispute_evidence_if_needed!).to be nil
      end
    end

    it "creates a dispute evidence" do
      expect do
        disputed_purchase.create_dispute_evidence_if_needed!
      end.to change { DisputeEvidence.count }.by(1)
    end
  end

  describe "#eligible_for_dispute_evidence?" do
    let(:purchase) { create(:purchase) }

    context "when processor is PayPal" do
      before { purchase.update!(charge_processor_id: PaypalChargeProcessor.charge_processor_id) }

      it "returns false" do
        expect(purchase.eligible_for_dispute_evidence?).to be(false)
      end
    end

    context "when processor is Braintree" do
      before { purchase.update!(charge_processor_id: BraintreeChargeProcessor.charge_processor_id) }

      it "returns false" do
        expect(purchase.eligible_for_dispute_evidence?).to be(false)
      end
    end

    context "when the purchase is made via a Stripe Connect account" do
      before do
        expect_any_instance_of(MerchantAccount).to receive(:is_a_stripe_connect_account?).at_least(:once).and_return(true)
      end

      it "returns true" do
        expect(purchase.eligible_for_dispute_evidence?).to be(true)
      end
    end

    it "returns true" do
      expect(purchase.eligible_for_dispute_evidence?).to be(true)
    end
  end

  describe "#fight_chargeback" do
    let(:disputed_purchase) do create(:disputed_purchase, full_name: "John Example", street_address: "123 Sample St",
                                                          city: "San Francisco", state: "CA", country: "United States",
                                                          zip_code: "12343", ip_state: "California", ip_country: "United States",
                                                          credit_card_zipcode: "1234",  link: create(:physical_product),
                                                          url_redirect: create(:url_redirect)) end
    let!(:shipment) do create(:shipment, carrier: "UPS", tracking_number: "123456", purchase: disputed_purchase,
                                         ship_state: "shipped", shipped_at: DateTime.parse("2023-02-10 14:55:32")) end

    before do
      create_list(:purchase, 2, email: disputed_purchase.email)
      create(:dispute_formalized, purchase: disputed_purchase)

      allow(DisputeEvidence::GenerateUncategorizedTextService).to(
          receive(:perform).with(disputed_purchase).and_return("Sample uncategorized text")
      )
    end

    it "calls ChargeProcessor.fight_chargeback with correct params" do
      sample_image = File.read(Rails.root.join("spec", "support", "fixtures", "test-small.jpg"))
      allow(DisputeEvidence::GenerateReceiptImageService).to receive(:perform).with(disputed_purchase).and_return(sample_image)
      disputed_purchase.create_dispute_evidence_if_needed!

      expect(ChargeProcessor).to receive(:fight_chargeback) do |charge_processor_id, stripe_transaction_id, dispute_evidence, merchant_account:|
        expect(charge_processor_id).to eq disputed_purchase.charge_processor_id
        expect(stripe_transaction_id).to eq disputed_purchase.stripe_transaction_id
        expect(merchant_account).to eq disputed_purchase.merchant_account
        expect(dispute_evidence.customer_purchase_ip).to eq disputed_purchase.ip_address
        expect(dispute_evidence.customer_email).to eq disputed_purchase.email
        expect(dispute_evidence.uncategorized_text).to eq "Sample uncategorized text"
        expect(dispute_evidence.purchased_at).to eq disputed_purchase.created_at
        # The card's own billing address never reaches us as structured data (gumroad-private#1665).
        expect(dispute_evidence.billing_address).to be_nil
        expect(dispute_evidence.shipping_address).to eq "123 Sample St, San Francisco, CA, 12343, United States"
        expect(dispute_evidence.receipt_image).to be_attached
        expect(dispute_evidence.shipping_carrier).to eq "UPS"
        expect(dispute_evidence.shipped_at).to eq shipment.shipped_at
        expect(dispute_evidence.shipping_tracking_number).to eq shipment.tracking_number
      end

      disputed_purchase.fight_chargeback
    end
  end

  describe "fighting chargeback during dispute formalized" do
    it "fights chargeback via stripe" do
      user = create(:user, unpaid_balance_cents: 200)
      link = create(:product, user:)
      purchase = create(:purchase, link:, seller: user, stripe_transaction_id: "ch_zitkxbhds3zqlt", price_cents: 100,
                                   total_transaction_cents: 100, fee_cents: 30)
      event = build(:charge_event_dispute_formalized, charge_id: "ch_zitkxbhds3zqlt")
      Purchase.handle_charge_event(event)
      expect(FightDisputeJob).to have_enqueued_sidekiq_job(purchase.dispute.id)
    end
  end

  describe "#disputed?", :vcr do
    describe "for a Charge" do
      it "returns true if disputed_at is set" do
        expect(create(:charge, disputed_at: Date.today).disputed?).to be true
      end

      it "returns false if disputed_at is not set" do
        expect(create(:charge, disputed_at: nil).disputed?).to be false
      end
    end

    describe "for a Purchase" do
      it "returns true if chargeback_date is set" do
        expect(create(:purchase, chargeback_date: Date.today).disputed?).to be true
      end

      it "returns false if chargeback_date is not set" do
        expect(create(:purchase, chargeback_date: nil).disputed?).to be false
      end
    end
  end
end
