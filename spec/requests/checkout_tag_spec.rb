# frozen_string_literal: true

require "spec_helper"

describe "<gumroad-checkout> on the seller's site", type: :system, js: true do
  let(:product) { create(:product, user: create(:named_seller), price_cents: 0, price_range: "0+") }
  # Browsers keep files of `public` for an hour, so each run needs a page of its own.
  let(:site) { Rails.root.join("public", "checkout_tag_#{SecureRandom.hex}.html") }

  before do
    Feature.activate_user(:embedded_checkout, product.user)
    product.user.update!(embedded_checkout_sites: ["https://example.com"])
    site.write(<<~HTML)
      <!DOCTYPE html>
      <script src="/js/gumroad.js"></script>
      <gumroad-checkout product="#{product.long_url}?quantity=2&price=0&email=buyer@example.com">
        <a href="#{product.long_url}">Buy</a>
      </gumroad-checkout>
    HTML
  end

  after { site.delete }

  it "sells the product without leaving the page, and tells the page about the sale" do
    visit "/#{site.basename}"
    checkout = find("gumroad-checkout[ready]", wait: 30)
    execute_script("arguments[0].addEventListener('purchase', ({ detail }) => { window.sales = detail.sales; })", checkout)
    expect(evaluate_script("document.querySelector('a').checkVisibility()")).to be(false)

    within_frame(checkout.shadow_root.find(:css, "iframe")) do
      click_on "Get"
      expect(page).to have_text("We emailed the details to buyer@example.com")
    end
    sale = product.sales.successful.sole
    expect(sale).to have_attributes(email: "buyer@example.com", quantity: 2)
    expect(evaluate_script("window.sales")).to eq([{ "id" => sale.external_id, "permalink" => product.unique_permalink, "quantity" => 2 }])
  end
end
