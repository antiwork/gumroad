# frozen_string_literal: true

require "spec_helper"

describe "Custom HTML product page", type: :system, js: true do
  let(:seller) { create(:user) }
  let(:product) do
    create(
      :product,
      user: seller,
      quantity_enabled: true,
      custom_html: <<~HTML
        <main>
          <h1>Custom landing</h1>
          <button type="button" data-gumroad-action="buy" data-gumroad-quantity="2">Buy from iframe</button>
        </main>
      HTML
    )
  end

  before do
    Feature.activate_user(:custom_html_pages, seller)
  end

  it "navigates from the sandboxed landing iframe to checkout when the buy control is clicked" do
    visit short_link_path(product)

    expect(page).to have_selector("iframe#gumroad-landing-frame")
    within_frame(find("iframe#gumroad-landing-frame")) do
      expect(page).to have_text("Custom landing")
      click_on "Buy from iframe"
    end

    expect(page).to have_current_path(/^\/checkout/, wait: 10)
    within_cart_item(product.name) do
      expect(page).to have_text("Qty: 2")
    end
  end

  it "credits the affiliate in the page URL when the browser keeps no affiliate cookie" do
    affiliate = create(:direct_affiliate, seller:, products: [product], affiliate_basis_points: 1000)

    visit short_link_path(product, affiliate_id: affiliate.external_id_numeric)
    within_frame(find("iframe#gumroad-landing-frame")) do
      expect(page).to have_text("Custom landing")
      # The same as a browser that blocks cookies: nothing is left to send with the next request.
      page.driver.browser.manage.delete_all_cookies
      click_on "Buy from iframe"
    end

    expect(page).to have_current_path(/^\/checkout/, wait: 10)
    Timeout.timeout(10) { sleep 0.1 until Cart.alive.one? }
    expect(Cart.alive.sole.cart_products.sole).to have_attributes(product:, affiliate:)

    # The checkout link sets the cookie again in this browser, so drop it before paying too.
    page.driver.browser.manage.delete_cookie(CGI.escape(affiliate.cookie_key))
    check_out(product)
    expect(Purchase.successful.sole.affiliate).to eq(affiliate)
  end

  context "when a seller script reads sandbox-restricted storage on load" do
    let(:product) do
      create(
        :product,
        user: seller,
        custom_html: <<~HTML
          <main>
            <h1>Custom landing</h1>
            <div id="reveal-ls" style="display:none">localStorage reveal worked</div>
            <div id="reveal-ck" style="display:none">cookie reveal worked</div>
            <button type="button" data-gumroad-action="buy">Buy</button>
          </main>
          <script>
            if (localStorage.getItem("theme") !== "never") {
              document.getElementById("reveal-ls").style.display = "block";
            }
          </script>
          <script>
            var cookie = document.cookie;
            document.getElementById("reveal-ck").style.display = "block";
          </script>
        HTML
      )
    end

    it "reveals content gated behind localStorage and document.cookie instead of blanking" do
      visit short_link_path(product)

      within_frame(find("iframe#gumroad-landing-frame")) do
        expect(page).to have_text("localStorage reveal worked")
        expect(page).to have_text("cookie reveal worked")
      end
    end
  end
end
