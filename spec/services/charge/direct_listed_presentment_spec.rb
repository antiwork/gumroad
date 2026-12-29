# frozen_string_literal: true

require "spec_helper"

describe Charge::DirectListedPresentment do
  let(:seller) { create(:user) }
  let(:merchant_account) { create(:merchant_account_stripe_connect, user: seller) }
  let(:order) { create(:order) }
  let(:charge) { create(:charge, order:, seller:, merchant_account:, amount_cents: 22_25, gumroad_amount_cents: 3_00) }
  let(:product) { create(:product, user: seller, price_currency_type: Currency::CAD, price_cents: 15_00) }
  let(:purchase) do
    create(:purchase,
           link: product,
           seller:,
           merchant_account:,
           displayed_price_cents: 15_00,
           displayed_price_currency_type: Currency::CAD,
           rate_converted_to_usd: "0.8",
           price_cents: 18_75,
           tax_cents: 1_00,
           was_tax_excluded_from_price: true,
           gumroad_tax_cents: 50,
           shipping_cents: 2_00,
           total_transaction_cents: 22_25)
  end

  subject(:result) do
    described_class.new(charge:,
                        purchases: [purchase],
                        gumroad_amount_cents: 3_00,
                        currency: Currency::CAD).perform
  end

  it "persists the listed price untouched and converts USD-stored components with the purchase's stored rate" do
    allow_any_instance_of(described_class).to receive(:get_rate).and_raise("live rate used")

    expect(result).to have_attributes(presentment_total_cents: 17_80,
                                      presentment_currency: Currency::CAD,
                                      presentment_gumroad_amount_cents: 2_40,
                                      stripe_fx_quote_id: nil)

    charge_presentment = charge.reload.charge_presentment
    expect(charge_presentment).to have_attributes(presentment_currency: Currency::CAD,
                                                  presentment_total_cents: 17_80,
                                                  presentment_gumroad_amount_cents: 2_40,
                                                  stripe_fx_quote_id: nil,
                                                  fx_rate: nil)

    expect(purchase.reload.purchase_presentment).to have_attributes(charge_presentment:,
                                                                    presentment_currency: Currency::CAD,
                                                                    presentment_price_cents: 15_00,
                                                                    presentment_seller_tax_cents: 80,
                                                                    presentment_gumroad_tax_cents: 40,
                                                                    presentment_shipping_cents: 1_60,
                                                                    presentment_total_cents: 17_80)
  end

  context "when the listed price includes tax" do
    let(:vat_rate) { create(:zip_tax_rate, combined_rate: 0.2, country: "DE", state: nil, zip_code: nil, is_seller_responsible: false) }

    # CA$15 listed is $18.75 at the stored rate: $15.63 and $3.12 tax (20%).
    before do
      purchase.update!(was_priced_tax_inclusive: true,
                       zip_tax_rate: vat_rate,
                       was_tax_excluded_from_price: false,
                       price_cents: 15_63,
                       tax_cents: 0,
                       gumroad_tax_cents: 3_12,
                       shipping_cents: 0,
                       total_transaction_cents: 18_75)
      charge.update!(amount_cents: 18_75)
    end

    it "charges the listed price and splits the tax out of it" do
      expect(result.presentment_total_cents).to eq(15_00)
      expect(purchase.reload.purchase_presentment).to have_attributes(presentment_price_cents: 12_50,
                                                                      presentment_gumroad_tax_cents: 2_50,
                                                                      presentment_total_cents: 15_00)
    end

    it "takes the tax out of the listed amount, not out of its conversion" do
      # CA$14 is $17.50: $14.58 and $2.92 tax, which would convert back to CA$2.34.
      purchase.update!(displayed_price_cents: 14_00, price_cents: 14_58, gumroad_tax_cents: 2_92, total_transaction_cents: 17_50)
      charge.update!(amount_cents: 17_50)

      expect(result.presentment_total_cents).to eq(14_00)
      expect(purchase.reload.purchase_presentment).to have_attributes(presentment_price_cents: 11_67,
                                                                      presentment_gumroad_tax_cents: 2_33)
    end

    it "adds shipping to the listed price" do
      purchase.update!(price_cents: 17_63, shipping_cents: 2_00, total_transaction_cents: 20_75)
      charge.update!(amount_cents: 20_75)

      expect(result.presentment_total_cents).to eq(16_60)
      expect(purchase.reload.purchase_presentment).to have_attributes(presentment_price_cents: 12_50,
                                                                      presentment_gumroad_tax_cents: 2_50,
                                                                      presentment_shipping_cents: 1_60)
    end

    it "takes the tax out of the price and leaves the tip whole" do
      create(:tip, purchase:, value_cents: 5_00, value_usd_cents: 6_25)

      expect(result.presentment_total_cents).to eq(15_00)
      expect(purchase.reload.purchase_presentment).to have_attributes(presentment_price_cents: 7_50,
                                                                      presentment_tip_cents: 5_00,
                                                                      presentment_gumroad_tax_cents: 2_50)
    end

    it "takes the part of the tax that the price cannot hold out of the tip" do
      create(:tip, purchase:, value_cents: 14_00, value_usd_cents: 15_63)

      expect(result.presentment_total_cents).to eq(15_00)
      expect(purchase.reload.purchase_presentment).to have_attributes(presentment_price_cents: 0,
                                                                      presentment_tip_cents: 12_50,
                                                                      presentment_gumroad_tax_cents: 2_50)
    end

    context "when a business with a valid tax ID buys" do
      before do
        purchase.update!(zip_tax_rate: nil, gumroad_tax_cents: 0, business_tax_removed_cents: 3_12, business_tax_removed_rate: "0.2", total_transaction_cents: 15_63)
        charge.update!(amount_cents: 15_63)
      end

      it "charges the listed price without the tax" do
        expect(result.presentment_total_cents).to eq(12_50)
        expect(purchase.reload.purchase_presentment).to have_attributes(presentment_price_cents: 12_50,
                                                                        presentment_gumroad_tax_cents: 0)
      end

      it "takes off the tax that another buyer pays, not its conversion" do
        # As above, $2.92 tax would convert back to CA$2.34.
        purchase.update!(displayed_price_cents: 14_00, price_cents: 14_58, business_tax_removed_cents: 2_92, total_transaction_cents: 14_58)
        charge.update!(amount_cents: 14_58)

        expect(result.presentment_total_cents).to eq(11_67)
      end
    end
  end

  it "raises when the purchase has no stored conversion rate" do
    purchase.update!(rate_converted_to_usd: nil)

    expect { result }.to raise_error(RuntimeError, /rate_converted_to_usd must be set/)
    expect(charge.reload.charge_presentment).to be_nil
    expect(purchase.reload.purchase_presentment).to be_nil
  end

  it "charges the sum of listed cents for a multi-purchase same-currency cart" do
    second = create(:purchase,
                    link: create(:product, user: seller, price_currency_type: Currency::CAD, price_cents: 25_00),
                    seller:,
                    merchant_account:,
                    displayed_price_cents: 25_00,
                    displayed_price_currency_type: Currency::CAD,
                    rate_converted_to_usd: "0.8",
                    price_cents: 31_25,
                    tax_cents: 0,
                    gumroad_tax_cents: 0,
                    shipping_cents: 0,
                    total_transaction_cents: 31_25)
    purchase.update!(tax_cents: 0, gumroad_tax_cents: 0, shipping_cents: 0, total_transaction_cents: 18_75)
    charge.update!(amount_cents: 50_00, gumroad_amount_cents: 5_00)

    summed = described_class.new(charge:,
                                 purchases: [purchase, second],
                                 gumroad_amount_cents: 5_00,
                                 currency: Currency::CAD).perform

    expect(summed.presentment_total_cents).to eq(40_00)
    expect(summed.presentment_currency).to eq(Currency::CAD)
    expect(purchase.reload.purchase_presentment.presentment_total_cents).to eq(15_00)
    expect(second.reload.purchase_presentment.presentment_total_cents).to eq(25_00)
  end

  it "caps the converted Gumroad amount at the purchase total" do
    charge.update!(amount_cents: 18_75, gumroad_amount_cents: 18_76)
    purchase.update!(tax_cents: 0,
                     gumroad_tax_cents: 0,
                     shipping_cents: 0,
                     total_transaction_cents: 18_75)

    capped = described_class.new(charge:,
                                 purchases: [purchase],
                                 gumroad_amount_cents: 18_76,
                                 currency: Currency::CAD).perform

    expect(capped.presentment_total_cents).to eq(15_00)
    expect(capped.presentment_gumroad_amount_cents).to eq(15_00)
    expect(purchase.reload.purchase_presentment.presentment_gumroad_amount_cents).to eq(15_00)
  end
end
