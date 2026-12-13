# frozen_string_literal: true

require "spec_helper"

# A PayPal order refund is drawn from the merchant account that received the capture. When the
# seller has since disconnected that account (for example to connect a different PayPal login),
# the insufficient-funds message must name that account instead of "your PayPal account".
describe Purchase::Refundable, "PayPal insufficient-funds message" do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }
  let(:purchase) do
    create(:purchase, link: product, seller:, charge_processor_id: PaypalChargeProcessor.charge_processor_id,
                      merchant_account:, paypal_order_id: "36842509RK4544740", stripe_transaction_id: "8LE286804S000725B")
  end

  before do
    allow(ChargeProcessor).to receive(:refund!)
      .and_raise(ChargeProcessorInsufficientFundsError, "Failed refund capture id - 8LE286804S000725B REFUND_FAILED_INSUFFICIENT_FUNDS")
  end

  def refund_error
    expect(purchase.refund_and_save!(seller.id)).to be(false)
    expect(purchase.reload.refunds).to be_empty
    purchase.errors[:base]
  end

  context "when the account that received the payment is still connected" do
    let(:merchant_account) { create(:merchant_account_paypal, user: seller, charge_processor_merchant_id: "OLDMERCHANT01") }

    it "tells the seller their PayPal account is short" do
      expect(refund_error).to eq([Purchase::Refundable::INSUFFICIENT_FUNDS_PAYPAL_BALANCE_ERROR_MESSAGE])
    end
  end

  context "when the account that received the payment was disconnected and another one connected" do
    let(:merchant_account) { create(:merchant_account_paypal, user: seller, charge_processor_merchant_id: "OLDMERCHANT01") }

    before do
      purchase
      merchant_account.delete_charge_processor_account!
      create(:merchant_account_paypal, user: seller, charge_processor_merchant_id: "NEWMERCHANT02")
    end

    it "names the disconnected account that the refund is drawn from" do
      message = refund_error.sole
      expect(message).to include("no longer connected")
      expect(message).to include("OLDMERCHANT01")
      expect(message).not_to include("NEWMERCHANT02")
      expect(message).to include("Connecting a different PayPal account does not change this.")
    end
  end
end
