# frozen_string_literal: true

require "spec_helper"

describe "Checkout funnel analytics", :js, :sidekiq_inline, :elasticsearch_wait_for_refresh, type: :system do
  let(:seller) { create(:user, created_at: Date.new(2023, 1, 1)) }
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

  it "shows the seller's checkout visitors and abandonment per product, flags provisional days and links the CSV" do
    visit sales_dashboard_path

    expect(page).to have_text("provisional")
    within "table", text: "Checkout funnel" do
      expect(page).to have_text("Funnel guide")
      expect(page).to have_text("53") # 40 + 10 + 3
      expect(page).to have_text("38") # 30 + 5 + 3
      expect(page).to have_text("71.7%")
      expect(page).not_to have_text("Someone else's product")
      expect(page).to have_link("Download CSV", href: %r{/analytics/data/by_checkout\.csv})
    end
  end
end
