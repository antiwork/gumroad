# frozen_string_literal: true

require "spec_helper"

describe FightDisputeJob do
  include_context "without the weekend window extension"

  describe ".below_contest_minimum?" do
    let(:purchase) { create(:purchase, total_transaction_cents: 20_00) }
    let(:dispute) { create(:dispute_formalized, purchase:) }

    def record_processor_amount(cents, currency = Currency::USD)
      dispute.update!(processor_amount_cents: cents, processor_currency: currency)
      purchase.reload
    end

    it "reads the processor's disputed amount when only part of the sale is disputed" do
      record_processor_amount(10_00)

      expect(described_class.below_contest_minimum?(purchase)).to be(true)
    end

    it "contests a dispute the bank rolled up from several charges, even against a small sale" do
      purchase.update!(total_transaction_cents: 10_00)
      record_processor_amount(30_00)

      expect(described_class.below_contest_minimum?(purchase)).to be(false)
    end

    it "contests a dispute whose amount was never recorded" do
      purchase.update!(total_transaction_cents: 1_00)
      purchase.reload

      expect(described_class.below_contest_minimum?(purchase)).to be(false)
    end

    context "when the buyer paid in their own currency" do
      before do
        purchase.update!(total_transaction_cents: 10_00)
        create(:purchase_presentment, purchase:, presentment_currency: Currency::CAD, presentment_price_cents: 13_50,
                                      presentment_gumroad_tax_cents: 0, presentment_total_cents: 13_50)
      end

      it "converts at the sale's own recorded rate" do
        # 18.90 CAD is 14 USD here, though its CAD cents alone clear the minimum.
        record_processor_amount(18_90, Currency::CAD)
        expect(described_class.below_contest_minimum?(purchase)).to be(true)

        record_processor_amount(20_25, Currency::CAD)
        expect(described_class.below_contest_minimum?(purchase)).to be(false)
      end

      it "contests a dispute in a currency the sale has no rate for" do
        record_processor_amount(1_00, Currency::EUR)

        expect(described_class.below_contest_minimum?(purchase)).to be(false)
      end
    end

    context "for a combined charge" do
      let(:charge) { create(:charge, amount_cents: 10_00) }
      let(:dispute) { create(:dispute_formalized_on_charge, charge:) }

      it "converts at the charge's own recorded rate" do
        create(:charge_presentment, charge:, presentment_currency: Currency::EUR, presentment_total_cents: 9_25)
        # 14.80 EUR is 16 USD here, though its EUR cents alone fall below the minimum.
        dispute.update!(processor_amount_cents: 14_80, processor_currency: Currency::EUR)
        charge.reload

        expect(described_class.below_contest_minimum?(charge)).to be(false)
      end
    end
  end

  describe "#perform" do
    let(:dispute_evidence) { create(:dispute_evidence) }
    let(:dispute) { dispute_evidence.dispute }

    shared_examples_for "submitted dispute evidence" do
      it "fights chargeback" do
        expect_any_instance_of(Purchase).to receive(:fight_chargeback)
        described_class.new.perform(dispute.id)
        expect(dispute_evidence.reload.resolved?).to eq(true)
        expect(dispute_evidence.resolution).to eq(DisputeEvidence::RESOLUTION_SUBMITTED)
      end
    end

    shared_examples_for "does nothing" do
      it "does nothing" do
        expect_any_instance_of(Purchase).not_to receive(:fight_chargeback)
        described_class.new.perform(dispute.id)
      end
    end

    context "when dispute is on a combined charge", :vcr do
      let(:dispute_evidence) { create(:dispute_evidence_on_charge) }

      before do
        dispute_evidence.update_as_not_seller_contacted!
        expect_any_instance_of(Charge).to receive(:fight_chargeback)
      end

      it "submits evidence correctly" do
        described_class.new.perform(dispute.id)

        expect(dispute_evidence.reload.resolved?).to eq(true)
        expect(dispute_evidence.resolution).to eq(DisputeEvidence::RESOLUTION_SUBMITTED)
      end
    end

    context "when the dispute evidence has been resolved" do
      before do
        dispute_evidence.update_as_resolved!(
          resolution: DisputeEvidence::RESOLUTION_SUBMITTED,
          seller_contacted_at: nil
        )
      end

      it_behaves_like "does nothing"
    end

    context "when the disputable has a blank charge_processor_transaction_id" do
      before do
        dispute_evidence.update_as_not_seller_contacted!
        allow_any_instance_of(Purchase).to receive(:charge_processor_transaction_id).and_return(nil)
      end

      it "notifies and marks the dispute evidence as rejected without calling Stripe" do
        expect_any_instance_of(Purchase).not_to receive(:fight_chargeback)
        expect(ErrorNotifier).to receive(:notify).with(/Missing charge processor transaction ID/)
        described_class.new.perform(dispute.id)
        expect(dispute_evidence.reload.resolved?).to eq(true)
        expect(dispute_evidence.resolution).to eq(DisputeEvidence::RESOLUTION_REJECTED)
        expect(dispute_evidence.error_message).to include("Missing charge processor transaction ID")
      end
    end

    context "when the dispute evidence has not been saved" do
      context "when the seller hasn't been contacted" do
        before do
          dispute_evidence.update_as_not_seller_contacted!
        end

        it_behaves_like "submitted dispute evidence"

        context "when the dispute is already closed" do
          let(:error_message) { "(Status 400) (Request req_OagvpePrZlJtTF) This dispute is already closed" }
          before do
            allow_any_instance_of(Purchase).to receive(:fight_chargeback)
              .and_raise(ChargeProcessorInvalidRequestError.new(error_message))
          end

          it "marks the dispute evidence as rejected" do
            described_class.new.perform(dispute.id)
            expect(dispute_evidence.reload.resolved?).to eq(true)
            expect(dispute_evidence.resolution).to eq(DisputeEvidence::RESOLUTION_REJECTED)
            expect(dispute_evidence.error_message).to eq(error_message)
          end
        end
      end

      context "when the seller has been contacted" do
        context "when the seller has saved a response" do
          before do
            dispute_evidence.update_as_seller_submitted!
          end

          # The whole point of holding it: Stripe accepts one submission, so a seller who answers
          # early keeps the rest of their window to revise. Forwarding here would spend it at hour 1.
          context "when there are still hours left to submit evidence" do
            before do
              dispute_evidence.update_as_seller_contacted!
            end

            it_behaves_like "does nothing"
          end

          context "when there are no more hours left to submit evidence" do
            before do
              dispute_evidence.update!(seller_contacted_at: DisputeEvidence::SUBMIT_EVIDENCE_WINDOW_DURATION_IN_HOURS.hours.ago)
            end

            it_behaves_like "submitted dispute evidence"
          end
        end

        context "when the window was extended over a weekend" do
          let(:stamp) { Time.utc(2026, 10, 10, 16, 18) }

          before do
            stub_const("DisputeEvidence::WEEKEND_EXTENSION_STARTS_AT", Time.utc(2026, 10, 5))
            dispute_evidence.update!(seller_contacted_at: stamp)
          end

          it "does nothing after 72 hours, while the extended window is still open" do
            travel_to(stamp + 73.hours) do
              expect_any_instance_of(Purchase).not_to receive(:fight_chargeback)
              described_class.new.perform(dispute.id)
              expect(dispute_evidence.reload.resolved?).to eq(false)
            end
          end

          it "submits once the extended window has closed" do
            travel_to(stamp + 120.hours + 1.minute) do
              expect_any_instance_of(Purchase).to receive(:fight_chargeback)
              described_class.new.perform(dispute.id)
              expect(dispute_evidence.reload.resolution).to eq(DisputeEvidence::RESOLUTION_SUBMITTED)
            end
          end
        end

        context "when the seller has not saved a response" do
          context "when there are still hours left to submit evidence" do
            before do
              dispute_evidence.update_as_seller_contacted!
            end

            it_behaves_like "does nothing"
          end

          context "when there are no more hours left to submit evidence" do
            before do
              dispute_evidence.update!(seller_contacted_at: DisputeEvidence::SUBMIT_EVIDENCE_WINDOW_DURATION_IN_HOURS.hours.ago)
            end

            it_behaves_like "submitted dispute evidence"
          end
        end
      end
    end

    context "when the disputed amount is below the contest minimum" do
      before do
        dispute_evidence.update_as_not_seller_contacted!
        dispute.update!(processor_amount_cents: 14_99, processor_currency: Currency::USD)
      end

      it "does not submit evidence, resolves as not contested and tells the seller" do
        expect_any_instance_of(Purchase).not_to receive(:fight_chargeback)

        expect do
          described_class.new.perform(dispute.id)
        end.to have_enqueued_mail(ContactingCreatorMailer, :chargeback_not_contested).with(dispute.id)

        expect(dispute_evidence.reload.resolution).to eq(DisputeEvidence::RESOLUTION_NOT_CONTESTED)
      end

      it "leaves the evidence unresolved when the notification cannot be enqueued, so the retry still tells the seller" do
        attempts = 0
        allow(ContactingCreatorMailer).to receive(:chargeback_not_contested).and_wrap_original do |original, *args|
          attempts += 1
          raise Redis::CannotConnectError if attempts == 1
          original.call(*args)
        end

        expect { described_class.new.perform(dispute.id) }.to raise_error(Redis::CannotConnectError)
        expect(dispute_evidence.reload).not_to be_resolved

        expect do
          described_class.new.perform(dispute.id)
        end.to have_enqueued_mail(ContactingCreatorMailer, :chargeback_not_contested).with(dispute.id)
        expect(dispute_evidence.reload.resolution).to eq(DisputeEvidence::RESOLUTION_NOT_CONTESTED)
      end

      it "tells the seller once when resolving fails and the job retries" do
        attempts = 0
        allow_any_instance_of(DisputeEvidence).to receive(:update_as_resolved!).and_wrap_original do |original, *args, **kwargs|
          attempts += 1
          raise ActiveRecord::Deadlocked if attempts == 1
          original.call(*args, **kwargs)
        end

        expect do
          expect { described_class.new.perform(dispute.id) }.to raise_error(ActiveRecord::Deadlocked)
          expect(dispute_evidence.reload).not_to be_resolved
          described_class.new.perform(dispute.id)
        end.to have_enqueued_mail(ContactingCreatorMailer, :chargeback_not_contested).with(dispute.id).exactly(:once)
        expect(dispute_evidence.reload.resolution).to eq(DisputeEvidence::RESOLUTION_NOT_CONTESTED)
      end

      it "submits when the seller saved their own evidence" do
        dispute_evidence.update_as_seller_submitted!
        expect_any_instance_of(Purchase).to receive(:fight_chargeback)

        described_class.new.perform(dispute.id)

        expect(dispute_evidence.reload.resolution).to eq(DisputeEvidence::RESOLUTION_SUBMITTED)
      end

      it "submits at exactly the minimum" do
        dispute.update!(processor_amount_cents: 15_00)
        expect_any_instance_of(Purchase).to receive(:fight_chargeback)

        described_class.new.perform(dispute.id)
      end
    end

    context "when the processor left out the seller's customer communication file" do
      before do
        dispute_evidence.update_as_not_seller_contacted!
        allow_any_instance_of(Purchase).to receive(:fight_chargeback).and_return([:customer_communication])
      end

      it "resolves as submitted, records why, and tells the seller" do
        expect do
          described_class.new.perform(dispute.id)
        end.to have_enqueued_mail(ContactingCreatorMailer, :chargeback_evidence_file_omitted).with(dispute.id)

        dispute_evidence.reload
        expect(dispute_evidence.resolution).to eq(DisputeEvidence::RESOLUTION_SUBMITTED)
        expect(dispute_evidence.error_message).to eq(described_class::CUSTOMER_COMMUNICATION_OMITTED_MESSAGE)
      end
    end

    context "when nothing was left out" do
      before do
        dispute_evidence.update_as_not_seller_contacted!
        allow_any_instance_of(Purchase).to receive(:fight_chargeback).and_return([])
      end

      it "does not email the seller" do
        expect do
          described_class.new.perform(dispute.id)
        end.to_not have_enqueued_mail(ContactingCreatorMailer, :chargeback_evidence_file_omitted)
        expect(dispute_evidence.reload.error_message).to be_nil
      end
    end

    # A retry whose previous attempt reached Stripe but lost the response.
    context "when Stripe says the evidence was already submitted" do
      let(:error_message) { "(Status 400) You've reached the maximum number of evidence submissions for this dispute." }

      before do
        dispute_evidence.update_as_not_seller_contacted!
        allow_any_instance_of(Purchase).to receive(:fight_chargeback)
          .and_raise(ChargeProcessorInvalidRequestError.new(error_message))
      end

      it "resolves as submitted instead of retrying" do
        expect do
          described_class.new.perform(dispute.id)
        end.to_not have_enqueued_mail(ContactingCreatorMailer, :chargeback_evidence_file_omitted)

        dispute_evidence.reload
        expect(dispute_evidence.resolution).to eq(DisputeEvidence::RESOLUTION_SUBMITTED)
        expect(dispute_evidence.error_message).to eq(error_message)
      end

      context "and the seller's file was left out of that submission" do
        before do
          error = ChargeProcessorInvalidRequestError.new(error_message)
          error.omitted_evidence_fields = [:customer_communication]
          allow_any_instance_of(Purchase).to receive(:fight_chargeback).and_raise(error)
        end

        it "still tells the seller" do
          expect do
            described_class.new.perform(dispute.id)
          end.to have_enqueued_mail(ContactingCreatorMailer, :chargeback_evidence_file_omitted).with(dispute.id)
          expect(dispute_evidence.reload.resolution).to eq(DisputeEvidence::RESOLUTION_SUBMITTED)
        end
      end
    end

    context "when the dispute is in the seller's PayPal account" do
      before do
        dispute.purchase.update_columns(charge_processor_id: PaypalChargeProcessor.charge_processor_id)
        dispute.update_columns(charge_processor_id: PaypalChargeProcessor.charge_processor_id)
        dispute_evidence.update!(seller_contacted_at: 73.hours.ago)
      end

      it "sends the response through PayPal, however small the sale" do
        dispute.purchase.update_columns(total_transaction_cents: 1_00)
        expect_any_instance_of(PaypalDisputeCase).to receive(:submit!).with(dispute_evidence)

        described_class.new.perform(dispute.id)

        expect(dispute_evidence.reload.resolution).to eq(DisputeEvidence::RESOLUTION_SUBMITTED)
      end

      it "waits for the end of the seller's window while PayPal's deadline is far" do
        dispute_evidence.update!(seller_contacted_at: 1.hour.ago)
        allow_any_instance_of(PaypalDisputeCase).to receive(:deadline_close?).and_return(false)
        expect_any_instance_of(PaypalDisputeCase).not_to receive(:submit!)

        described_class.new.perform(dispute.id)

        expect(dispute_evidence.reload.resolved_at).to be_nil
      end

      it "sends before the seller's window ends when PayPal's deadline is close" do
        dispute_evidence.update!(seller_contacted_at: 1.hour.ago)
        allow_any_instance_of(PaypalDisputeCase).to receive(:deadline_close?).and_return(true)
        expect_any_instance_of(PaypalDisputeCase).to receive(:submit!).with(dispute_evidence)

        described_class.new.perform(dispute.id)

        expect(dispute_evidence.reload.resolution).to eq(DisputeEvidence::RESOLUTION_SUBMITTED)
      end

      it "leaves the evidence open until PayPal asks for it" do
        allow_any_instance_of(PaypalDisputeCase).to receive(:submit!).and_raise(PaypalDisputeCase::NotAskedError)

        expect { described_class.new.perform(dispute.id) }.not_to have_enqueued_mail

        expect(dispute_evidence.reload).not_to be_resolved
      end

      it "tells the seller to respond when PayPal does not accept ours" do
        allow_any_instance_of(PaypalDisputeCase).to receive(:submit!).and_raise(PaypalDisputeCase::NotAcceptedError, "PayPal refused the response (403).")
        expect(ErrorNotifier).to receive(:notify).with(instance_of(PaypalDisputeCase::NotAcceptedError), context: { dispute_id: dispute.id })

        expect { described_class.new.perform(dispute.id) }
          .to have_enqueued_mail(ContactingCreatorMailer, :paypal_dispute_response_not_sent).with(dispute.id)

        expect(dispute_evidence.reload.resolution).to eq(DisputeEvidence::RESOLUTION_REJECTED)
        expect(dispute_evidence.error_message).to eq("PayPal refused the response (403).")
      end

      it "sends no email when the seller has nothing left to do" do
        error = PaypalDisputeCase::NotAcceptedError.new("Closed.", seller_must_respond: false)
        allow_any_instance_of(PaypalDisputeCase).to receive(:submit!).and_raise(error)
        expect(ErrorNotifier).not_to receive(:notify)

        expect { described_class.new.perform(dispute.id) }.not_to have_enqueued_mail(ContactingCreatorMailer, :paypal_dispute_response_not_sent)

        expect(dispute_evidence.reload).to be_resolved
      end

      it "leaves the evidence open when PayPal is unavailable" do
        allow_any_instance_of(PaypalDisputeCase).to receive(:submit!).and_raise(ChargeProcessorUnavailableError)

        expect { described_class.new.perform(dispute.id) }.to raise_error(ChargeProcessorUnavailableError)

        expect(dispute_evidence.reload).not_to be_resolved
      end
    end

    context "when the processor raises any other invalid request" do
      before do
        dispute_evidence.update_as_not_seller_contacted!
        allow_any_instance_of(Purchase).to receive(:fight_chargeback)
          .and_raise(ChargeProcessorInvalidRequestError.new("(Status 400) Invalid file."))
      end

      it "raises so Sidekiq retries" do
        expect { described_class.new.perform(dispute.id) }.to raise_error(ChargeProcessorInvalidRequestError)
        expect(dispute_evidence.reload.resolved?).to eq(false)
      end
    end
  end
end
