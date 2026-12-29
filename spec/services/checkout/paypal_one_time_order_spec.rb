# frozen_string_literal: true

require "spec_helper"

describe Checkout::PaypalOneTimeOrder do
  let(:seller) { create(:named_seller) }
  let!(:merchant_account) { create(:merchant_account_paypal, user: seller, currency: "usd") }
  let(:product) { create(:product, user: seller, price_cents: 2500) }
  let(:buyer_location) { { country: "US", state: "CA", postal_code: "94107", ip_address: "203.0.113.1" } }
  let(:quantity) { 1 }
  let(:price_cents) { 2500 }
  let(:has_vat_id) { false }

  before do
    allow_any_instance_of(User).to receive(:native_paypal_payment_enabled?).and_return(true)
    allow(SalesTaxCalculator).to receive(:new).and_return(
      double(calculate: SalesTaxCalculation.new(price_cents: price_cents, tax_cents: 0, zip_tax_rate: nil))
    )
  end

  def create_order!
    described_class.new(
      product:,
      price_cents:,
      quantity:,
      buyer_location:,
      has_vat_id:,
    ).create!
  end

  it "creates an order charging the product's price and Gumroad's fee" do
    expect(PaypalChargeProcessor).to receive(:create_order) do |purchase_unit_info|
      expect(purchase_unit_info[:currency]).to eq("usd")
      expect(purchase_unit_info[:merchant_id]).to eq(merchant_account.charge_processor_merchant_id)
      expect(purchase_unit_info[:quantity]).to eq(1)
      expect(purchase_unit_info[:price]).to eq(25)
      expect(purchase_unit_info[:tax]).to eq(0)
      expect(purchase_unit_info[:total]).to eq(25)
      # Purchase#calculate_fees for this sale: 10% of 2500 = 250, plus the 50 fixed fee. The
      # capture path subtracts exactly that from the seller when it builds its own order.
      expect((purchase_unit_info[:fee].to_d * 100).round).to eq(300)
      "PAYPAL-ORDER-1"
    end

    result = create_order!

    expect(result.order_id).to eq("PAYPAL-ORDER-1")
    expect(result.total_cents).to eq(2500)
  end

  context "when the buyer owes sales tax" do
    before do
      allow(SalesTaxCalculator).to receive(:new).and_return(
        double(calculate: SalesTaxCalculation.new(price_cents: 2500, tax_cents: 200, zip_tax_rate: nil))
      )
    end

    it "refuses the order: the tax has to be split with Gumroad, which only the purchase knows how to do" do
      expect(PaypalChargeProcessor).not_to receive(:create_order)

      expect { create_order! }.to raise_error(described_class::NotEligible, /Sales tax/)
    end
  end

  describe "eligibility" do
    it "builds the order for the price the buyer chose when a variant moves it off the base price" do
      allow(PaypalChargeProcessor).to receive(:create_order).and_return({ "id" => "PAYPAL-ORDER-1" })

      result = described_class.new(product:, price_cents: 4_000, quantity: 1, buyer_location:).create!

      expect(result.total_cents).to eq(4_000)
      expect(PaypalChargeProcessor).to have_received(:create_order).once
    end

    it "refuses an order above the $60,000 PayPal maximum" do
      expect(PaypalChargeProcessor).not_to receive(:create_order)

      expect do
        described_class.new(product:, price_cents: 60_000_01, quantity: 1, buyer_location:).create!
      end.to raise_error(described_class::NotEligible, /PayPal maximum/)
    end

    it "accepts full payment for a product that also offers installments" do
      create(:product_installment_plan, link: product)
      allow(PaypalChargeProcessor).to receive(:create_order).and_return({ "id" => "PAYPAL-ORDER-1" })

      expect(create_order!.total_cents).to eq(2500)
    end

    it "refuses a price of zero" do
      expect(PaypalChargeProcessor).not_to receive(:create_order)

      expect { described_class.new(product:, price_cents: 0, quantity: 1, buyer_location:).create! }
        .to raise_error(described_class::NotEligible, /positive price/)
    end

    it "refuses more than one unit" do
      expect { described_class.new(product:, price_cents: 2500, quantity: 2, buyer_location:).create! }
        .to raise_error(described_class::NotEligible, /single one-time purchase/)
    end

    it "refuses a recurring product, which needs a saved agreement for the renewals" do
      recurring_product = create(:product, user: seller, price_cents: 2500, is_recurring_billing: true,
                                           subscription_duration: :monthly)

      expect { described_class.new(product: recurring_product, price_cents: 2500, quantity: 1, buyer_location:).create! }
        .to raise_error(described_class::NotEligible, /saved PayPal agreement/)
    end

    it "refuses a physical product, whose shipping address the order does not collect" do
      physical_product = create(:product, user: seller, price_cents: 2500, is_physical: true, require_shipping: true)

      expect { described_class.new(product: physical_product, price_cents: 2500, quantity: 1, buyer_location:).create! }
        .to raise_error(described_class::NotEligible, /shipping address/)
    end

    it "refuses a product not listed in USD" do
      eur_product = create(:product, user: seller, price_cents: 2500, price_currency_type: "eur")

      expect { described_class.new(product: eur_product, price_cents: 2500, quantity: 1, buyer_location:).create! }
        .to raise_error(described_class::NotEligible, /USD-only/)
    end

    it "refuses an affiliate sale, whose fee the purchase records differently" do
      expect(PaypalChargeProcessor).not_to receive(:create_order)

      expect do
        described_class.new(product:, price_cents: 2500, quantity: 1, buyer_location:, has_affiliate: true).create!
      end.to raise_error(described_class::NotEligible, /Affiliate sales/)
    end

    it "refuses a recommended sale, whose fee and tax the purchase records differently" do
      expect(PaypalChargeProcessor).not_to receive(:create_order)

      expect do
        described_class.new(product:, price_cents: 2500, quantity: 1, buyer_location:, was_recommended: true).create!
      end.to raise_error(described_class::NotEligible, /Recommended sales/)
    end

    it "refuses a buyer who entered a business VAT id" do
      expect { described_class.new(product:, price_cents: 2500, quantity: 1, buyer_location:, has_vat_id: true).create! }
        .to raise_error(described_class::NotEligible, /Business VAT ids/)
    end

    it "refuses a seller who cannot take native PayPal payments" do
      allow_any_instance_of(User).to receive(:native_paypal_payment_enabled?).and_return(false)

      expect { create_order! }.to raise_error(described_class::NotEligible, /PayPal is not available/)
    end

    context "when PayPal is hidden on adult products" do
      before { Feature.activate(:disable_nsfw_paypal_connect_sales) }

      it "refuses a product marked adult" do
        product.update!(is_adult: true)

        expect { create_order! }.to raise_error(described_class::NotEligible, /PayPal is not available/)
      end

      it "refuses a product whose seller has an adult keyword in the name" do
        seller.update!(name: "Boudoir Studio")

        expect { create_order! }.to raise_error(described_class::NotEligible, /PayPal is not available/)
      end

      it "accepts a product whose seller has an adult keyword only in the bio" do
        seller.update!(bio: "Graphic design, Lingerie Manufacturer/sales, printing")
        allow(PaypalChargeProcessor).to receive(:create_order).and_return({ "id" => "PAYPAL-ORDER-1" })

        expect(product.rated_as_adult?).to eq(true)
        expect(create_order!.total_cents).to eq(2500)
      end
    end

    it "refuses a PayPal merchant account that does not settle in USD" do
      merchant_account.update!(currency: "eur")

      expect { create_order! }.to raise_error(described_class::NotEligible, /USD merchant account/)
    end
  end
end
