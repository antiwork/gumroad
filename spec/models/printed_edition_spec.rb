# frozen_string_literal: true

require "spec_helper"

describe "Printed editions of a digital product" do
  let(:product) { create(:product) }
  let(:category) { create(:variant_category, link: product) }
  let(:paperback) { create(:variant, variant_category: category, name: "Paperback", is_printed_edition: true) }
  let(:ebook) { create(:variant, variant_category: category, name: "Ebook") }
  let(:address) { { full_name: "Ada Reader", street_address: "1 Main St", city: "Austin", state: "TX", zip_code: "78701", country: "United States" } }

  def purchase_of(variant, **attributes)
    build(:purchase, link: product, seller: product.user, variant_attributes: [variant], **attributes)
  end

  before do
    Feature.activate_user(:printed_editions, product.user)
    product.shipping_destinations << create(:shipping_destination, country_code: "US", one_item_rate_cents: 5_00, multiple_items_rate_cents: 2_00)
  end

  it "needs an address for the printed version only" do
    printed = purchase_of(paperback)
    expect(printed).to_not be_valid
    expect(printed.errors.attribute_names).to include(:street_address, :city, :zip_code)
    expect(purchase_of(paperback, **address)).to be_valid
    expect(purchase_of(ebook)).to be_valid
  end

  it "tells checkout which option ships" do
    expect(paperback.to_option[:requires_shipping]).to eq(true)
    expect(ebook.to_option).to_not have_key(:requires_shipping)
  end

  it "does nothing when the flag is off" do
    Feature.deactivate_user(:printed_editions, product.user)

    expect(purchase_of(paperback)).to be_valid
    expect(paperback.to_option).to_not have_key(:requires_shipping)
  end

  it "does not ask a bundle member purchase for an address" do
    expect(purchase_of(paperback, is_bundle_product_purchase: true).require_shipping?).to eq(false)
  end

  it "keeps what checkout decided when the seller changes the switch later" do
    printed = create(:purchase, link: product, seller: product.user, variant_attributes: [paperback], **address)
    digital = create(:purchase, link: product, seller: product.user, variant_attributes: [ebook])

    paperback.update!(is_printed_edition: false)
    ebook.update!(is_printed_edition: true)
    Feature.deactivate_user(:printed_editions, product.user)

    expect(Purchase.find(printed.id).require_shipping?).to eq(true)
    expect(Purchase.find(printed.id).required_delivery_at_checkout?).to eq(true)
    expect(Purchase.find(digital.id).require_shipping?).to eq(false)
    expect(Purchase.find(digital.id).required_delivery_at_checkout?).to eq(false)
  end

  it "does not let a later preorder or installment charge read the live switch" do
    preorder_charge = purchase_of(paperback).tap { _1.preorder = Preorder.new }
    installment_charge = purchase_of(paperback, subscription: build(:subscription), is_original_subscription_purchase: false)

    expect([preorder_charge, installment_charge].map(&:printed_edition?)).to eq([false, false])
  end

  it "copies what checkout decided onto later installment charges" do
    product.update!(price_cents: 3_000)
    create(:product_installment_plan, link: product)
    subscription = create(:subscription, link: product, is_installment_plan: true)
    create(:installment_plan_purchase, link: product, subscription:, variant_attributes: [paperback], **address)

    paperback.update!(is_printed_edition: false)

    expect(subscription.reload.build_purchase.is_printed_edition_purchase?).to eq(true)
  end

  it "records the printed edition on both sides of a gift" do
    product.update!(price_cents: 0)
    product.shipping_destinations.alive.each { _1.update!(one_item_rate_cents: 0, multiple_items_rate_cents: 0) }
    paperback
    purchase, error = Purchase::CreateService.new(
      product:,
      params: {
        variants: [paperback.external_id],
        is_gift: "true",
        gift: { giftee_email: "friend@example.com" },
        purchase: {
          email: "reader@example.com", quantity: 1, perceived_price_cents: 0,
          ip_address: "0.0.0.0", session_id: "a1b2", browser_guid: SecureRandom.uuid, is_mobile: false,
          **address.merge(country: "US")
        },
      },
    ).perform

    expect(error).to eq(nil)
    receiver = Purchase.find(purchase.gift_given.giftee_purchase_id)
    expect([purchase.reload, receiver].map(&:require_shipping?)).to eq([true, true])
    expect(receiver.shipping_information[:street_address]).to eq("1 Main St")
  end

  it "stores the address and a shipment at checkout" do
    product.update!(price_cents: 0)
    product.shipping_destinations.alive.each { _1.update!(one_item_rate_cents: 0, multiple_items_rate_cents: 0) }
    paperback
    purchase, error = Purchase::CreateService.new(
      product:,
      params: {
        variants: [paperback.external_id],
        purchase: {
          email: "reader@example.com", quantity: 1, perceived_price_cents: 0,
          ip_address: "0.0.0.0", session_id: "a1b2", browser_guid: SecureRandom.uuid, is_mobile: false,
          **address.merge(country: "US")
        },
      },
    ).perform

    expect(error).to eq(nil)
    expect(purchase).to be_successful
    expect(purchase.shipping_information[:street_address]).to eq("1 Main St")
    expect(purchase.shipment).to be_persisted
  end

  describe "the rules of a physical product" do
    let(:physical_product) { create(:physical_product, user: product.user) }

    # No outside tax quote: these examples compare the inputs, not TaxJar's answer.
    before do
      allow_any_instance_of(TaxjarApi).to receive(:calculate_tax_for_order).and_return(
        "rate" => 0, "amount_to_collect" => 0, "breakdown" => {}, "jurisdictions" => {}
      )
      physical_product.shipping_destinations << create(:shipping_destination, country_code: "US", one_item_rate_cents: 5_00, multiple_items_rate_cents: 2_00)
    end

    def priced(link, variant: nil, **attributes)
      build(:purchase, link:, seller: link.user, variant_attributes: [variant].compact, quantity: 2, **address, **attributes).tap do |purchase|
        purchase.send(:calculate_shipping)
        purchase.send(:calculate_taxes)
      end
    end

    it "charges the shipping rate for the printed version only" do
      expect(priced(product, variant: paperback).shipping_cents).to eq(7_00)
      expect(priced(product, variant: paperback).shipping_cents).to eq(priced(physical_product).shipping_cents)
      expect(priced(product, variant: ebook).shipping_cents).to eq(0)
    end

    it "refuses a country without a rate for the printed version only" do
      errors_for = lambda do |variant|
        purchase = purchase_of(variant, **address, country: "Germany")
        purchase.send(:validate_shipping)
        purchase.errors.full_messages
      end

      expect(errors_for.call(paperback)).to eq(["The creator cannot ship the product to the country you have selected."])
      expect(errors_for.call(ebook)).to eq([])
    end

    it "follows the switch that limits physical shipping to three countries" do
      product.shipping_destinations << create(:shipping_destination, country_code: "DE")
      Feature.activate(:physical_shipping_us_ca_uk_only)
      purchase = purchase_of(paperback, **address, country: "Germany")
      purchase.send(:validate_shipping)

      expect(purchase.errors.full_messages).to eq(["Printed editions on Gumroad can only ship to the United States, Canada, and the United Kingdom."])
      expect(product.shippable_country_codes).to eq(["US"])
    end

    it "charges one shipping for an installment plan" do
      product.update!(price_cents: 3_000)
      create(:product_installment_plan, link: product)
      subscription = create(:subscription, link: product, is_installment_plan: true)
      create(:installment_plan_purchase, link: product, subscription:, variant_attributes: [paperback], shipping_cents: 5_00, **address)
      product.shipping_destinations.alive.each { _1.update!(deleted_at: Time.current) }

      later = subscription.reload.build_purchase
      later.send(:calculate_shipping)
      later.send(:validate_shipping)

      expect(later.printed_edition?).to eq(true)
      expect(later.shipping_cents).to eq(0)
      expect(later.errors).to be_empty
    end

    it "sends the full rate, not the ebook tax code, to the tax calculator" do
      allow(SalesTaxCalculator).to receive(:new).and_call_original
      priced(product, variant: paperback)
      priced(product, variant: ebook)

      expect(SalesTaxCalculator).to have_received(:new).with(hash_including(printed_edition: true)).once
      expect(SalesTaxCalculator).to have_received(:new).with(hash_including(printed_edition: false)).once
    end

    it "collects UK VAT on both versions and none of the digital-only taxes on the printed one" do
      create(:zip_tax_rate, country: "GB", state: nil, zip_code: nil, combined_rate: 0.20, is_seller_responsible: false)
      create(:zip_tax_rate, country: "KR", state: nil, zip_code: nil, combined_rate: 0.10, is_seller_responsible: false)
      Feature.activate(:collect_tax_kr)
      tax = lambda do |country, link, printed|
        SalesTaxCalculator.new(product: link, price_cents: 10_00, buyer_location: { country: }, printed_edition: printed).calculate.tax_cents.to_i
      end

      expect([tax.("GB", product, true), tax.("GB", product, false), tax.("GB", physical_product, false)]).to eq([2_00, 2_00, 2_00])
      expect([tax.("KR", product, true), tax.("KR", product, false), tax.("KR", physical_product, false)]).to eq([0, 1_00, 0])
    end

    it "lets the seller mark only the printed copy as shipped" do
      seller_context = SellerContext.new(user: product.user, seller: product.user)
      printed = create(:purchase, link: product, seller: product.user, variant_attributes: [paperback], **address)
      digital = create(:purchase, link: product, seller: product.user, variant_attributes: [ebook])
      shipping = ->(purchase) { CustomerPresenter.new(purchase:).customer(pundit_user: seller_context)[:shipping] }

      expect(Audience::PurchasePolicy.new(seller_context, printed).mark_as_shipped?).to eq(true)
      expect(Audience::PurchasePolicy.new(seller_context, digital).mark_as_shipped?).to eq(false)
      expect(shipping.(printed)[:tracking]).to eq(shipped: false)
      expect(shipping.(digital)).to eq(nil)
    end

    it "sends the shipping cost in the Ping of the printed copy only" do
      printed = create(:purchase, link: product, seller: product.user, variant_attributes: [paperback], shipping_cents: 5_00, **address)
      digital = create(:purchase, link: product, seller: product.user, variant_attributes: [ebook])

      expect(printed.payload_for_ping_notification[:shipping_rate]).to eq(5_00)
      expect(digital.payload_for_ping_notification).to_not have_key(:shipping_rate)
    end

    it "asks for a review as late as for a physical product" do
      printed = create(:purchase, link: product, seller: product.user, variant_attributes: [paperback], **address)
      digital = create(:purchase, link: product, seller: product.user, variant_attributes: [ebook])
      delay = ->(purchase) { create(:order, purchases: [purchase]).tap(&:schedule_review_reminder!) }

      delay.(printed)
      delay.(digital)
      jobs = OrderReviewReminderJob.jobs.map { Time.zone.at(_1["at"]).to_date }
      expect(jobs).to eq([ProductReview::REVIEW_REMINDER_PHYSICAL_DELAY.from_now.to_date, ProductReview::REVIEW_REMINDER_DELAY.from_now.to_date])
    end

    it "gives the seller the address and the buyer the shipping note" do
      printed = create(:purchase, link: product, seller: product.user, variant_attributes: [paperback], shipping_cents: 5_00, **address)
      digital = create(:purchase, link: product, seller: product.user, variant_attributes: [ebook])

      expect(ContactingCreatorMailer.notify(printed.id).body.encoded).to include("1 Main St")
      expect(ContactingCreatorMailer.notify(digital.id).body.encoded).to_not include("Shipping")
      notes = [printed, digital].map { ReceiptPresenter::ItemInfo.new(_1).props[:notes] }
      expect(notes).to eq([["Your order will ship shortly. The creator will notify you when your package is on its way."], []])
    end
  end

  describe "what a seller needs before switching it on" do
    let(:product) { create(:product, user: create(:user)) }
    let(:options) { [{ id: ebook.external_id, name: "Ebook", is_printed_edition: true }] }

    def save!(options)
      Product::VariantCategoryUpdaterService.new(product:, category_params: { id: category.external_id, title: "Version", options: }).perform
    end

    it "asks for the same standing as a physical product" do
      allow(product.user).to receive(:can_create_physical_products?).and_return(false)

      expect { save!(options) }.to raise_error(Link::LinkInvalid)
      expect(product.errors.full_messages.first).to include("can't sell printed editions or physical products yet")
      expect(ebook.reload.is_printed_edition?).to eq(false)

      allow(product.user).to receive(:can_create_physical_products?).and_return(true)
      save!(options)
      expect(ebook.reload.is_printed_edition?).to eq(true)
    end

    it "lets a seller who already sells one keep it" do
      allow(product.user).to receive(:can_create_physical_products?).and_return(false)

      save!([{ id: paperback.external_id, name: "Softcover", is_printed_edition: true }])
      expect(paperback.reload).to have_attributes(name: "Softcover", is_printed_edition?: true)
    end

    it "keeps a printed copy out of bundles from both sides" do
      allow(product.user).to receive(:can_create_physical_products?).and_return(true)
      bundle = create(:product, :bundle, user: product.user)
      row = build(:bundle_product, bundle:, product:, variant: paperback)
      expect(row).to_not be_valid
      expect(row.errors.full_messages.first).to include("printed edition can't be added to a bundle yet")

      row.variant = ebook
      row.save!
      expect { save!(options) }.to raise_error(Link::LinkInvalid)
      expect(product.errors.full_messages.first).to include("Remove \"#{ebook.name}\" from the bundle \"#{bundle.name}\" first")
      card = BundlePresenter.bundle_product(product:)
      expect(card[:has_printed_edition]).to eq(true)
      expect(card[:variants][:list].map { _1[:name] }).to eq(["Ebook"])
    end

    it "needs a country to ship to before the product goes live" do
      paperback
      expect { product.enforce_shipping_destinations_presence! }.to_not raise_error

      product.shipping_destinations.alive.each { _1.update!(deleted_at: Time.current) }
      expect { product.reload.enforce_shipping_destinations_presence! }.to raise_error(Link::LinkInvalid, "Your printed edition needs at least one country it can ship to.")
    end
  end
end
