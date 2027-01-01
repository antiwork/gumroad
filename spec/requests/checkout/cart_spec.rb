# frozen_string_literal: true

require "spec_helper"

describe "Checkout cart", :js, type: :system do
  def poll_until(timeout: 60)
    Timeout.timeout(timeout) do
      sleep 0.1 until yield
    end
  end

  before do
    @product = create(:product, price_cents: 1000, quantity_enabled: true)
    @pwyw_product = create(:product, price_cents: 1000, customizable_price: true, thumbnail: create(:thumbnail))
    @versioned_product = create(:product_with_digital_versions, thumbnail: create(:thumbnail))
    @membership_product = create(:membership_product_with_preset_tiered_pricing, recurrence_price_values: [
                                   {
                                     "monthly": { enabled: true, price_cents: 2_00 },
                                     "yearly": { enabled: true, price_cents: 4_00 }
                                   },
                                   {
                                     "monthly": { enabled: true, price_cents: 5_00 },
                                     "yearly": { enabled: true, price_cents: 10_00 }
                                   }
                                 ])
    @rental_product = create(:product, purchase_type: "buy_and_rent", price_cents: 500, rental_price_cents: 300)
  end

  describe "edit popover" do
    it "updates the option" do
      @variant1 = @versioned_product.variant_categories.first.variants.first
      @variant2 = @versioned_product.variant_categories.first.variants.second
      @variant2.update!(price_difference_cents: 100)

      visit @versioned_product.long_url
      add_to_cart(@versioned_product, option: @variant1.name)
      within_cart_item(@versioned_product.name) do
        expect(page).to have_link(@versioned_product.name, href: @versioned_product.long_url)
        expect(page).to have_selector("a[href='#{@versioned_product.long_url}'] > img[src='#{@versioned_product.thumbnail.url}']")
        expect(page).to have_text("US$1")
        select_disclosure "Edit" do
          choose @variant2.name
          click_on "Save changes"
        end
      end
      within_cart_item(@versioned_product.name) do
        expect(page).to have_link(@versioned_product.name, href: @versioned_product.long_url)
        expect(page).to have_selector("a[href='#{@versioned_product.long_url}'] > img[src='#{@versioned_product.thumbnail.url}']")
        expect(page).to have_text("US$2")
        expect(page).to have_text("Version: #{@variant2.name}")
      end

      visit @versioned_product.long_url
      add_to_cart(@versioned_product, option: @variant1.name)
      within_cart_item(@versioned_product.name) do
        select_disclosure "Edit" do
          choose @variant2.name
          click_on "Save changes"
        end
        expect(page).to have_alert(text: "You already have this item in your cart.")
        choose @variant1.name
        expect(page).to_not have_alert
      end
      check_out(@versioned_product, cart_item_count: 2)
    end

    it "updates the recurrence" do
      visit @membership_product.long_url
      add_to_cart(@membership_product, recurrence: "Yearly", option: @membership_product.variant_categories.first.variants.first.name)
      within_cart_item(@membership_product.name) do
        expect(page).to have_link(@membership_product.name, href: @membership_product.long_url)
        expect(page).to have_selector("a[href='#{@membership_product.long_url}'] > img")
        expect(page).to have_text("US$4 Yearly", normalize_ws: true)
        select_disclosure "Edit" do
          select "Monthly", from: "Recurrence"
          click_on "Save changes"
        end
      end
      within_cart_item(@membership_product.name) do
        expect(page).to have_link(@membership_product.name, href: @membership_product.long_url)
        expect(page).to have_text("US$2 Monthly", normalize_ws: true)
      end
      check_out(@membership_product)
    end

    it "replaces a membership line when a direct link brings a different tier and recurrence" do
      first_tier, second_tier = @membership_product.variant_categories.first.variants.alive.to_a

      visit "#{@membership_product.long_url}?option=#{first_tier.external_id}&recurrence=yearly&wanted=true"
      within_cart_item(@membership_product.name) { expect(page).to have_text("US$4 Yearly", normalize_ws: true) }
      poll_until { Cart.alive.sole.alive_cart_products.sole.option == first_tier }

      visit "#{@membership_product.long_url}?option=#{second_tier.external_id}&recurrence=monthly&wanted=true"
      within_cart_item(@membership_product.name) do
        expect(page).to have_text("US$5 Monthly", normalize_ws: true)
        expect(page).to have_text("Tier: #{second_tier.name}")
      end
      expect(page).to have_selector("[role=listitem] h4", text: @membership_product.name, count: 1)
      poll_until { Cart.alive.sole.alive_cart_products.sole.option == second_tier }
      expect(Cart.alive.sole.alive_cart_products.sole.recurrence).to eq("monthly")

      check_out(@membership_product)
    end

    def edit_and_remove_boxes
      %w[Edit Remove].map do |label|
        find_button(label).evaluate_script("(({ top, width, height }) => ({ top, width, height }))(this.getBoundingClientRect())")
      end
    end

    it "renders Edit at the same size as Remove, on the same line" do
      visit @membership_product.long_url
      add_to_cart(@membership_product, recurrence: "Yearly", option: @membership_product.variant_categories.first.variants.first.name)
      within_cart_item(@membership_product.name) do
        edit, remove = edit_and_remove_boxes
        expect(edit).to eq(remove)
      end
    end

    it "renders Edit at the same size as Remove on a phone", :mobile_view do
      visit @membership_product.long_url
      add_to_cart(@membership_product, recurrence: "Yearly", option: @membership_product.variant_categories.first.variants.first.name)
      within_cart_item(@membership_product.name) do
        edit, remove = edit_and_remove_boxes
        expect(edit).to eq(remove)
      end
    end

    describe "renewal reminder notice" do
      before do
        Feature.activate_user(:membership_renewal_reminders, @membership_product.user)
      end

      def box(node)
        node.evaluate_script("(({ left, right, top, bottom }) => ({ left, right, top, bottom }))(this.getBoundingClientRect())")
      end

      # The notice is its own line under the row: it starts at the thumbnail's left
      # edge, ends at the price's right edge and sits below Edit and Remove.
      def expect_notice_across_the_line
        notice = box(find("span", text: "We'll email you a reminder 30 days and 7 days before each renewal.", exact_text: true))
        expect(notice["top"]).to be >= box(find_button("Remove"))["bottom"]
        expect(notice["left"]).to be_within(1).of(box(find("figure"))["left"])
        expect(notice["right"]).to be_within(1).of(box(find("[aria-label='Price']"))["right"])
      end

      it "spans the line below Edit and Remove" do
        visit @membership_product.long_url
        add_to_cart(@membership_product, recurrence: "Yearly", option: @membership_product.variant_categories.first.variants.first.name)
        within_cart_item(@membership_product.name) { expect_notice_across_the_line }
      end

      it "spans the line below Edit and Remove on a phone", :mobile_view do
        visit @membership_product.long_url
        add_to_cart(@membership_product, recurrence: "Yearly", option: @membership_product.variant_categories.first.variants.first.name)
        within_cart_item(@membership_product.name) { expect_notice_across_the_line }
      end
    end

    it "updates the quantity" do
      visit @product.long_url
      add_to_cart(@product)
      within_cart_item(@product.name) do
        expect(page).to have_link(@product.name, href: @product.long_url)
        expect(page).to have_selector("a[href='#{@product.long_url}'] > img")
        expect(page).to have_text("US$10")
        select_disclosure "Edit" do
          fill_in "Quantity", with: 4
          click_on "Save changes"
        end
      end
      within_cart_item(@product.name) do
        expect(page).to have_link(@product.name, href: @product.long_url)
        expect(page).to have_text("US$40")
        expect(page).to have_text("Qty: 4")
      end
      check_out(@product)
    end

    it "updates the PWYW price" do
      visit @pwyw_product.long_url
      add_to_cart(@pwyw_product, pwyw_price: 10)
      within_cart_item(@pwyw_product.name) do
        expect(page).to have_link(@pwyw_product.name, href: @pwyw_product.long_url)
        expect(page).to have_selector("a[href='#{@pwyw_product.long_url}'] > img[src='#{@pwyw_product.thumbnail.url}']")
        expect(page).to have_text("US$10")
        select_disclosure "Edit" do
          fill_in "Name a fair price", with: "5"
          click_on "Save changes"
          expect(find_field("Name a fair price")["aria-invalid"]).to eq("true")
          fill_in "Name a fair price", with: "20"
          click_on "Save changes"
        end
      end
      within_cart_item(@pwyw_product.name) do
        expect(page).to have_link(@pwyw_product.name, href: @pwyw_product.long_url)
        expect(page).to have_selector("a[href='#{@pwyw_product.long_url}'] > img[src='#{@pwyw_product.thumbnail.url}']")
        expect(page).to have_text("US$20")
      end
      check_out(@pwyw_product)
    end

    it "updates the rental" do
      visit @rental_product.long_url
      add_to_cart(@rental_product)
      within_cart_item(@rental_product.name) do
        expect(page).to have_link(@rental_product.name, href: @rental_product.long_url)
        expect(page).to have_selector("a[href='#{@rental_product.long_url}'] > img")
        expect(page).to have_text("US$5")
        select_disclosure "Edit" do
          choose "Rent"
          click_on "Save changes"
        end
      end
      within_cart_item(@rental_product.name) do
        expect(page).to have_link(@rental_product.name, href: @rental_product.long_url)
        expect(page).to have_text("US$3")
      end
      check_out(@rental_product)
    end

    describe "cart persistence" do
      context "when adding a product with a discount code" do
        let(:offer_code) { create(:percentage_offer_code, code: "get-it-for-free", amount_percentage: 100, products: [@product], user: @product.user) }

        it "calculates the discount and adds it to the cart" do
          buyer = create(:user)
          cart = create(:cart, user: buyer)

          login_as buyer
          visit "#{@product.long_url}/#{offer_code.code}"

          add_to_cart(@product, offer_code:)

          # Wait for the discount to be successfully verified - the card form will be removed when the product is free
          expect(page).to have_text("Discounts get-it-for-free -US$10", normalize_ws: true)
          expect(page).not_to have_selector(:fieldset, "Card information")

          # The cart save is debounced, so it can land after the page shows the discount.
          poll_until { cart.reload.discount_codes.present? }
          expect(cart.discount_codes).to eq([{ "code" => "get-it-for-free", "fromUrl" => true }])
        end
      end

      it "persists the cart for a logged-in user and creates a different cart for the guest user on logout" do
        buyer = create(:user)
        login_as buyer
        visit @product.long_url
        add_to_cart(@product)
        poll_until { buyer.reload.alive_cart.present? }
        user_cart = Cart.alive.sole
        expect(user_cart.user).to eq(buyer)
        expect(user_cart.alive_cart_products.sole.product_id).to eq(@product.id)
        check_out(@product, logged_in_user: buyer, email: buyer.email)
        expect(user_cart.reload).to be_deleted
        expect(user_cart.email).to eq(buyer.email)
        expect(user_cart.order_id).to eq(Order.last.id)

        click_on "Back to Library"
        toggle_disclosure buyer.username
        click_on "Logout"
        expect(page).to have_content("Log in")

        visit @membership_product.long_url
        add_to_cart(@membership_product, recurrence: "Yearly", option: @membership_product.variants.first.name)
        poll_until { Cart.alive.where(user: nil).count == 1 }
        guest_cart = Cart.alive.where(user: nil).sole
        expect(guest_cart).to be_alive
        expect(guest_cart.user).to be_nil
        expect(guest_cart.alive_cart_products.sole.product_id).to eq(@membership_product.id)
        check_out(@membership_product)
        expect(guest_cart.reload).to be_deleted
        expect(guest_cart.email).to eq("test@gumroad.com")
        expect(guest_cart.order_id).to eq(Order.last.id)
      end

      it "creates and updates a cart during checkout for a logged-in user" do
        buyer = create(:user)
        login_as buyer
        visit @membership_product.long_url

        add_to_cart(@membership_product, recurrence: "Yearly", option: @membership_product.variant_categories.first.variants.first.name)

        poll_until { buyer.reload.alive_cart.present? && buyer.alive_cart.cart_products.exists? }

        cart = buyer.alive_cart
        cart_product = cart.cart_products.sole

        expect(cart_product).to have_attributes(
          product: @membership_product,
          recurrence: BasePrice::Recurrence::YEARLY,
          option: @membership_product.variant_categories.first.variants.first
        )

        within_cart_item(@membership_product.name) do
          select_disclosure "Edit" do
            select "Monthly", from: "Recurrence"
            choose @membership_product.variants.second.name
            click_on "Save changes"
          end
        end

        poll_until { cart_product.reload.deleted? }

        new_cart_product = cart.cart_products.alive.sole

        expect(new_cart_product.reload).to have_attributes(
          recurrence: BasePrice::Recurrence::MONTHLY,
          option: @membership_product.variants.second
        )

        visit @product.long_url
        add_to_cart(@product)

        poll_until { cart.cart_products.alive.count == 2 }
        expect(cart.cart_products.alive.first.product).to eq @membership_product
        expect(cart.cart_products.alive.second.product).to eq @product

        check_out(@product, logged_in_user: buyer)

        expect(cart.reload).to be_deleted
        visit checkout_path
        expect(page).to_not have_cart_item(@membership_product.name)
        expect(page).to_not have_cart_item(@product.name)
      end

      it "creates a new cart with the failed item when an item fails after checkout" do
        buyer = create(:user)
        login_as buyer
        visit @membership_product.long_url

        add_to_cart(@membership_product, recurrence: "Yearly", option: @membership_product.variants.first.name)

        visit @product.long_url
        add_to_cart(@product)

        check_out(@product, logged_in_user: buyer, error: "The price just changed! Refresh the page for the updated price.") do
          @product.update!(price_cents: 100_00)
        end
        expect(page).to have_link("View content")

        poll_until { buyer.carts.count == 2 }

        expect(buyer.alive_cart.cart_products.sole.product).to eq @product

        refresh

        within_cart_item(@product.name) do
          expect(page).to have_text("US$100")
        end
      end

      it "merges the guest cart with the user's cart on login" do
        buyer = create(:user)
        buyer_cart = create(:cart, user: buyer, browser_guid: "old-browser-guid", email: "john@example.com")
        create(:cart_product, cart: buyer_cart, product: @product)

        visit @membership_product.long_url
        add_to_cart(@membership_product, recurrence: "Yearly", option: @membership_product.variants.first.name)
        poll_until { Cart.alive.count == 2 }
        guest_cart = Cart.alive.last
        expect(guest_cart.user).to be_nil
        expect(guest_cart.alive_cart_products.count).to eq(1)

        visit login_path
        fill_in "Email", with: buyer.email
        fill_in "Password", with: buyer.password
        click_on "Login"
        wait_for_ajax
        expect(page).to_not have_current_path(login_path)
        expect(buyer_cart.reload).to be_alive
        expect(guest_cart.reload).to be_deleted
        expect(buyer_cart.alive_cart_products.pluck(:product_id, :option_id)).to eq([[@product.id, nil], [@membership_product.id, @membership_product.variants.first.id]])
        expect(buyer_cart.browser_guid).to_not eq("old-browser-guid")
        expect(buyer_cart.browser_guid).to eq(guest_cart.browser_guid)
      end

      it "replaces the saved cart when a link asks for an empty cart, and adds to it otherwise" do
        Feature.activate(:checkout_link_clear_cart)
        @product.update!(name: "Linked product")
        saved_product = create(:product, name: "Saved product")
        visit "#{saved_product.long_url}?wanted=true"
        expect(page).to have_cart_item(saved_product.name)
        poll_until { CartProduct.alive.exists?(product: saved_product) }

        visit "#{@product.long_url}?wanted=true"
        expect(page).to have_cart_item(@product.name)
        expect(page).to have_cart_item(saved_product.name)

        visit "#{@product.long_url}?wanted=true&clear_cart=true"
        expect(page).to have_cart_item(@product.name)
        expect(page).to_not have_cart_item(saved_product.name)
        poll_until { CartProduct.alive.pluck(:product_id) == [@product.id] }

        visit checkout_path
        expect(page).to have_cart_item(@product.name)
        expect(page).to_not have_cart_item(saved_product.name)
      end

      it "prefills the name and country a product link gives, from the product page too" do
        Feature.activate(:checkout_link_buyer_prefill)
        query = { full_name: "Jane Doe", country: "de", email: "jane@example.com" }.to_query

        visit "#{@product.long_url}?wanted=true&#{query}"
        expect(page).to have_field("Email address", with: "jane@example.com")
        expect(page).to have_field("Full name", with: "Jane Doe")
        expect(page).to have_select("Country", selected: "Germany")

        visit "#{@product.long_url}?#{query}"
        add_to_cart(@product)
        expect(page).to have_field("Full name", with: "Jane Doe")
        expect(page).to have_select("Country", selected: "Germany")
      end

      it "keeps the buyer's edits on refresh but uses a fresh link's own details" do
        Feature.activate(:checkout_link_buyer_prefill)
        query = { full_name: "Jane Doe", country: "de", email: "jane@example.com", wanted: true }.to_query
        visit "#{@product.long_url}?#{query}"
        expect(page).to have_current_path(checkout_path)
        expect(page).to have_select("Country", selected: "Germany")
        poll_until { CartProduct.alive.exists?(product: @product) }
        wait_for_ajax

        refresh
        expect(page).to have_field("Email address", with: "jane@example.com")
        expect(page).to have_field("Full name", with: "Jane Doe")
        expect(page).to have_select("Country", selected: "Germany")

        fill_in "Full name", with: "Jane Smith", fill_options: { clear: :backspace }
        fill_in "Email address", with: "smith@example.com", fill_options: { clear: :backspace }
        select "France", from: "Country"
        expect(page).to have_field("Full name", with: "Jane Smith")

        refresh
        expect(page).to have_field("Email address", with: "smith@example.com")
        expect(page).to have_field("Full name", with: "Jane Smith")
        expect(page).to have_select("Country", selected: "France")

        visit "#{@product.long_url}?#{query}"
        expect(page).to have_field("Full name", with: "Jane Doe")
        expect(page).to have_select("Country", selected: "Germany")
      end

      it "keeps the name and shipping warning on refresh when the link country is unavailable" do
        Feature.activate(:checkout_link_buyer_prefill)
        product = create(:physical_product)
        product.shipping_exclusions.create!(country_code: "DE")

        visit checkout_path(product: product.unique_permalink, country: "DE", full_name: "Jane Doe", email: "jane@example.com")
        expect(page).to have_text("This order can't be shipped to your country (Germany)")
        expect(page).to have_field("Full name", with: "Jane Doe")
        poll_until { CartProduct.alive.exists?(product:) }
        wait_for_ajax

        refresh
        expect(page).to have_field("Full name", with: "Jane Doe")
        expect(page).to have_field("Email address", with: "jane@example.com")
        expect(page).to have_select("Country", selected: "Choose a country")
        expect(page).to have_text("This order can't be shipped to your country (Germany)")
      end

      describe "when adding products to the cart" do
        let(:buyer) { create(:buyer_user) }
        let(:seller) { create(:named_seller, name: "John Doe") }
        let(:product1) { create(:product, user: seller) }
        let(:product2) { create(:product, user: seller, name: "Another product") }

        describe "when cart has the maximum allowed products" do
          before do
            login_as buyer
            visit product1.long_url
            click_on text: "I want this!"
            poll_until { buyer.reload.alive_cart.present? }
            create_list(:cart_product, 49, cart: buyer.alive_cart)
          end

          it "shows an error message on adding a product to the cart" do
            visit product2.long_url
            click_on text: "I want this!"
            expect_alert_message "You cannot add more than 50 products to the cart."
            expect(page).to_not have_cart_item("Another product")
            expect(buyer.alive_cart.reload.alive_cart_products.find_by(product_id: product2.id)).to be_nil
          end
        end
      end

      context "when the checkout page URL contains `cart_id` query param" do
        context "when user is logged in" do
          it "shows user's cart without any modifications" do
            buyer = create(:user)
            user_cart = create(:cart, user: buyer)
            create(:cart_product, cart: user_cart, product: create(:product, name: "Product 1"))
            another_cart = create(:cart, :guest)
            create(:cart_product, cart: another_cart, product: create(:product, name: "Product 2"))

            login_as buyer
            visit checkout_path(cart_id: another_cart.secure_external_id(scope: "cart_login"))
            expect(page).to have_current_path(checkout_path)
            expect(page).to have_text("Product 1")
            expect(page).to_not have_text("Product 2")

            expect(Cart.alive.count).to eq(2)
            expect(user_cart.reload.alive_cart_products.sole.product.name).to eq("Product 1")
            expect(another_cart.reload.alive_cart_products.sole.product.name).to eq("Product 2")
          end
        end

        context "when user is not logged in" do
          context "when the cart matching the `cart_id` query param belongs to a user" do
            it "redirects to the login page and merges the current guest cart with the logged in user's cart" do
              user_cart = create(:cart)
              create(:cart_product, cart: user_cart, product: create(:product, name: "Product 1"))
              product2 = create(:product, name: "Product 2")
              visit product2.long_url
              add_to_cart(product2)
              poll_until { Cart.alive.count == 2 }
              guest_cart = Cart.alive.last

              visit checkout_path(cart_id: user_cart.secure_external_id(scope: "cart_login"))
              expect(page).to have_current_path(login_path(email: user_cart.user.email, next: checkout_path(referrer: UrlService.discover_domain_with_protocol)))
              fill_in "Password", with: user_cart.user.password
              click_on "Login"
              wait_for_ajax
              expect(page).to have_current_path(checkout_path)
              expect(Cart.alive.count).to eq(1)
              expect(guest_cart.reload).to be_deleted
              expect(user_cart.reload).to be_alive
              expect(user_cart.alive_cart_products.map(&:product).map(&:name)).to match_array(["Product 1", "Product 2"])
              expect(user_cart.browser_guid).to eq(guest_cart.browser_guid)
              expect(page).to have_text("Product 1")
              expect(page).to have_text("Product 2")
            end
          end

          context "when the cart matching the `cart_id` query param has `browser_guid` different from the current `_gumroad_guid` cookie value" do
            it "merges the current guest cart with the cart matching the `cart_id` query param" do
              cart = create(:cart, :guest, browser_guid: SecureRandom.uuid)
              create(:cart_product, cart:, product: create(:product, name: "Product 1"))
              current_guest_cart = create(:cart, :guest)
              create(:cart_product, cart: current_guest_cart, product: create(:product, name: "Product 2"))

              visit root_path
              current_browser_guid = Capybara.current_session.driver.browser.manage.all_cookies.find { _1[:name] == "_gumroad_guid" }&.[](:value)
              current_guest_cart.update!(browser_guid: current_browser_guid)

              visit checkout_path(cart_id: cart.secure_external_id(scope: "cart_login"))
              expect(page).to have_current_path(checkout_path)
              expect(page).to have_text("Product 1")
              expect(page).to have_text("Product 2")
              expect(Cart.alive.count).to eq(1)
              expect(current_guest_cart.reload).to be_deleted
              expect(cart.reload.alive_cart_products.map(&:product).map(&:name)).to match_array(["Product 1", "Product 2"])
              expect(cart.reload.browser_guid).to eq(current_browser_guid)
            end
          end
        end
      end
    end

    context "when there are no configuration inputs" do
      it "hides the edit popover" do
        @product.update!(quantity_enabled: false)

        visit @product.long_url
        add_to_cart(@product)
        expect(page).to_not have_disclosure("Edit")
      end
    end
  end

  describe "confirmation alert" do
    let(:seller) { create(:named_seller) }
    let(:free_product) { create(:product, user: seller, name: "Free product", price_cents: 0) }
    let(:free_product2) { create(:product, user: seller, name: "Free product 2", price_cents: 0) }
    let(:paid_product) { create(:product, user: seller, name: "Paid product", price_cents: 500) }

    it "says the buyer signed up with the seller for free when every item is free" do
      visit free_product.long_url
      add_to_cart(free_product, pwyw_price: 0)
      visit free_product2.long_url
      add_to_cart(free_product2, pwyw_price: 0)

      fill_checkout_form(free_product, is_free: true)
      click_on "Get", exact: true

      expect(page).to have_alert(text: "You signed up with #{seller.name_or_username} for free. We emailed the details to test@gumroad.com.", visible: :all, wait: 60)
    end

    it "keeps the purchase sentence when a free item is bought with a paid one" do
      visit free_product.long_url
      add_to_cart(free_product, pwyw_price: 0)
      visit paid_product.long_url
      add_to_cart(paid_product)

      fill_checkout_form(paid_product)
      click_on "Pay"

      expect(page).to have_alert(text: "Your purchase was successful! We sent a receipt to test@gumroad.com.", visible: :all, wait: 60)
      expect(free_product.sales.successful.sole.price_cents).to eq(0)
      expect(paid_product.sales.successful.sole.price_cents).to eq(500)
    end
  end
end
