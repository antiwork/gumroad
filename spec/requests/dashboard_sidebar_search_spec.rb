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

    def open_search
      find("main input[role=combobox]").click
      find("main input[role=combobox][aria-expanded=true]:focus")
    end

    it "keeps search in one place above the page title on every page" do
      visit products_path
      expect(page).to have_css("head link[rel=preload][as=font][href$='ABCFavorit-Regular.woff2']", visible: :all)
      expect(page).to have_selector("[role=tab][aria-selected=true]", text: "All products")
      page.evaluate_async_script("const done = arguments[0]; document.fonts.ready.then(() => done(true))")
      positions = lambda do |selector|
        page.evaluate_script(<<~JS, selector)
          Array.from(document.querySelectorAll(arguments[0]), el => {
            const { x, y, width, height } = el.getBoundingClientRect();
            return [x, y, width, height];
          })
        JS
      end
      heading_and_tabs = "main header h1, main header [role=tab]"
      initial = positions.call(heading_and_tabs)
      search_selector = "main input[role=combobox]"
      closed_position = positions.call(search_selector)
      field = find(search_selector)
      expect(field[:placeholder]).to eq("Search")
      expect(page.evaluate_script(<<~JS, field)).to be(true)
        (field => {
          const header = document.querySelector("main header");
          const title = header.querySelector("h1").getBoundingClientRect();
          const tabs = header.querySelector("[role=tablist]").getBoundingClientRect();
          const input = field.getBoundingClientRect();
          return !header.contains(field) && input.bottom < title.top && input.left - title.left < 40 &&
            tabs.top - title.bottom >= 16;
        })(arguments[0])
      JS
      open_search
      expect(field[:placeholder]).to eq("Search")
      expect(positions.call(heading_and_tabs)).to eq(initial)
      # The clear button is wider than the shortcut hint, so only the input's origin is fixed.
      expect(positions.call(search_selector).first.first(2)).to eq(closed_position.first.first(2))
      field.send_keys(:escape)

      ["Affiliated", "Collabs", "All products"].each do |tab|
        find("[role=tab]", exact_text: tab).click
        expect(page).to have_selector("[role=tab][aria-selected=true]", exact_text: tab)
        expect(positions.call(heading_and_tabs)).to eq(initial)
        expect(positions.call(search_selector)).to eq(closed_position)
      end

      visit settings_profile_path
      expect(page).to have_css("main header h1")
      expect(positions.call(search_selector)).to eq(closed_position)
    end

    it "offers Help and Settings beside search and leaves Help out of the sidebar" do
      visit products_path

      within("nav[aria-label='Help and settings']") do
        expect(page).to have_link("Help")
        expect(page).to have_link("Settings")
      end
      within(sidebar) { expect(page).not_to have_link("Help") }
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
      within(sidebar) { expect(page).to have_selector("a[aria-current='page']", text: "Products") }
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

      it "opens the editor from the product card in Getting started" do
        visit dashboard_path
        expect(sidebar).not_to have_link(href: new_product_path)
        within("main") do
          expect(page).to have_link(href: new_product_path, count: 1)
          find_link(href: new_product_path, text: "Create your first product").click
        end
        expect(page).to have_current_path(new_product_path)
      end

      it "keeps creation in Products after the first product is deleted" do
        create(:product, user: seller, deleted_at: Time.current)
        visit dashboard_path
        expect(sidebar).to have_link("Home")
        expect(page).not_to have_link("Create your first product", exact: true)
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

    it "brings search back into view when the focused field has scrolled offscreen" do
      original_size = page.current_window.size
      page.current_window.resize_to(1200, 480)
      visit dashboard_path
      field = open_search
      field.send_keys(:escape)
      page.execute_script("const main = document.querySelector('main'); main.scrollTop = main.scrollHeight")
      expect(page.evaluate_script("arguments[0].getBoundingClientRect().bottom", field)).to be <= 0
      send_keys([ctrl_key, "k"])
      expect(page).to have_selector("main input[role=combobox][aria-expanded=true]:focus")
      expect(page.evaluate_script(<<~JS, field)).to be(true)
        (field => {
          const box = field.getBoundingClientRect();
          return document.elementFromPoint(box.x + box.width / 2, box.y + box.height / 2) === field;
        })(arguments[0])
      JS
    ensure
      page.current_window.resize_to(*original_size)
    end

    it "links to dashboard subsections from Saved on a seller subdomain" do
      visit wishlists_url(host: seller.subdomain_with_protocol)
      field = open_search
      field.set("drafts")
      expect(find("[role=option][aria-selected=true]", text: "Drafts")[:href]).to eq(drafts_emails_url(host: DOMAIN))
      field.set("billing")
      expect(find("[role=option][aria-selected=true]", text: "Billing")[:href]).to eq(settings_billing_url(host: DOMAIN))
      field.send_keys(:escape)
      within("nav[aria-label='Help and settings']") { click_on "Settings" }
      expect(page).to have_selector("h1", text: "Settings")
    end

    it "aligns the account choices and actions in the same columns" do
      create(:team_membership, user: seller, seller: create(:user, name: "Other store"))
      Feature.activate_user(:brand_accounts, seller)
      visit dashboard_path
      within(sidebar) { toggle_disclosure "#{seller.name} account" }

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

    it "logs out from the account menu in the sidebar" do
      visit dashboard_path

      within(sidebar) { toggle_disclosure "#{seller.name} account" }
      within("[role=menu][aria-label=Account]") { click_on "Logout" }

      expect(page).to have_content("Log in")
    end

    it "places New product in Products beside its tabs" do
      visit products_path

      expect(sidebar).not_to have_link("New product")
      within("main") { expect(page).to have_link("New product", count: 1) }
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
      expect(page).to have_css("main:focus, main :focus")

      click_on "Clear search for widg"
      expect(page).to have_link("Plain gadget")
    end

    it "leaves an empty page's actions to its placeholder" do
      visit collaborators_path

      expect(page).to have_link("Add collaborator", count: 1)
      within("main section") { expect(page).to have_link("Add collaborator") }
    end

    it "keeps form actions in the page header" do
      visit edit_link_path(product)

      within("main header", match: :first) { expect(page).to have_button("Save changes") }
      expect(page).to have_button("Save changes", count: 1)
    end

    context "on a phone", :mobile_view do
      it "has search and the drawer in its bar, and leaves creating to the page" do
        visit products_path

        within(sidebar) do
          field = find_button("Search")
          expect(field.rect.width).to be > 200
          expect(field).to have_text("Search")
          expect(page).to have_button("Toggle navigation")
          expect(page).not_to have_button("Create")
        end
        expect(page).to have_link("New product", count: 1)
      end

      it "keeps the page tabs with the page and destinations in the drawer" do
        visit products_path

        within("main") { expect(page).to have_selector("[role=tab]", text: "Affiliated") }
        click_on "Toggle navigation"
        within(sidebar) do
          expect(page).not_to have_selector("[role=tab]", text: "Affiliated")
          expect(page).to have_link("Sales")
        end
      end
    end
  end
end
