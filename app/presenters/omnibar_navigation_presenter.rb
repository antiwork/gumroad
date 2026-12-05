# frozen_string_literal: true

class OmnibarNavigationPresenter
  include Rails.application.routes.url_helpers

  def initialize(pundit_user:)
    @context = pundit_user
    @seller = pundit_user.seller
  end

  def props
    # Keyed as the sidebar keys its links (DashboardNav::ITEMS, plus settings), which lists each
    # section's destinations under the link.
    sections = {
      profile: ["Profile", profile],
      products: ["Products", products],
      collaborators: ["Collaborators", collaborations],
      checkout: ["Checkout", checkout],
      emails: ["Emails", emails],
      analytics: ["Analytics", analytics],
      affiliates: ["Affiliates", (policy(DirectAffiliate).index? ? [["Affiliate signup form", onboarding_affiliates_path]] : [])],
      payouts: ["Payouts", (policy(:balance).index? && @seller.tax_center_enabled? ? [["Taxes", tax_center_path, "tax forms 1099"]] : [])],
      library: ["Library", library],
      settings: ["Settings", [["AI connectors", mcp_path, "mcp assistants", true]]]
    }
    {
      settings: SettingsPresenter.new(pundit_user: @context).pages,
      destinations: sections.flat_map do |nav_item, (section, links)|
        links.map { |title, href, keywords, external| { nav_item:, section:, title:, href:, keywords:, external: }.compact }
      end
    }
  end

  private
    def policy(record) = Pundit.policy!(@context, record)

    def profile
      return [] unless policy([:settings, :profile]).show?
      tabs = %w[about design]
      tabs << "pages" unless @seller.custom_landing_page_visible?
      (tabs << "share").map { |tab| [tab.capitalize, profile_path(tab:)] }
    end

    def products
      links = []
      links << ["All products", products_path] if policy(Link).index?
      links << ["Affiliated", products_affiliated_index_path, "affiliate products"] if policy([:products, :affiliated]).index?
      links << ["Collabs", products_collabs_path, "collaborative products"] if policy([:products, :collabs]).index?
      links << ["Archived", products_archived_index_path, "archive"] if policy([:products, :archived, Link]).index? && @seller.links.visible.archived.exists?
      links << ["Piracy reports", piracy_reports_path, "copyright"] if policy(PiracyReport).tab?
      links
    end

    def collaborations
      return [] unless policy(Collaborator).index? && @seller.incoming_collaborators.alive.exists?
      [["Collaborations", collaborators_incomings_path, "incoming invitations"]]
    end

    def checkout
      links = []
      links << ["Discounts", checkout_discounts_path, "coupons offer codes"] if policy([:checkout, OfferCode]).index?
      links << ["Checkout form", checkout_form_path, "custom fields"] if policy([:checkout, :form]).show?
      links << ["Upsells", checkout_upsells_path] if policy([:checkout, Upsell]).index?
      links
    end

    def emails
      links = []
      if policy(Installment).index?
        links += [["Published", published_emails_path], ["Scheduled", scheduled_emails_path], ["Drafts", drafts_emails_path]]
      end
      links << ["Subscribers", followers_path, "followers"] if policy([:audience, Follower]).index?
      links
    end

    def analytics
      links = []
      links << ["Sales", sales_dashboard_path, "sales analytics revenue"] if policy(:analytics).index?
      links << ["Following", audience_dashboard_path, "audience analytics"] if policy(:audience).index?
      links << ["Churn", churn_dashboard_path] if policy(:churn).show?
      links << ["Links", dashboard_utm_links_path, "utm tracking"] if policy(UtmLink).index?
      links
    end

    def library
      return [] unless @context.user == @seller
      [
        ["Purchases", library_path],
        ["Subscriptions", library_path(subscriptions_only: true), "memberships"],
        ["Saved", wishlists_path, "wishlists"],
        ["Following", wishlists_following_index_path, "followed wishlists"],
        ["Reviews", reviews_path]
      ]
    end
end
