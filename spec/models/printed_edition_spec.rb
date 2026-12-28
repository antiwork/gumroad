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

  before { Feature.activate_user(:printed_editions, product.user) }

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
    preorder_charge = purchase_of(paperback, preorder: Preorder.new, is_preorder_authorization: false)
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
end
