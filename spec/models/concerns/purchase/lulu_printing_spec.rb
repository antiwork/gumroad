# frozen_string_literal: true

require "spec_helper"

describe Purchase::LuluPrinting do
  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller, price_cents: 30_00) }
  let(:category) { create(:variant_category, link: product) }
  let(:paperback) { create(:variant, variant_category: category, name: "Paperback", is_printed_edition: true) }
  let(:ebook) { create(:variant, variant_category: category, name: "Ebook") }
  let!(:edition) { create(:lulu_edition, :passed, base_variant: paperback) }
  let(:address) { { full_name: "Ada Reader", street_address: "1 Main St", city: "Austin", state: "TX", zip_code: "78701", country: "US" } }

  before do
    %i[printed_editions lulu_printing].each { Feature.activate_user(_1, seller) }
    product.shipping_destinations << create(:shipping_destination, country_code: "US", one_item_rate_cents: 5_00)
    allow_any_instance_of(TaxjarApi).to receive(:calculate_tax_for_order).and_return(
      "rate" => 0, "amount_to_collect" => 0, "breakdown" => {}, "jurisdictions" => {}
    )
  end

  def order(link: product, variant: paperback, shipping: {}, buyer: nil, **line_item)
    Order::CreateService.new(
      params: {
        email: "reader-#{SecureRandom.hex(4)}@example.com", purchase: address.merge(shipping), browser_guid: SecureRandom.uuid, ip_address: "0.0.0.0", session_id: "a1b2", is_mobile: false,
        line_items: [{ uid: "line", permalink: link.unique_permalink, variants: [variant&.external_id].compact, perceived_price_cents: link.price_cents, quantity: 1, **line_item }],
      },
      buyer:,
    ).perform
  end

  def buy(...)
    created, refusals = order(...)
    expect(refusals).to be_empty
    created.purchases.sole
  end

  def refusal(...) = order(...).second.fetch("line")

  def pay(purchase)
    purchase.update!(stripe_transaction_id: "ch_1", stripe_fingerprint: "card", charge_processor_id: StripeChargeProcessor.charge_processor_id,
                     merchant_account: MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id))
    purchase.mark_successful!
    purchase
  end

  describe "a paid sale" do
    it "makes one print job with what the buyer saw, also after the seller changed the edition" do
      purchase = buy(quantity: 2, perceived_price_cents: 60_00)
      edition.update!(interior_url: "#{S3_BASE_URL}attachments/seller/guid/original/new.pdf", interior_status: "checking", cost_cents_by_country: { "US" => 1 })

      expect { pay(purchase) }.to change(LuluPrintJob, :count).by(1)

      expect(purchase.lulu_print_jobs.sole).to have_attributes(
        base_variant: paperback, quantity: 2, status: "pending", shipping_level: "MAIL", quoted_cost_cents: 2 * 855 + 767,
        pod_package_id: edition.pod_package_id, interior_url: end_with("pages.pdf"), interior_md5: "md5", cover_url: end_with("cover.pdf"), cover_md5: "md5"
      )
      expect(ProcessLuluPrintJobJob.jobs.map { _1["args"] }).to eq([[purchase.lulu_print_jobs.sole.id]])
      expect { purchase.send(:create_lulu_print_jobs) }.not_to change(LuluPrintJob, :count)
    end

    it "makes no print job for the ebook, or for a copy that the seller prints" do
      expect { pay(buy(variant: ebook)) }.not_to change(LuluPrintJob, :count)

      Feature.deactivate_user(:lulu_printing, seller)
      expect { pay(buy) }.not_to change(LuluPrintJob, :count)
    end

    it "makes none for a test purchase of the seller, and none for the recipient's half of a gift" do
      expect(buy(buyer: seller).lulu_copies).to be_nil

      gift = build(:purchase, link: product, variant_attributes: [paperback], is_gift_receiver_purchase: true, purchase_state: "in_progress", **address, country: "United States")
      gift.save!
      expect(gift).to be_is_printed_edition_purchase
      expect(gift.lulu_copies).to be_nil
    end

    it "makes one for each printed book of a bundle, with the bundle's quantity" do
      other_book = create(:product, user: seller)
      other_book.shipping_destinations << create(:shipping_destination, country_code: "US", one_item_rate_cents: 1_00)
      hardcover = create(:variant, variant_category: create(:variant_category, link: other_book), is_printed_edition: true)
      create(:lulu_edition, :passed, base_variant: hardcover)
      bundle = create(:product, :bundle, user: seller, price_cents: 80_00)
      bundle.bundle_products.each(&:mark_deleted!)
      create(:bundle_product, bundle:, product:, variant: paperback, quantity: 2)
      create(:bundle_product, bundle:, product: other_book, variant: hardcover)
      bundle.reload
      bundle_products = bundle.bundle_products.alive.map { { product_id: _1.product.external_id, variant_id: _1.variant.external_id, quantity: _1.quantity, custom_fields: [] } }

      purchase = pay(buy(link: bundle, variant: nil, bundle_products:))

      expect(purchase.product_purchases.count).to eq(2)
      expect(LuluPrintJob.all.map { [_1.purchase, _1.base_variant, _1.quantity, _1.quoted_cost_cents] }).to match_array(
        [[purchase, paperback, 2, 2 * 855 + 767], [purchase, hardcover, 1, 855 + 629]]
      )

      bundle.update!(price_cents: 20_00)
      expect(refusal(link: bundle, variant: nil, bundle_products:)).to include(
        error_code: PurchaseErrorCode::LULU_PRICE_TOO_LOW, error_message: "We can't print and ship #{bundle.name} at this price. Ask the creator to raise it."
      )

      edition.update!(cover_status: "checking")
      expect(refusal(link: bundle, variant: nil, bundle_products:)).to include(
        error_code: PurchaseErrorCode::LULU_FILES_NOT_READY, error_message: "We can't print and ship #{bundle.name} right now. Try again later."
      )
    end
  end

  describe "a sale that does not pay for its copy" do
    let(:lowest_price) { Lulu::LowestPrice.new(edition).cents }

    it "is refused when the money left after our fee does not cover this copy" do
      product.update!(price_cents: lowest_price)
      expect(buy.lulu_copies).to be_present

      # $10.60 and $6.29 of shipping leave $14.70 after our fee, and the copy costs $14.84.
      product.update!(price_cents: 10_60)
      expect(refusal).to include(
        success: false, error_code: PurchaseErrorCode::LULU_PRICE_TOO_LOW,
        error_message: "We can't print and ship #{product.name} at this price. Choose another version."
      )
      expect(product.sales.last).to be_failed
      expect(buy(variant: ebook)).to be_in_progress
    end

    it "is refused when a discount makes the price too low" do
      create(:offer_code, user: seller, products: [product], code: "cheap", amount_cents: 25_00)

      expect(refusal(discount_code: "cheap", perceived_price_cents: 5_00)).to include(
        error_code: PurchaseErrorCode::LULU_PRICE_TOO_LOW, error_message: "We can't print and ship #{product.name} at this price. Remove the discount to buy the printed copy."
      )
    end

    it "asks for a higher amount when the buyer chose the price" do
      product.update!(price_cents: 1_00, customizable_price: true)

      expect(refusal(perceived_price_cents: 2_00)).to include(
        error_code: PurchaseErrorCode::LULU_PRICE_TOO_LOW, error_message: "We can't print and ship #{product.name} at this price. Enter a higher amount."
      )
      expect(buy(perceived_price_cents: 30_00).lulu_copies).to be_present
    end

    it "counts the VAT that comes out of a price with tax included" do
      create(:zip_tax_rate, country: "GB", state: nil, zip_code: nil, combined_rate: 0.20, is_seller_responsible: false)
      product.shipping_destinations << create(:shipping_destination, country_code: "GB", one_item_rate_cents: 5_00)
      product.update!(price_cents: 11_00)
      Feature.activate_user(TaxInclusivePricing::FEATURE, seller)
      london = { city: "London", state: "London", zip_code: "SW1A 2AA", country: "GB" }

      expect(refusal(shipping: london)).to include(error_code: PurchaseErrorCode::LULU_PRICE_TOO_LOW)

      # The buyer pays the VAT on top, so all of the price is there for the copy.
      seller.update!(tax_inclusive_pricing_enabled: false)
      expect(buy(shipping: london)).to have_attributes(gumroad_tax_cents: be_positive, lulu_copies: be_present)
    end

    it "counts the share of an affiliate" do
      product.update!(price_cents: lowest_price)
      affiliate = create(:direct_affiliate, seller:, affiliate_basis_points: 50_00, products: [product])

      expect(refusal(affiliate_id: affiliate.id)).to include(error_code: PurchaseErrorCode::LULU_PRICE_TOO_LOW)
      product.update!(price_cents: 60_00)
      expect(buy(affiliate_id: affiliate.id).affiliate_credit_cents).to be > 0
    end

    it "asks to pay in full when one installment is too low" do
      create(:product_installment_plan, link: product, number_of_installments: 3)

      expect(refusal(perceived_price_cents: 10_00, pay_in_installments: true)).to include(
        error_code: PurchaseErrorCode::LULU_PRICE_TOO_LOW, error_message: "The printed copy of #{product.name} can't be bought in installments. Pay in full to get it."
      )
    end

    it "is refused before the charge when our full fee, known only then, takes too much" do
      # The order does not know the card fee yet. It takes 85 cents more, and then too little is left.
      product.update!(price_cents: 11_00)
      created, = order
      purchase = created.purchases.sole
      expect(purchase).to be_in_progress
      expect(ChargeProcessor).not_to receive(:create_payment_intent_or_charge!)
      expect(Stripe::PaymentIntent).not_to receive(:create)
      allow(Stripe::ConfirmationToken).to receive(:retrieve).and_return(double(payment_method_preview: { type: "card", card: { country: "US" } }))

      responses = Order::PreparePaymentIntentService.new(order: created, params: { line_items: [{ uid: "line", permalink: product.unique_permalink }] }, confirmation_token: "ctoken").perform

      expect(responses["line"]).to include(success: false, error_message: /can't print and ship/)
      expect(purchase.reload).to have_attributes(purchase_state: "failed", error_code: PurchaseErrorCode::LULU_PRICE_TOO_LOW)
    end

    it "is refused at PayPal when the seller gets the money directly" do
      allow_any_instance_of(User).to receive(:native_paypal_payment_enabled?).and_return(true)
      create(:merchant_account_paypal, user: seller, charge_processor_merchant_id: "B66YJBBNCRW6L")
      expect(ChargeProcessor).not_to receive(:create_payment_intent_or_charge!)
      created, = order(quantity: 1)

      params = { line_items: [{ uid: "line", permalink: product.unique_permalink }], paypal_order_id: "9XX680320L106570A", visual: "reader@example.com", card_country: "US" }
      responses = Order::ChargeService.new(order: created, params:).perform

      expect(responses["line"]).to include(success: false, error_message: "The printed copy of #{product.name} can't be bought with this payment method. Try another one.")
      expect(created.purchases.sole).to have_attributes(purchase_state: "failed", error_code: PurchaseErrorCode::LULU_PAYMENT_ACCOUNT)
    end

    it "is refused when the money goes to the seller's own account" do
      purchase = buy
      allow(purchase).to receive(:charged_using_sellers_own_account?).and_return(true)

      purchase.validate_lulu_copies_are_paid_for

      expect(purchase.error_code).to eq(PurchaseErrorCode::LULU_PAYMENT_ACCOUNT)
      expect(purchase.errors.full_messages).to eq(["The printed copy of #{product.name} can't be bought with this payment method. Try another one."])
    end
  end

  it "refuses an address that does not fit Lulu's limits" do
    expect(refusal(shipping: { street_address: "a" * 40 })).to include(error_code: PurchaseErrorCode::LULU_ADDRESS, error_message: /street address is too long/)
    expect(buy(variant: ebook, shipping: { street_address: "a" * 40 })).to be_in_progress
  end

  it "refuses a copy whose cover Lulu did not accept" do
    edition.update!(cover_status: "failed")

    expect(refusal).to include(
      success: false, error_code: PurchaseErrorCode::LULU_FILES_NOT_READY,
      error_message: "We can't print and ship #{product.name} right now. Try again later."
    )
    expect(buy(variant: ebook)).to be_in_progress
  end

  it "refuses a preorder" do
    purchase = build(:purchase, link: product, variant_attributes: [paperback], is_preorder_authorization: true, purchase_state: "in_progress", **address, country: "United States")

    purchase.save

    expect(purchase.error_code).to eq(PurchaseErrorCode::LULU_PREORDER)
  end

  it "looks at the print jobs again after a full refund and after a dispute" do
    purchase = pay(buy)
    print_job_id = purchase.lulu_print_jobs.sole.id
    ProcessLuluPrintJobJob.clear

    refund = ->(cents) { purchase.refund_purchase!(FlowOfFunds.build_simple_flow_of_funds(Currency::USD, cents), seller.id) }
    refund.(10_00)
    expect(ProcessLuluPrintJobJob.jobs).to be_empty

    refund.(purchase.total_transaction_cents - 10_00)
    purchase.update!(chargeback_date: Time.current)
    expect(ProcessLuluPrintJobJob.jobs.map { _1["args"] }).to eq([[print_job_id]] * 2)
  end
end
