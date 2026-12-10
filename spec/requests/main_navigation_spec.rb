# frozen_string_literal: true

require "spec_helper"

describe "Main Navigation", type: :system, js: true do
  context "with logged in user" do
    let(:user) { create(:user, name: "Gum") }

    before do
      login_as user
      # The sidebar starts small and grows as destinations are used (DashboardNav); these examples are
      # about what the nav renders once a seller has earned every row.
      DashboardNav::PROMOTABLE_ITEMS.each { |item| user.promote_nav_item!(item) }
    end

    # Saved renders the dashboard sidebar on the seller's subdomain, where Inertia cannot visit the app domain.
    it "opens a sidebar link from Saved on the seller's subdomain" do
      visit wishlists_url(host: user.subdomain_with_protocol)

      within("nav[aria-label='Main']") { click_on "Products" }

      expect(page).to have_current_path(products_url(host: DOMAIN), url: true)
      expect(page).to have_selector("h1", text: "Products")
    end

    it "renders all menu links" do
      visit library_path

      within "nav[aria-label='Main']" do
        expect(page).to have_link("Workflows")
        expect(page).to have_link("Sales")
        expect(page).to have_link("Products")
        expect(page).to have_link("Profile", href: %r{://[^/]+/profile\z})
        # Roles that can manage pages also get a "Pages" entry alongside
        # Profile in the primary nav.
        expect(page).to have_link("Pages", href: %r{://[^/]+/pages\z})
        expect(page).to have_link("Emails")
        expect(page).to have_link("Analytics")

        expect(page).to have_link("Payouts")
        expect(page).to have_link("Discover")
        expect(page).to have_link("Library")

        expect(page).to have_link("Affiliates")

        expect(page).to have_link("Collaborators")

        expect(page).not_to have_link("Community")

        toggle_disclosure("Gum")
        within "div[role='menu']" do
          expect(page).not_to have_text(user.display_name)
          expect(page).not_to have_menuitem("Profile")
          expect(page).to have_menuitem("Settings")
          expect(page).to have_menuitem("Teams")
          expect(page).not_to have_menuitem("Affiliates")
          expect(page).to have_menuitem("Logout")
        end
      end
    end

    context "Community link" do
      it "renders the Community link if the logged in seller has an active community" do
        product = create(:product, user: user, community_chat_enabled: true)
        create(:community, seller: user, resource: product)

        visit library_path

        within "nav[aria-label='Main']" do
          expect(page).to have_link("Community", href: communities_path)
        end
      end

      it "renders the Community link if the logged in user has an access to a community" do
        seller = create(:user)

        product = create(:product, user: seller, community_chat_enabled: true)
        create(:community, resource: product, seller: seller)
        create(:purchase, seller: seller, link: product, purchaser: user)

        visit library_path

        within "nav[aria-label='Main']" do
          expect(page).to have_link("Community", href: communities_path)
        end
      end

      it "renders the Community link if the logged in user is a seller but has no active communities" do
        create(:product, user: user)

        visit library_path

        within "nav[aria-label='Main']" do
          expect(page).not_to have_link("Community")
        end
      end
    end

    context "with team membership" do
      let(:seller) { create(:user, name: "Joe") }

      before do
        create(:team_membership, user:, seller:)
      end

      it "renders memberships" do
        visit library_path

        within "nav[aria-label='Main']" do
          toggle_disclosure("Gum")
          within "div[role='menu']" do
            expect(page).to have_text(user.display_name)
            expect(page).to have_text(seller.display_name)
          end
        end
      end
    end
  end
end
