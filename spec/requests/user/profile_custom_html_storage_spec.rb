# frozen_string_literal: true

require "spec_helper"

describe "Profile custom HTML storage bridge", type: :system, js: true do
  let(:seller) { create(:user, username: "storagebridgeseller") }

  before do
    Feature.activate_user(:custom_html_pages, seller)
    Feature.activate_user(:custom_page_storage_bridge, seller)
    seller.update!(custom_html: <<~HTML)
      <p id="storage-result">pending</p>
      <p id="hash-result">pending</p>
      <p id="query-result">pending</p>
      <script>
        (async function () {
          document.getElementById("hash-result").textContent = location.hash || "empty";
          document.getElementById("query-result").textContent = new URL(document.referrer).search || "empty";
          var previous = await window.gumroadStorage.getItem("promo.seen");
          var saved = await window.gumroadStorage.setItem("promo.seen", "1");
          var invalid = await window.gumroadStorage.setItem("../other-seller", "1");
          document.getElementById("storage-result").textContent = (previous || "first") + ":" + saved + ":" + invalid;
        })();
      </script>
    HTML
  end

  it "persists a small seller-scoped flag across visits without accepting an invalid key" do
    visit seller.subdomain_with_protocol
    within_frame(find("iframe#gumroad-landing-frame")) do
      expect(page).to have_text("first:true:false", wait: 10)
      expect(page).to have_css("#hash-result", text: "empty")
    end

    visit seller.subdomain_with_protocol
    within_frame(find("iframe#gumroad-landing-frame")) do
      expect(page).to have_text("1:true:false", wait: 10)
      expect(page).to have_css("#hash-result", text: "empty")
    end

    page.refresh
    within_frame(find("iframe#gumroad-landing-frame")) do
      expect(page).to have_text("1:true:false", wait: 10)
      expect(page).to have_css("#hash-result", text: "empty")
    end
    expect(page.evaluate_script("localStorage.getItem('gumroad:custom-page:#{seller.external_id}:promo.seen')")).to eq("1")
  end

  it "lets the page read the query of the address the visitor opened" do
    visit "#{seller.subdomain_with_protocol}/?promo=summer"
    within_frame(find("iframe#gumroad-landing-frame")) do
      expect(page).to have_text("first:true:false", wait: 10)
      expect(page).to have_css("#query-result", text: "?promo=summer")
    end
  end

  it "reloads an edited seller profile from the embed URL instead of about:blank" do
    sign_in seller
    visit seller.subdomain_with_protocol
    within_frame(find("iframe#gumroad-landing-frame")) do
      expect(page).to have_css("#storage-result", text: "first:true:false", wait: 10)
    end

    seller.update!(custom_html: '<p id="updated-profile">Updated profile</p>')
    seller.page.update_column(:updated_at, 1.minute.from_now)

    within_frame(find("iframe#gumroad-landing-frame")) do
      expect(page).to have_css("#updated-profile", text: "Updated profile", wait: 15)
    end
  end
end
