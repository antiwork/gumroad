# frozen_string_literal: true

require "spec_helper"

describe RecordMissedStripeDisputeOutcomesJob do
  let(:event_created_at) { 30.days.ago }
  let(:state) { "formalized" }
  let(:purchase) { create(:free_purchase) }
  let!(:dispute) do
    create(:dispute_formalized, purchase:, state:, event_created_at:, charge_processor_id: "stripe", charge_processor_dispute_id: "du_missed")
  end

  let(:status) { "won" }
  let(:destination) { "acct_creator" }
  let(:reversed_at) { 3.days.ago }
  let(:withdrawal) { { id: "txn_withdrawal", amount: -10_00, description: "Chargeback withdrawal for ch_missed", created: 30.days.ago.to_i } }
  let(:reversal) { { id: "txn_reversal", amount: 10_00, description: "Chargeback reversal for ch_missed", created: reversed_at.to_i } }
  let(:balance_transactions) { [withdrawal, reversal] }

  before do
    allow(Stripe::Dispute).to receive(:retrieve).and_return(
      Stripe::Dispute.construct_from(id: "du_missed", object: "dispute", status:, balance_transactions:, charge: { id: "ch_missed", object: "charge", destination: })
    )
    allow(ErrorNotifier).to receive(:notify)
  end

  def enqueued_event
    HandleStripeEventWorker.jobs.sole["args"].sole
  end

  it "runs the reinstated event again for a won dispute on a charge into the creator's Stripe account" do
    described_class.new.perform

    expect(enqueued_event).to include("type" => "charge.dispute.funds_reinstated")
    expect(enqueued_event.dig("data", "object")).to eq("id" => "du_missed", "object" => "dispute", "charge" => "ch_missed", "status" => "won")
    expect(ErrorNotifier).to have_received(:notify).with(/dispute #{dispute.id} \(won\)/)
  end

  it "builds an event that the Stripe handler accepts" do
    described_class.new.perform

    expect(StripeChargeProcessor).to receive(:handle_stripe_event) do |stripe_event|
      expect(stripe_event["type"]).to eq("charge.dispute.funds_reinstated")
      expect(stripe_event["data"]["object"]["id"]).to eq("du_missed")
    end
    HandleStripeEventWorker.new.perform(enqueued_event)
  end

  context "when the charge has no destination" do
    let(:destination) { nil }

    it "runs the closed event again" do
      described_class.new.perform

      expect(enqueued_event["type"]).to eq("charge.dispute.closed")
    end
  end

  context "when the dispute was lost" do
    let(:status) { "lost" }
    let(:balance_transactions) { [withdrawal] }

    it "runs the closed event again" do
      described_class.new.perform

      expect(enqueued_event["type"]).to eq("charge.dispute.closed")
    end
  end

  context "when the money came back less than a day ago" do
    let(:reversed_at) { 2.hours.ago }

    it "leaves the dispute to the retries of Stripe's own event" do
      described_class.new.perform

      expect(HandleStripeEventWorker.jobs).to be_empty
    end
  end

  context "when the dispute is won but the money is not back" do
    let(:balance_transactions) { [withdrawal] }

    it "does nothing" do
      described_class.new.perform

      expect(HandleStripeEventWorker.jobs).to be_empty
    end
  end

  context "when Stripe has not decided" do
    let(:status) { "under_review" }

    it "does nothing" do
      described_class.new.perform

      expect(HandleStripeEventWorker.jobs).to be_empty
      expect(ErrorNotifier).not_to have_received(:notify)
    end
  end

  context "when the dispute is older than the lookback" do
    let(:event_created_at) { 121.days.ago }

    it "never asks Stripe" do
      described_class.new.perform

      expect(Stripe::Dispute).not_to have_received(:retrieve)
    end
  end

  context "when we already recorded the outcome" do
    let(:state) { "won" }

    it "never asks Stripe" do
      described_class.new.perform

      expect(Stripe::Dispute).not_to have_received(:retrieve)
    end
  end

  context "when the sale was charged on the creator's own Stripe account" do
    it "never asks Stripe" do
      purchase.update_columns(merchant_account_id: create(:merchant_account_stripe_connect).id)

      described_class.new.perform

      expect(Stripe::Dispute).not_to have_received(:retrieve)
    end
  end

  it "goes on with the other disputes when one cannot be read" do
    create(:dispute_formalized, purchase: create(:free_purchase), event_created_at: 20.days.ago, charge_processor_id: "stripe", charge_processor_dispute_id: "du_other")
    allow(Stripe::Dispute).to receive(:retrieve).with(hash_including(id: "du_other")).and_raise(Stripe::APIConnectionError.new("timeout"))

    described_class.new.perform

    expect(enqueued_event.dig("data", "object", "id")).to eq("du_missed")
    expect(ErrorNotifier).to have_received(:notify).with(/could not check dispute .* timeout/)
  end
end
