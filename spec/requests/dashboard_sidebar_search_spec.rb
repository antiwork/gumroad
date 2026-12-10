# frozen_string_literal: true

require "spec_helper"

describe "Dashboard sidebar search", type: :system, js: true do
  let(:seller) { create(:named_seller) }
  let!(:product) { create(:product, user: seller, name: "Beautiful widget") }

  before { login_as seller }

  def sidebar
    find("nav[aria-label='Main']")
  end

  it "keeps the sidebar for a seller who is not on the trial" do
    visit dashboard_path

    expect(page).not_to have_css("head link[rel=preload][href$='ABCFavorit-Regular.woff2']", visible: :all)
    within(sidebar) do
      expect(page).to have_button("Everything else")
      expect(page).not_to have_button("More")
    end
  end

  context "for a seller on the trial" do
    before { Feature.activate_user(:dashboard_omnibar, seller) }

    def search_selector
      "[role=search] input[role=combobox]"
    end

    def open_search
      find(search_selector).click
      find("#{search_selector}[aria-expanded=true]:focus")
    end

    def top_bar
      find("[role=search]").find(:xpath, "..")
    end

    def box(selector)
      page.evaluate_script(<<~JS, selector)
        (({ x, y, width, height }) => [x, y, width, height])(document.querySelector(arguments[0]).getBoundingClientRect())
      JS
    end

    it "keeps search in one place on every page, as wide as the bar allows" do
      visit products_path
      expect(page).to have_css("head link[rel=preload][as=font][href$='ABCFavorit-Regular.woff2']", visible: :all)
      page.evaluate_async_script("const done = arguments[0]; document.fonts.ready.then(() => done(true))")
      closed = box(search_selector)
      field = find(search_selector)
      expect(field[:placeholder]).to eq("Search")
      # The field takes the width the bar's other controls leave.
      search_width = box("[role=search]")[2]
      expect(search_width).to be > page.evaluate_script("document.querySelector('[role=search]').parentElement.clientWidth") * 0.6

      open_search
      results = find("[role=search] [role=listbox]")
      expect(page.evaluate_script("arguments[0].parentElement.parentElement.getBoundingClientRect().width", results)).to be_within(1).of(search_width)
      # The clear button is wider than the shortcut hint, so only the input's origin is fixed.
      expect(box(search_selector).first(2)).to eq(closed.first(2))
      field.send_keys(:escape)

      [dashboard_path, customers_path, settings_main_path, edit_link_path(product)].each do |path|
        visit path
        expect(box(search_selector)).to eq(closed)
      end
    end

    it "holds create, feedback, notifications, help and the account beside search" do
      visit products_path

      within(top_bar) do
        expect(page).to have_button("Create")
        expect(page).to have_button("Feedback")
        expect(page).to have_button("Notifications")
        expect(page).to have_link("Help", href: help_center_root_url(host: DOMAIN))
        expect(page).to have_button("#{seller.name} account")
        expect(page).not_to have_link("Settings")
      end
      within(sidebar) do
        expect(page).not_to have_link("Help")
        expect(page).to have_link("Settings")
      end
    end

    it "paints a black sidebar beside a page on the filled surface, in light and dark" do
      visit products_path

      # Pinned, because a headless browser otherwise follows the machine's appearance.
      prefer = ->(scheme) { page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: scheme ? [{ name: "prefers-color-scheme", value: scheme }] : []) }
      style = ->(element, property) { page.evaluate_script("getComputedStyle(arguments[0])[arguments[1]]", element, property) }
      surface = find("main").find(:xpath, "..")

      prefer.call("light")
      expect(style.call(sidebar, "backgroundColor")).to eq("rgb(0, 0, 0)")
      expect(style.call(surface, "backgroundColor")).to eq("rgb(255, 255, 255)")
      expect(style.call(find("main"), "backgroundColor")).to eq("rgba(0, 0, 0, 0)")
      expect(style.call(sidebar, "borderRightWidth")).to eq("0px")

      # Dark fills the page black as well, so there the sidebar gets an edge.
      prefer.call("dark")
      expect(style.call(sidebar, "backgroundColor")).to eq("rgb(0, 0, 0)")
      expect(style.call(surface, "backgroundColor")).to eq("rgb(0, 0, 0)")
      expect(style.call(sidebar, "borderRightWidth")).to eq("1px")
    ensure
      prefer.call(nil)
    end

    it "lists a section's pages in the sidebar, in place of a title and tabs on the page" do
      visit products_path

      within(sidebar) do
        expect(page).to have_selector("a[aria-current='true']", exact_text: "Products")
        expect(page).to have_selector("a[aria-current='page']", exact_text: "All products")
        click_on "Affiliated"
      end

      expect(page).to have_current_path(products_affiliated_index_path)
      within(sidebar) do
        expect(page).to have_selector("a[aria-current='page']", exact_text: "Affiliated")
        expect(page).not_to have_selector("a[aria-current='page']", exact_text: "All products")
      end
      expect(page).not_to have_selector("main [role=tab]")
      # The title stays in the page for assistive technology, a pixel tall.
      expect(page).to have_selector("main header h1", text: "Products", visible: :all)
      expect(box("main header h1")[3]).to be <= 1
    end

    it "keeps Settings in the sidebar, with its pages under it" do
      visit dashboard_path

      within(sidebar) do
        expect(page).not_to have_link("Password and authentication")
        click_on "Settings"
      end
      expect(page).to have_current_path(settings_main_path)
      within(sidebar) do
        expect(page).to have_selector("a[aria-current='page']", exact_text: "Settings")
        click_on "Password and authentication"
      end

      expect(page).to have_current_path(settings_password_path)
      within(sidebar) do
        expect(page).to have_selector("a[aria-current='true']", exact_text: "Settings")
        expect(page).to have_selector("a[aria-current='page']", exact_text: "Password and authentication")
      end
      expect(page).not_to have_selector("main [role=tab]")
    end

    it "switches profile tabs from the sidebar without leaving the page" do
      visit profile_path
      page.execute_script("window.stayedOnPage = true")

      within(sidebar) do
        expect(page).to have_selector("a[aria-current='page']", exact_text: "About")
        click_on "Design"
      end

      expect(page).to have_current_path(profile_path(tab: "design"))
      within(sidebar) { expect(page).to have_selector("a[aria-current='page']", exact_text: "Design") }
      expect(page).to have_selector("[role=radiogroup][aria-label=Font]")
      expect(page.evaluate_script("window.stayedOnPage")).to be(true)
    end

    it "creates a product, an email or a workflow from any page" do
      visit customers_path

      within(top_bar) { click_on "Create" }
      within("[role=menu][aria-label=Create]") do
        expect(all("[role=menuitem]").map(&:text)).to eq(["New product", "New email", "New workflow"])
        click_on "New workflow"
      end

      expect(page).to have_current_path(new_workflow_path)
    end

    it "lists recent sales under the bell" do
      create(:free_purchase, link: product, email: "ada@example.com")
      visit products_path

      within(top_bar) { click_on "Notifications" }

      within("[role=dialog]", text: "Notifications") do
        expect(page).to have_selector("li", text: "New sale of Beautiful widget", count: 1)
      end
    end

    it "sends feedback to support from any page" do
      visit products_path

      within(top_bar) { click_on "Feedback" }
      within("[role=dialog]", text: "Send feedback") do
        expect(page).not_to have_field("What do you need help with?")
        expect(page).to have_field("Your email", with: seller.email)
        fill_in "What should we improve?", with: "Let me reorder my products."
        expect do
          click_on "Send feedback"
          expect(page).to have_text("Feedback sent.")
        end.to have_enqueued_mail(SupportContactMailer, :contact_form).with(
          hash_including(category: "feedback", email: seller.email, user_id: seller.id, referrer_path: "/products")
        )
      end
    end

    it "keeps the search results area the same height as matches change" do
      visit products_collabs_path
      field = open_search
      results = find("[role=listbox]")
      height = page.evaluate_script("arguments[0].parentElement.clientHeight", results)
      field.set("billing")
      expect(page).to have_selector("[role=option][aria-selected=true]", text: "Billing")
      expect(page.evaluate_script("arguments[0].parentElement.clientHeight", results)).to eq(height)
    end

    it "keeps dashboard search out of the buyer's checkout preview" do
      visit checkout_form_path
      expect(page).to have_css("[role=document] header:not(.dashboard-page-header) h1", text: "Checkout")
      field = open_search
      expect(page.evaluate_script("arguments[0].closest('[role=document]') === null", field)).to be(true)
    end

    it "keeps creation off Home after the first product" do
      visit dashboard_path

      within(sidebar) do
        expect(page).to have_link("Home")
        expect(page).to have_link("Products")
        expect(page).to have_link("Sales")
        expect(page).not_to have_button("Search")
        expect(page).not_to have_link("New product")
        expect(page).not_to have_link("Create your first product")
        expect(page).to have_button("Everything else")

        click_on "Products"
      end

      expect(page).to have_current_path(products_path)
      within(sidebar) { expect(page).to have_selector("a[aria-current='true']", exact_text: "Products") }
    end

    it "opens a destination that is in Everything else" do
      visit dashboard_path

      within(sidebar) do
        expect(page).not_to have_link("Workflows")
        click_on "Everything else"
        click_on "Workflows"
      end

      expect(page).to have_current_path(workflows_path)
    end

    it "opens creation commands from search on Home" do
      visit dashboard_path
      open_search.set("new email")
      find("[role=option]", text: "New email").click
      expect(page).to have_current_path(new_email_path)
    end

    context "before the first product" do
      let!(:product) { nil }

      it "opens the editor from the first step of Getting started" do
        visit dashboard_path
        expect(sidebar).not_to have_link(href: new_product_path)
        within("main") do
          expect(page).to have_link(href: new_product_path, count: 1)
          within_section "Getting started", section_element: :section do
            expect(page).to have_selector("[role=listitem]", text: "Create your first product", count: 1)
            click_on "New product"
          end
        end
        expect(page).to have_current_path(new_product_path)
      end

      it "keeps creation in the + menu after the first product is deleted" do
        create(:product, user: seller, deleted_at: Time.current)
        visit dashboard_path
        expect(sidebar).to have_link("Home")
        within("main") do
          expect(page).to have_section("Getting started", section_element: :section)
          expect(page).not_to have_link(href: new_product_path)
        end
        within(top_bar) { expect(page).to have_button("Create") }
      end
    end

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
