# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"
require "shared_examples/creator_dashboard_page"

describe("Checkout form page", type: :system, js: true) do
  let(:seller) { create(:named_seller, recommendation_type: User::RecommendationType::OWN_PRODUCTS) }

  include_context "with switching account to user as admin for seller"

  it_behaves_like "creator dashboard page", "Checkout" do
    let(:path) { checkout_form_path }
  end

  describe "design" do
    it "gives the checkout page its own look, follows the store for the rest, and returns to the store's look" do
      Feature.activate_user(CheckoutDesign::FEATURE, seller)
      seller.seller_profile.update!(font: "Domine")
      product = create(:product, user: seller)

      visit checkout_form_path
      expect(page).to_not have_selector("[role=radiogroup][aria-label=Font]")
      check "Give checkout its own design"
      find("[role=radio]", text: "Roboto Mono").click
      find("[role=radio]", text: "Dark").click
      find("[role=radio]", text: "Square").click
      find("[role=radio]", text: "Small").click
      find("[role=radio]", text: "Compact").click
      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      expect(seller.reload.checkout_design).to eq(
        "enabled" => true,
        "font" => "Roboto Mono",
        "background_color" => "#000000",
        "highlight_color" => "#ffffff",
        "spacing" => "compact",
      )

      checkout_look = <<~JS
        (() => {
          const style = getComputedStyle(document.querySelector("[data-slot=checkout-page]"));
          return [style.fontFamily.split(",")[0].replaceAll('"', ""), ...["--spacing", "--radius"].map((name) => parseFloat(style.getPropertyValue(name)))];
        })()
      JS
      visit checkout_path(product: product.unique_permalink)
      expect(page).to have_button("Pay")
      expect(page.evaluate_script(checkout_look)).to eq(["Roboto Mono", 0.22, 0.25])
      expect(page.evaluate_script("getComputedStyle(document.body).backgroundColor")).to eq("rgb(0, 0, 0)")

      seller.seller_profile.update!(font: "Inter", border_radius: "large")
      visit checkout_path(product: product.unique_permalink)
      expect(page).to have_button("Pay")
      expect(page.evaluate_script(checkout_look)).to eq(["Roboto Mono", 0.22, 1.0])

      visit checkout_form_path
      uncheck "Give checkout its own design"
      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")

      visit checkout_path(product: product.unique_permalink)
      expect(page).to have_button("Pay")
      expect(page.evaluate_script(checkout_look)).to eq(["Inter", 0.25, 1.0])
    end
  end

  describe "discounts" do
    it "allows updating the visibility of the offer code field" do
      visit checkout_form_path
      choose "Only if a discount is available"
      in_preview do
        expect(page).to have_field("Discount code")
      end
      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      expect(seller.reload.display_offer_code_field).to eq(true)

      visit checkout_form_path
      choose "Never"
      in_preview do
        expect(page).to_not have_field("Discount code")
      end
      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      expect(seller.reload.display_offer_code_field).to eq(false)
    end
  end

  describe "custom fields" do
    it "allows managing custom fields" do
      visit checkout_form_path
      click_on "Add custom field"
      select "Checkbox", from: "Type of field"

      click_on "Save changes"
      expect(find_field("Label")["aria-invalid"]).to eq "true"
      expect(page).to have_alert(text: "Please complete all required fields.")

      fill_in "Label", with: "You should totally check this - out!"
      in_preview do
        expect(page).to have_unchecked_field("You should totally check this - out!")
      end
      check "Required"

      click_on "Save changes"
      expect(find_field("Label")["aria-invalid"]).to eq "false"
      expect(find_field("Products")["aria-invalid"]).to eq "true"
      expect(page).to have_alert(text: "Please complete all required fields.")

      check "All products"
      click_on "Save changes"
      expect(find_field("Products")["aria-invalid"]).to eq "false"
      expect(page).to have_alert(text: "Changes saved!")
      expect(seller.custom_fields.count).to eq(1)
      field = seller.custom_fields.last
      expect(field.name).to eq "You should totally check this - out!"
      expect(field.type).to eq "checkbox"
      expect(field.required).to eq true
      expect(field.global).to eq true

      visit checkout_form_path
      select "Terms", from: "Type of field"
      expect(page).to have_field "Terms URL", with: "You should totally check this - out!"
      click_on "Save changes"
      expect(find_field("Terms URL")["aria-invalid"]).to eq "true"

      fill_in "Terms URL", with: "https://www.gumroad.com"
      in_preview do
        expect(page).to have_unchecked_field("I accept")
      end
      click_on "Save changes"
      expect(find_field("Terms URL")["aria-invalid"]).to eq "false"
      expect(page).to have_alert(text: "Changes saved!")
      expect(field.reload.type).to eq "terms"
      expect(field.name).to eq "https://www.gumroad.com"

      visit checkout_form_path
      within_section "Custom fields", section_element: :section do
        click_on "Remove"
      end
      in_preview do
        expect(page).to_not have_field("I accept")
      end
      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      expect(page).to_not have_field("Type of field")
      expect(seller.custom_fields.count).to eq(0)
    end

    context "when a product is archived" do
      let(:product1) { create(:product, name: "Product 1", user: seller, price_cents: 1000, archived: true) }
      let(:product2) { create(:product, name: "Product 2", user: seller, price_cents: 500) }

      it "doens't include the product in the product list" do
        visit checkout_form_path
        click_on "Add custom field"

        find(:label, "Products").click
        expect(page).to have_combo_box "Products", options: ["Product 2"]
      end
    end
  end

  describe "more like this" do
    it "allows updating the recommendation type" do
      visit checkout_form_path
      in_preview do
        expect(page).to have_section("Customers who bought this item also bought")
        within_section("Customers who bought this item also bought") do
          expect(page).to have_section("A Sample Product")
        end
      end
      choose "Don't recommend any products"
      in_preview do
        expect(page).to_not have_section("Customers who bought this item also bought")
      end
      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      expect(seller.reload.recommendation_type).to eq(User::RecommendationType::NO_RECOMMENDATIONS)

      visit checkout_form_path
      choose "Recommend my products"
      in_preview do
        expect(page).to have_section("Customers who bought this item also bought")
        within_section("Customers who bought this item also bought") do
          expect(page).to have_section("A Sample Product")
        end
      end
      click_on "Save changes"
      wait_for_ajax
      expect(page).to have_alert(text: "Changes saved!")
      expect(seller.reload.recommendation_type).to eq(User::RecommendationType::OWN_PRODUCTS)

      choose "Recommend all products and earn a commission with Gumroad Affiliates"
      in_preview do
        expect(page).to have_section("Customers who bought this item also bought")
        within_section("Customers who bought this item also bought") do
          expect(page).to have_section("A Sample Product")
        end
      end
      click_on "Save changes"
      wait_for_ajax
      expect(page).to have_alert(text: "Changes saved!")
      expect(seller.reload.recommendation_type).to eq(User::RecommendationType::GUMROAD_AFFILIATES_PRODUCTS)

      choose "Recommend my products and products I'm an affiliate of"
      in_preview do
        expect(page).to have_section("Customers who bought this item also bought")
        within_section("Customers who bought this item also bought") do
          expect(page).to have_section("A Sample Product")
        end
      end
      click_on "Save changes"
      wait_for_ajax
      expect(page).to have_alert(text: "Changes saved!")
      expect(seller.reload.recommendation_type).to eq(User::RecommendationType::DIRECTLY_AFFILIATED_PRODUCTS)
    end

    it "allows ranking free products alongside paid ones once the feature is on" do
      visit checkout_form_path
      expect(page).to have_field("Recommend my products", checked: true)
      expect(page).to_not have_field("Rank my free products alongside paid ones")

      Feature.activate_user(:checkout_free_product_ranking, seller)
      visit checkout_form_path
      find_field("Rank my free products alongside paid ones", checked: false).check
      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      expect(seller.reload.recommend_free_products).to eq(true)

      visit checkout_form_path
      expect(page).to have_field("Rank my free products alongside paid ones", checked: true)
      choose "Don't recommend any products"
      expect(page).to_not have_field("Rank my free products alongside paid ones")
    end
  end

  describe "tipping" do
    it "allows updating the tipping setting" do
      visit checkout_form_path

      find_field("Allow customers to add tips to their orders", checked: false).check
      in_preview do
        expect(page).to have_text("Add a tip?")
        expect(page).to have_radio_button("No Tip", checked: true)
        expect(page).to have_radio_button("15%", checked: false)
        expect(page).to have_radio_button("20%", checked: false)
        expect(page).to have_radio_button("25%", checked: false)
        expect(page).to have_field("Custom tip", placeholder: "Custom tip")
      end
      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      expect(seller.reload.tipping_enabled).to eq(true)

      refresh
      in_preview do
        expect(page).to have_text("Add a tip?")
        expect(page).to have_radio_button("No Tip", checked: true)
        expect(page).to have_radio_button("15%", checked: false)
        expect(page).to have_radio_button("20%", checked: false)
        expect(page).to have_radio_button("25%", checked: false)
        expect(page).to have_field("Custom tip", placeholder: "Custom tip")
      end
      find_field("Allow customers to add tips to their orders", checked: true).uncheck
      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      expect(seller.reload.tipping_enabled).to eq(false)
    end
  end

  describe "taxes" do
    it "lets the seller include tax in the listed prices once the feature is on" do
      seller.update!(tax_inclusive_pricing_enabled: false)
      visit checkout_form_path
      expect(page).to_not have_field("Include tax in my prices")

      Feature.activate_user(TaxInclusivePricing::FEATURE, seller)
      visit checkout_form_path
      find_field("Include tax in my prices", checked: false).check
      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      expect(seller.reload.tax_inclusive_pricing_enabled).to eq(true)

      visit checkout_form_path
      expect(page).to have_field("Include tax in my prices", checked: true)
    end
  end

  describe "ACH payments" do
    it "allows updating the ACH Direct Debit setting" do
      visit checkout_form_path

      find_field("Allow customers to pay by bank account (ACH Direct Debit)", checked: false).check
      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      expect(seller.reload.ach_payments_enabled).to eq(true)

      refresh
      find_field("Allow customers to pay by bank account (ACH Direct Debit)", checked: true).uncheck
      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      expect(seller.reload.ach_payments_enabled).to eq(false)
    end
  end

  describe "payment method visibility" do
    it "allows switching Link and PayPal's card funding button off and back on" do
      visit checkout_form_path

      find_field("Offer Stripe Link at checkout", checked: true).uncheck
      find_field("Show PayPal's debit or credit card button", checked: true).uncheck
      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      expect(seller.reload.link_disabled).to eq(true)
      expect(seller.reload.paypal_card_funding_disabled).to eq(true)

      refresh
      find_field("Offer Stripe Link at checkout", checked: false).check
      find_field("Show PayPal's debit or credit card button", checked: false).check
      click_on "Save changes"
      expect(page).to have_alert(text: "Changes saved!")
      expect(seller.reload.link_disabled).to eq(false)
      expect(seller.reload.paypal_card_funding_disabled).to eq(false)
    end
  end

  describe "PayPal Connect" do
    context "when signed in as the seller (owner)" do
      before do
        logout
        login_as seller
        create(:user_compliance_info, user: seller)
      end

      it "shows the PayPal Connect section with a link to payout settings" do
        seller.update!(payment_address: "")

        visit checkout_form_path

        within_section "PayPal", match: :first do
          expect(page).to have_text("This is not how you receive payouts")
          expect(page).to have_link("payout settings", href: settings_payments_path)
          expect(page).to have_link("Connect with PayPal", inert: true)
        end
        expect(page).to have_text("You must set up how you receive payouts in your payout settings before you can connect a PayPal account.")
      end

      it "enables the connect button when the seller has payout information set up" do
        visit checkout_form_path

        expect(page).to have_link("Connect with PayPal", inert: false)
        expect(page).not_to have_text("You must set up how you receive payouts")
        expect(page).to have_text("Your fees depend on how buyers find your product:")
        expect(page).to have_selector("dt", text: "Direct sales")
        expect(page).to have_selector("dd", text: "10% + 50¢ Gumroad fee")
        expect(page).to have_selector("dt", text: "Discover sales")
        expect(page).to have_selector("dd", text: "30% Gumroad fee")
      end

      context "when the seller is in an unsupported country" do
        before do
          seller.alive_user_compliance_info.mark_deleted!
          create(:user_compliance_info, user: seller, country: "India")
        end

        it "does not show the PayPal Connect section" do
          visit checkout_form_path

          expect(page).not_to have_link("Connect with PayPal")
        end
      end
    end

    context "when signed in as a team admin" do
      it "shows the PayPal Connect section like the owner sees" do
        create(:user_compliance_info, user: seller)

        visit checkout_form_path

        # Team admins can manage payout settings (see
        # Settings::Payments::UserPolicy#update?), so they see the same
        # PayPal Connect section as the owner.
        expect(page).to have_link("Connect with PayPal")
      end
    end
  end

  describe "preview" do
    context "when the user has alive products" do
      let!(:product2) { create(:product, user: seller, name: "Product 2", created_at: 2.days.ago) }
      let!(:product1) { create(:product, user: seller, name: "Product 1", created_at: 1.day.ago) }

      it "displays the product that was created first" do
        visit checkout_form_path

        in_preview do
          expect(page).to have_selector("h4", text: "Product 1")
          within_cart_item "Product 1" do
            expect(page).to have_text("Seller")
            expect(page).to have_text("Qty: 1")
            expect(page).to have_text("US$1")
          end
        end
      end
    end

    context "when the user has no products" do
      it "displays a placeholder product" do
        visit checkout_form_path

        in_preview do
          within_cart_item "A Sample Product" do
            expect(page).to have_text("Gumroadian")
            expect(page).to have_text("Qty: 1")
            expect(page).to have_text("US$1")
          end
        end
      end
    end
  end
end
