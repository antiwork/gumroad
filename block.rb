    describe "Getting started on Home" do
      before do
        Feature.deactivate(:youtube_connect)
        Feature.deactivate(:instagram_connect)
        Feature.deactivate(:tiktok_connect)
      end

      def guide(&block)
        within_section("Getting started", section_element: :section, &block)
      end

      it "asks for one next step in place of the checklist, and lists the rest on request" do
        visit dashboard_path

        expect(page).not_to have_text("Welcome aboard")
        expect(page).not_to have_text("Connect a social account (optional)")
        guide do
          expect(page).to have_selector("[role=listitem]", count: 1)
          expect(page).to have_selector("[role=listitem]", text: "Make your first sale")
          expect(page).to have_link("Go to products", href: products_path)
          expect(page).to have_link(count: 1)

          click_on "3 of 4 done"
          # The four steps to a first sale, then the two optional connections.
          expect(page).to have_selector("[role=listitem]", count: 6)
          expect(page).to have_selector("[role=listitem]", text: "Optional", count: 2)
          expect(page).not_to have_link(href: new_product_path)
          expect(page).to have_link("Connect an account", href: settings_social_connections_path(social_connect_origin: "onboarding"))
          expect(page).to have_link("Connect an assistant", href: mcp_path)
        end

        # The open list is the seller's choice, so it is still open on the next visit.
        visit dashboard_path
        guide do
          expect(page).to have_selector("[role=listitem]", count: 6)
          click_on "3 of 4 done"
          expect(page).to have_selector("[role=listitem]", count: 1)
        end
      end

      it "hides for good once the seller confirms" do
        visit dashboard_path

        click_on "Dismiss getting started"
        within_modal "Hide getting started checklist?" do
          click_on "Cancel"
        end
        expect(page).to have_section("Getting started", section_element: :section)

        click_on "Dismiss getting started"
        within_modal "Hide getting started checklist?" do
          click_on "Yes, hide it"
        end
        expect(page).not_to have_text("Getting started")
        wait_for_ajax
        expect(seller.reload.has_dismissed_getting_started_checklist?).to eq(true)

        visit dashboard_path
        expect(page).to have_text("Best selling")
        expect(page).not_to have_text("Getting started")
      end

      it "moves on to the steps a first sale opens, in the same list" do
        create(:purchase, link: create(:product, user: seller, price_cents: 0), price_cents: 0, purchase_state: "successful")
        visit dashboard_path

        expect(page).not_to have_text("Your next steps after the first sale")
        guide do
          expect(page).to have_selector("[role=listitem]", count: 1)
          expect(page).to have_selector("[role=listitem]", text: "Thank your first buyers")
          expect(page).to have_link("Write the email", href: new_email_path)

          # The guide leaves out the follow form, so the sale opens three more steps, not four.
          click_on "4 of 7 done"
          expect(page).to have_selector("[role=listitem]", count: 9)
          # The broadcast is locked below $100 in sales, so it gives its reason in place of an action.
          expect(page).to have_selector("[role=listitem]", text: "Unlocks once you have $100 in sales")
          expect(page).not_to have_link("Write the broadcast")
          expect(page).not_to have_button("Write the broadcast")
        end
      end
    end

    it "opens a product from the search field" do
      visit dashboard_path

      open_search.set("widg")
      find("[role=option]", text: "Beautiful widget").click

      expect(page).to have_current_path(edit_link_path(product))
    end

    it "moves focus from Home to Billing details after Enter" do
      visit dashboard_path
      field = open_search
      field.set("billing")
      expect(find("[role=option][aria-selected=true]", text: "Billing")[:href]).to eq(settings_billing_url(host: DOMAIN))
      field.send_keys(:enter)
      expect(page).to have_current_path(settings_billing_path)
      expect(page).to have_css("main h2:focus", text: "Billing details")
      send_keys(:tab)
      expect(page).to have_css("main :focus")
    end

    it "moves focus to the page's title after Enter, though the sidebar is what shows it" do
      visit dashboard_path
      field = open_search
      field.set("products")
      expect(page).to have_selector("[role=option][aria-selected=true]", exact_text: "Products")
      field.send_keys(:enter)

      expect(page).to have_current_path(products_path)
      expect(page).to have_css("main header h1:focus", text: "Products", visible: :all)
    end

    it "keeps search in view while the page scrolls" do
      original_size = page.current_window.size
      page.current_window.resize_to(1200, 480)
      visit dashboard_path
      field = find(search_selector)
      top = field.rect.y
      page.execute_script("const main = document.querySelector('main'); main.scrollTop = main.scrollHeight")
      expect(page.evaluate_script("document.querySelector('main').scrollTop")).to be > 0
      expect(field.rect.y).to eq(top)
      send_keys([ctrl_key, "k"])
      expect(page).to have_selector("#{search_selector}[aria-expanded=true]:focus")
      expect(page.evaluate_script(<<~JS, field)).to be(true)
        (field => {
          const box = field.getBoundingClientRect();
          return document.elementFromPoint(box.x + box.width / 2, box.y + box.height / 2) === field;
        })(arguments[0])
      JS
    ensure
      page.current_window.resize_to(*original_size)
    end

    it "keeps a sticky page header right under the bar" do
      visit settings_main_path
      bar_bottom = top_bar.rect.y + top_bar.rect.height
      page.execute_script("document.querySelector('main').scrollTop = 400")

      within("main > header") { expect(page).to have_button("Update settings") }
      expect(find("main > header").rect.y).to be_within(1).of(bar_bottom)
    end

    it "links to the dashboard from Saved on a seller subdomain" do
      visit wishlists_url(host: seller.subdomain_with_protocol)
      field = open_search
      field.set("drafts")
      expect(find("[role=option][aria-selected=true]", text: "Drafts")[:href]).to eq(drafts_emails_url(host: DOMAIN))
      field.set("billing")
      expect(find("[role=option][aria-selected=true]", text: "Billing")[:href]).to eq(settings_billing_url(host: DOMAIN))
      field.send_keys(:escape)
      within(sidebar) { click_on "Settings" }
      expect(page).to have_current_path(settings_main_url(host: DOMAIN), url: true)
      within(sidebar) { expect(page).to have_selector("a[aria-current='page']", exact_text: "Settings") }
    end

    it "aligns the account choices and actions in the same columns" do
      create(:team_membership, user: seller, seller: create(:user, name: "Other store"))
      Feature.activate_user(:brand_accounts, seller)
      visit dashboard_path
      within(top_bar) { toggle_disclosure "#{seller.name} account" }

      expect(find("[role=dialog][aria-label=Account]")).to have_text(seller.email)
      menu = find("[role=menu][aria-label=Account]")
      expect(menu).to have_selector("[role=menuitemradio]", text: "Other store")
      expect(menu).to have_selector("[role=menuitem]", text: "Logout")
      columns = page.evaluate_script(<<~JS, menu)
        Array.from(arguments[0].querySelectorAll('[role^="menuitem"]'), row => [
          row.querySelector('img, svg').getBoundingClientRect().left,
          row.querySelector('span').getBoundingClientRect().left,
          row.getBoundingClientRect().height,
        ])
      JS
      expect(columns.uniq.size).to eq(1)
    end

    it "logs out from the account menu in the top bar" do
      visit dashboard_path

      within(top_bar) { toggle_disclosure "#{seller.name} account" }
      within("[role=menu][aria-label=Account]") { click_on "Logout" }

      expect(page).to have_content("Log in")
    end

    it "leaves creating a product to the + menu, on Products too" do
      visit products_path

      expect(sidebar).not_to have_link("New product")
      within("main") { expect(page).not_to have_link("New product") }
      within(top_bar) { click_on "Create" }
      within("[role=menu][aria-label=Create]") { click_on "New product" }
      expect(page).to have_current_path(new_product_path)
    end

    it "searches the page being viewed from the search bar, in place of the page's own search" do
      create(:product, user: seller, name: "Plain gadget")
      visit products_path

      expect(page).not_to have_button("Toggle Search")
      open_search.set("widg")
      find("[role=option]", text: "Search products for “widg”").click

      expect(page).to have_current_path(products_path, ignore_query: true)
      expect(page).to have_link("Beautiful widget")
      expect(page).not_to have_link("Plain gadget")
      expect(page).to have_css("main:focus, main :focus", visible: :all)

      click_on "Clear search for widg"
      expect(page).to have_link("Plain gadget")
    end

    it "leaves an empty page's actions to its placeholder" do
      visit collaborators_path

      expect(page).to have_link("Add collaborator", count: 1)
      within("main section") { expect(page).to have_link("Add collaborator") }
    end

    it "keeps a product's own name, sections and actions in the editor's bar, on the page's surface" do
      visit edit_link_path(product)

      within("[aria-label='Product editor controls']") do
        expect(page).to have_text("Beautiful widget")
        expect(page).to have_selector("[role=tab]", text: "Content")
        expect(page).to have_button("Save changes")
      end
      expect(page).to have_button("Save changes", count: 1)
      within(sidebar) { expect(page).to have_selector("a[aria-current='page']", exact_text: "Products") }
      colors = page.evaluate_script(<<~JS)
        [document.querySelector("[aria-label='Product editor controls']"), document.querySelector("main").parentElement]
          .map(element => getComputedStyle(element).backgroundColor)
      JS
      expect(colors.uniq.size).to eq(1)
    end

    context "on a phone", :mobile_view do
      it "has the wordmark in its bar, then search, the + menu and the drawer, each a button" do
        original_size = page.current_window.size
        # The headless phone driver's window is wider than a phone, and search only takes the bar's place below `sm`.
        page.current_window.resize_to(390, 844)
        visit products_path

        within(sidebar) do
          wordmark = find_link("Gumroad home")
          expect(wordmark).to have_text("Gumroad")
          controls = %w[Search Create].map { find_button(_1) } << find_button("Toggle navigation")
          # Left to right: the wordmark, then the three buttons, each big enough to tap.
          expect(([wordmark] + controls).map { _1.rect.x }).to eq(([wordmark] + controls).map { _1.rect.x }.sort)
          expect(controls.map { _1.rect.width }).to all(be >= 40)

          click_on "Search"
        end
        search = find("[role=dialog]", text: "Search")
        expect(search).to have_selector("input[role=combobox]:focus")
        # The field takes the bar's place at the bar's height, so the results start where the page did.
        bar_bottom = page.evaluate_script("document.querySelector(\"nav[aria-label='Main']\").firstElementChild.getBoundingClientRect().bottom")
        results_top = page.evaluate_script("document.querySelector('[role=dialog] [role=listbox]').parentElement.getBoundingClientRect().top")
        expect(results_top).to be_within(1).of(bar_bottom)
        send_keys(:escape)

        within(sidebar) { click_on "Create" }
        within("[role=menu][aria-label=Create]") { click_on "New product" }
        expect(page).to have_current_path(new_product_path)
      ensure
        page.current_window.resize_to(*original_size)
      end

      it "gives the next step on Home a button as wide as its row, and controls big enough to tap" do
        original_size = page.current_window.size
        page.current_window.resize_to(390, 844)
        visit dashboard_path

        within_section "Getting started", section_element: :section do
          row = find("[role=listitem]")
          action = find_link("Go to products")
          # The row's own padding is all that separates the button from its edges.
          expect(action.rect.width).to be_within(40).of(row.rect.width)
          controls = [find_button("3 of 4 done"), find_button("Dismiss getting started")]
          expect(controls.map { _1.rect.height }).to all(be >= 44)
        end
      ensure
        page.current_window.resize_to(*original_size)
      end

      it "keeps the page's title and tabs with the page, and lists them in the drawer too" do
        visit products_path

        within("main") do
          expect(page).to have_selector("h1", text: "Products")
          expect(page).to have_selector("[role=tab]", text: "Affiliated")
        end
        click_on "Toggle navigation"
        within(sidebar) do
          expect(page).to have_link("Sales")
          expect(page).to have_selector("a[aria-current='page']", exact_text: "All products")
          expect(page).to have_button("Notifications")
          expect(page).to have_button("Feedback")
          click_on "Affiliated"
        end
        expect(page).to have_current_path(products_affiliated_index_path)
      end
    end
  end
end
