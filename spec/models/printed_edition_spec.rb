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

  it "validates shipping without looking up a second exchange rate" do
    purchase = purchase_of(paperback, **address)
    product.update_columns(price_currency_type: "eur")
    purchase.send(:calculate_shipping, locked_rate: "0.5")
    expect_any_instance_of(ShippingDestination).not_to receive(:calculate_shipping_rate)

    purchase.send(:validate_shipping)

    expect(purchase.errors).to be_empty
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

  describe "a version that Lulu prints" do
    before do
      Feature.activate_user(:lulu_printing, product.user)
      product.shipping_destinations << create(:shipping_destination, country_code: "CA", one_item_rate_cents: 5_00)
      product.shipping_destinations << create(:shipping_destination, country_code: "DE", one_item_rate_cents: 5_00)
      allow_any_instance_of(TaxjarApi).to receive(:calculate_tax_for_order).and_return(
        "rate" => 0, "amount_to_collect" => 0, "breakdown" => {}, "jurisdictions" => {}
      )
    end

    let!(:edition) { create(:lulu_edition, :passed, base_variant: paperback) }

    def shipping_of(**attributes)
      purchase_of(paperback, **address, **attributes).tap { _1.send(:calculate_shipping) }.shipping_cents
    end

    def errors_of(purchase) = purchase.tap { _1.send(:validate_shipping) }.errors.full_messages

    it "charges Lulu's rate in place of the seller's" do
      expect([shipping_of, shipping_of(quantity: 2)]).to eq([629, 767])
      expect(shipping_of(state: "AK", zip_code: "99501")).to eq(823)
      expect(shipping_of(country: "Canada", state: "ON", zip_code: "M5V 2T6")).to eq(1302)
    end

    it "refuses two printed versions when checkout can quote only one" do
      extra = create(:variant, variant_category: create(:variant_category, link: product), is_printed_edition: true)
      create(:lulu_edition, :passed, base_variant: extra)
      purchase = purchase_of(paperback, **address, variant_attributes: [paperback, extra])

      expect(product.shipping_cents_to("US", quantity: 1, printed_edition: true, versions: [paperback, extra])).to be_nil
      expect(errors_of(purchase)).to eq(["Choose one printed version of this product."])
    end

    it "charges it in US dollars for a product in another currency" do
      product.update_columns(price_currency_type: "eur")

      expect(product.reload.shipping_cents_to("US", quantity: 1, printed_edition: true, rate: "0.5", versions: [paperback])).to eq(629)
    end

    it "charges the seller's rate when Lulu does not print the version" do
      Feature.deactivate_user(:lulu_printing, product.user)
      expect(shipping_of).to eq(500)

      Feature.activate_user(:lulu_printing, product.user)
      hardcover = create(:variant, variant_category: category, name: "Hardcover", is_printed_edition: true)
      own = purchase_of(hardcover, **address)
      own.send(:calculate_shipping)
      expect(own.shipping_cents).to eq(500)
    end

    it "ships only where both the seller and Lulu ship" do
      expect(paperback.to_option).to include(printed_by_lulu: true, shippable_country_codes: match_array(%w[US CA]))
      expect(ebook.to_option.keys & %i[printed_by_lulu shippable_country_codes]).to be_empty
      expect(product.shippable_country_codes).to match_array(%w[US CA DE])

      expect(errors_of(purchase_of(paperback, **address))).to eq([])
      ["Germany", "United Kingdom"].each do |country|
        expect(errors_of(purchase_of(paperback, **address, country:))).to eq(["The creator cannot ship the product to the country you have selected."])
      end
    end

    it "refuses a US territory" do
      expect(errors_of(purchase_of(paperback, **address, state: "PR", zip_code: "00901"))).to eq(["#{product.name} can't ship to this ZIP code. Try a different shipping address."])
    end

    it "refuses more copies than Lulu mails in one parcel" do
      purchase = purchase_of(paperback, **address, quantity: 3)

      expect(errors_of(purchase)).to eq(["Too many copies of #{product.name} to ship in one order. Please lower the quantity to 2."])
      expect(purchase.error_code).to eq(PurchaseErrorCode::INVALID_QUANTITY)
    end

    it "refuses a new sale without rates, but not the recipient's half of a gift that was paid" do
      edition.update!(shipping_cents_by_destination: nil)

      expect(errors_of(purchase_of(paperback, **address))).to eq(["The creator cannot ship the product to the country you have selected."])
      expect(errors_of(purchase_of(paperback, **address, is_gift_receiver_purchase: true))).to eq([])
      expect { product.enforce_shipping_destinations_presence! }.to_not raise_error
    end

    it "charges Lulu's rate for all its copies in a bundle, and narrows where the bundle ships" do
      bundle = create(:product, :bundle, user: product.user, price_cents: 5_000)
      bundle.bundle_products.each(&:mark_deleted!)
      create(:bundle_product, bundle:, product:, variant: paperback, quantity: 2)
      bundle.reload

      expect(bundle.shipping_cents_to("US", quantity: 1, printed_edition: true, zip_code: "99501")).to eq(983)
      expect(bundle.shipping_cents_to("US", quantity: 2, printed_edition: true)).to be_nil
      expect(bundle.ships_to?("DE", printed_edition: true)).to eq(false)
      expect(bundle.buyer_country_codes).to match_array(%w[US CA])
      expect(bundle.shippable_country_codes).to match_array(%w[US CA DE])
      props = CheckoutPresenter.new(logged_in_user: nil, ip: nil).checkout_product(bundle, bundle.cart_item({}), {})[:product]
      expect(props[:shippable_country_codes]).to match_array(%w[US CA])
    end

    it "does not offer a country where one bundle has more copies than Lulu mails in one parcel" do
      edition.update!(shipping_cents_by_destination: edition.shipping_cents_by_destination.merge("CA" => [1302, 1535, 1768]))
      bundle = create(:product, :bundle, user: product.user, price_cents: 5_000)
      bundle.bundle_products.each(&:mark_deleted!)
      create(:bundle_product, bundle:, product:, variant: paperback, quantity: 3)
      bundle.reload

      expect(bundle.buyer_country_codes).to eq(%w[CA])
      sale = build(:purchase, link: bundle, seller: bundle.user, **address)
      expect(errors_of(sale)).to eq(["The creator cannot ship the product to the country you have selected."])
    end

    it "keeps a bundle that was sold shipping where it was sold" do
      bundle = create(:product, :bundle, user: product.user, price_cents: 5_000)
      bundle.bundle_products.each(&:mark_deleted!)
      create(:bundle_product, bundle:, product:, variant: paperback)
      bundle.reload
      edition.update!(shipping_cents_by_destination: nil)
      sale = ->(**attributes) { build(:purchase, link: bundle, seller: bundle.user, **address, **attributes) }

      expect(errors_of(sale.call)).to eq(["The creator cannot ship the product to the country you have selected."])
      expect(errors_of(sale.call(is_gift_receiver_purchase: true))).to eq([])
      codes = ->(**options) { CheckoutPresenter.new(logged_in_user: nil, ip: nil).send(:product_common, bundle, recommended_by: nil, **options)[:shippable_country_codes] }
      expect(codes.call).to eq([])
      expect(codes.call(restrict_shipping_countries: false)).to match_array(%w[US CA DE])
    end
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
      expect(shipping.(printed)[:tracking]).to include(shipped: false)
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

    it "can switch on a version that a bundle already sells" do
      allow(product.user).to receive(:can_create_physical_products?).and_return(true)
      create(:bundle_product, bundle: create(:product, :bundle, user: product.user), product:, variant: ebook)

      save!(options)
      expect(ebook.reload.is_printed_edition?).to eq(true)
    end

    it "needs a country to ship to before the product goes live" do
      paperback
      expect { product.enforce_shipping_destinations_presence! }.to_not raise_error

      product.shipping_destinations.alive.each { _1.update!(deleted_at: Time.current) }
      expect { product.reload.enforce_shipping_destinations_presence! }.to raise_error(Link::LinkInvalid, "Your printed edition needs at least one country it can ship to.")
    end
  end

  describe "in a bundle" do
    let(:other_book) { create(:product, user: product.user, name: "Second book") }
    let(:hardcover) { create(:variant, variant_category: create(:variant_category, link: other_book), name: "Hardcover", is_printed_edition: true) }
    let(:download) { create(:product, user: product.user, name: "Workbook") }
    let(:bundle) { create(:product, user: product.user, is_bundle: true, native_type: "bundle", price_cents: 40_00) }

    def include_in_bundle(*versions)
      versions.each { create(:bundle_product, bundle:, product: _1.try(:link) || _1, variant: (_1 if _1.is_a?(BaseVariant))) }
      bundle.reload
    end

    def bundle_purchase(**attributes)
      build(:purchase, link: bundle, seller: product.user, is_bundle_purchase: true, **address, **attributes)
    end

    def tax_on(link, country, printed: true)
      SalesTaxCalculator.new(product: link, price_cents: 10_00, buyer_location: { country: }, printed_edition: printed).calculate.tax_cents.to_i
    end

    before do
      other_book.shipping_destinations << create(:shipping_destination, country_code: "US", one_item_rate_cents: 7_00, multiple_items_rate_cents: 1_00)
    end

    it "needs an address only while a printed copy is inside" do
      include_in_bundle(ebook, download)
      expect(bundle_purchase(**address.transform_values { nil })).to be_valid

      bundle.bundle_products.find_by(product:).update!(variant: paperback)
      printed = bundle_purchase(**address.transform_values { nil })
      expect(printed).to_not be_valid
      expect(printed.errors.attribute_names).to include(:street_address, :city, :zip_code)

      Feature.deactivate_user(:printed_editions, product.user)
      expect(Purchase.new(link: bundle.reload).require_shipping?).to eq(false)
    end

    it "charges each printed product's own rate for every copy" do
      include_in_bundle(paperback, hardcover, download)
      bundle.bundle_products.find_by(product:).update!(quantity: 2)
      purchase = bundle_purchase(quantity: 3)
      purchase.send(:calculate_shipping)

      # Paperback: 6 copies, 5 + 5 x 2. Hardcover: 3 copies, 7 + 2 x 1.
      expect(purchase.shipping_cents).to eq(15_00 + 9_00)
    end

    it "converts a rate from the currency of the product it belongs to" do
      include_in_bundle(paperback, hardcover)
      [bundle, product].each { _1.update_columns(price_currency_type: "gbp") }
      other_book.update_columns(price_currency_type: "eur")
      allow_any_instance_of(CurrencyHelper).to receive(:get_rate).with("eur").and_return("0.5")

      # GBP 5 at the rate checkout locked for the bundle, and EUR 7 at the euro's own rate.
      expect(bundle.reload.shipping_cents_to("US", quantity: 1, printed_edition: true, rate: "0.8")).to eq(6_25 + 14_00)
    end

    it "sells only to a country that every printed copy ships to" do
      product.shipping_destinations << create(:shipping_destination, country_code: "DE")
      include_in_bundle(paperback, hardcover)
      purchase = bundle_purchase(country: "Germany")
      purchase.send(:validate_shipping)

      expect(purchase.errors.full_messages).to eq(["The creator cannot ship the product to the country you have selected."])
      expect(product.shippable_country_codes).to match_array(%w[US DE])
      expect(bundle.shippable_country_codes).to eq(["US"])
      expect { bundle.enforce_shipping_destinations_presence! }.to_not raise_error
    end

    it "can't go live, or be saved live, when the printed copies share no country" do
      other_book.shipping_destinations.alive.each { _1.update!(country_code: "CA") }
      include_in_bundle(paperback)
      message = "Your bundle needs a country that every printed edition in it can ship to. Add it in each product's shipping settings."
      products = [paperback, hardcover].map.with_index { |version, position| { product_id: version.link.external_id, variant_id: version.external_id, quantity: 1, position: } }

      expect { Bundle::UpdateProductsService.new(bundle:, products:).perform }.to raise_error(Link::LinkInvalid, message)
      expect(bundle.reload.shippable_country_codes).to eq([])
      expect { bundle.enforce_shipping_destinations_presence! }.to raise_error(Link::LinkInvalid, message)
    end

    it "names the supported countries when the printed copies share only another country" do
      Feature.activate(Product::Shipping::SUPPORTED_COUNTRIES_FEATURE)
      [product, other_book].each { |book| book.shipping_destinations.alive.each { _1.update!(country_code: "DE") } }
      include_in_bundle(paperback, hardcover)

      expect { bundle.enforce_shipping_destinations_presence! }
        .to raise_error(Link::LinkInvalid, "Your bundle needs a country that every printed edition in it can ship to: the United States, Canada, or the United Kingdom. Add it in each product's shipping settings.")
    end

    it "rejects a change that leaves a published bundle with no shared destination" do
      include_in_bundle(paperback, hardcover)
      expect(bundle.shippable_country_codes).to eq(["US"])

      product.shipping_destinations.alive.sole.update!(country_code: "CA")
      expect { product.enforce_bundle_shipping_destinations! }.to raise_error(Link::LinkInvalid, /every printed edition/)
      bundle.unpublish!
      expect { product.enforce_bundle_shipping_destinations! }.to_not raise_error
    end

    it "tells checkout to ask for an address and where the bundle ships" do
      include_in_bundle(paperback, download)
      props = -> { CheckoutPresenter.new(logged_in_user: nil, ip: nil).checkout_product(bundle.reload, bundle.cart_item({}), {})[:product] }
      expect(props.call).to include(require_shipping: true, shippable_country_codes: ["US"], ships_nowhere: false)

      product.shipping_destinations.alive.each { _1.update!(deleted_at: Time.current) }
      expect(props.call).to include(require_shipping: true, shippable_country_codes: [], ships_nowhere: true)

      bundle.bundle_products.find_by(product:).update!(variant: ebook)
      expect(props.call).to include(require_shipping: false, ships_nowhere: false)
    end

    it "does not ask the buyer to give up the 14 days they have for a printed copy" do
      Feature.activate_user(:no_refund_withdrawal_consent, product.user)
      allow(bundle).to receive(:no_refunds_allowed?).and_return(true)
      include_in_bundle(ebook, download)
      expect(bundle.requires_withdrawal_consent?).to eq(true)

      bundle.bundle_products.find_by(product:).update!(variant: paperback)
      expect(bundle.requires_withdrawal_consent?).to eq(false)
    end

    it "keeps the taxes on the digital part, and drops them when everything is printed" do
      %w[DE GB KR].each { create(:zip_tax_rate, country: _1, state: nil, zip_code: nil, combined_rate: 0.20, is_seller_responsible: false) }
      Feature.activate(:collect_tax_kr)
      include_in_bundle(paperback, download)
      expect(%w[DE GB KR].map { tax_on(bundle, _1) }).to eq([2_00, 2_00, 2_00])

      bundle.bundle_products.find_by(product: download).mark_deleted!
      expect(%w[DE GB KR].map { tax_on(bundle, _1) }).to eq([0, 2_00, 0])
    end

    it "charges the digital-only tax of a mixed bundle on the sale itself" do
      create(:zip_tax_rate, country: "KR", state: nil, zip_code: nil, combined_rate: 0.10, is_seller_responsible: false)
      Feature.activate(:collect_tax_kr)
      include_in_bundle(paperback, download)
      purchase = bundle_purchase(country: "South Korea", price_cents: 40_00, shipping_cents: 0)
      purchase.send(:calculate_taxes)
      expect(purchase.gumroad_tax_cents).to eq(4_00)
    end

    context "when it is sold" do
      let(:sale) do
        [product, other_book].each { |book| book.shipping_destinations.alive.each { _1.update!(one_item_rate_cents: 0, multiple_items_rate_cents: 0) } }
        include_in_bundle(paperback, download)
        bundle.update!(price_cents: 0)
        purchase, error = Purchase::CreateService.new(
          product: bundle,
          params: {
            bundle_products: bundle.bundle_products.alive.map { { product_id: _1.product.external_id, variant_id: _1.variant&.external_id, quantity: 1, custom_fields: [] } },
            purchase: {
              email: "reader@example.com", quantity: 1, perceived_price_cents: 0,
              ip_address: "0.0.0.0", session_id: "a1b2", browser_guid: SecureRandom.uuid, is_mobile: false,
              **address.merge(country: "US")
            },
          },
        ).perform
        expect(error).to eq(nil)
        purchase.reload
      end

      it "is one parcel, on the bundle's own purchase" do
        expect(sale).to be_successful
        expect(sale).to have_attributes(is_printed_edition_purchase?: true, street_address: "1 Main St", country: "United States")
        expect(sale.shipment).to be_persisted
        expect(sale.product_purchases.map { [_1.link, _1.printed_edition?, _1.shipment] }).to match_array([[product, false, nil], [download, false, nil]])

        seller_context = SellerContext.new(user: product.user, seller: product.user)
        expect(Audience::PurchasePolicy.new(seller_context, sale).mark_as_shipped?).to eq(true)
        expect(CustomerPresenter.new(purchase: sale).customer(pundit_user: seller_context)[:shipping][:tracking]).to include(shipped: false)
      end

      it "tells the buyer about the parcel next to the printed copy only" do
        notes = sale.product_purchases.to_h { [_1.link, ReceiptPresenter::ItemInfo.new(_1).props[:notes]] }

        expect(notes[product]).to eq(["Your order will ship shortly. The creator will notify you when your package is on its way."])
        expect(notes[download]).to eq([])
      end

      it "keeps the shipping note on an existing receipt after printed editions are disabled" do
        item = sale.product_purchases.find_by!(link: product)
        notes = ReceiptPresenter::ItemInfo.new(item).props[:notes]
        expect(notes).to be_present

        Feature.deactivate_user(:printed_editions, product.user)
        expect(ReceiptPresenter::ItemInfo.new(item.reload).props[:notes]).to eq(notes)
      end

      it "keeps what checkout decided when the seller changes the bundle later" do
        sale
        bundle.bundle_products.find_by(product:).update!(variant: ebook)

        expect(Purchase.find(sale.id).require_shipping?).to eq(true)
      end
    end

    it "gives a printed copy added later to new buyers only" do
      include_in_bundle(download)
      earlier = create(:purchase, link: bundle, seller: product.user, is_bundle_purchase: true)
      earlier.create_artifacts_and_send_receipt!
      include_in_bundle(paperback, create(:product, user: product.user, name: "Audio"))

      Purchase::UpdateBundlePurchaseContentService.new(earlier).perform
      expect(earlier.reload.product_purchases.map { _1.link.name }).to match_array(%w[Workbook Audio])
    end

    it "does not grant earlier buyers a printed version while the feature is off" do
      include_in_bundle(download)
      earlier = create(:purchase, link: bundle, seller: product.user, is_bundle_purchase: true)
      earlier.create_artifacts_and_send_receipt!
      include_in_bundle(paperback)

      Feature.deactivate_user(:printed_editions, product.user)
      Purchase::UpdateBundlePurchaseContentService.new(earlier).perform

      expect(earlier.reload.product_purchases.pluck(:link_id)).to eq([download.id])
    end

    it "lets the seller choose the printed version but does not choose it for them" do
      paperback
      ebook
      variants = BundlePresenter.bundle_product(product:)[:variants]

      expect(variants[:selected_id]).to eq(ebook.external_id)
      expect(variants[:list].map { [_1[:name], _1[:is_printed_edition]] }).to eq([["Paperback", true], ["Ebook", nil]])
    end
  end
end
