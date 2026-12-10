# frozen_string_literal: true

require "spec_helper"

describe "Dashboard getting started", type: :system, js: true do
  let(:seller) { create(:named_seller) }
  let!(:product) { create(:product, user: seller, name: "Beautiful widget") }

  before do
    login_as seller
    Feature.deactivate(:youtube_connect)
    Feature.deactivate(:instagram_connect)
    Feature.deactivate(:tiktok_connect)
  end

  def guide(&block)
    within_section("Getting started", section_element: :section, &block)
  end

  it "keeps the checklist for a seller who is not on the trial" do
    visit dashboard_path

    expect(page).to have_text("Welcome aboard")
    expect(page).not_to have_section("Getting started", section_element: :section)
  end

  context "for a seller on the trial" do
    before { Feature.activate_user(:dashboard_omnibar, seller) }

    context "before the first product" do
      let!(:product) { nil }

      it "opens the editor from the first step of Getting started" do
        visit dashboard_path

        guide do
          expect(page).to have_selector("[role=listitem]", text: "Create your first product", count: 1)
          click_on "New product"
        end
        expect(page).to have_current_path(new_product_path)
      end

      it "does not ask for a first product again after it is deleted" do
        create(:product, user: seller, deleted_at: Time.current)
        visit dashboard_path

        guide { expect(page).not_to have_link(href: new_product_path) }
        expect(page).not_to have_link("Create your first product", exact: true)
      end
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

    context "on a phone", :mobile_view do
      it "gives the next step a button as wide as its row, and controls big enough to tap" do
        original_size = page.current_window.size
        page.current_window.resize_to(390, 844)
        visit dashboard_path

        guide do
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
    end
  end
end
