# frozen_string_literal: true

require "spec_helper"

MB_WAY_PRICE_CENTS = 10_00
MB_WAY_SETTLE_WAIT_SECONDS = 12
MB_WAY_MAX_POLLS = 10
MB_WAY_POLL_INTERVAL_SECONDS = 2

describe "MB WAY checkout in Stripe test mode", :vcr, type: :request do
  let(:seller) { create(:user, disable_buyer_local_currency: false) }
  let!(:product) { create(:product, user: seller, price_currency_type: Currency::EUR, price_cents: MB_WAY_PRICE_CENTS) }
  let(:buyer_ip) { "185.162.65.1" }
  let(:currency_rates) { Redis::Namespace.new(:currencies, redis: $redis) }
  let(:seller_features) do
    [
      Checkout::StripePaymentPresenter::STRIPE_PAYMENT_ELEMENT_CHECKOUT_FEATURE_NAME,
      Checkout::StripePaymentPresenter::STRIPE_PAYMENT_ELEMENT_CLIENT_CONFIRM_FEATURE_NAME,
      :buyer_local_currency,
      Checkout::BuyerCurrencyEligibility::FEATURE_NAME,
      :checkout_local_method_mb_way,
    ]
  end

  before do
    host! DOMAIN
    Rack::Attack.enabled = false
    MerchantAccount.find_or_create_by!(user_id: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id) do |account|
      account.charge_processor_alive_at = Time.current
    end
    currency_rates.set("EUR", "0.8")
    allow(GeoIp).to receive(:lookup).and_call_original
    allow(GeoIp).to receive(:lookup).with(buyer_ip).and_return(
      GeoIp::Result.new(country_name: "Portugal", country_code: "PT", region_name: nil, city_name: nil,
                        postal_code: nil, latitude: nil, longitude: nil)
    )
    seller_features.each { Feature.activate_user(_1, seller) }
  end

  after do
    seller_features.each { Feature.deactivate_user(_1, seller) }
    currency_rates.del("EUR")
    Rack::Attack.enabled = true
  end

  def mounted_elements_options
    get "/checkout", params: { product: product.unique_permalink }, headers: { "X-Inertia" => "true", "REMOTE_ADDR" => buyer_ip }
    expect(response).to be_successful
    response.parsed_body.dig("props", "checkout_payment", "elements_options")
  end

  def direct_listed_amount_token(elements_options)
    post "/customer_surcharge/", params: {
      products: [{ permalink: product.unique_permalink, uid: "unique-id-0", quantity: 1,
                   price: product.price_cents, tip_cents: 0, listed_price_cents: product.price_cents,
                   listed_tip_cents: 0 }],
      country: "PT",
      payment_details_source: PurchasePaymentFlow::PAYMENT_ELEMENT,
      payment_element_mount_currency: Currency::EUR,
      payment_element_direct_listed_currency: Currency::EUR,
      payment_method_list_token: elements_options.fetch("payment_method_list_token"),
    }, headers: { "REMOTE_ADDR" => buyer_ip }, as: :json
    expect(response).to be_successful
    response.parsed_body.fetch("direct_listed_amount_token")
  end

  def confirmation_token_id(phone:)
    stripe_response = Stripe.raw_request(:post, "/v1/test_helpers/confirmation_tokens", {
                                           payment_method_data: { type: "mb_way", billing_details: { phone: phone }, mb_way: {} },
                                         })
    Stripe.deserialize(stripe_response.http_body).id
  end

  def prepare_order(phone:)
    elements_options = mounted_elements_options
    expect(elements_options).to include("currency" => Currency::EUR)
    expect(elements_options.fetch("payment_method_types")).to include("mb_way")

    post "/orders/prepare", params: {
      line_items: [{ uid: "unique-id-0", permalink: product.unique_permalink,
                     perceived_price_cents: product.price_cents, quantity: 1 }],
      email: "buyer@example.com",
      cc_zipcode: "1000-001",
      purchase: { full_name: "Buyer", country: "PT", zip_code: "1000-001" },
      browser_guid: SecureRandom.uuid,
      session_id: SecureRandom.hex,
      is_mobile: false,
      payment_element_mount_currency: Currency::EUR,
      payment_method_list_token: elements_options.fetch("payment_method_list_token"),
      direct_listed_amount_token: direct_listed_amount_token(elements_options),
      confirmation_token: confirmation_token_id(phone: phone),
    }, headers: { "REMOTE_ADDR" => buyer_ip }, as: :json

    expect(response).to be_successful
    result = response.parsed_body.dig("line_items", "unique-id-0")
    expect(result.fetch("success")).to eq(true), result.slice("success", "error_message").inspect
    intent = Stripe::PaymentIntent.retrieve(Charge.last.stripe_payment_intent_id)
    expect([intent.currency, intent.amount, intent.status]).to eq([Currency::EUR, MB_WAY_PRICE_CENTS, "requires_payment_method"])
    expect(intent.payment_method_types).to include("mb_way")
    expect(Purchase.last).to be_in_progress
    [Order.last, intent]
  end

  def confirm_mb_way(intent, phone:)
    confirmed = Stripe::PaymentIntent.confirm(intent.id, {
                                                payment_method_data: { type: "mb_way", billing_details: { phone: phone } },
                                                return_url: "https://example.com/checkout",
                                              })
    sleep MB_WAY_SETTLE_WAIT_SECONDS if VCR.current_cassette.recording?
    settled = nil
    MB_WAY_MAX_POLLS.times do
      settled = Stripe::PaymentIntent.retrieve(intent.id)
      break unless settled.status == "requires_action"
      sleep MB_WAY_POLL_INTERVAL_SECONDS if VCR.current_cassette.recording?
    end
    [confirmed.status, settled.status, settled.last_payment_error&.code]
  end

  it "prepares, finalizes, exports and refunds a EUR MB WAY payment" do
    order, intent = prepare_order(phone: "+351911111117")
    expect(confirm_mb_way(intent, phone: "+351911111117")).to eq(["requires_action", "succeeded", nil])

    post "/orders/#{order.secure_external_id(scope: "confirm")}/finalize"
    expect(response).to be_successful
    purchase = Purchase.last.reload
    expect(purchase).to be_successful
    expect(purchase.card_type).to eq(CardType::MB_WAY)
    expect(ReceiptPresenter::PaymentInfo.new(purchase).payment_method_attribute).to include(value: "MB WAY")
    exported = Exports::PurchaseExportService.new(Purchase.where(id: purchase.id)).purchases_data.sole.first
    expect(exported.fetch("Payment Type")).to eq("MB WAY")

    refund_succeeded = purchase.refund_and_save!(create(:admin_user).id, reason: "Test checkout refund")
    expect(refund_succeeded).to eq(true), { errors: purchase.errors.full_messages, charge: purchase.charge&.attributes&.slice("processor_transaction_id", "stripe_payment_intent_id") }.inspect
    expect(purchase.reload).to be_stripe_refunded
    stripe_refund = Stripe::Refund.retrieve(purchase.refunds.last.processor_refund_id)
    expect([stripe_refund.amount, stripe_refund.currency]).to eq([MB_WAY_PRICE_CENTS, Currency::EUR])
    expect(%w[pending succeeded]).to include(stripe_refund.status)
    expect(purchase.buyer_presentment_refunded_cents).to eq(MB_WAY_PRICE_CENTS)
  end

  {
    "decline" => ["+351911111116", "payment_method_customer_decline"],
    "expiry" => ["+351911111115", "payment_intent_payment_attempt_expired"],
  }.each do |scenario, (phone, error_code)|
    it "keeps the purchase unfulfilled when MB WAY test mode reports #{scenario}" do
      order, intent = prepare_order(phone: phone)
      expect(confirm_mb_way(intent, phone: phone)).to eq(["requires_action", "requires_payment_method", error_code])

      post "/orders/#{order.secure_external_id(scope: "confirm")}/finalize"
      expect(response).to be_successful
      expect(response.parsed_body.fetch("line_items").values.sole.fetch("success")).to eq(false)
      expect(Purchase.last.reload).to be_failed
      expect(SendChargeReceiptJob.jobs.size).to eq(0)
      expect(Refund.count).to eq(0)
    end
  end
end
