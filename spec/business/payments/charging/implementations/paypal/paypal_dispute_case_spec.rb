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

  def requested(*types) = types.map { |type| { "evidence_type" => type, "source" => "REQUESTED_FROM_SELLER" } }

  def live(status: "WAITING_FOR_SELLER_RESPONSE", actions: %w[provide_evidence accept_claim],
           evidences: requested("OTHER", "PROOF_OF_FULFILLMENT", "PROOF_OF_REFUND"), **fields)
    OpenStruct.new(status_code: 200, result: {
      "status" => status, "create_time" => 5.minutes.ago.iso8601, "seller_response_due_date" => due_date,
      "evidences" => evidences, "links" => actions.map { |rel| { "rel" => rel } }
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

  describe "#deadline_close?" do
    subject(:deadline_close) { described_class.new(dispute).deadline_close? }

    { 1.day => true, 3.days => false }.each do |time_left, answer|
      it "is #{answer} when PayPal asks and its deadline is #{time_left.inspect} away" do
        allow(api).to receive(:fetch_dispute).and_return(live(seller_response_due_date: time_left.from_now.iso8601))
        expect(deadline_close).to be(answer)
      end
    end

    it "is false before PayPal asks" do
      allow(api).to receive(:fetch_dispute).and_return(live(status: "UNDER_REVIEW", actions: [], evidences: nil, seller_response_due_date: nil))
      expect(deadline_close).to be(false)
    end

    it "is false without reading the case when responding is switched off" do
      Feature.deactivate(described_class::FEATURE_FLAG)
      expect(api).not_to receive(:fetch_dispute)
      expect(deadline_close).to be(false)
    end
  end

  describe "#can_respond?" do
    subject(:can_respond) { described_class.new(dispute).can_respond? }

    it "is true when the seller granted dispute updates and PayPal takes evidence in time" do
      expect(can_respond).to be(true)
    end

    it "reads a case the SDK parsed into an OpenStruct" do
      allow(api).to receive(:fetch_dispute).and_return(OpenStruct.new(status_code: 200, result: OpenStruct.new(
        seller_response_due_date: due_date, links: [OpenStruct.new(rel: "provide_evidence")],
        evidences: [OpenStruct.new(evidence_type: "OTHER", source: "REQUESTED_FROM_SELLER")]
      )))
      expect(can_respond).to be(true)
    end

    it "is true for a new case PayPal reviews before it asks the seller" do
      allow(api).to receive(:fetch_dispute).and_return(live(status: "UNDER_REVIEW", actions: [], evidences: nil, seller_response_due_date: nil))
      expect(can_respond).to be(true)
    end

    { 4.days => true, 6.days => false }.each do |age, answer|
      it "is #{answer} for a case under review for #{age.inspect}, by the earliest deadline PayPal can set" do
        allow(api).to receive(:fetch_dispute).and_return(live(status: "UNDER_REVIEW", actions: [], evidences: nil, seller_response_due_date: nil, create_time: age.ago.iso8601))
        expect(can_respond).to be(answer)
      end
    end

    it "is false when the seller already responded in PayPal" do
      allow(api).to receive(:fetch_dispute).and_return(live(status: "UNDER_REVIEW", actions: [], evidences: [{ "source" => "SUBMITTED_BY_SELLER" }]))
      expect(can_respond).to be(false)
    end

    it "is false when PayPal asks only for evidence we cannot give" do
      allow(api).to receive(:fetch_dispute).and_return(live(evidences: requested("PROOF_OF_REFUND")))
      expect(can_respond).to be(false)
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
    let(:type_refused) do
      OpenStruct.new(status_code: 400, result: OpenStruct.new(name: "INVALID_REQUEST", details: [OpenStruct.new(issue: "EVIDENCE_TYPE_IS_NOT_ALLOWED")]))
    end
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
      expect(entry.keys).to eq(%i[evidence_type notes documents])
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

    it "sends everything as proof of fulfillment when the sale has a tracking number" do
      evidence.update!(shipping_carrier: "FedEx", shipping_tracking_number: "123")
      submit

      entry = sent[:evidences].sole
      expect(entry[:evidence_type]).to eq("PROOF_OF_FULFILLMENT")
      expect(entry[:evidence_info]).to eq(tracking_info: [{ carrier_name: "FEDEX", tracking_number: "123" }])
      expect(entry[:notes]).to start_with(described_class::NOTES_HEADER)
      expect(entry[:documents].map { |document| document[:name] }).to eq(sent[:contents].keys)
    end

    it "names a carrier PayPal has no code for" do
      evidence.update!(shipping_carrier: "Evri", shipping_tracking_number: "123")
      submit
      expect(sent[:evidences].sole[:evidence_info][:tracking_info])
        .to eq([{ carrier_name: "OTHER", carrier_name_other: "Evri", tracking_number: "123" }])
    end

    it "keeps the tracking number in the PDF when PayPal does not ask for proof of fulfillment" do
      evidence.update!(shipping_carrier: "FedEx", shipping_tracking_number: "123")
      allow(api).to receive(:fetch_dispute).and_return(live(evidences: requested("OTHER", "PROOF_OF_REFUND")))
      expect(PDFKit).to receive(:new).with(a_string_including("FedEx 123"), page_size: "Letter").and_call_original
      submit

      expect(sent[:evidences].sole.slice(:evidence_type, :evidence_info)).to eq(evidence_type: "OTHER")
    end

    it "sends proof of fulfillment without a tracking number when PayPal asks for nothing else" do
      allow(api).to receive(:fetch_dispute).and_return(live(evidences: requested("PROOF_OF_FULFILLMENT")))
      submit
      expect(sent[:evidences].sole.slice(:evidence_type, :evidence_info)).to eq(evidence_type: "PROOF_OF_FULFILLMENT")
    end

    it "sends the next type PayPal asks for when it refuses the first" do
      evidence.update!(shipping_carrier: "FedEx", shipping_tracking_number: "123")
      attempts = []
      allow(api).to receive(:provide_dispute_evidence) do |evidences:, files:, **|
        attempts << [evidences.sole, files.map { |file| file.read.bytesize }]
        attempts.one? ? type_refused : accepted
      end
      submit

      (first, first_sizes), (second, second_sizes) = attempts
      expect(attempts.size).to eq(2)
      expect(first[:evidence_type]).to eq("PROOF_OF_FULFILLMENT")
      expect(second).to eq(first.except(:evidence_info).merge(evidence_type: "OTHER"))
      expect(second_sizes).to eq(first_sizes).and all(be_positive)
    end

    it "does not send twice when an earlier attempt landed" do
      landed = { "source" => "SUBMITTED_BY_SELLER", "notes" => "#{described_class::NOTES_HEADER} More." }
      allow(api).to receive(:fetch_dispute).and_return(live(evidences: requested("OTHER") + [landed]))
      submit
      expect(api).not_to have_received(:provide_dispute_evidence)
    end

    %w[UNDER_REVIEW OPEN WAITING_FOR_BUYER_RESPONSE].each do |status|
      it "sends nothing yet when PayPal has not asked the seller (#{status})" do
        allow(api).to receive(:fetch_dispute).and_return(live(status:, actions: %w[provide_supporting_info], evidences: nil))
        expect { submit }.to raise_error(described_class::NotAskedError)
        expect(api).not_to have_received(:provide_dispute_evidence)
      end
    end

    context "when the seller already responded in PayPal" do
      let(:own_response) { [{ "source" => "SUBMITTED_BY_SELLER" }] }

      it "adds our note and every file while PayPal reviews the case" do
        allow(api).to receive(:fetch_dispute)
          .and_return(live(status: "UNDER_REVIEW", actions: %w[provide_supporting_info], evidences: own_response))
        expect(api).to receive(:provide_dispute_supporting_info) do |notes:, files:, **|
          expect(notes).to start_with("#{described_class::NOTES_HEADER} The attached response.pdf has the full details.")
          expect(files.map { |file| File.basename(file.path) }).to include("response.pdf", "receipt.png", "refund-policy.png")
          expect(files.map { |file| file.read.bytesize }).to all(be_positive)
          accepted
        end
        submit
        expect(api).not_to have_received(:provide_dispute_evidence)
      end

      it "asks nothing of them when PayPal refuses our note" do
        allow(api).to receive(:fetch_dispute)
          .and_return(live(status: "UNDER_REVIEW", actions: %w[provide_supporting_info], evidences: own_response))
        allow(api).to receive(:provide_dispute_supporting_info).and_return(OpenStruct.new(status_code: 422, result: OpenStruct.new(name: "UNPROCESSABLE_ENTITY")))
        expect { submit }.to raise_error(described_class::NotAcceptedError) { |error| expect(error.seller_must_respond?).to be(false) }
      end

      it "asks nothing of them when PayPal takes no note" do
        allow(api).to receive(:fetch_dispute).and_return(live(status: "UNDER_REVIEW", actions: [], evidences: own_response))
        expect { submit }.to raise_error(described_class::NotAcceptedError) { |error| expect(error.seller_must_respond?).to be(false) }
      end

      it "hands the dispute back when PayPal asks them again for evidence we cannot give" do
        allow(api).to receive(:fetch_dispute).and_return(live(evidences: own_response + requested("PROOF_OF_REFUND")))
        expect { submit }.to raise_error(described_class::NotAcceptedError) { |error| expect(error.seller_must_respond?).to be(true) }
      end
    end

    it "retries when PayPal is unavailable" do
      allow(api).to receive(:provide_dispute_evidence).and_return(OpenStruct.new(status_code: 503))
      expect { submit }.to raise_error(ChargeProcessorUnavailableError)
    end

    it "retries when the case cannot be read" do
      allow(api).to receive(:fetch_dispute).and_raise(Net::ReadTimeout)
      expect { submit }.to raise_error(Net::ReadTimeout)
    end

    it "hands the dispute back to the seller when our response still fails a day before PayPal's deadline" do
      allow(api).to receive(:fetch_dispute).and_return(live(seller_response_due_date: 23.hours.from_now.iso8601))
      allow(api).to receive(:provide_dispute_evidence).and_raise(Net::ReadTimeout)
      expect { submit }.to raise_error(described_class::NotAcceptedError) { |error| expect(error.seller_must_respond?).to be(true) }
    end

    it "hands the dispute back to the seller when PayPal refuses every type it asks for" do
      allow(api).to receive(:provide_dispute_evidence).and_return(type_refused)
      expect { submit }.to raise_error(described_class::NotAcceptedError, "PayPal refused the response (400 EVIDENCE_TYPE_IS_NOT_ALLOWED).") { |error|
        expect(error.seller_must_respond?).to be(true)
      }
      expect(api).to have_received(:provide_dispute_evidence).twice
    end

    it "hands the dispute back to the seller at once when PayPal refuses for another reason" do
      allow(api).to receive(:provide_dispute_evidence).and_return(OpenStruct.new(status_code: 422, result: OpenStruct.new(name: "UNPROCESSABLE_ENTITY")))
      expect { submit }.to raise_error(described_class::NotAcceptedError, "PayPal refused the response (422 UNPROCESSABLE_ENTITY).")
      expect(api).to have_received(:provide_dispute_evidence).once
    end

    it "hands the dispute back to the seller when PayPal asks only for evidence we cannot give" do
      allow(api).to receive(:fetch_dispute).and_return(live(evidences: requested("PROOF_OF_REFUND")))
      expect { submit }.to raise_error(described_class::NotAcceptedError) { |error| expect(error.seller_must_respond?).to be(true) }
    end

    it "hands the dispute back to the seller when the feature was switched off" do
      Feature.deactivate(described_class::FEATURE_FLAG)
      expect { submit }.to raise_error(described_class::NotAcceptedError) { |error| expect(error.seller_must_respond?).to be(true) }
      expect(api).not_to have_received(:provide_dispute_evidence)
    end

    it "asks nothing of the seller when the case is resolved" do
      allow(api).to receive(:fetch_dispute).and_return(live(status: "RESOLVED", actions: [], evidences: nil))
      expect { submit }.to raise_error(described_class::NotAcceptedError) { |error| expect(error.seller_must_respond?).to be(false) }
    end
  end
end
