# frozen_string_literal: true

require "spec_helper"

describe "Buying a copy that Lulu prints", type: :system, js: true do
  let(:product) { create(:product, user: create(:user_with_compliance_info), price_cents: 30_00, quantity_enabled: true) }
  let(:versions) { create(:variant_category, link: product, title: "Version") }
  let!(:ebook) { create(:variant, variant_category: versions, name: "Ebook") }
  let!(:paperback) { create(:variant, variant_category: versions, name: "Paperback", is_printed_edition: true) }

  before do
    MerchantAccount.find_or_create_by!(user_id: nil, charge_processor_id: StripeChargeProcessor.charge_processor_id) do |merchant_account|
      merchant_account.charge_processor_alive_at = Time.current
    end
    allow_any_instance_of(TaxjarApi).to receive(:calculate_tax_for_order).and_return("rate" => 0, "amount_to_collect" => 0, "breakdown" => {}, "jurisdictions" => {})
    %i[printed_editions lulu_printing].each { Feature.activate_user(_1, product.user) }
    product.shipping_destinations << create(:shipping_destination, country_code: "US", one_item_rate_cents: 5_00)
    create(:lulu_edition, :passed, base_variant: paperback)
  end

  it "charges Lulu's shipping and queues one print job for all copies" do
    visit product.long_url
    add_to_cart(product, option: "Paperback", quantity: 2)
    expect(page).to have_text("Lulu prints and ships #{product.name}, so it gets the name and shipping address on your order.")
    check_out(product, address: { city: "San Francisco" })

    purchase = Purchase.last
    expect(purchase).to have_attributes(purchase_state: "successful", price_cents: 67_67, shipping_cents: 7_67)
    print_job = purchase.lulu_print_jobs.sole
    expect(print_job).to have_attributes(status: LuluPrintJob::PENDING, base_variant: paperback, quantity: 2)
    expect(ProcessLuluPrintJobJob).to have_enqueued_sidekiq_job(print_job.id)
  end

  it "takes no money for a copy that doesn't pay for its printing, until the buyer removes the discount" do
    product.user.update!(display_offer_code_field: true)
    offer_code = create(:percentage_offer_code, user: product.user, products: [product], amount_percentage: 80)

    visit product.long_url
    add_to_cart(product, option: "Paperback")
    check_out(product, address: { city: "San Francisco" }, offer_code: offer_code.code, error: "We can't print and ship #{product.name} at this price. Remove the discount to buy the printed copy.")
    expect(Purchase.last).to have_attributes(purchase_state: "failed", stripe_transaction_id: nil)

    click_on "Back to checkout"
    expect(page).to have_current_path(checkout_path)
    find("[aria-label='Discount code']", text: offer_code.code).click
    check_out(product, address: { city: "San Francisco" })
    expect(Purchase.last.lulu_print_jobs.sole.quantity).to eq(1)
  end

  it "asks for no address and prints nothing when the buyer takes the ebook" do
    visit product.long_url
    add_to_cart(product, option: "Ebook")
    expect(page).to have_field("ZIP code")
    expect(page).to_not have_field("Street address")
    expect(page).to_not have_text("Lulu")
    check_out(product)

    expect(Purchase.last).to have_attributes(purchase_state: "successful", price_cents: 30_00, lulu_print_jobs: [])
  end
end
