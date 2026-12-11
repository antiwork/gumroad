# frozen_string_literal: true

require "spec_helper"

# A PayPal capture in a seller's non-USD PayPal account currency: the receipt and the invoice
# state what PayPal charged, in that currency, rather than USD.
describe "Receipt and invoice for a PayPal charge in the seller's PayPal currency" do
  include ActionView::Helpers::UrlHelper

  let(:seller) { create(:named_seller) }
  let(:merchant_account) { create(:merchant_account_paypal, user: seller, currency: "eur") }
  let(:product) { create(:product, user: seller, name: "Digital product", price_cents: 56_31) }
  let(:purchase) do
    create(:purchase, link: product, seller:, price_cents: 56_31, merchant_account:,
                      charge_processor_id: PaypalChargeProcessor.charge_processor_id,
                      created_at: DateTime.parse("January 1, 2023"))
  end
  let(:purchase_unit) do
    {
      "amount" => {
        "currency_code" => "EUR",
        "value" => "52.00",
        "breakdown" => {
          "item_total" => { "currency_code" => "EUR", "value" => "52.00" },
          "shipping" => { "currency_code" => "EUR", "value" => "0.00" },
          "tax_total" => { "currency_code" => "EUR", "value" => "0.00" },
        },
      },
      "items" => [{ "sku" => product.unique_permalink, "quantity" => "1", "unit_amount" => { "currency_code" => "EUR", "value" => "52.00" } }],
      "payments" => { "captures" => [{ "id" => "CAPTURE" }] },
    }
  end
  let(:invoice_url) do
    Rails.application.routes.url_helpers.new_purchase_invoice_url(purchase.external_id, email: purchase.email, host: UrlService.domain_with_protocol)
  end
  let(:usd_note) { "All charges are processed in United States Dollars. Your bank or financial institution may apply their own fees for currency conversion." }
  let(:fallback_note) { "This payment was charged in Euro (EUR); the amounts above are shown in United States Dollars. Your bank or financial institution may apply their own fees for currency conversion." }

  def record_snapshot
    processor_charge = PaypalCharge.allocate
    processor_charge.instance_variable_set(:@purchase_unit, purchase_unit)
    purchase.record_paypal_charge_currency_amounts(processor_charge)
    purchase.save!
    purchase.reload
  end

  def invoice
    InvoicePresenter::OrderInfo.new(purchase, address_fields: {}, additional_notes: nil, business_vat_id: nil)
  end

  context "with the charge-currency snapshot" do
    before { record_snapshot }

    it "keeps the snapshot on the purchase and writes no buyer-currency presentment row" do
      expect(purchase.paypal_charge_currency_amounts).to include("currency" => "eur", "total_cents" => 52_00)
      expect(purchase.buyer_presentment?).to be(false)
      expect(PurchasePresentment.where(purchase:)).to be_empty
    end

    it "states the payment in EUR without the USD note" do
      payment_info = ReceiptPresenter::PaymentInfo.new(purchase)

      expect(payment_info.today_payment_attributes).to eq(
        [
          { label: "Digital product", value: "€52" },
          { label: nil, value: link_to("Generate invoice", invoice_url) },
        ]
      )
      expect(payment_info.notes).not_to include(usd_note)
      expect(payment_info.notes).not_to include(fallback_note)
    end

    it "states the product price in EUR" do
      props = ReceiptPresenter::ItemInfo.new(purchase).props

      expect(props[:general_attributes]).to include({ label: "Product price", value: "€52" })
    end

    it "states the total in EUR" do
      expect(ReceiptPresenter::ChargeInfo.new(purchase, for_email: true).formatted_total_transaction_amount).to eq("€52")
    end

    it "states the invoice payment total in EUR" do
      expect(invoice.pdf_attributes).to include({ label: "Payment Total", value: "€52" })
    end

    context "when the purchase was partly refunded through Gumroad" do
      let(:paypal_refund_response) do
        Struct.new(:id, :status, :amount).new("REFUND", "COMPLETED", Struct.new(:value, :currency_code).new("26.00", "EUR"))
      end

      before do
        purchase.update!(paypal_order_id: "ORDER", stripe_transaction_id: "CAPTURE")
        allow(ChargeProcessor).to receive(:refund!).and_return(PaypalOrderRefund.new(paypal_refund_response, "CAPTURE"))
        expect(purchase.refund_and_save!(seller.id, amount_cents: 28_15)).to be(true)
        purchase.reload
      end

      it "records what PayPal refunded, in EUR, on the refund" do
        refund = purchase.refunds.last

        expect(refund.amount_cents).to eq(28_15)
        expect(refund.presentment_currency).to eq("eur")
        expect(refund.presentment_amount_cents).to eq(26_00)
        expect(refund.presentment_price_cents).to eq(26_00)
        expect(refund.presentment_settled_amount_cents).to be_nil
        expect(purchase.buyer_presentment?).to be(false)
      end

      it "keeps the documents in EUR, net of the refund" do
        payment_info = ReceiptPresenter::PaymentInfo.new(purchase)

        expect(payment_info.today_payment_attributes).to include({ label: "Digital product", value: "€52" })
        expect(payment_info.notes).not_to include(fallback_note)
        expect(invoice.pdf_attributes).to include({ label: "Payment Total", value: "€26" })
      end

      it "states a second refund against what is left in EUR, and refuses more than that" do
        second = Struct.new(:id, :status, :amount).new("REFUND2", "COMPLETED", Struct.new(:value, :currency_code).new("27.00", "EUR"))
        allow(ChargeProcessor).to receive(:refund!).and_return(PaypalOrderRefund.new(second, "CAPTURE"))
        expect(purchase.refund_and_save!(seller.id, amount_cents: 28_16)).to be(true)

        # PayPal reported more EUR than the capture had left: no snapshot, documents fall back to USD.
        expect(purchase.reload.refunds.order(:id).last.presentment_amount_cents).to be_nil
        expect(ReceiptPresenter::PaymentInfo.new(purchase).notes).to include(fallback_note)
      end
    end

    context "when the purchase was refunded at PayPal (no EUR amount on the refund)" do
      before do
        create(:refund, purchase:, amount_cents: 10_00, total_transaction_cents: 10_00)
        purchase.reload
      end

      # The remaining EUR is unknown: fall back to USD, and say which currency the charge
      # was in.
      it "falls back to USD and names the charge currency" do
        payment_info = ReceiptPresenter::PaymentInfo.new(purchase)

        expect(payment_info.today_payment_attributes).to include({ label: "Digital product", value: "$56.31" })
        expect(payment_info.notes).to include(fallback_note)
      end
    end
  end

  context "without the snapshot (a purchase made before it existed)" do
    it "keeps USD amounts and names the charge currency instead of claiming USD" do
      payment_info = ReceiptPresenter::PaymentInfo.new(purchase)

      expect(payment_info.today_payment_attributes).to include({ label: "Digital product", value: "$56.31" })
      expect(payment_info.notes).to include(fallback_note)
      expect(payment_info.notes).not_to include(usd_note)
    end
  end

  context "when the seller's PayPal account is in USD" do
    let(:merchant_account) { create(:merchant_account_paypal, user: seller, currency: "usd") }

    it "keeps the USD note" do
      expect(ReceiptPresenter::PaymentInfo.new(purchase).notes).to include(usd_note)
    end
  end
end
