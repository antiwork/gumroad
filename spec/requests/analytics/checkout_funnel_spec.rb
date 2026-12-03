# frozen_string_literal: true

require "spec_helper"

describe "Checkout funnel analytics", :js, :sidekiq_inline, :elasticsearch_wait_for_refresh, type: :system do
  # The page's date range is the seller's calendar month, while the rollup rows below are UTC-dated;
  # the two only line up when the seller is UTC. Unpinned (Pacific by default) the spec lost today's row
  # for every CI run between 00:00 and 08:00 UTC.
  let(:seller) { create(:user, timezone: "UTC", created_at: Date.new(2023, 1, 1)) }
  let!(:product) { create(:product, user: seller, name: "Funnel guide") }
  let!(:other_seller_product) { create(:product, name: "Someone else's product") }

  before do
    login_as seller
    create(:purchase, link: product, price_cents: product.price_cents)
    today = Time.current.utc.to_date
    CheckoutFunnelDaily.create!(seller_id: seller.id, product_id: product.id, date: today - 10, visitors: 40, abandoned: 30, computed_at: Time.current)
    CheckoutFunnelDaily.create!(seller_id: seller.id, product_id: product.id, date: today - 9, visitors: 10, abandoned: 5, computed_at: Time.current)
    CheckoutFunnelDaily.create!(seller_id: seller.id, product_id: product.id, date: today, visitors: 3, abandoned: 3, computed_at: Time.current)
    CheckoutFunnelDaily.create!(seller_id: other_seller_product.user_id, product_id: other_seller_product.id, date: today - 9, visitors: 99, abandoned: 99, computed_at: Time.current)
  end

  it "shows the seller's checkout visitors and abandonment per product, shows both outcomes and offers a daily CSV" do
    visit sales_dashboard_path

    within "section[aria-labelledby]", text: "Checkout funnel" do
      expect(page).to have_text("can still change")
      expect(page).to have_text("Funnel guide")
      expect(page).to have_text("53") # 40 + 10 + 3
      expect(page).to have_css("td", exact_text: "15")
      expect(page).to have_text("38") # 30 + 5 + 3
      expect(page).to have_text("71.7%")
      expect(page).not_to have_text("Someone else's product")
      expect(page).to have_button("Download daily CSV")
    end

    help_window = window_opened_by { click_link "Checkout funnel" }
    within_window(help_window) do
      expect(page).to have_css("h3#checkout-funnel", exact_text: "Checkout funnel")
      expect(URI(page.current_url).fragment).to eq("checkout-funnel")
    end
  end
end
