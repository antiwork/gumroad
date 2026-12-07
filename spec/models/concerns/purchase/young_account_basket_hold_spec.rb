# frozen_string_literal: true

require "spec_helper"

describe Purchase::YoungAccountBasketHold do
  before do
    MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) ||
      create(:merchant_account, user: nil, charge_processor_merchant_id: "acct_#{SecureRandom.hex(8)}")
  end

  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller, price_cents: 2999) }

  def charged_back_order(email:, products:, block: true, chargeback_date: 5.days.ago, chargeback_reversed: false, charge_processor_id: nil)
    order = create(:order)
    attributes = { link: nil, seller:, email:, order:, chargeback_date:, chargeback_reversed: }
    attributes[:charge_processor_id] = charge_processor_id if charge_processor_id
    purchases = products.map do |p|
      create(:purchase, **attributes.merge(link: p)).tap do |purchase|
        order.purchases << purchase unless order.purchases.include?(purchase)
      end
    end
    BlockedCustomerObject.block_email!(email:, seller_id: seller.id) if block
    purchases
  end

  def young_purchase(products:, account_age: 2.days)
    buyer = create(:user, created_at: account_age.ago)
    order = create(:order, purchaser: buyer)
    purchases = products.map do |p|
      create(:purchase, link: p, seller:, purchaser: buyer, email: buyer.email, purchase_state: "in_progress").tap { order.purchases << _1 }
    end
    purchases.first
  end

  def mark_successful(purchase)
    purchase.update_columns(purchase_state: "in_progress")
    purchase.mark_successful!
    purchase.reload
  end

  describe "flag off" do
    it "does nothing" do
      2.times { |i| charged_back_order(email: "bad#{i}@example.com", products: [product]) }
      purchase = young_purchase(products: [product])
      mark_successful(purchase)
      expect(purchase.is_access_revoked).to eq(false)
    end
  end

  describe "flag on for the seller" do
    before { Feature.activate_user(described_class::FEATURE_FLAG, seller) }

    it "holds a young account that repeats the basket of two blocked buyers' chargebacks" do
      2.times { |i| charged_back_order(email: "bad#{i}@example.com", products: [product]) }
      purchase = young_purchase(products: [product])
      mark_successful(purchase)

      expect(purchase.is_access_revoked).to eq(true)
      expect(purchase.purchase_state).to eq("successful")
      expect(purchase.stripe_refunded).to be_falsey
      expect(purchase.comments.last.content).to start_with(described_class::NOTE_PREFIX)
    end

    it "does not hold when the account is older than the limit" do
      2.times { |i| charged_back_order(email: "bad#{i}@example.com", products: [product]) }
      purchase = young_purchase(products: [product], account_age: 30.days)
      mark_successful(purchase)
      expect(purchase.is_access_revoked).to eq(false)
    end

    it "does not hold when only one blocked buyer matches" do
      charged_back_order(email: "bad@example.com", products: [product])
      purchase = young_purchase(products: [product])
      mark_successful(purchase)
      expect(purchase.is_access_revoked).to eq(false)
    end

    it "does not count chargebacks from buyers that are not blocked" do
      2.times { |i| charged_back_order(email: "ok#{i}@example.com", products: [product], block: false) }
      purchase = young_purchase(products: [product])
      mark_successful(purchase)
      expect(purchase.is_access_revoked).to eq(false)
    end

    it "does not hold a different basket" do
      other = create(:product, user: seller, price_cents: 500)
      2.times { |i| charged_back_order(email: "bad#{i}@example.com", products: [product, other]) }
      purchase = young_purchase(products: [product])
      mark_successful(purchase)
      expect(purchase.is_access_revoked).to eq(false)
    end

    it "holds a two-product basket that matches exactly" do
      other = create(:product, user: seller, price_cents: 500)
      2.times { |i| charged_back_order(email: "bad#{i}@example.com", products: [product, other]) }
      purchase = young_purchase(products: [product, other])
      mark_successful(purchase)
      expect(purchase.is_access_revoked).to eq(true)
    end

    it "fails open when the match raises" do
      2.times { |i| charged_back_order(email: "bad#{i}@example.com", products: [product]) }
      purchase = young_purchase(products: [product])
      allow_any_instance_of(Purchase).to receive(:young_account_basket_matches).and_raise("boom")
      expect { mark_successful(purchase) }.not_to raise_error
      expect(purchase.purchase_state).to eq("successful")
      expect(purchase.is_access_revoked).to eq(false)
    end

    it "still matches when the blocked buyer's rows are older than the read cap" do
      stub_const("Purchase::YoungAccountBasketHold::SAMPLE_LIMIT", 3)
      4.times { |i| charged_back_order(email: "ok#{i}@example.com", products: [product], block: false, chargeback_date: i.hours.ago) }
      2.times { |i| charged_back_order(email: "bad#{i}@example.com", products: [product], chargeback_date: 10.days.ago - i.hours) }
      purchase = young_purchase(products: [product])
      mark_successful(purchase)

      expect(purchase.is_access_revoked).to eq(true)
    end

    it "does not count a chargeback the seller won" do
      2.times { |i| charged_back_order(email: "bad#{i}@example.com", products: [product], chargeback_reversed: true) }
      purchase = young_purchase(products: [product])
      mark_successful(purchase)

      expect(purchase.is_access_revoked).to eq(false)
    end

    it "does not count a PayPal dispute, which the seller carries" do
      2.times do |i|
        charged_back_order(email: "bad#{i}@example.com", products: [product],
                           charge_processor_id: PaypalChargeProcessor.charge_processor_id)
      end
      purchase = young_purchase(products: [product])
      mark_successful(purchase)

      expect(purchase.is_access_revoked).to eq(false)
    end

    it "matches an email written with dots and a plus tag against a normalized block" do
      charged_back_order(email: "Bad.One+promo@example.com", products: [product], block: false)
      charged_back_order(email: "Bad.Two+promo@example.com", products: [product], block: false)
      BlockedCustomerObject.block_email!(email: "badone@example.com", seller_id: seller.id)
      BlockedCustomerObject.block_email!(email: "badtwo@example.com", seller_id: seller.id)
      purchase = young_purchase(products: [product])
      mark_successful(purchase)

      expect(purchase.is_access_revoked).to eq(true)
    end
  end
end
