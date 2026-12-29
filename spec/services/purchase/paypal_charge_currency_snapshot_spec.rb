# frozen_string_literal: true

require "spec_helper"

describe Purchase::PaypalChargeCurrencySnapshot do
  let(:seller) { create(:user) }
  let(:merchant_account) { create(:merchant_account_paypal, user: seller, currency: "eur") }
  let(:product) { create(:product, user: seller, price_cents: 56_31) }
  let(:purchase) do
    create(:purchase, link: product, seller:, price_cents: 56_31,
                      charge_processor_id: PaypalChargeProcessor.charge_processor_id, merchant_account:)
  end

  def money(value, currency = "EUR")
    { "currency_code" => currency, "value" => value }
  end

  def purchase_unit(total:, item_total:, items:, shipping: "0.00", tax: "0.00", currency: "EUR")
    {
      "amount" => money(total, currency).merge(
        "breakdown" => {
          "item_total" => money(item_total, currency),
          "shipping" => money(shipping, currency),
          "tax_total" => money(tax, currency),
        }
      ),
      "items" => items.map do |sku, quantity, unit|
        { "sku" => sku, "quantity" => quantity.to_s, "unit_amount" => money(unit, currency) }
      end,
    }
  end

  subject(:amounts) { described_class.amounts_for(purchase:, purchase_unit: unit) }

  context "with one purchase charged in EUR" do
    let(:unit) { purchase_unit(total: "52.00", item_total: "52.00", items: [[product.unique_permalink, 1, "52.00"]]) }

    it "returns what PayPal charged, in EUR charge units" do
      expect(amounts).to eq(
        "currency" => "eur",
        "price_cents" => 52_00,
        "tip_cents" => 0,
        "seller_tax_cents" => 0,
        "gumroad_tax_cents" => 0,
        "shipping_cents" => 0,
        "total_cents" => 52_00
      )
    end
  end

  context "with a quantity above one, shipping and tax added on top" do
    let(:purchase) do
      create(:purchase, link: product, seller:, quantity: 2, price_cents: 120_00, shipping_cents: 5_00,
                        tax_cents: 10_00, was_tax_excluded_from_price: true, was_purchase_taxable: true,
                        charge_processor_id: PaypalChargeProcessor.charge_processor_id, merchant_account:)
    end
    let(:unit) do
      purchase_unit(total: "110.00", item_total: "96.00", shipping: "4.75", tax: "9.25",
                    items: [[product.unique_permalink, 2, "48.00"]])
    end

    it "keeps shipping and the seller's tax apart from the price" do
      expect(amounts).to include(
        "price_cents" => 96_00,
        "seller_tax_cents" => 9_25,
        "gumroad_tax_cents" => 0,
        "shipping_cents" => 4_75,
        "total_cents" => 110_00
      )
    end
  end

  context "when Gumroad collects the tax" do
    let(:purchase) do
      create(:purchase, link: product, seller:, price_cents: 56_31, gumroad_tax_cents: 11_26,
                        total_transaction_cents: 67_57, was_purchase_taxable: true,
                        charge_processor_id: PaypalChargeProcessor.charge_processor_id, merchant_account:)
    end
    let(:unit) { purchase_unit(total: "62.40", item_total: "52.00", tax: "10.40", items: [[product.unique_permalink, 1, "52.00"]]) }

    it "states the tax as Gumroad's" do
      expect(amounts).to include("price_cents" => 52_00, "seller_tax_cents" => 0, "gumroad_tax_cents" => 10_40, "total_cents" => 62_40)
    end
  end

  context "with several copies of a product whose listed price includes the tax that Gumroad collects" do
    let(:purchase) do
      create(:purchase, link: product, seller:, quantity: 3, price_cents: 25_00, gumroad_tax_cents: 5_00,
                        total_transaction_cents: 30_00, was_purchase_taxable: true, was_priced_tax_inclusive: true,
                        charge_processor_id: PaypalChargeProcessor.charge_processor_id, merchant_account:)
    end
    let(:unit) { purchase_unit(total: "27.00", item_total: "22.50", tax: "4.50", items: [[product.unique_permalink, 1, "22.50"]]) }

    it "reads the one item that stands for all copies" do
      expect(amounts).to include("price_cents" => 22_50, "gumroad_tax_cents" => 4_50, "total_cents" => 27_00)
    end
  end

  context "when the price includes the seller's tax" do
    let(:purchase) do
      create(:purchase, link: product, seller:, price_cents: 60_00, tax_cents: 10_00, was_purchase_taxable: true,
                        was_tax_excluded_from_price: false,
                        charge_processor_id: PaypalChargeProcessor.charge_processor_id, merchant_account:)
    end
    let(:unit) { purchase_unit(total: "54.00", item_total: "54.00", items: [[product.unique_permalink, 1, "54.00"]]) }

    it "carves the included tax out of the line at the USD ratio" do
      expect(amounts).to include("price_cents" => 45_00, "seller_tax_cents" => 9_00, "total_cents" => 54_00)
    end
  end

  context "with a tip" do
    let(:unit) { purchase_unit(total: "52.00", item_total: "52.00", items: [[product.unique_permalink, 1, "52.00"]]) }

    before { create(:tip, purchase:, value_cents: 5_63) }

    it "carves the tip out of the line at the USD ratio" do
      expect(amounts).to include("price_cents" => 46_80, "tip_cents" => 5_20, "total_cents" => 52_00)
    end
  end

  context "with a tip that has part of the included tax inside it" do
    let(:purchase) do
      create(:purchase, link: product, seller:, price_cents: 12_50, displayed_price_cents: 15_00, gumroad_tax_cents: 2_50,
                        total_transaction_cents: 15_00, was_purchase_taxable: true, was_priced_tax_inclusive: true,
                        charge_processor_id: PaypalChargeProcessor.charge_processor_id, merchant_account:)
    end
    let(:unit) { purchase_unit(total: "13.50", item_total: "11.25", tax: "2.25", items: [[product.unique_permalink, 1, "11.25"]]) }

    before { create(:tip, purchase:, value_cents: 14_00, value_usd_cents: 12_50) }

    it "gives the whole line to the tip" do
      expect(amounts).to include("price_cents" => 0, "tip_cents" => 11_25, "gumroad_tax_cents" => 2_25, "total_cents" => 13_50)
    end
  end

  context "with a cart charged as one PayPal order" do
    let(:other_product) { create(:product, user: seller, price_cents: 20_00) }
    let(:other_purchase) do
      create(:purchase, link: other_product, seller:, price_cents: 23_00, shipping_cents: 3_00,
                        charge_processor_id: PaypalChargeProcessor.charge_processor_id, merchant_account:)
    end
    let(:unit) do
      purchase_unit(total: "73.03", item_total: "70.27", shipping: "2.76",
                    items: [[product.unique_permalink, 1, "51.87"], [other_product.unique_permalink, 1, "18.40"]])
    end

    before do
      purchase.update!(shipping_cents: 0)
      create(:charge, seller:, merchant_account:, purchases: [purchase, other_purchase])
    end

    it "gives each purchase its own line and its share of the order shipping" do
      first = described_class.amounts_for(purchase: purchase.reload, purchase_unit: unit)
      second = described_class.amounts_for(purchase: other_purchase.reload, purchase_unit: unit)

      expect(first).to include("price_cents" => 51_87, "shipping_cents" => 0, "total_cents" => 51_87)
      expect(second).to include("price_cents" => 18_40, "shipping_cents" => 2_76, "total_cents" => 21_16)
      expect(first["total_cents"] + second["total_cents"]).to eq(73_03)
    end
  end

  context "when the items do not match the purchase" do
    let(:unit) { purchase_unit(total: "52.00", item_total: "52.00", items: [["another-product", 1, "52.00"]]) }

    it { is_expected.to be_nil }
  end

  context "when the breakdown does not add up to the total" do
    let(:unit) { purchase_unit(total: "53.00", item_total: "52.00", items: [[product.unique_permalink, 1, "52.00"]]) }

    it { is_expected.to be_nil }
  end

  context "when the capture is in USD" do
    let(:unit) { purchase_unit(total: "56.31", item_total: "56.31", items: [[product.unique_permalink, 1, "56.31"]], currency: "USD") }

    it { is_expected.to be_nil }
  end

  context "when the purchase unit is malformed" do
    let(:unit) { { "amount" => "52.00" } }

    it "reports the error and returns nil without raising" do
      expect(ErrorNotifier).to receive(:notify).with("PayPal charge currency snapshot failed", anything)

      expect(amounts).to be_nil
    end
  end
end
