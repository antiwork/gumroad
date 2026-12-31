# frozen_string_literal: true

require "spec_helper"

describe ReceiptPresenter::ReceiptUpsellInfo do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller) }
  let(:offered) { create(:product, user: seller, name: "Second thing") }
  let!(:merchant_account) { MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) || create(:merchant_account, user: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id) }
  let(:purchase) { create(:purchase, link: product, seller:, merchant_account:) }

  subject(:info) { described_class.new(purchase) }

  context "when the flag is off" do
    it "offers nothing even when configured" do
      product.update!(receipt_upsell_product_id: offered.external_id)
      expect(info.present?).to eq(false)
    end
  end

  context "when the flag is on for the seller" do
    before { Feature.activate_user(:receipt_upsell, seller) }

    it "offers nothing when the seller configured nothing" do
      expect(info.present?).to eq(false)
    end

    it "offers the configured product with the default and custom headline" do
      product.update!(receipt_upsell_product_id: offered.external_id)
      expect(info.present?).to eq(true)
      expect(info.product[:name]).to eq("Second thing")
      expect(info.text).to eq("You might also like")

      product.update!(receipt_upsell_text: "Finish the set")
      expect(described_class.new(purchase).text).to eq("Finish the set")
    end

    it "skips the offer when the buyer already bought the offered product in this order" do
      product.update!(receipt_upsell_product_id: offered.external_id)
      allow(purchase).to receive(:successful_purchases).and_return([purchase, create(:purchase, link: offered, seller:, merchant_account:)])
      expect(described_class.new(purchase).present?).to eq(false)
    end

    it "skips the offer once the offered product is unpublished" do
      product.update!(receipt_upsell_product_id: offered.external_id)
      offered.update!(purchase_disabled_at: Time.current)
      expect(info.present?).to eq(false)
    end

    it "skips the offer once the offered product isn't sold on its own" do
      Feature.activate_user(:add_on_only_products, seller)
      product.update!(receipt_upsell_product_id: offered.external_id)
      offered.update!(add_on_only: true)
      expect(info.present?).to eq(false)
    end
  end

  describe "product validation" do
    it "rejects another seller's product and the product itself" do
      other = create(:product)
      product.receipt_upsell_product_id = other.external_id
      expect(product).not_to be_valid
      product.receipt_upsell_product_id = product.external_id
      expect(product).not_to be_valid
      product.receipt_upsell_product_id = offered.external_id
      expect(product).to be_valid
    end

    it "rejects a product that isn't sold on its own" do
      Feature.activate_user(:add_on_only_products, seller)
      offered.update!(add_on_only: true)
      product.receipt_upsell_product_id = offered.external_id
      expect(product).not_to be_valid
      expect(product.errors.full_messages).to eq(["Receipt offer: choose another published product of yours."])
    end

    it "lets the seller keep saving the product after the offered product is unpublished" do
      product.update!(receipt_upsell_product_id: offered.external_id)
      offered.update!(purchase_disabled_at: Time.current)

      expect(product.update(name: "Renamed")).to eq(true)
      expect(product.update(draft: true)).to eq(true)
    end
  end
end

describe "receipt email with a receipt upsell", type: :mailer do
  let(:seller) { create(:named_seller) }
  let(:product) { create(:product, user: seller) }
  let(:offered) { create(:product, user: seller, name: "Second thing") }
  let!(:merchant_account) { MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id) || create(:merchant_account, user: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id) }
  let(:purchase) { create(:purchase, link: product, seller:, merchant_account:) }

  before { product.update!(receipt_upsell_product_id: offered.external_id, receipt_upsell_text: "Finish the set") }

  it "shows the offer only while the flag is on" do
    expect(CustomerMailer.receipt(purchase.id).body.encoded).not_to include("Finish the set")

    Feature.activate_user(:receipt_upsell, seller)
    body = CustomerMailer.receipt(purchase.id).body.encoded
    expect(body).to include("Finish the set")
    expect(body).to include("Second thing")
  end

  it "keeps the offered product out of the recommendation block under the offer" do
    Feature.activate_user(:receipt_upsell, seller)
    other = create(:product, user: seller, name: "Third thing")
    allow(RecommendedProducts::CheckoutService).to receive(:fetch_for_receipt).and_return(
      [offered, other].map { RecommendedProducts::ProductInfo.new(_1, source: RecommendedProducts::ProductInfo::CREATOR_FEATURED) }
    )

    presenter = ReceiptPresenter.new(purchase, for_email: true)
    expect(presenter.receipt_upsell_info.present?).to eq(true)
    expect(presenter.recommended_products_info.products.map { _1[:name] }).to eq(["Third thing"])
  end
end
