# frozen_string_literal: true

describe OmnibarNavigationPresenter do
  include Rails.application.routes.url_helpers

  let(:seller) { create(:user) }
  let(:viewer) { seller }
  let(:result) { described_class.new(pundit_user: SellerContext.new(user: viewer, seller:)).props }

  it "links the seller to settings, checkout, email and library subsections" do
    expect(result[:settings]).to include("billing")
    expect(result[:destinations].pluck(:href)).to include(checkout_form_path, drafts_emails_path, library_path(subscriptions_only: true), profile_path(tab: "design"))
  end

  it "files each destination under the sidebar link that lists it" do
    by_link = result[:destinations].group_by { _1[:nav_item] }.transform_values { |links| links.pluck(:title) }

    expect(by_link[:emails]).to eq(%w[Published Scheduled Drafts Subscribers])
    expect(by_link[:checkout]).to eq(["Discounts", "Checkout form", "Upsells"])
    expect(by_link[:settings]).to eq(["AI connectors"])
    expect(by_link.keys - DashboardNav::ITEMS.map(&:to_sym)).to eq([:settings])
  end

  context "when working on another seller's team" do
    let(:viewer) { create(:user) }
    before { create(:team_membership, user: viewer, seller:, role: TeamMembership::ROLE_SUPPORT) }

    it "omits the owner's billing and purchases but keeps read-only sections" do
      expect(result[:settings]).not_to include("billing")
      expect(result[:destinations].pluck(:section)).not_to include("Library")
      expect(result[:destinations].pluck(:href)).to include(checkout_form_path)
    end
  end
end
