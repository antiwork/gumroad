# frozen_string_literal: true

require "spec_helper"

# The listed price is $10 and UK VAT is 20% in every example unless it says otherwise.
describe "Purchase tax-inclusive pricing" do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller, price_cents: 10_00) }

  before do
    Feature.activate_user(TaxInclusivePricing::FEATURE, seller)
    create(:zip_tax_rate, country: "GB", state: nil, zip_code: nil, combined_rate: 0.20, is_seller_responsible: false)
  end

  def price!(purchase)
    purchase.skip_preparing_for_charge = true
    purchase.prepare_for_charge!
    expect(purchase.errors.full_messages).to eq([])
    purchase
  end

  def buy(link = product, country: "United Kingdom", **attributes)
    price!(build(:purchase_in_progress, link:, seller: link.user, country:, ip_country: country, **attributes))
  end

  def stub_taxjar(rate:, amount_to_collect:, state:)
    allow_any_instance_of(TaxjarApi).to receive(:calculate_tax_for_order).and_return(
      "rate" => rate,
      "amount_to_collect" => amount_to_collect,
      "breakdown" => {},
      "jurisdictions" => { "state" => state }
    )
  end

  def accept_business_tax_id
    allow_any_instance_of(RegionalVatIdValidationService).to receive(:process).and_return(true)
  end

  describe "a new sale" do
    it "takes the tax out of the listed price, and out of what the seller earns" do
      purchase = buy

      expect(purchase.displayed_price_cents).to eq(10_00)
      expect(purchase.total_transaction_cents).to eq(10_00)
      expect(purchase.price_cents).to eq(8_33)
      expect(purchase.gumroad_tax_cents).to eq(1_67)
      expect(purchase.tax_cents).to eq(0)
      expect(purchase.fee_cents).to eq(1_87)
      expect(purchase.payment_cents).to eq(6_46)
      expect(purchase.was_purchase_taxable).to be(true)
      expect(purchase.was_tax_excluded_from_price).to be(false)
      expect(purchase.reload.was_priced_tax_inclusive?).to be(true)
    end

    it "adds the tax on top while the feature is off for the seller" do
      Feature.deactivate_user(TaxInclusivePricing::FEATURE, seller)

      purchase = buy

      expect(purchase.total_transaction_cents).to eq(12_00)
      expect(purchase.price_cents).to eq(10_00)
      expect(purchase.gumroad_tax_cents).to eq(2_00)
      expect(purchase.fee_cents).to eq(2_09)
      expect(purchase.payment_cents).to eq(7_91)
      expect(purchase.was_tax_excluded_from_price).to be(true)
      expect(purchase.was_priced_tax_inclusive?).to be(false)
    end

    it "adds the tax on top while the seller has the setting off" do
      seller.update!(tax_inclusive_pricing_enabled: false)

      expect(buy).to have_attributes(total_transaction_cents: 12_00, price_cents: 10_00, gumroad_tax_cents: 2_00, payment_cents: 7_91, was_priced_tax_inclusive: false)
    end

    it "charges the listed price where no tax is collected" do
      purchase = buy(country: "Brazil")

      expect(purchase.total_transaction_cents).to eq(10_00)
      expect(purchase.price_cents).to eq(10_00)
      expect(purchase.gumroad_tax_cents).to eq(0)
      expect(purchase.was_purchase_taxable).to be_falsey
    end

    it "always adds up to the listed price" do
      [1_00, 1_01, 9_99, 33_33, 1234_56].each do |price_cents|
        purchase = buy(create(:product, user: seller, price_cents:))

        expect(purchase.price_cents + purchase.gumroad_tax_cents).to eq(price_cents)
        expect(purchase.price_cents).to eq((price_cents / 1.2).round)
      end
    end

    describe "at a price near $1" do
      let(:cheap_product) { create(:product, user: seller, price_cents: 1_00) }

      it "lowers the fee so that the seller still earns something" do
        create(:zip_tax_rate, country: "HU", state: nil, zip_code: nil, combined_rate: 0.27, is_seller_responsible: false)

        british_sale = buy(cheap_product)
        expect(british_sale).to have_attributes(price_cents: 83, gumroad_tax_cents: 17, fee_cents: 77, payment_cents: 6)

        hungarian_sale = buy(cheap_product, country: "Hungary")
        expect(hungarian_sale).to have_attributes(price_cents: 79, gumroad_tax_cents: 21, fee_cents: 73, payment_cents: 6)
      end

      it "lowers the fee for a business that does not pay the tax" do
        accept_business_tax_id

        expect(buy(cheap_product, business_vat_id: "GB980780684")).to have_attributes(price_cents: 83, gumroad_tax_cents: 0, fee_cents: 77, payment_cents: 6)
      end

      it "leaves the affiliate and the seller a share each" do
        affiliate = create(:direct_affiliate, seller:, affiliate_basis_points: 5000, products: [cheap_product])

        expect(buy(cheap_product, affiliate:)).to have_attributes(payment_cents: 6, affiliate_credit_cents: 3)
      end

      it "keeps the full fee when the price without tax covers it" do
        expect(buy(create(:product, user: seller, price_cents: 1_30))).to have_attributes(price_cents: 108, fee_cents: 94, payment_cents: 14)
      end

      it "keeps the full fee while the tax is added on top" do
        Feature.deactivate_user(TaxInclusivePricing::FEATURE, seller)

        expect(buy(cheap_product)).to have_attributes(price_cents: 1_00, gumroad_tax_cents: 20, fee_cents: 93, payment_cents: 7)
      end
    end

    it "keeps adding sales tax for a buyer in the United States" do
      stub_taxjar(rate: 0.1, amount_to_collect: 1.0, state: "WA")

      purchase = buy(country: "United States", zip_code: "98121")

      expect(purchase.price_cents).to eq(10_00)
      expect(purchase.gumroad_tax_cents).to eq(1_00)
      expect(purchase.total_transaction_cents).to eq(11_00)
      expect(purchase.was_tax_excluded_from_price).to be(true)
      expect(purchase.was_priced_tax_inclusive?).to be(false)
    end

    it "keeps adding sales tax for a buyer in Canada" do
      stub_taxjar(rate: 0.13, amount_to_collect: 1.3, state: "ON")

      purchase = buy(country: "Canada", state: "ON")

      expect(purchase.price_cents).to eq(10_00)
      expect(purchase.gumroad_tax_cents).to eq(1_30)
      expect(purchase.total_transaction_cents).to eq(11_30)
      expect(purchase.was_priced_tax_inclusive?).to be(false)
    end

    it "adds nothing and removes nothing when the buyer's country is unknown" do
      purchase = buy(country: nil)

      expect(purchase.total_transaction_cents).to eq(10_00)
      expect(purchase.price_cents).to eq(10_00)
      expect(purchase.was_priced_tax_inclusive?).to be(false)
    end

    it "adds shipping to the listed price and takes no tax out of it" do
      product = create(:physical_product, user: seller, price_cents: 10_00)
      product.shipping_destinations = [build(:shipping_destination, country_code: "GB", one_item_rate_cents: 5_00, multiple_items_rate_cents: 0)]

      purchase = buy(product, variant_attributes: [product.skus.is_default_sku.first], full_name: "Ada", street_address: "1 High Street", city: "London", state: "London", zip_code: "N1 1AA")

      expect(purchase.shipping_cents).to eq(5_00)
      expect(purchase.gumroad_tax_cents).to eq(1_67)
      expect(purchase.price_cents).to eq(8_33 + 5_00)
      expect(purchase.total_transaction_cents).to eq(15_00)
    end

    it "takes the tax out of the discounted price" do
      purchase = buy(offer_code: create(:percentage_offer_code, products: [product], user: seller, amount_percentage: 50))

      expect(purchase.displayed_price_cents).to eq(5_00)
      expect(purchase.price_cents).to eq(4_17)
      expect(purchase.gumroad_tax_cents).to eq(83)
      expect(purchase.total_transaction_cents).to eq(5_00)
    end

    it "takes the tax out of the regional price" do
      seller.update!(purchasing_power_parity_enabled: true)
      allow_any_instance_of(PurchasingPowerParityService).to receive(:get_factor).and_return(0.5)

      purchase = buy(is_purchasing_power_parity_discounted: true, card_country: "GB", ip_address: "2.47.255.255")

      expect(purchase.displayed_price_cents).to eq(5_00)
      expect(purchase.price_cents).to eq(4_17)
      expect(purchase.total_transaction_cents).to eq(5_00)
    end

    it "pays an affiliate a share of the price without tax" do
      affiliate = create(:direct_affiliate, seller:, affiliate_user: create(:user), affiliate_basis_points: 50_00, products: [product])

      purchase = buy(affiliate:)

      expect(purchase.fee_cents).to eq(1_87)
      expect(purchase.affiliate_credit_cents).to eq(((8_33 - 1_87) * 0.5).floor)
    end
  end

  describe "a business with a valid tax ID" do
    before { accept_business_tax_id }

    it "pays the listed price without the tax" do
      purchase = buy(business_vat_id: "GB123456789")

      expect(purchase.displayed_price_cents).to eq(10_00)
      expect(purchase.price_cents).to eq(8_33)
      expect(purchase.gumroad_tax_cents).to eq(0)
      expect(purchase.total_transaction_cents).to eq(8_33)
      expect(purchase.payment_cents).to eq(6_46)
      expect(purchase.was_purchase_taxable).to be(false)
      expect(purchase.reload).to have_attributes(business_tax_removed_cents: 1_67, business_tax_removed_rate: "0.2")
    end

    it "pays the listed price where no tax is collected" do
      purchase = buy(country: "Brazil", business_vat_id: "GB123456789")

      expect(purchase.total_transaction_cents).to eq(10_00)
      expect(purchase).to have_attributes(business_tax_removed_cents: 0, business_tax_removed_rate: nil)
    end

    it "pays the listed price while the tax is added on top" do
      Feature.deactivate_user(TaxInclusivePricing::FEATURE, seller)

      purchase = buy(business_vat_id: "GB123456789")

      expect(purchase.price_cents).to eq(10_00)
      expect(purchase.total_transaction_cents).to eq(10_00)
      expect(purchase.business_tax_removed_cents).to eq(0)
    end
  end

  describe "a tip" do
    before { seller.update!(tipping_enabled: true) }

    def buy_with_tip(tip_cents, link: product, price_cents: link.price_cents, **attributes)
      total_cents = price_cents + tip_cents
      purchase = build(:purchase_in_progress, link:, seller:, country: "United Kingdom", ip_country: "United Kingdom", price_range: total_cents / 100.0, perceived_price_cents: total_cents, **attributes)
      purchase.build_tip(value_cents: tip_cents, value_usd_cents: tip_cents)
      price!(purchase)
    end

    def receipt_rows(purchase)
      ReceiptPresenter::ItemInfo.new(purchase).props[:general_attributes].to_h { _1.values_at(:label, :value) }
    end

    it "keeps its face value, and its tax comes out of the price" do
      purchase = buy_with_tip(2_00)

      expect(purchase.total_transaction_cents).to eq(12_00)
      expect(purchase.price_cents).to eq(10_00)
      expect(purchase.gumroad_tax_cents).to eq(2_00)
      expect(purchase.tip.reload.value_usd_cents).to eq(2_00)
    end

    it "gives up the part of the tax that the price cannot hold" do
      purchase = buy_with_tip(90_00, link: create(:product, user: seller, price_cents: 1_00))

      expect(purchase.total_transaction_cents).to eq(91_00)
      expect(purchase.price_cents).to eq(75_83)
      expect(purchase.tip.reload.value_cents).to eq(90_00)
      expect(purchase.tip.value_usd_cents).to eq(75_83)
    end

    it "keeps its face value on the receipt of a business that pays no tax" do
      accept_business_tax_id

      purchase = buy_with_tip(2_00, business_vat_id: "GB123456789")

      expect(purchase.total_transaction_cents).to eq(10_00)
      expect(receipt_rows(purchase)).to include("Product price" => "$8", "Tip" => "$2")
    end

    it "keeps its face value on the receipt after the tax is refunded" do
      purchase = buy_with_tip(2_00)
      expect(receipt_rows(purchase)).to include("Product price" => "$10", "Tip" => "$2")

      create(:refund, purchase:, amount_cents: 0, gumroad_tax_cents: 2_00, total_transaction_cents: 2_00)

      expect(receipt_rows(purchase.reload)).to include("Product price" => "$8", "Tip" => "$2")
    end

    it "comes off the price of all units on the receipt of a business" do
      accept_business_tax_id

      purchase = buy_with_tip(4_00, price_cents: 20_00, quantity: 2, business_vat_id: "GB123456789")

      expect(purchase.total_transaction_cents).to eq(20_00)
      expect(receipt_rows(purchase)).to include("Product price" => "$8", "Tip" => "$4")
    end

    it "is for both payments on the commission receipt of a business" do
      accept_business_tax_id
      seller.update!(created_at: User::MIN_AGE_FOR_SERVICE_PRODUCTS.ago - 1.day)
      commission_product = create(:commission_product, user: seller, price_cents: 20_00)

      deposit = buy_with_tip(2_00, link: commission_product, price_cents: 10_00, is_commission_deposit_purchase: true, business_vat_id: "GB123456789")
      deposit.create_commission!

      expect(deposit.total_transaction_cents).to eq(10_00)
      expect(receipt_rows(deposit.reload)).to include("Product price" => "$16", "Tip" => "$4")
    end

    it "is never larger on the receipt than what a business paid" do
      accept_business_tax_id

      purchase = buy_with_tip(10_00, link: create(:product, user: seller, price_cents: 1_00), business_vat_id: "GB123456789")

      expect(purchase.total_transaction_cents).to eq(9_17)
      expect(receipt_rows(purchase)).to include("Product price" => "$0", "Tip" => "$9.17")
    end

    describe "on a receipt in the buyer's currency" do
      let(:cheap_product) { create(:product, user: seller, price_cents: 1_00) }

      # The parts are what checkout stores: the tax comes out of the price first and then out of the tip.
      def charge_in_cad(purchase, price_cents: 0, tip_cents: 0, tax_cents: 0, shipping_cents: 0)
        total_cents = price_cents + tip_cents + tax_cents + shipping_cents
        charge_presentment = create(:charge_presentment, charge: create(:charge, seller:, purchases: [purchase]), presentment_total_cents: total_cents)
        create(:purchase_presentment, purchase:, charge_presentment:, presentment_price_cents: price_cents, presentment_tip_cents: tip_cents,
                                      presentment_gumroad_tax_cents: tax_cents, presentment_shipping_cents: shipping_cents, presentment_total_cents: total_cents)
        purchase.reload
      end

      it "keeps its face value when part of the tax came out of it" do
        purchase = charge_in_cad(buy_with_tip(14_00, link: cheap_product), tip_cents: 17_13, tax_cents: 3_42)

        # $15 was charged as CAD$20.55.
        expect(receipt_rows(purchase)).to include("Product price" => "CAD$1.37", "Tip" => "CAD$19.18")
      end

      it "is the whole amount when the product is free" do
        purchase = charge_in_cad(buy_with_tip(5_00, link: create(:product, user: seller, price_cents: 0, customizable_price: true)), tip_cents: 5_71, tax_cents: 1_14)

        expect(receipt_rows(purchase)).to include("Product price" => "CAD$0", "Tip" => "CAD$6.85")
      end

      it "keeps its face value when the price could hold the tax" do
        purchase = charge_in_cad(buy_with_tip(2_00), price_cents: 10_96, tip_cents: 2_74, tax_cents: 2_74)

        expect(receipt_rows(purchase)).to include("Product price" => "CAD$13.70", "Tip" => "CAD$2.74")
      end

      it "is the amount from checkout when the price could just hold the tax" do
        purchase = charge_in_cad(buy_with_tip(50_00), price_cents: 8, tip_cents: 39_09, tax_cents: 7_83)

        expect(receipt_rows(purchase)).to include("Product price" => "CAD$7.91", "Tip" => "CAD$39.09")
      end

      it "is what a business paid when the price could not hold the tax" do
        accept_business_tax_id

        purchase = charge_in_cad(buy_with_tip(14_00, link: cheap_product, business_vat_id: "GB123456789"), tip_cents: 17_13)

        expect(receipt_rows(purchase)).to include("Product price" => "CAD$0", "Tip" => "CAD$17.13")
      end

      it "is what is left after the tax is refunded" do
        purchase = charge_in_cad(buy_with_tip(14_00, link: cheap_product), tip_cents: 17_13, tax_cents: 3_42)
        create(:refund, purchase:, amount_cents: 0, gumroad_tax_cents: 2_50, total_transaction_cents: 2_50,
                        presentment_currency: Currency::CAD, presentment_amount_cents: 3_42, presentment_gumroad_tax_cents: 3_42)

        expect(receipt_rows(purchase.reload)).to include("Product price" => "CAD$0", "Tip" => "CAD$17.13")
      end

      it "leaves shipping out" do
        product = create(:physical_product, user: seller, price_cents: 1_00)
        product.shipping_destinations = [build(:shipping_destination, country_code: "GB", one_item_rate_cents: 5_00, multiple_items_rate_cents: 0)]
        purchase = buy_with_tip(14_00, link: product, variant_attributes: [product.skus.is_default_sku.first],
                                       full_name: "Ada", street_address: "1 High Street", city: "London", state: "London", zip_code: "N1 1AA")

        expect(purchase.total_transaction_cents).to eq(20_00)
        expect(receipt_rows(charge_in_cad(purchase, tip_cents: 17_13, tax_cents: 3_42, shipping_cents: 6_85)))
          .to include("Product price" => "CAD$1.37", "Tip" => "CAD$19.18")
      end
    end
  end

  describe "a later charge for the same sale" do
    let(:membership) { create(:membership_product, user: seller, price_cents: 10_00) }

    def first_membership_sale(tax_inclusive:, country: "United Kingdom", **attributes)
      create(:membership_purchase, link: membership, seller:, country:, ip_country: country, price_cents: 10_00, was_priced_tax_inclusive: tax_inclusive, created_at: 1.month.ago, **attributes)
    end

    it "renews at the listed price, also after the feature is turned off" do
      subscription = first_membership_sale(tax_inclusive: true).subscription
      Feature.deactivate_user(TaxInclusivePricing::FEATURE, seller)

      renewal = price!(subscription.reload.build_purchase)

      expect(renewal.was_priced_tax_inclusive?).to be(true)
      expect(renewal.total_transaction_cents).to eq(10_00)
      expect(renewal.price_cents).to eq(8_33)
      expect(renewal.gumroad_tax_cents).to eq(1_67)
    end

    it "renews at the listed price, also after the seller turns the setting off" do
      subscription = first_membership_sale(tax_inclusive: true).subscription
      seller.update!(tax_inclusive_pricing_enabled: false)

      expect(price!(subscription.reload.build_purchase))
        .to have_attributes(was_priced_tax_inclusive: true, total_transaction_cents: 10_00, price_cents: 8_33, gumroad_tax_cents: 1_67)
    end

    it "keeps adding the tax to a membership that was sold that way" do
      subscription = first_membership_sale(tax_inclusive: false).subscription

      renewal = price!(subscription.reload.build_purchase)

      expect(renewal.was_priced_tax_inclusive?).to be(false)
      expect(renewal.total_transaction_cents).to eq(12_00)
      expect(renewal.price_cents).to eq(10_00)
      expect(renewal.gumroad_tax_cents).to eq(2_00)
    end

    it "keeps the terms of the membership when the member upgrades" do
      inclusive = first_membership_sale(tax_inclusive: true).subscription.reload
      exclusive = first_membership_sale(tax_inclusive: false).subscription.reload

      upgrades = [inclusive, exclusive].map do |subscription|
        price!(subscription.build_purchase(override_params: { is_upgrade_purchase: true, prorated_discount_price_cents: 4_00, perceived_price_cents: 6_00 }))
      end

      expect(upgrades.map(&:displayed_price_cents)).to eq([6_00, 6_00])
      expect(upgrades.map(&:total_transaction_cents)).to eq([6_00, 7_20])
    end

    describe "after the member changes the plan" do
      let(:pricier_tier) { create(:variant, variant_category: membership.tier_category, name: "Pro") }

      before { create(:variant_price, variant: pricier_tier, recurrence: BasePrice::Recurrence::MONTHLY, price_cents: 20_00) }

      def terms_after_plan_change(subscription)
        subscription.update_current_plan!(new_variants: [pricier_tier], new_price: subscription.price, skip_preparing_for_charge: true)
        subscription.reload.original_purchase
      end

      it "keeps the tax inside the price, also when the feature is off by then" do
        subscription = first_membership_sale(tax_inclusive: true).subscription.reload
        Feature.deactivate_user(TaxInclusivePricing::FEATURE, seller)

        expect(terms_after_plan_change(subscription))
          .to have_attributes(was_priced_tax_inclusive: true, displayed_price_cents: 20_00, price_cents: 16_67, gumroad_tax_cents: 3_33)
      end

      it "keeps the tax on top of the price, also when the feature is on by then" do
        subscription = first_membership_sale(tax_inclusive: false).subscription.reload

        expect(terms_after_plan_change(subscription))
          .to have_attributes(was_priced_tax_inclusive: false, displayed_price_cents: 20_00, price_cents: 20_00, gumroad_tax_cents: 4_00)
      end
    end

    it "adds sales tax once the member lives in the United States" do
      stub_taxjar(rate: 0.1, amount_to_collect: 1.0, state: "WA")
      first_sale = first_membership_sale(tax_inclusive: true)
      first_sale.update!(country: "United States", ip_country: "United States", zip_code: "98121")

      renewal = price!(first_sale.subscription.reload.build_purchase)

      expect(renewal.was_priced_tax_inclusive?).to be(false)
      expect(renewal.price_cents).to eq(10_00)
      expect(renewal.total_transaction_cents).to eq(11_00)
    end

    it "removes the tax from every renewal of a business with a valid tax ID" do
      accept_business_tax_id
      first_sale = first_membership_sale(tax_inclusive: true)
      first_sale.create_purchase_sales_tax_info!(business_vat_id: "GB123456789")

      renewal = price!(first_sale.subscription.reload.build_purchase)

      expect(renewal.total_transaction_cents).to eq(8_33)
      expect(renewal.gumroad_tax_cents).to eq(0)
    end

    it "charges the listed price after a free trial" do
      trial_product = create(:membership_product, :with_free_trial_enabled, user: seller, price_cents: 10_00)
      trial = create(:free_trial_membership_purchase, link: trial_product, seller:, country: "United Kingdom", ip_country: "United Kingdom", price_cents: 10_00, purchase_state: "in_progress", created_at: 1.month.ago)
      price!(trial)
      expect(trial.was_priced_tax_inclusive?).to be(true)

      expect(price!(trial.subscription.reload.build_purchase).total_transaction_cents).to eq(10_00)
    end

    it "remembers the promise when the first period costs nothing" do
      free = buy(create(:product, user: seller, price_cents: 0))

      expect(free.total_transaction_cents).to eq(0)
      expect(free.reload.was_priced_tax_inclusive?).to be(true)
    end

    it "charges a preorder on the terms it was authorized on" do
      preorder_product = create(:product, user: seller, price_cents: 10_00, is_in_preorder_state: false)
      preorder_link = create(:preorder_link, link: preorder_product)

      totals = [true, false].map do |tax_inclusive|
        preorder = create(:preorder, preorder_link:, seller:, state: "authorization_successful")
        create(:preorder_authorization_purchase, link: preorder_product, seller:, preorder:, is_preorder_authorization: true, was_priced_tax_inclusive: tax_inclusive)
        price!(build(:purchase_in_progress, link: preorder_product, seller:, preorder: preorder.reload, country: "United Kingdom", ip_country: "United Kingdom")).total_transaction_cents
      end

      expect(totals).to eq([10_00, 12_00])
    end

    it "charges the rest of a commission on the terms of its deposit" do
      commission_product = create(:commission_product, user: create(:user, :eligible_for_service_products), price_cents: 20_00)

      totals = [true, false].map do |tax_inclusive|
        deposit_purchase = create(:commission_deposit_purchase, link: commission_product, credit_card: nil, was_priced_tax_inclusive: tax_inclusive)
        commission = create(:commission, deposit_purchase:)
        completion = commission.build_completion_purchase(
          link: commission_product, seller: commission_product.user, email: deposit_purchase.email, quantity: 1, browser_guid: deposit_purchase.browser_guid,
          country: "United Kingdom", ip_country: "United Kingdom", perceived_price_cents: commission.completion_display_price_cents, is_commission_completion_purchase: true
        )
        price!(completion).total_transaction_cents
      end

      expect(totals).to eq([10_00, 12_00])
    end

    it "charges every installment on the terms of the first" do
      product = create(:product, :with_installment_plan, user: seller, price_cents: 30_00)

      totals = [true, false].map do |tax_inclusive|
        first = create(:installment_plan_purchase, link: product, seller:, country: "United Kingdom", ip_country: "United Kingdom", was_priced_tax_inclusive: tax_inclusive, created_at: 1.month.ago)
        price!(first.subscription.reload.build_purchase).total_transaction_cents
      end

      expect(totals).to eq([10_00, 12_00])
    end
  end

  describe "refund amounts" do
    let(:purchase) { buy }

    it "are on the price the buyer paid" do
      expect(purchase.amount_refundable_in_currency).to eq("10")
      expect(purchase.amount_refundable_cents_in_currency).to eq(10_00)
      expect(purchase.refunding_amount_cents("10")).to eq(purchase.price_cents)
      expect(purchase.refunding_amount_cents("6")).to eq(5_00)
    end

    it "leave out what was refunded before" do
      create(:refund, purchase:, amount_cents: 5_00, gumroad_tax_cents: 1_00, total_transaction_cents: 6_00)

      expect(purchase.reload.amount_refundable_cents_in_currency).to eq(4_00)
      expect(purchase.refunding_amount_cents("4")).to eq(3_33)
    end

    it "leave out the tax once it was returned to a business" do
      create(:refund, purchase:, amount_cents: 0, gumroad_tax_cents: 1_67, total_transaction_cents: 1_67)

      expect(purchase.reload.amount_refundable_cents_in_currency).to eq(8_33)
      expect(purchase.refunding_amount_cents("8.33")).to eq(8_33)
    end

    it "stay on the price without tax when the tax was added on top" do
      Feature.deactivate_user(TaxInclusivePricing::FEATURE, seller)

      expect(purchase.amount_refundable_cents_in_currency).to eq(10_00)
      expect(purchase.refunding_amount_cents("6")).to eq(6_00)
    end

    # $30 at 19% VAT. A third of the price and a third of the tax, each rounded down, make $9.99.
    describe "in several parts" do
      let(:purchase) { create(:purchase, link: product, seller:, price_cents: 25_21, gumroad_tax_cents: 4_79, total_transaction_cents: 30_00, was_priced_tax_inclusive: true) }

      before do
        create(:balance, user: seller, amount_cents: 100_00)
        allow(ChargeProcessor).to receive(:refund!) do |_processor_id, charge_id, amount_cents:, **|
          stripe_refund = double("stripe_refund", status: "succeeded", id: "re_#{SecureRandom.hex(6)}")
          refunded_cents = amount_cents || Purchase.find_by!(stripe_transaction_id: charge_id).gross_amount_refundable_cents
          ChargeRefund.new.tap do |charge_refund|
            charge_refund.charge_processor_id = StripeChargeProcessor.charge_processor_id
            charge_refund.id = stripe_refund.id
            charge_refund.flow_of_funds = FlowOfFunds.build_simple_flow_of_funds(Currency::USD, -refunded_cents)
            charge_refund.instance_variable_set(:@refund, stripe_refund)
          end
        end
      end

      def refund_parts(*amounts)
        amounts.each { |amount| expect(purchase.refund!(refunding_user_id: seller.id, amount:)).to be(true) }
        purchase.reload
      end

      it "return the entered amount to the cent" do
        refund_parts("10", "10", "10")

        expect(purchase.refunds.map(&:total_transaction_cents)).to eq([10_00, 10_00, 10_00])
        expect(purchase.refunds.sum(&:gumroad_tax_cents)).to eq(4_79)
        expect(purchase.stripe_refunded).to be(true)
      end

      it "return it on a charge with another sale too" do
        charge = create(:charge, seller:)
        charge.purchases << [purchase, create(:purchase, link: create(:product, user: seller), seller:, is_part_of_combined_charge: true)]
        purchase.update!(is_part_of_combined_charge: true)

        refund_parts("10", "10", "10")

        expect(purchase.refunds.map(&:total_transaction_cents)).to eq([10_00, 10_00, 10_00])
        expect(purchase.stripe_refunded).to be(true)
      end

      it "never return more of the price or of the tax than is left" do
        refund_parts("10", "10", "9.99")

        expect([purchase.amount_refundable_cents, purchase.gumroad_tax_refundable_cents]).to eq([1, 0])
      end
    end
  end

  describe "what the buyer and the seller read" do
    it "says that the tax is included" do
      purchase = buy

      expect(purchase.tax_label).to eq("VAT (20%, included)")
      expect(purchase.tax_included_in_price).to be(true)
      expect(purchase.formatted_display_price).to eq("$10")
      expect(purchase.formatted_total_price).to eq("$10")
    end

    it "shows a business the total it paid" do
      accept_business_tax_id

      expect(buy(business_vat_id: "GB123456789").formatted_total_price).to eq("$8.33")
    end
  end
end
