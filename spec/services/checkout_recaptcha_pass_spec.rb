# frozen_string_literal: true

require "spec_helper"

describe CheckoutRecaptchaPass do
  let(:pass) { described_class.issue(browser_guid: "browser", purpose: "checkout") }

  def find(token = pass.token, browser_guid: "browser", purpose: "checkout")
    described_class.find(token, browser_guid:, purpose:)
  end

  it "is found only by the browser and purpose it was issued for" do
    expect(find).to be_present
    expect(find(browser_guid: "other")).to be_nil
    expect(find(purpose: "subscription")).to be_nil
    expect(find("unknown")).to be_nil
    expect(find({ "a" => "b" })).to be_nil
  end

  it "is not issued without a browser guid" do
    expect(described_class.issue(browser_guid: nil, purpose: "checkout")).to be_nil
  end

  it "allows three card attempts" do
    expect(Array.new(4) { |i| pass.spend_card_attempt("pm_#{i}") }).to eq([true, true, true, false])
    expect(pass.card_attempts_left).to eq(0)
    expect(pass.redeem_for_order("pm_3")).to be false
  end

  it "covers one order, and only with a card set up under it" do
    pass.spend_card_attempt("pm_1")

    expect(pass.redeem_for_order("pm_2")).to be false
    expect(pass.redeem_for_order(nil)).to be false
    expect(pass.redeem_for_order("pm_1")).to be true
    expect(pass.redeem_for_order("pm_1")).to be false
    expect(find).to be_nil
  end

  it "survives orders that only record a failed card, up to the attempt limit" do
    expect(Array.new(4) { pass.redeem_for_failed_card(delivers_free_products: false) }).to eq([true, true, true, false])
    expect(find).to be_present
  end

  it "is spent by a failed-card order that still delivers free products" do
    expect(Array.new(2) { pass.redeem_for_failed_card(delivers_free_products: true) }).to eq([true, false])
    expect(find).to be_nil
  end

  it "keeps the expiry it was issued with, however often it is used or refused" do
    key = RedisKey.checkout_recaptcha_pass(pass.token)
    expect($redis.ttl(key)).to be_between(1, described_class::TTL.to_i)
    $redis.expire(key, 60)

    4.times { |i| pass.spend_card_attempt("pm_#{i}") }
    4.times { pass.redeem_for_failed_card(delivers_free_products: false) }
    pass.allow_card("pm_stored")

    expect($redis.ttl(key)).to be_between(1, 60)
  end

  it "cannot be revived by a request that found it before it was spent or expired" do
    found_earlier = find
    $redis.del(RedisKey.checkout_recaptcha_pass(pass.token))

    expect(found_earlier.spend_card_attempt("pm_1")).to be false
    expect(found_earlier.allow_card("pm_1")).to be false
    expect(found_earlier.redeem_for_failed_card(delivers_free_products: false)).to be false
    expect($redis.exists?(RedisKey.checkout_recaptcha_pass(pass.token))).to be false
  end

  it "asks for a new CAPTCHA instead of failing checkout when Redis is down" do
    allow($redis).to receive(:multi).and_raise(RedisClient::ReadTimeoutError)

    expect(pass).to be_nil
  end

  it "is not enforced while pages do not run the CAPTCHA early" do
    user = create(:user)
    Feature.activate_user(described_class::ENFORCE_FEATURE, user)

    expect(described_class.enforced?(user)).to be false
  ensure
    Feature.deactivate_user(described_class::ENFORCE_FEATURE, user)
  end
end
