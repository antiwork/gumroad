# frozen_string_literal: true

require "spec_helper"

describe "Dashboard header nav", type: :system, js: true do
  let(:seller) { create(:named_seller) }
  let!(:product) { create(:product, user: seller, name: "Beautiful widget") }

  before { login_as seller }

  def header
    find("nav[aria-label='Main']")
  end

  it "keeps the sidebar for a seller who is not on the trial" do
    visit dashboard_path

    within(header) do
      expect(page).to have_button("Everything else")
      expect(page).not_to have_button("More")
    end
  end

  context "for a seller on the trial" do
    before { Feature.activate_user(:dashboard_header_nav, seller) }

    def open_search
      within(header) { click_button "Search" }
      find("[role=dialog] input[role=combobox]:focus")
    end

    it "keeps creation off Home after the first product" do
      visit dashboard_path

      within(header) do
        expect(page).to have_link("Home")
        expect(page).to have_link("Products")
        expect(page).to have_link("Sales")
        expect(page).to have_button("Search")
        expect(page).not_to have_link("New product")
        expect(page).not_to have_link("Create your first product")
        expect(page).not_to have_button("Everything else")

        click_on "Products"
      end

      expect(page).to have_current_path(products_path)
      within(header) { expect(page).to have_selector("a[aria-current='page']", text: "Products") }
    end

    it "opens a destination that is not in the bar from More" do
      visit dashboard_path

      within(header) do
        expect(page).not_to have_link("Workflows")
        click_on "More"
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
        expect(header).not_to have_link(href: new_product_path)
        within("main") do
          expect(page).to have_link(href: new_product_path, count: 1)
          find_link(href: new_product_path, text: "Create your first product").click
        end
        expect(page).to have_current_path(new_product_path)
      end

      it "keeps creation in Products after the first product is deleted" do
        create(:product, user: seller, deleted_at: Time.current)
        visit dashboard_path
        expect(header).to have_link("Home")
        expect(page).not_to have_link("Create your first product", exact: true)
      end
    end

    it "opens a product from the search dialog" do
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

    it "links to dashboard subsections from Saved on a seller subdomain" do
      visit wishlists_url(host: seller.subdomain_with_protocol)
      field = open_search
      field.set("drafts")
      expect(find("[role=option][aria-selected=true]", text: "Drafts")[:href]).to eq(drafts_emails_url(host: DOMAIN))
      field.set("billing")
      expect(find("[role=option][aria-selected=true]", text: "Billing")[:href]).to eq(settings_billing_url(host: DOMAIN))
    end

    it "logs out from the account menu at the right end" do
      visit dashboard_path

      within(header) do
        toggle_disclosure "#{seller.name} account"
        click_on "Logout"
      end

      expect(page).to have_content("Log in")
    end

    it "places New product in Products beside its tabs" do
      visit products_path

      expect(header).not_to have_link("New product")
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

    it "keeps a form's buttons in a bar under the page" do
      visit edit_link_path(product)

      within("[role=group][aria-label='Page actions']") { expect(page).to have_button("Save changes") }
      expect(page).to have_button("Save changes", count: 1)
    end

    context "on a phone", :mobile_view do
      it "has search and the drawer in its bar, and leaves creating to the page" do
        visit products_path

        within(header) do
          expect(page).to have_button("Search")
          expect(page).to have_button("Toggle navigation")
          expect(page).not_to have_button("Create")
        end
        expect(page).to have_link("New product", count: 1)
      end

      it "keeps the page's tabs in the drawer" do
        visit products_path

        expect(page).not_to have_selector("[role=tab]", text: "Affiliated")
        click_on "Toggle navigation"
        within(header) do
          expect(page).to have_selector("[role=tab]", text: "Affiliated")
          expect(page).to have_link("Sales")
        end
      end
    end
  end
end
