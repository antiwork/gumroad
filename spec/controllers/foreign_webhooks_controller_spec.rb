# frozen_string_literal: false

require "spec_helper"

describe ForeignWebhooksController do
  before do
    @query = { some: "data", and: { nested: "data" } }
  end

  describe "#stripe" do
    it "responds successfully to charge.succeeded" do
      json = { type: "charge.succeeded", id: "evt_dafasdfadsf", pending_webhooks: "0", user_id: "1" }
      endpoint_secret = GlobalConfig.dig(:stripe, :endpoint_secret)
      request.headers["Stripe-Signature"] = stripe_signature_header(json, endpoint_secret)
      post :stripe, params: json, as: :json
      expect(response).to be_successful
      expect(HandleStripeEventWorker).to have_enqueued_sidekiq_job(json)
    end

    it "responds successfully to charge.refunded" do
      json = { type: "charge.refunded", id: "evt_dafasdfadsf", pending_webhooks: "0", user_id: "1" }
      endpoint_secret = GlobalConfig.dig(:stripe, :endpoint_secret)
      request.headers["Stripe-Signature"] = stripe_signature_header(json, endpoint_secret)
      post :stripe, params: json, as: :json
      expect(response).to be_successful
      expect(HandleStripeEventWorker).to have_enqueued_sidekiq_job(json)
    end

    it "responds with bad request for invalid stripe signature" do
      json = { type: "charge.succeeded", id: "evt_dafasdfadsf", pending_webhooks: "0", user_id: "1" }
      request.headers["Stripe-Signature"] = "invalid"
      post :stripe, params: json
      expect(response).to be_a_bad_request
      expect(HandleStripeEventWorker.jobs.size).to eq(0)
    end

    it "responds with bad request for a stripe signature header whose scheme has no value" do
      json = { type: "charge.succeeded", id: "evt_dafasdfadsf", pending_webhooks: "0", user_id: "1" }
      request.headers["Stripe-Signature"] = "t=#{Time.now.to_i},v1"
      post :stripe, params: json, as: :json
      expect(response).to be_a_bad_request
      expect(HandleStripeEventWorker.jobs.size).to eq(0)
    end

    it "responds with bad request for missing stripe signature header" do
      json = { type: "charge.succeeded", id: "evt_dafasdfadsf", pending_webhooks: "0", user_id: "1" }
      post :stripe, params: json
      expect(response).to be_a_bad_request
      expect(HandleStripeEventWorker.jobs.size).to eq(0)
    end

    it "answers 503 so Stripe redelivers when the enqueue cannot reach Redis" do
      json = { type: "charge.succeeded", id: "evt_dafasdfadsf", pending_webhooks: "0", user_id: "1" }
      request.headers["Stripe-Signature"] = stripe_signature_header(json, GlobalConfig.dig(:stripe, :endpoint_secret))
      allow(HandleStripeEventWorker).to receive(:perform_async).and_raise(Redis::CannotConnectError)
      expect(ErrorNotifier).to receive(:notify).with(an_instance_of(Redis::CannotConnectError), action: "stripe")

      post :stripe, params: json, as: :json

      expect(response).to have_http_status(:service_unavailable)
    end
  end

  describe "#stripe_connect" do
    it "responds successfully" do
      json = { type: "transfer.paid", id: "evt_dafasdfadsf", pending_webhooks: "0", user_id: "acct_1234" }
      endpoint_secret = GlobalConfig.dig(:stripe_connect, :endpoint_secret)
      request.headers["Stripe-Signature"] = stripe_signature_header(json, endpoint_secret)
      post :stripe_connect, params: json, as: :json
      expect(response).to be_successful
      expect(HandleStripeEventWorker).to have_enqueued_sidekiq_job(json)
    end

    it "responds with bad request for invalid stripe signature" do
      json = { type: "transfer.paid", id: "evt_dafasdfadsf", pending_webhooks: "0", user_id: "acct_1234" }
      request.headers["Stripe-Signature"] = "invalid"
      post :stripe_connect, params: json, as: :json
      expect(response).to be_a_bad_request
      expect(HandleStripeEventWorker.jobs.size).to eq(0)
    end

    it "responds with bad request for a stripe signature header whose scheme has no value" do
      json = { type: "transfer.paid", id: "evt_dafasdfadsf", pending_webhooks: "0", user_id: "acct_1234" }
      request.headers["Stripe-Signature"] = "t=#{Time.now.to_i},v1"
      post :stripe_connect, params: json, as: :json
      expect(response).to be_a_bad_request
      expect(HandleStripeEventWorker.jobs.size).to eq(0)
    end

    it "responds with bad request for missing stripe signature header" do
      json = { type: "transfer.paid", id: "evt_dafasdfadsf", pending_webhooks: "0", user_id: "acct_1234" }
      post :stripe_connect, params: json, as: :json
      expect(response).to be_a_bad_request
      expect(HandleStripeEventWorker.jobs.size).to eq(0)
    end
  end

  describe "#paypal" do
    let(:modern_webhook_payload) { { event_type: "PAYMENT.CAPTURE.COMPLETED", id: "WH-123" } }

    before do
      request.headers.merge!(
        "HTTP_PAYPAL_TRANSMISSION_ID" => "abc",
        "HTTP_PAYPAL_TRANSMISSION_SIG" => "sig",
        "HTTP_PAYPAL_CERT_URL" => "https://api.paypal.com/certs/123",
        "HTTP_PAYPAL_AUTH_ALGO" => "SHA256",
        "HTTP_PAYPAL_TRANSMISSION_TIME" => Time.current.httpdate
      )
      stub_const("PAYPAL_WEBHOOK_ID", "TEST_WEBHOOK_ID")
    end

    context "with valid webhook signature" do
      let(:verifier) { instance_double(PaypalWebhookVerifier, valid?: true) }

      before do
        allow(PaypalWebhookVerifier).to receive(:new).and_return(verifier)
      end

      it "responds successfully" do
        expect(PaypalEventHandler).to receive(:new).with(modern_webhook_payload.as_json).and_call_original
        expect_any_instance_of(PaypalEventHandler).to receive(:schedule_paypal_event_processing)

        post :paypal, params: modern_webhook_payload, as: :json

        expect(response).to be_successful
      end

      it "enqueues a HandlePaypalEventWorker job with the correct arguments" do
        post :paypal, params: modern_webhook_payload, as: :json

        expect(response).to be_successful
        expect(HandlePaypalEventWorker).to have_enqueued_sidekiq_job(modern_webhook_payload.as_json)
      end
    end

    context "with invalid webhook signature" do
      before do
        verifier = instance_double(PaypalWebhookVerifier, valid?: false)
        allow(PaypalWebhookVerifier).to receive(:new).and_return(verifier)
      end

      it "returns bad request and does not process the event" do
        post :paypal, params: modern_webhook_payload, as: :json

        expect(response).to be_a_bad_request
        expect(HandlePaypalEventWorker.jobs.size).to eq(0)
      end
    end

    context "with missing required headers" do
      before do
        request.headers["HTTP_PAYPAL_TRANSMISSION_ID"] = nil
      end

      it "returns bad request and does not process the event" do
        post :paypal, params: modern_webhook_payload, as: :json

        expect(response).to be_a_bad_request
        expect(HandlePaypalEventWorker.jobs.size).to eq(0)
      end
    end

    context "with legacy IPN payload (no event_type)" do
      let(:legacy_payload) { { "txn_type" => "masspay", "txn_id" => "123" } }

      it "skips verification and processes the event" do
        expect(PaypalWebhookVerifier).not_to receive(:new)
        expect(PaypalEventHandler).to receive(:new).with(legacy_payload.as_json).and_call_original
        expect_any_instance_of(PaypalEventHandler).to receive(:schedule_paypal_event_processing)

        post :paypal, params: legacy_payload, as: :json

        expect(response).to be_successful
      end

      it "enqueues a HandlePaypalEventWorker job for legacy payloads" do
        post :paypal, params: legacy_payload, as: :json

        expect(response).to be_successful
        expect(HandlePaypalEventWorker).to have_enqueued_sidekiq_job(legacy_payload.as_json)
      end
    end

    context "when verifier initialization happens" do
      it "passes correct parameters to PaypalWebhookVerifier" do
        verifier = instance_double(PaypalWebhookVerifier, valid?: true)
        expect(PaypalWebhookVerifier).to receive(:new).with(
          headers: anything,
          raw_body: anything,
          fallback_payload: hash_including("event_type" => "PAYMENT.CAPTURE.COMPLETED")
        ).and_return(verifier)

        post :paypal, params: modern_webhook_payload, as: :json
      end
    end
  end

  describe "#sendgrid" do
    let(:ec_keys) { ForeignWebhooksController::SENDGRID_WEBHOOK_PUBLIC_KEY_ENV_VARS.map { OpenSSL::PKey::EC.generate("prime256v1") } }
    let(:public_keys) { ec_keys.map { |k| Base64.strict_encode64(k.public_to_der) } }
    let(:signing_key) { ec_keys.last }
    let(:timestamp) { Time.current.to_i.to_s }
    let(:events) { [{ event: "delivered", email: "buyer@example.com", sg_message_id: "abc123" }] }
    let(:raw_body) { events.to_json }
    let(:signature) do
      digest = Digest::SHA256.digest("#{timestamp}#{raw_body}")
      Base64.strict_encode64(signing_key.dsa_sign_asn1(digest))
    end

    before do
      ForeignWebhooksController::SENDGRID_WEBHOOK_PUBLIC_KEY_ENV_VARS.each_with_index do |name, i|
        allow(GlobalConfig).to receive(:get).with(name).and_return(public_keys[i])
      end
      allow(Feature).to receive(:active?).and_call_original
      allow(Feature).to receive(:active?).with(:verify_sendgrid_webhook_signatures).and_return(true)
      request.headers["X-Twilio-Email-Event-Webhook-Signature"] = signature
      request.headers["X-Twilio-Email-Event-Webhook-Timestamp"] = timestamp
    end

    context "with valid signature" do
      it "enqueues handlers and responds successfully when signed by any configured key" do
        post :sendgrid, body: raw_body, as: :json
        expect(response).to be_successful
        expect(HandleSendgridEventJob.jobs.size).to eq(1)
      end

      it "accepts a signature from the first configured key" do
        first_key = ec_keys.first
        digest = Digest::SHA256.digest("#{timestamp}#{raw_body}")
        request.headers["X-Twilio-Email-Event-Webhook-Signature"] =
          Base64.strict_encode64(first_key.dsa_sign_asn1(digest))
        post :sendgrid, body: raw_body, as: :json
        expect(response).to be_successful
        expect(HandleSendgridEventJob.jobs.size).to eq(1)
      end

      it "accepts events from the older accounts that creators' emails went out through" do
        older_accounts = %w[
          SENDGRID_GUMROAD_CREATOR_PRODUCTION_WEBHOOK_PUBLIC_KEY
          SENDGRID_GR_CREATORS_PRODUCTION_WEBHOOK_PUBLIC_KEY
          SENDGRID_GR_CREATORS_PRODUCTION_2_WEBHOOK_PUBLIC_KEY
        ]
        digest = Digest::SHA256.digest("#{timestamp}#{raw_body}")

        older_accounts.each do |name|
          key = ec_keys[ForeignWebhooksController::SENDGRID_WEBHOOK_PUBLIC_KEY_ENV_VARS.index(name)]
          request.headers["X-Twilio-Email-Event-Webhook-Signature"] = Base64.strict_encode64(key.dsa_sign_asn1(digest))
          post :sendgrid, body: raw_body, as: :json
          expect(response).to be_successful
        end

        expect(HandleSendgridEventJob.jobs.size).to eq(older_accounts.size)
      end

      it "ignores blank entries when some keys are unset" do
        ForeignWebhooksController::SENDGRID_WEBHOOK_PUBLIC_KEY_ENV_VARS.each_with_index do |name, i|
          value = (i == ec_keys.size - 1) ? public_keys.last : nil
          allow(GlobalConfig).to receive(:get).with(name).and_return(value)
        end
        post :sendgrid, body: raw_body, as: :json
        expect(response).to be_successful
        expect(HandleSendgridEventJob.jobs.size).to eq(1)
      end
    end

    context "with missing headers" do
      it "does not enqueue unsigned events when the enforcement flag is unavailable" do
        allow(Feature).to receive(:active?).with(:verify_sendgrid_webhook_signatures).and_call_original
        Feature.activate(:verify_sendgrid_webhook_signatures)
        allow($redis).to receive(:hgetall).and_call_original
        allow($redis).to receive(:hgetall).with("verify_sendgrid_webhook_signatures").and_raise(Redis::TimeoutError)
        allow(ErrorNotifier).to receive(:notify)
        request.headers["X-Twilio-Email-Event-Webhook-Signature"] = nil

        post :sendgrid, body: raw_body, as: :json

        expect(response).to have_http_status(:service_unavailable)
        expect(ErrorNotifier).to have_received(:notify).with(an_instance_of(Redis::TimeoutError), action: "sendgrid")
        expect(HandleSendgridEventJob.jobs.size).to eq(0)
      end

      it "returns 500 so SendGrid retries when signature header is missing" do
        request.headers["X-Twilio-Email-Event-Webhook-Signature"] = nil
        expect(ErrorNotifier).to receive(:notify).with("Error verifying SendGrid webhook: Missing signature")
        post :sendgrid, body: raw_body, as: :json
        expect(response).to be_a_server_error
        expect(HandleSendgridEventJob.jobs.size).to eq(0)
      end

      it "returns 500 so SendGrid retries when timestamp header is missing" do
        request.headers["X-Twilio-Email-Event-Webhook-Timestamp"] = nil
        expect(ErrorNotifier).to receive(:notify).with("Error verifying SendGrid webhook: Missing timestamp")
        post :sendgrid, body: raw_body, as: :json
        expect(response).to be_a_server_error
        expect(HandleSendgridEventJob.jobs.size).to eq(0)
      end

      it "returns 500 so SendGrid retries when no public keys are configured" do
        ForeignWebhooksController::SENDGRID_WEBHOOK_PUBLIC_KEY_ENV_VARS.each do |name|
          allow(GlobalConfig).to receive(:get).with(name).and_return(nil)
        end
        expect(ErrorNotifier).to receive(:notify).with("Error verifying SendGrid webhook: No public keys configured")
        post :sendgrid, body: raw_body, as: :json
        expect(response).to be_a_server_error
        expect(HandleSendgridEventJob.jobs.size).to eq(0)
      end
    end

    context "with invalid signature" do
      it "returns 500 so SendGrid retries when signature is from a key not in the allowed set" do
        unrelated_key = OpenSSL::PKey::EC.generate("prime256v1")
        digest = Digest::SHA256.digest("#{timestamp}#{raw_body}")
        forged = Base64.strict_encode64(unrelated_key.dsa_sign_asn1(digest))
        request.headers["X-Twilio-Email-Event-Webhook-Signature"] = forged
        expect(ErrorNotifier).to receive(:notify).with("Error verifying SendGrid webhook: Invalid signature")
        post :sendgrid, body: raw_body, as: :json
        expect(response).to be_a_server_error
        expect(HandleSendgridEventJob.jobs.size).to eq(0)
      end

      it "returns 500 so SendGrid retries when payload is tampered" do
        expect(ErrorNotifier).to receive(:notify).with("Error verifying SendGrid webhook: Invalid signature")
        post :sendgrid, body: [{ event: "tampered", email: "attacker@example.com" }].to_json, as: :json
        expect(response).to be_a_server_error
        expect(HandleSendgridEventJob.jobs.size).to eq(0)
      end
    end

    context "when the event was signed some time ago" do
      it "accepts an event that SendGrid is still sending again" do
        sign_sendgrid_event(signed_at: 24.hours.ago)
        post :sendgrid, body: raw_body, as: :json
        expect(response).to be_successful
        expect(HandleSendgridEventJob.jobs.size).to eq(1)
      end

      it "refuses an event older than SendGrid keeps sending" do
        sign_sendgrid_event(signed_at: 26.hours.ago)
        expect(ErrorNotifier).to receive(:notify).with("Error verifying SendGrid webhook: Timestamp too old")
        post :sendgrid, body: raw_body, as: :json
        expect(response).to be_a_server_error
        expect(HandleSendgridEventJob.jobs.size).to eq(0)
      end

      it "refuses an event signed in the future" do
        sign_sendgrid_event(signed_at: 6.minutes.from_now)
        expect(ErrorNotifier).to receive(:notify).with("Error verifying SendGrid webhook: Timestamp in the future")
        post :sendgrid, body: raw_body, as: :json
        expect(response).to be_a_server_error
        expect(HandleSendgridEventJob.jobs.size).to eq(0)
      end

      def sign_sendgrid_event(signed_at:)
        signed_timestamp = signed_at.to_i.to_s
        digest = Digest::SHA256.digest("#{signed_timestamp}#{raw_body}")
        request.headers["X-Twilio-Email-Event-Webhook-Timestamp"] = signed_timestamp
        request.headers["X-Twilio-Email-Event-Webhook-Signature"] = Base64.strict_encode64(signing_key.dsa_sign_asn1(digest))
      end
    end

    it "logs verification failures via Rails.logger.warn" do
      request.headers["X-Twilio-Email-Event-Webhook-Signature"] = nil
      allow(ErrorNotifier).to receive(:notify)
      expect(Rails.logger).to receive(:warn).with("SendGrid webhook verification failed: Missing signature")
      post :sendgrid, body: raw_body, as: :json
    end

    context "when the body holds a number JSON cannot serialize" do
      # A raw body, because the Ruby literal 1e400 is already Infinity and cannot be re-encoded.
      let(:raw_body) { '{"_json":{"event":"open","email":"p@example.invalid","timestamp":1e400}}' }

      it "answers 400 instead of raising inside Sidekiq and enqueues nothing" do
        post :sendgrid, body: raw_body, as: :json

        expect(response).to be_a_bad_request
        expect(HandleSendgridEventJob.jobs.size).to eq(0)
      end
    end

    context "when verify_sendgrid_webhook_signatures feature flag is disabled" do
      before do
        allow(Feature).to receive(:active?).with(:verify_sendgrid_webhook_signatures).and_return(false)
      end

      it "still processes a valid webhook successfully" do
        post :sendgrid, body: raw_body, as: :json
        expect(response).to be_successful
        expect(HandleSendgridEventJob.jobs.size).to eq(1)
      end

      it "shadow-logs failures but processes the webhook anyway" do
        request.headers["X-Twilio-Email-Event-Webhook-Signature"] = nil
        expect(Rails.logger).to receive(:warn).with("SendGrid webhook verification failed: Missing signature")
        expect(ErrorNotifier).not_to receive(:notify)
        post :sendgrid, body: raw_body, as: :json
        expect(response).to be_successful
        expect(HandleSendgridEventJob.jobs.size).to eq(1)
      end

      it "processes unsigned legacy webhooks without erroring" do
        request.headers["X-Twilio-Email-Event-Webhook-Signature"] = nil
        request.headers["X-Twilio-Email-Event-Webhook-Timestamp"] = nil
        allow(Rails.logger).to receive(:warn)
        post :sendgrid, body: raw_body, as: :json
        expect(response).to be_successful
        expect(HandleSendgridEventJob.jobs.size).to eq(1)
      end
    end
  end

  describe "#resend" do
    let(:timestamp) { Time.current.to_i }
    let(:message_id) { "msg_123" }
    let(:payload) { { some: "data", and: { nested: "data" } } }
    let(:secret) { "whsec_test123" }
    let(:secret_bytes) { Base64.decode64(secret.split("_", 2).last) }

    before do
      allow(GlobalConfig).to receive(:get).with("RESEND_WEBHOOK_SECRET").and_return(secret)
      @json = payload.to_json
      signed_payload = "#{message_id}.#{timestamp}.#{@json}"
      signature = Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", secret_bytes, signed_payload))
      request.headers["svix-signature"] = "v1,#{signature}"
      request.headers["svix-timestamp"] = timestamp.to_s
      request.headers["svix-id"] = message_id
    end

    context "with valid signature" do
      it "responds successfully" do
        post :resend, params: payload, as: :json
        expected_params = payload.merge(
          format: "json",
          controller: "foreign_webhooks",
          action: "resend",
          foreign_webhook: payload
        )
        expect(HandleResendEventJob).to have_enqueued_sidekiq_job(expected_params)
        expect(response).to be_successful
      end

      it "reports and answers 503 so the event is redelivered when the enqueue cannot reach Redis" do
        error = RedisClient::CannotConnectError.new("unreachable")
        allow(HandleResendEventJob).to receive(:perform_async).and_raise(error)
        expect(ErrorNotifier).to receive(:notify).with(error, action: "resend")

        post :resend, params: payload, as: :json

        expect(response).to have_http_status(:service_unavailable)
      end

      it "still raises an unrelated error" do
        allow(HandleResendEventJob).to receive(:perform_async).and_raise(NoMethodError)

        expect { post :resend, params: payload, as: :json }.to raise_error(NoMethodError)
      end
    end

    context "with missing headers" do
      it "returns bad request when signature is missing" do
        request.headers["svix-signature"] = nil
        expect(ErrorNotifier).to receive(:notify).with("Error verifying Resend webhook: Missing signature")
        post :resend, params: payload, as: :json
        expect(response).to be_a_bad_request
        expect(HandleResendEventJob.jobs.size).to eq(0)
      end

      it "returns bad request when timestamp is missing" do
        request.headers["svix-timestamp"] = nil
        expect(ErrorNotifier).to receive(:notify).with("Error verifying Resend webhook: Missing timestamp")
        post :resend, params: payload, as: :json
        expect(response).to be_a_bad_request
        expect(HandleResendEventJob.jobs.size).to eq(0)
      end

      it "returns bad request when message ID is missing" do
        request.headers["svix-id"] = nil
        expect(ErrorNotifier).to receive(:notify).with("Error verifying Resend webhook: Missing message ID")
        post :resend, params: payload, as: :json
        expect(response).to be_a_bad_request
        expect(HandleResendEventJob.jobs.size).to eq(0)
      end
    end

    context "with invalid signature" do
      it "returns bad request when signature format is invalid" do
        request.headers["svix-signature"] = "invalid"
        expect(ErrorNotifier).to receive(:notify).with("Error verifying Resend webhook: Invalid signature format")
        post :resend, params: payload, as: :json
        expect(response).to be_a_bad_request
        expect(HandleResendEventJob.jobs.size).to eq(0)
      end

      it "returns bad request when signature is incorrect" do
        request.headers["svix-signature"] = "v1,invalid"
        expect(ErrorNotifier).to receive(:notify).with("Error verifying Resend webhook: Invalid signature")
        post :resend, params: payload, as: :json
        expect(response).to be_a_bad_request
        expect(HandleResendEventJob.jobs.size).to eq(0)
      end
    end

    context "with old timestamp" do
      it "returns bad request when timestamp is too old" do
        request.headers["svix-timestamp"] = (6.minutes.ago.to_i).to_s
        expect(ErrorNotifier).to receive(:notify).with("Error verifying Resend webhook: Timestamp too old")
        post :resend, params: payload, as: :json
        expect(response).to be_a_bad_request
        expect(HandleResendEventJob.jobs.size).to eq(0)
      end
    end

    # A large send arrives as one callback per event, so anything the job would discard is
    # worth discarding before it reaches the queue.
    describe "discarding events the job would no-op on" do
      before do
        # The outer stub is scoped to one key, which makes header encryption raise.
        allow(GlobalConfig).to receive(:get).and_call_original
        allow(GlobalConfig).to receive(:get).with("RESEND_WEBHOOK_SECRET").and_return(secret)
      end

      def gum_header(name, value)
        { "name" => MailerInfo.header_name(name), "value" => MailerInfo.encrypt(value) }
      end

      def sign_and_post(event)
        json = event.to_json
        signature = Base64.strict_encode64(
          OpenSSL::HMAC.digest("SHA256", secret_bytes, "#{message_id}.#{timestamp}.#{json}")
        )
        request.headers["svix-signature"] = "v1,#{signature}"
        post :resend, body: json, as: :json
      end

      let(:tracked_headers) do
        [
          gum_header(:mailer_class, "CustomerMailer"),
          gum_header(:mailer_method, "receipt"),
        ]
      end

      def event(type:, headers: tracked_headers)
        {
          "created_at" => "2025-01-02T00:14:12.391Z",
          "type" => type,
          "data" => {
            "created_at" => "2025-01-02 00:14:11.140106+00",
            "to" => ["buyer@example.com"],
            "headers" => headers,
          },
        }
      end

      it "enqueues an event type we track" do
        sign_and_post(event(type: "email.delivered"))

        expect(response).to be_successful
        expect(HandleResendEventJob.jobs.size).to eq(1)
      end

      it "does not enqueue an event type we do not track" do
        sign_and_post(event(type: "email.sent"))

        expect(response).to be_successful
        expect(HandleResendEventJob.jobs.size).to eq(0)
      end

      it "does not enqueue mail sent without our mailer headers" do
        sign_and_post(event(type: "email.delivered", headers: []))

        expect(response).to be_successful
        expect(HandleResendEventJob.jobs.size).to eq(0)
      end

      it "enqueues a payload it cannot parse, leaving the job to decide" do
        sign_and_post({ "type" => "email.delivered" })

        expect(response).to be_successful
        expect(HandleResendEventJob.jobs.size).to eq(1)
      end
    end
  end

  describe "POST mediaconvert" do
    let(:notification) do
      {
        "Type" => "Notification",
        "SignatureVersion" => "2",
        "TopicArn" => "arn:aws:sns:us-east-1:#{AWS_ACCOUNT_ID}:mediaconvert-events",
        "Message" => {
          "detail" => {
            "jobId" => "abcd",
            "status" => "COMPLETE",
            "outputGroupDetails" => [
              "playlistFilePaths" => [
                "s3://#{S3_BUCKET}/path/to/playlist/file.m3u8"
              ]
            ]
          }
        }.to_json
      }
    end

    context "when SNS notification is valid" do
      before do
        allow_any_instance_of(Aws::SNS::MessageVerifier).to receive(:authentic?).and_return(true)
      end

      it "enqueues a HandleSnsMediaconvertEventWorker job with notification" do
        post :mediaconvert, body: notification.to_json, as: :json

        expect(HandleSnsMediaconvertEventWorker).to have_enqueued_sidekiq_job(notification)
      end

      it "rejects a notification signed with SignatureVersion 1" do
        post :mediaconvert, body: notification.merge("SignatureVersion" => "1").to_json, as: :json

        expect(response).to be_a_bad_request
        expect(HandleSnsMediaconvertEventWorker.jobs.size).to eq(0)
      end

      it "rejects a notification from a same-named topic in another AWS account" do
        post :mediaconvert, body: notification.merge("TopicArn" => "arn:aws:sns:us-east-1:999999999999:mediaconvert-events").to_json, as: :json

        expect(response).to be_a_bad_request
        expect(HandleSnsMediaconvertEventWorker.jobs.size).to eq(0)
      end
    end

    context "when SNS notification is invalid" do
      before do
        allow_any_instance_of(Aws::SNS::MessageVerifier).to receive(:authentic?).and_return(false)
      end

      it "renders bad request response" do
        post :mediaconvert, body: notification.to_json, as: :json

        expect(response).to be_a_bad_request
        expect(HandleSnsMediaconvertEventWorker.jobs.size).to eq(0)
      end
    end

    context "when the body is not a JSON object" do
      [%w[not_json not-json], %w[null null], %w[array []], %w[number 123], %w[boolean true], %w[string "\"abc\""]].each do |name, body|
        it "renders bad request for a #{name} body and does not enqueue a job" do
          request.headers["CONTENT_TYPE"] = "text/plain"
          post :mediaconvert, body: body

          expect(response).to be_a_bad_request
          expect(response.media_type).to eq("application/json")
          expect(response.parsed_body).to eq({ "success" => false })
          expect(HandleSnsMediaconvertEventWorker.jobs.size).to eq(0)
        end
      end
    end
  end

  describe "POST sns_aws_config" do
    let(:notification) do
      {
        "SignatureVersion" => "2",
        "TopicArn" => "arn:aws:sns:us-east-1:#{AWS_ACCOUNT_ID}:logs-config",
        "configurationItemDiff" => { "changeType" => "UPDATE" }
      }
    end

    context "when SNS notification is valid" do
      before do
        allow_any_instance_of(Aws::SNS::MessageVerifier).to receive(:authentic?).and_return(true)
      end

      it "enqueues a HandleSnsAwsConfigEventWorker job with the notification" do
        post :sns_aws_config, body: notification.to_json, as: :json

        expect(HandleSnsAwsConfigEventWorker).to have_enqueued_sidekiq_job(notification)
      end

      it "rejects a notification with no SignatureVersion" do
        post :sns_aws_config, body: notification.except("SignatureVersion").to_json, as: :json

        expect(response).to be_a_bad_request
        expect(HandleSnsAwsConfigEventWorker.jobs.size).to eq(0)
      end

      it "rejects a notification from the MediaConvert topic" do
        post :sns_aws_config, body: notification.merge("TopicArn" => "arn:aws:sns:us-east-1:#{AWS_ACCOUNT_ID}:mediaconvert-events").to_json, as: :json

        expect(response).to be_a_bad_request
        expect(HandleSnsAwsConfigEventWorker.jobs.size).to eq(0)
      end
    end

    context "when SNS notification is invalid" do
      before do
        allow_any_instance_of(Aws::SNS::MessageVerifier).to receive(:authentic?).and_return(false)
      end

      it "renders bad request response and does not enqueue a job" do
        post :sns_aws_config, body: notification.to_json, as: :json

        expect(response).to be_a_bad_request
        expect(HandleSnsAwsConfigEventWorker.jobs.size).to eq(0)
      end
    end

    context "when the body has a signature but no SigningCertURL" do
      it "renders bad request and does not enqueue a job" do
        body = notification.merge("Type" => "Notification", "MessageId" => "x", "Message" => "{}", "Signature" => "abc")

        post :sns_aws_config, body: body.to_json, as: :json

        expect(response).to be_a_bad_request
        expect(HandleSnsAwsConfigEventWorker.jobs.size).to eq(0)
      end
    end
  end

  describe "#lulu" do
    let(:print_job) { create(:lulu_print_job, :sent) }
    let(:body) { { topic: "PRINT_JOB_STATUS_CHANGED", data: { id: 4711, external_id: print_job.external_id, status: { name: "SHIPPED" } } }.to_json }

    before do
      allow(GlobalConfig).to receive(:get).and_call_original
      allow(GlobalConfig).to receive(:get).with("LULU_CLIENT_SECRET").and_return("secret")
      print_job
      ProcessLuluPrintJobJob.clear
    end

    def deliver(payload, secret: "secret", signed: payload)
      request.headers["Lulu-HMAC-SHA256"] = OpenSSL::HMAC.hexdigest("SHA256", secret, signed)
      post :lulu, body: payload, as: :json
    end

    it "asks Lulu about the print job a minute later, and saves nothing from the message" do
      deliver(body)

      expect(response).to have_http_status(:ok)
      expect(ProcessLuluPrintJobJob).to have_enqueued_sidekiq_job(print_job.id).in(1.minute)
      expect(print_job.reload.status).to eq("unpaid")
    end

    it "accepts a message about a print job that is not ours" do
      deliver({ data: { external_id: nil } }.to_json)
      deliver({ topic: "PRINT_JOB_STATUS_CHANGED" }.to_json)

      expect(response).to have_http_status(:ok)
      expect(ProcessLuluPrintJobJob.jobs).to be_empty
    end

    it "rejects a message that Lulu did not sign" do
      deliver(body, signed: "{}")
      expect(response).to have_http_status(:bad_request)

      post :lulu, body:, as: :json
      expect(response).to have_http_status(:bad_request)
      expect(ProcessLuluPrintJobJob.jobs).to be_empty
    end

    it "rejects every message when we have no secret" do
      allow(GlobalConfig).to receive(:get).with("LULU_CLIENT_SECRET").and_return("")

      deliver(body, secret: "")

      expect(response).to have_http_status(:bad_request)
      expect(ProcessLuluPrintJobJob.jobs).to be_empty
    end
  end

  describe "#github_secret_scanning" do
    let(:key) { OpenSSL::PKey::EC.generate("prime256v1") }
    let(:seller) { create(:user) }
    let(:access_token) do
      create("doorkeeper/access_token", application: create(:oauth_application, owner: seller), resource_owner_id: seller.id, scopes: "view_sales")
    end
    let(:body) do
      [{ token: access_token.plaintext_token || access_token.token, type: "gumroad_access_token",
         url: "https://github.com/octocat/store/blob/main/config.js" }].to_json
    end

    before do
      stub_request(:get, GithubSecretScanningSignature::KEYS_URL).to_return(
        status: 200,
        headers: { "Content-Type" => "application/json" },
        body: { public_keys: [{ key_identifier: "key-1", key: key.public_to_pem, is_current: true }] }.to_json,
      )
      Rails.cache.delete(GithubSecretScanningSignature::CACHE_KEY)
      Rails.cache.delete(GithubSecretScanningSignature::LAST_FETCH_CACHE_KEY)
    end

    def deliver(payload, signed: payload, key_id: "key-1")
      request.headers["Github-Public-Key-Identifier"] = key_id
      request.headers["Github-Public-Key-Signature"] = Base64.strict_encode64(key.sign("SHA256", signed))
      post :github_secret_scanning, body: payload, as: :json
    end

    it "revokes the reported token when GitHub signed the report" do
      deliver(body)

      expect(response).to have_http_status(:ok)
      expect(access_token.reload).to be_revoked
    end

    it "rejects a report that does not match its signature" do
      deliver(body, signed: "[]")

      expect(response).to have_http_status(:bad_request)
      expect(access_token.reload).not_to be_revoked
    end

    it "rejects a report signed with a key GitHub does not list" do
      deliver(body, key_id: "key-2")

      expect(response).to have_http_status(:bad_request)
      expect(access_token.reload).not_to be_revoked
    end

    it "rejects a report without a signature" do
      post :github_secret_scanning, body:, as: :json

      expect(response).to have_http_status(:bad_request)
      expect(access_token.reload).not_to be_revoked
    end

    it "rejects a signed body that is not a list of reports" do
      deliver('{"token":"x"}')

      expect(response).to have_http_status(:bad_request)
    end

    it "answers 503 when GitHub's keys cannot be read" do
      stub_request(:get, GithubSecretScanningSignature::KEYS_URL).to_return(status: 500)
      expect(ErrorNotifier).to receive(:notify).with(an_instance_of(GithubSecretScanningSignature::KeysUnavailable))

      deliver(body)

      expect(response).to have_http_status(:service_unavailable)
      expect(access_token.reload).not_to be_revoked
    end

    it "fetches and reports once a minute while GitHub refuses the keys" do
      deliver(body)
      refused = stub_request(:get, GithubSecretScanningSignature::KEYS_URL).to_return(status: 403)
      WebMock.reset_executed_requests!
      allow(ErrorNotifier).to receive(:notify)

      travel_to(2.minutes.from_now) do
        3.times do
          deliver(body, key_id: "made-up")
          expect(response).to have_http_status(:service_unavailable)
        end
        expect(refused).to have_been_requested.once
        expect(ErrorNotifier).to have_received(:notify).once

        # A key we already hold still works.
        deliver(body)
        expect(response).to have_http_status(:ok)
      end

      travel_to(4.minutes.from_now) { deliver(body, key_id: "made-up") }
      expect(refused).to have_been_requested.twice
    end

    it "keeps the reported token out of the logs" do
      filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)

      expect(filter.filter("_json" => [{ "token" => "gmrd_at_secret" }])).to eq("_json" => [{ "token" => "[FILTERED]" }])
    end
  end

  private
    def stripe_signature_header(payload, secret)
      timestamp = Time.now.utc
      signature = Stripe::Webhook::Signature.compute_signature(timestamp, payload.to_json, secret)
      Stripe::Webhook::Signature.generate_header(timestamp, signature)
    end
end
