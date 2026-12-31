# frozen_string_literal: true

require "spec_helper"

describe "Returning customers analytics", :js, :sidekiq_inline, :elasticsearch_wait_for_refresh, type: :system do
  let(:seller) { create(:user, timezone: "UTC", created_at: Date.new(2023, 1, 1)) }
  let(:guide) { create(:product, user: seller, name: "Camera guide", price_cents: 10_00) }
  let(:presets) { create(:product, user: seller, name: "Photo presets", price_cents: 30_00) }

  before do
    Feature.activate_user(:returning_customer_analytics, seller)
    login_as seller
    create(:purchase, link: guide, email: "returning@example.com", created_at: 20.days.ago)
    create(:purchase, link: presets, email: "returning@example.com", created_at: 10.days.ago)
    create(:purchase, link: guide, email: "once@example.com", created_at: 15.days.ago)
  end

  it "shows how many customers came back, what they paid, who brought them, and which products they first bought" do
    visit sales_dashboard_path

    within "section[aria-labelledby]", text: "Returning customers" do
      expect(page).to have_text("1 of 2 (50%)")
      expect(page).to have_text("$30 of $50 (60%)")
      expect(page).to have_text("the percentages can still go up")
      within("tbody tr", text: "Direct, email, IM") { expect(page).to have_text("50% (1)", count: 3) }
      within("tbody tr", text: "Camera guide") { expect(page).to have_text("50% (1)", count: 3) }
      within("tbody tr", text: "Photo presets") { expect(page).to have_text("0% (0)", count: 3) }
    end

    help_window = window_opened_by { click_link "Returning customers" }
    within_window(help_window) do
      expect(page).to have_css("h3#returning-customers", exact_text: "Returning customers")
    end
  end

  it "adds the figures to the CSV export" do
    visit sales_dashboard_path
    expect(page).to have_text("Back in 30 days")

    select_disclosure "Export analytics" do
      expect(page).to have_button("Returning customers by product", disabled: false)
      expect(page).to have_button("Returning customers by referrer", disabled: false)
    end
  end

  it "does not show the section while the feature is off" do
    Feature.deactivate_user(:returning_customer_analytics, seller)

    visit sales_dashboard_path

    expect(page).to have_text("Referrer")
    expect(page).not_to have_text("Returning customers")
  end
end
