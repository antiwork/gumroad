# frozen_string_literal: true

require "spec_helper"

describe PaypalDisputeCase do
  include_context "without the weekend window extension"

  let(:seller) { create(:user) }
  let(:merchant_account) { create(:merchant_account_paypal, user: seller, charge_processor_merchant_id: "PAYERID123") }
  let(:product) { create(:product, user: seller, name: "Recipe Pack") }
  let(:purchase) do
    create(:purchase, link: product, seller:, merchant_account:, charge_processor_id: PaypalChargeProcessor.charge_processor_id)
  end
  let(:dispute) do
    create(:dispute, purchase:, charge_processor_id: PaypalChargeProcessor.charge_processor_id,
                     charge_processor_dispute_id: "PP-R-ABC-1", state: "formalized", reason: "UNAUTHORISED")
  end
  let(:api) { instance_double(PaypalRestApi) }
  let(:scopes) { [described_class::UPDATE_SCOPE] }
  let(:integration) do
    { "oauth_integrations" => [{ "oauth_third_party" => [{ "partner_client_id" => PAYPAL_PARTNER_CLIENT_ID, "scopes" => scopes }] }] }
  end
  let(:due_date) { 10.days.from_now.iso8601 }

  def live(status: "WAITING_FOR_SELLER_RESPONSE", actions: %w[provide_evidence accept_claim], **fields)
    OpenStruct.new(status_code: 200, result: {
      "status" => status, "seller_response_due_date" => due_date, "links" => actions.map { |rel| { "rel" => rel } }
    }.merge(fields.stringify_keys))
  end

  before do
    Feature.activate(described_class::FEATURE_FLAG)
    allow(PaypalRestApi).to receive(:new).and_return(api)
    allow(api).to receive(:successful_response?) { |response| (200...300).include?(response.status_code) }
    allow(api).to receive(:fetch_dispute).and_return(live)
    allow(PaypalPartnerRestCredentials).to receive(:new).and_return(double(auth_token: "Bearer token"))
    allow_any_instance_of(PaypalIntegrationRestApi).to receive(:get_merchant_account_by_merchant_id)
      .with("PAYERID123").and_return(double(success?: true, parsed_response: integration))
  end

  describe "#can_respond?" do
    subject(:can_respond) { described_class.new(dispute).can_respond? }

    it "is true when the seller granted dispute updates and PayPal takes evidence in time" do
      expect(can_respond).to be(true)
    end

    it "reads a case the SDK parsed into an OpenStruct" do
      allow(api).to receive(:fetch_dispute).and_return(
        OpenStruct.new(status_code: 200, result: OpenStruct.new(seller_response_due_date: due_date, links: [OpenStruct.new(rel: "provide_evidence")]))
      )
      expect(can_respond).to be(true)
    end

    it "is false without calling PayPal when the feature is off" do
      Feature.deactivate(described_class::FEATURE_FLAG)
      expect(can_respond).to be(false)
      expect(api).not_to have_received(:fetch_dispute)
    end

    context "when the seller did not grant dispute updates" do
      let(:scopes) { ["https://uri.paypal.com/services/disputes/read-seller"] }

      it { is_expected.to be(false) }
    end

    it "is false when PayPal does not offer to take evidence" do
      allow(api).to receive(:fetch_dispute).and_return(live(actions: %w[accept_claim]))
      expect(can_respond).to be(false)
    end

    context "when PayPal's deadline is too close for the seller's window" do
      let(:due_date) { (DisputeEvidence::SUBMIT_EVIDENCE_WINDOW_DURATION_IN_HOURS + 47).hours.from_now.iso8601 }

      it { is_expected.to be(false) }
    end

    context "when PayPal gives no deadline" do
      let(:due_date) { nil }

      it { is_expected.to be(false) }
    end

    it "is false and reports when PayPal cannot be reached" do
      allow(api).to receive(:fetch_dispute).and_raise(Net::ReadTimeout)
      expect(ErrorNotifier).to receive(:notify).with(instance_of(Net::ReadTimeout), context: { dispute_id: dispute.id })
      expect(can_respond).to be(false)
    end
  end

  describe "#submit!" do
    subject(:submit) { described_class.new(dispute).submit!(evidence) }

    let(:evidence) do
      create(:dispute_evidence, dispute:, reason_for_winning: "The buyer <b>thanked</b> me – twice.",
                                cancellation_rebuttal: nil, refund_refusal_explanation: nil,
                                shipping_carrier: nil, shipping_tracking_number: nil)
    end
    let(:accepted) { OpenStruct.new(status_code: 200, result: {}) }
    let(:sent) { {} }

    before do
      allow_any_instance_of(PDFKit).to receive(:to_pdf).and_return("%PDF-1.4")
      allow(api).to receive(:provide_dispute_evidence) do |**args|
        sent.merge!(args, contents: args[:files].to_h { |file| [File.basename(file.path), file.read] })
        accepted
      end
      create(:consumption_event, purchase_id: purchase.id, link_id: product.id, url_redirect_id: 1, product_file_id: nil,
                                 event_type: "download", consumed_at: Time.utc(2026, 9, 26, 19, 35, 53))
    end

    it "sends the seller's statement, the access record and every file" do
      submit

      expect(sent[:dispute_id]).to eq("PP-R-ABC-1")
      expect(sent[:merchant_account]).to eq(merchant_account)
      entry = sent[:evidences].sole
      expect(entry[:evidence_type]).to eq("OTHER")
      expect(entry[:notes]).to start_with(described_class::NOTES_HEADER)
      expect(entry[:notes]).to include("Seller's statement: The buyer <b>thanked</b> me – twice.")
      expect(entry[:notes]).to include("file downloaded 2026-09-26 19:35:53")
      expect(entry[:documents].map { |document| document[:name] }).to eq(sent[:contents].keys)
      expect(sent[:contents].keys).to include("response.pdf", "receipt.png", "refund-policy.png")
      expect(sent[:contents].values.map(&:bytesize)).to all(be_positive)
    end

    it "keeps the notes within PayPal's limit and the access record in them" do
      evidence.update!(reason_for_winning: "a" * 3_000, refund_refusal_explanation: "b" * 3_000)
      product.update!(name: "Recipe " * 15)
      30.times do |i|
        create(:consumption_event, purchase_id: purchase.id, link_id: product.id, url_redirect_id: 1, product_file_id: nil,
                                   event_type: i < 24 ? "download" : "view", consumed_at: Time.utc(2026, 9, 27, 1, i))
      end
      submit

      notes = sent[:evidences].first[:notes]
      expect(notes.length).to be <= 2_000
      expect(notes).to include("file downloaded 2026-09-26 19:35:53")
    end

    it "escapes the seller's words in the PDF" do
      expect(PDFKit).to receive(:new).with(a_string_including("The buyer &lt;b&gt;thanked&lt;/b&gt; me"), page_size: "Letter").and_call_original
      submit
    end

    it "wraps a long link in the PDF so the page does not cut it" do
      evidence.update!(reason_for_winning: "https://example.com/#{"a" * 200}")
      expect(PDFKit).to receive(:new).with(%r{word-wrap: break-word">https://example\.com/a{200}</p>}, page_size: "Letter").and_call_original
      submit
    end

    it "adds the tracking number as proof of fulfillment" do
      evidence.update!(shipping_carrier: "FedEx", shipping_tracking_number: "123")
      submit
      expect(sent[:evidences].last).to eq(evidence_type: "PROOF_OF_FULFILLMENT",
                                          evidence_info: { tracking_info: [{ carrier_name: "FEDEX", tracking_number: "123" }] })
    end

    it "names a carrier PayPal has no code for" do
      evidence.update!(shipping_carrier: "Evri", shipping_tracking_number: "123")
      submit
      expect(sent[:evidences].last[:evidence_info][:tracking_info])
        .to eq([{ carrier_name: "OTHER", carrier_name_other: "Evri", tracking_number: "123" }])
    end

    it "does not send twice when an earlier attempt landed" do
      allow(api).to receive(:fetch_dispute).and_return(live(evidences: [{ "notes" => "#{described_class::NOTES_HEADER} More." }]))
      submit
      expect(api).not_to have_received(:provide_dispute_evidence)
    end

    it "sends a note when the case has moved to review" do
      allow(api).to receive(:fetch_dispute).and_return(live(status: "UNDER_REVIEW", actions: %w[provide_supporting_info]))
      expect(api).to receive(:provide_dispute_supporting_info) do |notes:, **|
        expect(notes).to start_with(described_class::NOTES_HEADER)
        expect(notes).not_to include("response.pdf")
        accepted
      end
      submit
      expect(api).not_to have_received(:provide_dispute_evidence)
    end

    it "retries when PayPal is unavailable" do
      allow(api).to receive(:provide_dispute_evidence).and_return(OpenStruct.new(status_code: 503))
      expect { submit }.to raise_error(ChargeProcessorUnavailableError)
    end

    it "hands the dispute back to the seller when PayPal refuses the evidence" do
      allow(api).to receive(:provide_dispute_evidence).and_return(OpenStruct.new(status_code: 403))
      expect { submit }.to raise_error(described_class::NotAcceptedError) { |error| expect(error.seller_must_respond?).to be(true) }
    end

    it "hands the dispute back to the seller when the feature was switched off" do
      Feature.deactivate(described_class::FEATURE_FLAG)
      expect { submit }.to raise_error(described_class::NotAcceptedError) { |error| expect(error.seller_must_respond?).to be(true) }
      expect(api).not_to have_received(:provide_dispute_evidence)
    end

    it "asks nothing of the seller when the case is resolved" do
      allow(api).to receive(:fetch_dispute).and_return(live(status: "RESOLVED", actions: []))
      expect { submit }.to raise_error(described_class::NotAcceptedError) { |error| expect(error.seller_must_respond?).to be(false) }
    end

    it "asks nothing of a seller who already responded in PayPal" do
      allow(api).to receive(:fetch_dispute).and_return(live(status: "UNDER_REVIEW", actions: [], evidences: [{ "source" => "SUBMITTED_BY_SELLER" }]))
      expect { submit }.to raise_error(described_class::NotAcceptedError) { |error| expect(error.seller_must_respond?).to be(false) }
    end
  end
end
