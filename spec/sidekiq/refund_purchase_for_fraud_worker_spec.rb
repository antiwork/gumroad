# frozen_string_literal: true

require "spec_helper"

describe RefundPurchaseForFraudWorker do
  let!(:gumroad_merchant_account) { create(:merchant_account, user: nil) }
  let(:admin_user) { create(:admin_user) }
  let(:user) { create(:compliant_user, user_risk_state: "suspended_for_fraud") }
  let(:product) { create(:product, user:) }

  it "retries per purchase" do
    expect(described_class.sidekiq_options["retry"]).to eq(5)
  end

  it "refunds without blocking the buyer by default" do
    purchase = create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test")

    expect_any_instance_of(Purchase).to receive(:refund_for_fraud!).with(admin_user.id, skip_already_refunded: true).and_return(true)
    expect_any_instance_of(Purchase).not_to receive(:block_buyer!)

    described_class.new.perform(purchase.id, admin_user.id, false)
  end

  it "refunds and blocks the buyer when block_buyers is true" do
    purchase = create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test")

    expect_any_instance_of(Purchase).to receive(:refund_for_fraud!).with(admin_user.id, skip_already_refunded: true, block_job_id: kind_of(String)).and_return(true)

    expect { described_class.new.perform(purchase.id, admin_user.id, true) }.to change { purchase.reload.blocked_by_email? }.from(false).to(true)
  end

  context "when this job completes the refund" do
    let(:worker) { described_class.new.tap { |job| job.jid = SecureRandom.hex(12) } }
    let(:purchase) { create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test") }

    before do
      flow = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, -purchase.total_transaction_cents)
      expect(ChargeProcessor).to receive(:refund!).once.and_return(double(id: "refund", flow_of_funds: flow, refund: nil))
    end

    it "retries just the block when blocking fails" do
      allow(PlatformBlock).to receive(:add!).and_raise(ActiveRecord::Deadlocked)
      expect { worker.perform(purchase.id, admin_user.id, true) }.to raise_error(ActiveRecord::Deadlocked)
      expect(purchase.reload.stripe_refunded?).to be(true)

      allow(PlatformBlock).to receive(:add!).and_call_original
      expect { worker.perform(purchase.id, admin_user.id, true) }.to change { purchase.reload.blocked_by_email? }.from(false).to(true)
    end

    it "still blocks if a license update fails after the final refund commits" do
      allow_any_instance_of(Purchase).to receive(:disable_attached_license_if_fully_refunded!).and_raise(ActiveRecord::Deadlocked)
      expect { worker.perform(purchase.id, admin_user.id, true) }.to raise_error(ActiveRecord::Deadlocked)
      expect(purchase.reload.stripe_refunded?).to be(true)

      expect do
        described_class.sidekiq_retries_exhausted_block.call({ "args" => [purchase.id, admin_user.id, true], "jid" => worker.jid }, ActiveRecord::Deadlocked.new)
      end.to change { purchase.reload.blocked_by_email? }.from(false).to(true)
    end
  end

  it "retries the remaining amount if a block fails after a capped refund" do
    worker = described_class.new
    worker.jid = SecureRandom.hex(12)
    purchase = create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test")
    flow = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, -(purchase.total_transaction_cents / 2))
    expect(ChargeProcessor).to receive(:refund!).once.and_return(double(id: "refund", flow_of_funds: flow, refund: nil))
    allow(PlatformBlock).to receive(:add!).and_raise(ActiveRecord::Deadlocked)
    expect { worker.perform(purchase.id, admin_user.id, true) }.to raise_error(ActiveRecord::Deadlocked)
    expect(purchase.reload.amount_refundable_cents).to be_positive

    allow(PlatformBlock).to receive(:add!).and_call_original
    expect(ChargeProcessor).to receive(:refund!).once.and_raise(ChargeProcessorUnavailableError)
    expect { worker.perform(purchase.id, admin_user.id, true) }.to raise_error(/Bulk fraud refund failed/)
  end

  it "remembers both jobs if one refunds the remainder after a capped refund" do
    purchase = create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test", price_cents: 100)
    flow = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, -50)
    expect(ChargeProcessor).to receive(:refund!).twice.and_return(double(id: "refund", flow_of_funds: flow, refund: nil))

    %w[first second].each do |job_id|
      expect(purchase.reload.refund_for_fraud!(admin_user.id, skip_already_refunded: true, block_job_id: job_id)).to be(true)
    end

    expect(purchase.reload.stripe_refunded?).to be(true)
    expect(purchase.refunded_by_fraud_job?("first")).to be(true)
    expect(purchase.refunded_by_fraud_job?("second")).to be(true)
    expect(purchase.refunded_by_fraud_job?("another")).to be(false)
  end

  # Deliberately unstubbed: exercises the real refund primitives against an
  # already-refunded purchase (the race where a concurrent refund won). The nil
  # return from refund_and_save! must be treated as a clean skip — no exception,
  # no buyer blocking, no subscription side effects.
  it "treats an already-refunded purchase as a clean skip without blocking the buyer" do
    purchase = create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test", stripe_refunded: true)

    expect(ErrorNotifier).not_to receive(:notify)
    expect do
      described_class.new.perform(purchase.id, admin_user.id, true)
    end.not_to change { PlatformBlock.count }
  end

  it "notifies and re-raises when the refund fails so Sidekiq retries" do
    purchase = create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test")

    allow_any_instance_of(Purchase).to receive(:refund_for_fraud!) do |instance|
      instance.errors.add :base, "Refund amount cannot be greater than the purchase price."
      false
    end

    expect(ErrorNotifier).to receive(:notify).and_call_original

    expect do
      described_class.new.perform(purchase.id, admin_user.id, false)
    end.to raise_error(/Refund amount cannot be greater than the purchase price/)
  end

  it "notifies and re-raises on unexpected exceptions" do
    purchase = create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test")

    allow_any_instance_of(Purchase).to receive(:refund_for_fraud!).and_raise(StandardError, "Stripe is unavailable")

    expect(ErrorNotifier).to receive(:notify).and_call_original

    expect do
      described_class.new.perform(purchase.id, admin_user.id, false)
    end.to raise_error(StandardError, "Stripe is unavailable")
  end

  describe "when the processor refuses the refund" do
    let(:paypal_account) { create(:merchant_account_paypal, user:, charge_processor_merchant_id: "RINGMERCHANT1") }
    let(:purchase) do
      create(:purchase, seller: user, link: product, email: "ring@example.com",
                        charge_processor_id: PaypalChargeProcessor.charge_processor_id, merchant_account: paypal_account,
                        paypal_order_id: "36842509RK4544740", stripe_transaction_id: "8LE286804S000725B")
    end

    def refuse_refund_with(error)
      allow(ChargeProcessor).to receive(:refund!).and_raise(error)
    end

    [
      [ChargeProcessorInsufficientFundsError.new("REFUND_FAILED_INSUFFICIENT_FUNDS"), Purchase::Refundable::INSUFFICIENT_FUNDS_PAYPAL_BALANCE_ERROR_MESSAGE],
      [ChargeProcessorInvalidRequestError.new("Refund not allowed", processor_error_code: "REFUND_NOT_ALLOWED"), Purchase::Refundable::PROCESSOR_REJECTED_REFUND_ERROR_MESSAGE],
    ].each do |error, reason|
      it "notes the PayPal refusal and does not retry on #{error.class}" do
        purchase
        refuse_refund_with(error)
        expect(ErrorNotifier).not_to receive(:notify)

        expect { described_class.new.perform(purchase.id, admin_user.id, false) }
          .to change { purchase.comments.with_type_note.count }.by(1)
          .and not_change { PlatformBlock.count }

        note = purchase.comments.with_type_note.last
        expect(note.content).to include("Check PayPal for prior refunds on this purchase", reason)
        expect(note.author_id).to eq(admin_user.id)
        expect(purchase.reload.stripe_refunded?).to be_falsey
      end
    end

    it "does not repeat a refused refund or undo a support unblock on redelivery" do
      purchase
      worker = described_class.new
      worker.jid = SecureRandom.hex(12)
      expect(ChargeProcessor).to receive(:refund!).once.and_raise(ChargeProcessorInvalidRequestError.new("Refund not allowed", processor_error_code: "REFUND_NOT_ALLOWED"))
      worker.perform(purchase.id, admin_user.id, true)
      purchase.reload.unblock_buyer!

      expect { worker.perform(purchase.id, admin_user.id, true) }.not_to change { purchase.comments.with_type_note.count }
      expect(purchase.reload.blocked_by_email?).to be(false)
    end

    it "retries only the Radar enqueue if the refusal and block have committed" do
      purchase
      worker = described_class.new
      worker.jid = SecureRandom.hex(12)
      expect(ChargeProcessor).to receive(:refund!).once.and_raise(ChargeProcessorInvalidRequestError.new("Refund not allowed", processor_error_code: "REFUND_NOT_ALLOWED"))
      allow(Radar::AddValueListItemJob).to receive(:perform_async).and_raise(Redis::CannotConnectError)

      expect { worker.perform(purchase.id, admin_user.id, true) }.to raise_error(Redis::CannotConnectError)
      block = PlatformBlock.active.email.find_by!(object_value: purchase.email)
      allow(Radar::AddValueListItemJob).to receive(:perform_async).and_call_original
      expect(Radar::AddValueListItemJob).to receive(:perform_async).with(block.id).once.and_call_original

      expect { worker.perform(purchase.id, admin_user.id, true) }.not_to change { purchase.comments.with_type_note.count }
    end

    it "notes the refusal without calling PayPal when the seller disconnected the account" do
      purchase
      paypal_account.delete_charge_processor_account!
      expect(ChargeProcessor).not_to receive(:refund!)
      expect(ErrorNotifier).not_to receive(:notify)

      described_class.new.perform(purchase.id, admin_user.id, false)

      expect(purchase.comments.with_type_note.last.content).to include("disconnected the associated payment account")
    end

    it "blocks the buyer on a PayPal refusal when block_buyers is true" do
      purchase
      refuse_refund_with(ChargeProcessorInvalidRequestError.new("Refund not allowed", processor_error_code: "REFUND_NOT_ALLOWED"))

      expect { described_class.new.perform(purchase.id, admin_user.id, true) }
        .to change { purchase.reload.blocked_by_email? }.from(false).to(true)
    end

    it "retries the refusal note and block together after a deadlock" do
      purchase
      refuse_refund_with(ChargeProcessorInvalidRequestError.new("Refund not allowed", processor_error_code: "REFUND_NOT_ALLOWED"))
      calls = 0
      allow(PlatformBlock).to receive(:add!).and_wrap_original do |original, **kwargs|
        calls += 1
        raise ActiveRecord::Deadlocked if calls == 1
        original.call(**kwargs)
      end
      allow_any_instance_of(described_class).to receive(:sleep)

      expect { described_class.new.perform(purchase.id, admin_user.id, true) }
        .to change { purchase.comments.with_type_note.where("content LIKE ?", "Gumroad could not issue%").count }.by(1)
        .and change { purchase.reload.blocked_by_email? }.from(false).to(true)
      expect(calls).to be > 1
      expect(purchase.comments.with_type_note.find_by("content LIKE ?", "Gumroad could not issue%").content).to include("Check PayPal for prior refunds")
    end

    it "does not retry the refusal note inside a caller's transaction" do
      purchase
      refuse_refund_with(ChargeProcessorInvalidRequestError.new("Refund not allowed", processor_error_code: "REFUND_NOT_ALLOWED"))
      allow(PlatformBlock).to receive(:add!).and_raise(ActiveRecord::Deadlocked)

      expect do
        Purchase.transaction { described_class.new.perform(purchase.id, admin_user.id, true) }
      end.to raise_error(ActiveRecord::Deadlocked)
      expect(purchase.comments.with_type_note).to be_empty
      expect(purchase.reload.blocked_by_email?).to be(false)
    end

    {
      401 => "AUTHENTICATION_FAILURE",
      408 => "REQUEST_TIMEOUT",
      409 => "RESOURCE_CONFLICT",
      429 => "RATE_LIMIT_REACHED",
      500 => "INTERNAL_SERVER_ERROR",
      503 => "SERVICE_UNAVAILABLE"
    }.each do |status, name|
      it "retries a PayPal HTTP #{status} response without recording a refusal" do
        purchase
        details = [OpenStruct.new(issue: "PREVIOUS_REQUEST_IN_PROGRESS")] if status == 409
        response = OpenStruct.new(status_code: status, result: OpenStruct.new(name:, details:))
        allow_any_instance_of(PaypalRestApi).to receive(:refund).and_return(response)
        expect(ErrorNotifier).to receive(:notify).and_call_original

        expect { described_class.new.perform(purchase.id, admin_user.id, true) }.to raise_error(/temporary problem/)
        expect(purchase.comments.with_type_note).to be_empty
        expect(purchase.reload.blocked_by_email?).to be(false)
      end
    end

    def express_checkout_error(code, message)
      purchase.update!(paypal_order_id: nil)
      api = double
      allow(PaypalChargeProcessor).to receive(:paypal_api).and_return(api)
      allow(api).to receive(:build_refund_transaction).and_return(:request)
      error = OpenStruct.new(ErrorCode: code, LongMessage: message)
      allow(api).to receive(:refund_transaction).with(:request).and_return(OpenStruct.new(errors: [error]))
    end

    it "records an Express Checkout refusal when the receiver account is closed" do
      express_checkout_error("10009", "Refund failed as receiver account is closed.")
      expect(ErrorNotifier).not_to receive(:notify)

      described_class.new.perform(purchase.id, admin_user.id, false)

      expect(purchase.comments.with_type_note.sole.content).to include("Check PayPal for prior refunds on this purchase")
    end

    it "retries an internal error from Express Checkout without recording a refusal" do
      express_checkout_error("10001", "Internal Error")
      expect(ErrorNotifier).to receive(:notify)

      expect { described_class.new.perform(purchase.id, admin_user.id, true) }.to raise_error(/payment processor rejected/)
      expect(purchase.comments.with_type_note).to be_empty
      expect(purchase.reload.blocked_by_email?).to be(false)
    end

    [403, 404].each do |status|
      it "retries an order lookup after HTTP #{status} without a confirmed PayPal refusal" do
        purchase.update!(is_part_of_combined_charge: true)
        result = OpenStruct.new(name: "NOT_AUTHORIZED") if status == 403
        response = OpenStruct.new(status_code: status, result:)
        allow_any_instance_of(PaypalRestApi).to receive(:fetch_order).and_return(response)
        expect_any_instance_of(PaypalRestApi).not_to receive(:refund)
        expect(ErrorNotifier).to receive(:notify)

        worker = described_class.new
        worker.jid = SecureRandom.hex(12)
        expect { worker.perform(purchase.id, admin_user.id, false) }.to raise_error(/temporary problem/)
        expect(purchase.comments.with_type_note).to be_empty
      end
    end

    it "tells support to check an open dispute before refunding" do
      purchase
      refuse_refund_with(ChargeProcessorInvalidRequestError.new("Disputed", processor_error_code: "TRANSACTION_DISPUTED"))
      described_class.new.perform(purchase.id, admin_user.id, false)

      note = purchase.comments.with_type_note.sole.content
      expect(note).to include("Check the dispute in PayPal", "TRANSACTION_DISPUTED")
      expect(note).not_to include("Refund only")
    end

    it "keeps the code out of a single admin refund error" do
      sale = Purchase.find(purchase.id)
      refuse_refund_with(ChargeProcessorInvalidRequestError.new("Refund not allowed", processor_error_code: "REFUND_NOT_ALLOWED"))

      expect(sale.refund_for_fraud_and_block_buyer!(admin_user.id)).to be(false)
      expect(sale.errors.full_messages).to eq([Purchase::Refundable::PROCESSOR_REJECTED_REFUND_ERROR_MESSAGE])
    end

    it "keeps the PayPal issue in the note for a restricted account" do
      purchase
      result = OpenStruct.new(name: "UNPROCESSABLE_ENTITY", details: [OpenStruct.new(issue: "PAYEE_ACCOUNT_RESTRICTED")])
      allow_any_instance_of(PaypalRestApi).to receive(:refund).and_return(OpenStruct.new(status_code: 422, result:))
      expect(ErrorNotifier).not_to receive(:notify)

      described_class.new.perform(purchase.id, admin_user.id, false)

      expect(purchase.comments.with_type_note.sole.content).to include("PAYEE_ACCOUNT_RESTRICTED")
    end

    { 400 => "INVALID_STRING_LENGTH", 422 => "REFUND_AMOUNT_EXCEEDED" }.each do |status, issue|
      it "reports #{issue} without marking it as a seller refusal" do
        purchase
        result = OpenStruct.new(name: "INVALID_REQUEST", details: [OpenStruct.new(issue:)])
        allow_any_instance_of(PaypalRestApi).to receive(:refund).and_return(OpenStruct.new(status_code: status, result:))
        expect(ErrorNotifier).to receive(:notify)

        expect { described_class.new.perform(purchase.id, admin_user.id, false) }.to raise_error(/payment processor rejected/)
        expect(purchase.comments.with_type_note).to be_empty
      end
    end

    [404, 200].each do |status|
      it "notes a shared order that cannot be matched after HTTP #{status} without guessing the refund amount" do
        purchase.update!(is_part_of_combined_charge: true)
        other_capture = OpenStruct.new(id: "OTHER")
        unit = OpenStruct.new(payments: OpenStruct.new(captures: [other_capture]))
        result = status == 404 ? OpenStruct.new(name: "RESOURCE_NOT_FOUND") : OpenStruct.new(purchase_units: [unit])
        response = OpenStruct.new(status_code: status, result:)
        allow_any_instance_of(PaypalRestApi).to receive(:fetch_order).and_return(response)
        expect_any_instance_of(PaypalRestApi).not_to receive(:refund)
        expect(ErrorNotifier).not_to receive(:notify)

        worker = described_class.new
        worker.jid = SecureRandom.hex(12)
        2.times { worker.perform(purchase.id, admin_user.id, false) }

        note = purchase.comments.with_type_note.sole.content
        expect(note).to include("could not match the order", "Check PayPal for prior refunds", "Refund only the amount still due")
        expect(note).not_to include("PayPal refused")
        expect(purchase.reload.stripe_refunded?).to be(false)
      end
    end

    it "keeps the partner token when PayPal rejects the seller assertion" do
      purchase
      credentials = PaypalPartnerRestCredentials
      credentials::REDIS_KEY_STORAGE_NS.set(credentials::TOKEN_KEY, "Bearer partner")
      http = instance_double(PayPal::PayPalHttpClient)
      allow(PayPal::PayPalHttpClient).to receive(:new).and_return(http)
      result = OpenStruct.new(name: "AUTHENTICATION_FAILURE", details: [OpenStruct.new(issue: "INVALID_AUTH_ASSERTION")])
      allow(http).to receive(:execute).and_return(OpenStruct.new(status_code: 401, result:))
      allow(ErrorNotifier).to receive(:notify)

      expect { described_class.new.perform(purchase.id, admin_user.id, true) }.to raise_error(/temporary problem/)
      expect(credentials::REDIS_KEY_STORAGE_NS.get(credentials::TOKEN_KEY)).to eq("Bearer partner")
    end

    it "replaces a rejected partner token before retrying a refund" do
      purchase
      credentials = PaypalPartnerRestCredentials
      credentials::REDIS_KEY_STORAGE_NS.set(credentials::TOKEN_KEY, "Bearer expired")
      allow(credentials).to receive(:post).and_return("token_type" => "Bearer", "access_token" => "fresh", "expires_in" => 300)
      http = instance_double(PayPal::PayPalHttpClient)
      allow(PayPal::PayPalHttpClient).to receive(:new).and_return(http)
      allow(ErrorNotifier).to receive(:notify)
      headers = []
      allow(http).to receive(:execute) do |request|
        headers << request.headers.fetch("Authorization")
        OpenStruct.new(status_code: 401, result: OpenStruct.new(name: "AUTHENTICATION_FAILURE"))
      end

      worker = described_class.new
      worker.jid = SecureRandom.hex(12)
      2.times do
        expect { worker.perform(purchase.id, admin_user.id, true) }.to raise_error(/temporary problem/)
      end

      expect(headers).to eq(["Bearer expired", "Bearer fresh"])
      expect(purchase.comments.with_type_note).to be_empty
    end

    it "replays the same amount and request ID on a shared charge after a timeout" do
      paypal_account.update!(currency: "gbp")
      purchase.update!(is_part_of_combined_charge: true)
      sibling = create(:purchase, seller: user, link: create(:product, user:), charge_processor_id: purchase.charge_processor_id,
                                  merchant_account: paypal_account, stripe_transaction_id: purchase.stripe_transaction_id)
      create(:charge, seller: user, merchant_account: paypal_account, purchases: [purchase, sibling],
                      processor_transaction_id: purchase.stripe_transaction_id)
      money = OpenStruct.new(value: "10.00", currency_code: "GBP")
      total = OpenStruct.new(value: "20.00", currency_code: "GBP")
      items = [product.unique_permalink, sibling.link.unique_permalink].map { |sku| OpenStruct.new(sku:, unit_amount: money, quantity: 1) }
      capture = OpenStruct.new(id: purchase.stripe_transaction_id, amount: total)
      unit = OpenStruct.new(items:, amount: total, payments: OpenStruct.new(captures: [capture], refunds: []))
      order = OpenStruct.new(purchase_units: [unit])
      requests = []
      http = instance_double(PayPal::PayPalHttpClient)
      allow(PayPal::PayPalHttpClient).to receive(:new).and_return(http)
      allow_any_instance_of(PaypalPartnerRestCredentials).to receive(:auth_token).and_return("Bearer test-token")
      allow(ErrorNotifier).to receive(:notify)
      allow(http).to receive(:execute) do |request|
        next OpenStruct.new(status_code: 200, result: order) if request.verb == "GET"

        requests << [request.headers.fetch("PayPal-Request-Id"), request.body.fetch(:amount)]
        raise Net::ReadTimeout if requests.one?

        OpenStruct.new(status_code: 201, result: OpenStruct.new(id: "REFUND_ID", status: "COMPLETED", amount: money))
      end

      worker = described_class.new
      worker.jid = SecureRandom.hex(12)
      expect { worker.perform(purchase.id, admin_user.id, false) }.to raise_error(/temporary problem/)
      unit.payments.refunds << OpenStruct.new(id: "REFUND_ID", amount: total)
      worker.perform(purchase.id, admin_user.id, false)

      expect(requests).to eq([["fraud-#{worker.jid}", { currency_code: "GBP", value: 10.0 }]] * 2)
      expect(purchase.reload.stripe_refunded?).to be(true)
      expect(sibling.reload.stripe_refunded?).to be(false)
    end

    it "reuses the same request ID and sends no amount for a full GBP fraud refund" do
      paypal_account.update!(currency: "gbp")
      purchase
      expect(PaypalChargeProcessor).not_to receive(:get_rate)
      request_ids = []
      http = instance_double(PayPal::PayPalHttpClient)
      allow(PayPal::PayPalHttpClient).to receive(:new).and_return(http)
      allow_any_instance_of(PaypalPartnerRestCredentials).to receive(:auth_token).and_return("Bearer test-token")
      allow(http).to receive(:execute) do |request|
        request_ids << request.headers.fetch("PayPal-Request-Id")
        expect(request.body).not_to have_key(:amount)
        OpenStruct.new(status_code: 503, result: OpenStruct.new(name: "SERVICE_UNAVAILABLE"))
      end
      allow(ErrorNotifier).to receive(:notify)

      worker = described_class.new
      worker.jid = SecureRandom.hex(12)
      2.times do
        expect { worker.perform(purchase.id, admin_user.id, true) }.to raise_error(/temporary problem/)
        travel 1.minute
      end

      expect(request_ids.size).to eq(2)
      expect(request_ids.uniq).to eq(["fraud-#{worker.jid}"])
    end

    it "still retries when PayPal is unavailable" do
      purchase
      refuse_refund_with(ChargeProcessorUnavailableError.new("INTERNAL_ERROR"))
      expect(ErrorNotifier).to receive(:notify).and_call_original

      expect { described_class.new.perform(purchase.id, admin_user.id, true) }.to raise_error(/temporary problem/)
      expect(purchase.comments.with_type_note).to be_empty
      expect(purchase.reload.blocked_by_email?).to be(false)
    end

    it "still retries a Stripe refusal" do
      stripe_purchase = create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test")
      refuse_refund_with(ChargeProcessorInsufficientFundsError.new("balance_insufficient"))
      expect(ErrorNotifier).to receive(:notify).and_call_original

      expect { described_class.new.perform(stripe_purchase.id, admin_user.id, false) }.to raise_error(/Bulk fraud refund failed/)
      expect(stripe_purchase.comments.with_type_note).to be_empty
    end
  end

  describe "when the retries run out" do
    let(:purchase) { create(:purchase, seller: user, link: product, stripe_transaction_id: "ch_test", email: "ring@example.com") }

    let(:refund_job_id) { SecureRandom.hex(12) }

    def exhaust_retries(*args)
      described_class.sidekiq_retries_exhausted_block.call({ "args" => args, "jid" => refund_job_id }, RuntimeError.new("Refund refused"))
    end

    it "blocks the buyer although the refund never succeeded when block_buyers is true" do
      expect { exhaust_retries(purchase.id, admin_user.id, true) }.to change { purchase.reload.blocked_by_email? }.from(false).to(true)
      expect(BlockFraudBuyerJob).not_to have_enqueued_sidekiq_job
      expect(purchase.is_buyer_blocked_by_admin?).to be(true)
      expect(purchase.stripe_refunded?).to be_falsey
    end

    it "skips a purchase that another worker has already refunded" do
      purchase.update!(stripe_refunded: true)

      expect { exhaust_retries(purchase.id, admin_user.id, true) }.not_to change { PlatformBlock.count }
      expect(purchase.reload.is_buyer_blocked_by_admin?).to be(false)
    end

    it "reports the original failure even when the retry queue is unavailable" do
      purchase
      failure = ActiveRecord::Deadlocked.new
      allow_any_instance_of(BlockFraudBuyerJob).to receive(:perform).and_raise(failure)
      allow(BlockFraudBuyerJob).to receive(:perform_async).and_raise(Redis::CannotConnectError)
      expect(ErrorNotifier).to receive(:notify).with(failure)

      expect { exhaust_retries(purchase.id, admin_user.id, true) }.to raise_error(Redis::CannotConnectError)
    end

    it "rolls back a partial block and retries without refunding again" do
      expect(ChargeProcessor).not_to receive(:refund!)
      allow(PlatformBlock).to receive(:add!).and_call_original
      allow(PlatformBlock).to receive(:add!).with(hash_including(object_type: :email)).and_raise(ActiveRecord::Deadlocked)

      exhaust_retries(purchase.id, admin_user.id, true)
      expect(PlatformBlock.count).to eq(0)
      expect(BlockFraudBuyerJob).to have_enqueued_sidekiq_job(purchase.id, admin_user.id, refund_job_id)

      allow(PlatformBlock).to receive(:add!).with(hash_including(object_type: :email)).and_call_original
      expect { BlockFraudBuyerJob.drain }.to change { purchase.reload.blocked_by_email? }.from(false).to(true)
    end

    it "requeues an active block when the Radar enqueue fails after commit" do
      purchase
      allow(Radar::AddValueListItemJob).to receive(:perform_async).and_raise(Redis::CannotConnectError)
      exhaust_retries(purchase.id, admin_user.id, true)
      block = PlatformBlock.active.email.find_by!(object_value: purchase.email)
      purchase.reload.update!(email: "changed@example.com")

      allow(Radar::AddValueListItemJob).to receive(:perform_async).and_call_original
      expect(Radar::AddValueListItemJob).to receive(:perform_async).with(block.id).once.and_call_original
      expect { BlockFraudBuyerJob.drain }.not_to change { purchase.comments.with_type_note.count }
    end

    it "keeps the committed block for daily sync if Redis rejects both enqueues" do
      purchase
      allow(Radar::AddValueListItemJob).to receive(:perform_async).and_raise(Redis::CannotConnectError)
      allow(BlockFraudBuyerJob).to receive(:perform_async).and_raise(Redis::CannotConnectError)
      expect { exhaust_retries(purchase.id, admin_user.id, true) }.to raise_error(Redis::CannotConnectError)

      allow(Radar::ValueListSyncService).to receive(:enabled?).and_return(true)
      allow(Stripe::Radar::ValueList).to receive(:list).and_return(double(data: [double(id: "rsl_123")]))
      allow(Stripe::Radar::ValueListItem).to receive(:list).and_return(double(data: []))
      expect(Stripe::Radar::ValueListItem).to receive(:create).with(value_list: "rsl_123", value: purchase.email)

      travel 24.hours do
        Radar::ValueListSyncService.new.sync_blocked_emails
      end
    end

    it "restores a cleared block even if this purchase still has its admin flag" do
      purchase.update!(is_buyer_blocked_by_admin: true)

      expect { exhaust_retries(purchase.id, admin_user.id, true) }.to change { purchase.reload.blocked_by_email? }.from(false).to(true)
    end

    it "does not undo a support unblock if the exhausted job is delivered twice" do
      exhaust_retries(purchase.id, admin_user.id, true)
      purchase.reload.unblock_buyer!

      expect(Radar::AddValueListItemJob).not_to receive(:perform_async)
      expect { exhaust_retries(purchase.id, admin_user.id, true) }.not_to change { purchase.comments.with_type_note.count }
      expect(purchase.reload.blocked_by_email?).to be(false)
    end

    it "does not repeat the note on a duplicate delivery" do
      expect { 2.times { exhaust_retries(purchase.id, admin_user.id, true) } }.to change { purchase.comments.with_type_note.count }.by(1)
    end

    it "does not block the buyer when block_buyers is false or absent" do
      expect do
        exhaust_retries(purchase.id, admin_user.id, false)
        exhaust_retries(purchase.id, admin_user.id)
      end.not_to change { PlatformBlock.count }
      expect(BlockFraudBuyerJob).not_to have_enqueued_sidekiq_job
    end
  end
end
