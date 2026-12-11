# frozen_string_literal: true

require "spec_helper"

# A membership receipt states today's payment in the currency it was charged in and the
# upcoming payment in the product's currency. When those differ, one line under the upcoming
# payment says why.
describe "Receipt for a membership whose upcoming payment is in another currency than today's" do
  let(:product) { create(:membership_product, name: "Membership product") }
  let(:purchase) do
    create(:membership_purchase, link: product, price_cents: 19_98, created_at: DateTime.parse("January 1, 2023"), **purchase_attributes)
  end
  let(:purchase_attributes) do
    stripe = StripeChargeProcessor.charge_processor_id
    { merchant_account: MerchantAccount.gumroad(stripe) || create(:merchant_account, user: nil, charge_processor_id: stripe) }
  end
  let(:payment_info) { ReceiptPresenter::PaymentInfo.new(purchase) }
  let(:upcoming_price) { { label: "Membership product", value: "$19.98 on Feb 1, 2023" } }

  context "when PayPal charged the seller's PayPal currency" do
    let(:purchase_attributes) do
      {
        merchant_account: create(:merchant_account_paypal, user: product.user, currency: "eur"),
        charge_processor_id: PaypalChargeProcessor.charge_processor_id,
      }
    end

    before do
      purchase.update!(
        paypal_charge_currency_amounts: {
          "currency" => "eur", "price_cents" => 18_40, "tip_cents" => 0, "seller_tax_cents" => 0,
          "gumroad_tax_cents" => 0, "shipping_cents" => 0, "total_cents" => 18_40,
        }
      )
    end

    it "explains the two currencies under the upcoming payment and changes no amount" do
      expect(payment_info.today_payment_attributes).to include({ label: "Membership product", value: "€18.40" })
      expect(payment_info.upcoming_payment_attributes).to eq(
        [
          { label: "Upcoming payment", value: nil },
          upcoming_price,
          { label: nil, value: "The upcoming payment is shown in the product's currency, United States Dollar (USD). It will be charged in Euro (EUR) at the exchange rate on the day." },
        ]
      )
    end

    it "builds the charge-currency amounts once per snapshot" do
      expect(purchase.document_presentment).to equal(purchase.document_presentment)

      purchase.paypal_charge_currency_amounts = purchase.paypal_charge_currency_amounts.merge("total_cents" => 20_00)
      expect(purchase.document_presentment.presentment_total_cents).to eq(20_00)
    end

    context "when the product is priced in the currency PayPal charged" do
      before { purchase.update!(displayed_price_currency_type: "eur") }

      it "adds no explanation" do
        expect(payment_info.upcoming_payment_attributes.size).to eq(2)
        expect(payment_info.upcoming_payment_attributes.pluck(:label)).to eq(["Upcoming payment", "Membership product"])
      end
    end
  end

  context "when Stripe charged the buyer's currency" do
    before do
      charge = create(:charge, seller: purchase.seller, purchases: [purchase])
      charge_presentment = create(:charge_presentment, charge:, presentment_total_cents: 27_20)
      create(:purchase_presentment,
             purchase:,
             charge_presentment:,
             presentment_price_cents: 27_20,
             presentment_tip_cents: 0,
             presentment_seller_tax_cents: 0,
             presentment_gumroad_tax_cents: 0,
             presentment_shipping_cents: 0,
             presentment_total_cents: 27_20)
    end

    it "explains the two currencies under the upcoming payment and changes no amount" do
      expect(payment_info.today_payment_attributes).to include({ label: "Membership product", value: "CAD$27.20" })
      expect(payment_info.upcoming_payment_attributes).to eq(
        [
          { label: "Upcoming payment", value: nil },
          upcoming_price,
          { label: nil, value: "The upcoming payment is shown in the product's currency, United States Dollar (USD). Today's payment is shown in Canadian Dollar (CAD), the currency you were charged in." },
        ]
      )
    end
  end

  context "when the purchase was charged in USD" do
    it "renders the upcoming payment exactly as before" do
      expect(payment_info.today_payment_attributes).to include({ label: "Membership product", value: "$19.98" })
      expect(payment_info.upcoming_payment_attributes).to eq([{ label: "Upcoming payment", value: nil }, upcoming_price])
      expect(payment_info.notes).to include("All charges are processed in United States Dollars. Your bank or financial institution may apply their own fees for currency conversion.")
    end
  end
end
