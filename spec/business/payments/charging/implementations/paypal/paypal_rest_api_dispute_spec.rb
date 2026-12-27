# frozen_string_literal: true

require "spec_helper"

# No VCR: these examples stub the HTTP client, so nothing leaves the process.
describe PaypalRestApi do
  let(:api_object) { PaypalRestApi.new }
  let(:http_client) { instance_double(PayPal::PayPalHttpClient) }
  let(:merchant_account) { build(:merchant_account_paypal, charge_processor_merchant_id: "MN7CSWD6RCNJ8") }
  let(:assertion) do
    "#{Base64.strict_encode64({ alg: 'none' }.to_json)}.#{Base64.strict_encode64({ payer_id: 'MN7CSWD6RCNJ8', iss: PAYPAL_PARTNER_CLIENT_ID }.to_json)}."
  end

  before do
    allow(PayPal::PayPalHttpClient).to receive(:new).and_return(http_client)
    allow_any_instance_of(PaypalPartnerRestCredentials).to receive(:auth_token).and_return("Bearer test-token")
  end

  describe "#fetch_dispute" do
    it "reads the dispute as the seller's merchant account" do
      expect(http_client).to receive(:execute) do |request|
        expect(request.verb).to eq("GET")
        expect(request.path).to eq("/v1/customer/disputes/PP-R-HDH-1")
        expect(request.headers["Paypal-Auth-Assertion"]).to eq(assertion)
        OpenStruct.new(status_code: 200, result: OpenStruct.new(status: "UNDER_REVIEW"))
      end

      api_object.fetch_dispute(dispute_id: "PP-R-HDH-1", merchant_account:)
    end
  end

  describe "#provide_dispute_supporting_info" do
    it "posts the notes as the multipart `input` part PayPal expects, and keeps them out of the log" do
      allow(Rails.logger).to receive(:info)
      expect(http_client).to receive(:execute) do |request|
        expect(request.verb).to eq("POST")
        expect(request.path).to eq("/v1/customer/disputes/PP-R-HDH-1/provide-supporting-info")
        expect(request.headers["Paypal-Auth-Assertion"]).to eq(assertion)

        encoded_request = OpenStruct.new(verb: request.verb, path: request.path, body: request.body,
                                         headers: request.headers.transform_keys(&:downcase))
        encoded = PayPalHttp::Encoder.new.serialize_request(encoded_request)
        expect(encoded).to include('Content-Disposition: form-data; name="input"; filename="input.json"')
        expect(encoded).to include({ notes: "Downloaded at 19:35:53 UTC" }.to_json)
        expect(encoded_request.headers["content-type"]).to start_with("multipart/form-data; boundary=")
        OpenStruct.new(status_code: 200, result: OpenStruct.new)
      end

      api_object.provide_dispute_supporting_info(dispute_id: "PP-R-HDH-1", merchant_account:, notes: "Downloaded at 19:35:53 UTC")

      expect(Rails.logger).to have_received(:info).with("Making PayPal request:: POST /v1/customer/disputes/PP-R-HDH-1/provide-supporting-info")
      expect(Rails.logger).not_to have_received(:info).with(a_string_including("Downloaded at"))
    end

    it "sends files with the note" do
      Tempfile.create(["response", ".pdf"]) do |file|
        expect(http_client).to receive(:execute) do |request|
          expect(request.path).to eq("/v1/customer/disputes/PP-R-HDH-1/provide-supporting-info")
          expect(request.body.keys).to eq(%w[input file1])
          expect(request.body["file1"]).to be(file)
          OpenStruct.new(status_code: 200, result: OpenStruct.new)
        end

        api_object.provide_dispute_supporting_info(dispute_id: "PP-R-HDH-1", merchant_account:, notes: "See the file", files: [file])
      end
    end
  end

  describe "#provide_dispute_evidence" do
    it "sends the evidence and its files, and keeps the body out of the log" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "response.pdf")
        File.binwrite(path, "%PDF-1.4\n\xFF\xFE".b)
        file = File.open(path)
        evidences = [{ evidence_type: "OTHER", notes: "Thanked me – twice", documents: [{ name: "response.pdf" }] }]
        allow(Rails.logger).to receive(:info)

        expect(http_client).to receive(:execute) do |request|
          expect(request.verb).to eq("POST")
          expect(request.path).to eq("/v1/customer/disputes/PP-R-HDH-1/provide-evidence")
          expect(request.headers["Paypal-Auth-Assertion"]).to eq(assertion)

          encoded_request = OpenStruct.new(verb: request.verb, path: request.path, body: request.body,
                                           headers: request.headers.transform_keys(&:downcase))
          encoded = PayPalHttp::Encoder.new.serialize_request(encoded_request).b
          expect(encoded).to include('name="input"; filename="input.json"'.b)
          expect(encoded).to include({ evidences: }.to_json.b)
          expect(encoded).to include("name=\"file1\"; filename=\"response.pdf\"\r\nContent-Type: application/pdf\r\n\r\n%PDF-1.4\n\xFF\xFE".b)
          OpenStruct.new(status_code: 200, result: OpenStruct.new)
        end

        api_object.provide_dispute_evidence(dispute_id: "PP-R-HDH-1", merchant_account:, evidences:, files: [file])

        expect(Rails.logger).to have_received(:info).with("Making PayPal request:: POST /v1/customer/disputes/PP-R-HDH-1/provide-evidence")
        expect(Rails.logger).not_to have_received(:info).with(a_string_including("Thanked me"))
      ensure
        file&.close
      end
    end

    it "logs why PayPal refused, without the value PayPal repeats" do
      details = [OpenStruct.new(issue: "INVALID_STRING_LENGTH", value: "Thanked me")]
      allow(http_client).to receive(:execute)
        .and_raise(PayPalHttp::HttpError.new(400, OpenStruct.new(name: "INVALID_REQUEST", details:), {}))
      expect(Rails.logger).to receive(:error).with("PayPal request failed:: Status code: 400, Result: INVALID_STRING_LENGTH")

      response = api_object.provide_dispute_evidence(dispute_id: "PP-R-HDH-1", merchant_account:, evidences: [], files: [])
      expect(response.status_code).to eq(400)
    end
  end

  describe "when the cached partner token has lapsed" do
    let(:credentials) { PaypalPartnerRestCredentials }

    before do
      allow_any_instance_of(credentials).to receive(:auth_token).and_call_original
      credentials::REDIS_KEY_STORAGE_NS.set(credentials::TOKEN_KEY, "Bearer lapsed")
      allow(credentials).to receive(:post).and_return("token_type" => "Bearer", "access_token" => "new", "expires_in" => 300)
    end

    def refuse_token
      raise PayPalHttp::HttpError.new(401, OpenStruct.new(error: "invalid_token"), {})
    end

    it "sends the evidence once more with a new token and the whole file" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "response.pdf")
        File.binwrite(path, "%PDF-1.4 the whole file")
        file = File.open(path)
        sent = []
        allow(http_client).to receive(:execute) do |request|
          sent << [request.headers["Authorization"], request.body["file1"].read]
          refuse_token if sent.one?
          OpenStruct.new(status_code: 200, result: OpenStruct.new)
        end

        response = api_object.provide_dispute_evidence(dispute_id: "PP-R-HDH-1", merchant_account:, evidences: [], files: [file])

        expect(response.status_code).to eq(200)
        expect(sent).to eq([["Bearer lapsed", "%PDF-1.4 the whole file"], ["Bearer new", "%PDF-1.4 the whole file"]])
      ensure
        file&.close
      end
    end

    it "gives up after PayPal refuses the new token too" do
      allow(http_client).to receive(:execute) { refuse_token }

      expect(api_object.fetch_dispute(dispute_id: "PP-R-HDH-1", merchant_account:).status_code).to eq(401)
      expect(http_client).to have_received(:execute).twice
    end
  end
end
