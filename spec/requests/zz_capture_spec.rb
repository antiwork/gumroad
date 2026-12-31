# frozen_string_literal: true

require "spec_helper"

describe "capture", type: :system, js: true do
  leg = ENV["LEG"]
  let(:geo) do
    GeoIp::Result.new(country_name: "India", country_code: "IN", region_name: "MH",
                      city_name: "Mumbai", postal_code: "400001", latitude: nil, longitude: nil)
  end

  before do
    allow(GeoIp).to receive(:lookup).and_return(geo)
    MerchantAccount.gumroad(StripeChargeProcessor.charge_processor_id)&.tap do |account|
      account.update!(charge_processor_merchant_id: "acct_gumroad", currency: Currency::USD)
    end || create(:merchant_account, user: nil, charge_processor_merchant_id: "acct_gumroad", currency: Currency::USD)
    @seller = create(:user_with_compliance_info, name: "Example Studio", disable_buyer_local_currency: false)
    [:buyer_local_currency, :buyer_currency_charging, Checkout::PagePrice::FEATURE_NAME].each { Feature.activate_user(_1, @seller) }
    @product = create(:product, user: @seller, name: "Brush pack", price_cents: 9_99)
    rate = BigDecimal("0.0111359")
    allow(Checkout::PagePrice).to receive(:stored_rate).and_return(rate)
    allow(StripeFxQuote).to receive(:create) { StripeFxQuote::Quote.new(id: "fxq_page_price_test", expires_at: 30.minutes.from_now, fx_rate: rate) }
  end

  def shot(name, size, theme)
    w, h, m = size == "mobile" ? [390, 844, true] : [1280, 860, false]
    b = page.driver.browser
    b.execute_cdp("Emulation.setDeviceMetricsOverride", width: w, height: h, deviceScaleFactor: 2, mobile: m)
    b.execute_cdp("Emulation.setEmulatedMedia", features: [{ name: "prefers-color-scheme", value: theme }])
    yield if block_given?
    sleep 2
    File.binwrite("/tmp/w7006/#{ENV["LEG"]}-#{name}-#{size}-#{theme}.png", Base64.decode64(b.execute_cdp("Page.captureScreenshot", format: "png")["data"]))
  end

  it "product and checkout" do
    visit "/l/#{@product.unique_permalink}"
    expect(page).to have_selector("[itemprop='price']")
    puts "PRODUCT #{leg} #{find("[itemprop='price']").text}"
    %w[desktop mobile].product(%w[light dark]).each { |s, t| shot("product", s, t) }
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
    click_on "I want this!"
    expect(page).to have_selector("h4", text: "Brush pack", wait: 120)
    expect(page).to have_no_selector("[aria-busy=true]", wait: 60)
    expect(page).to have_text("Total")
    puts "CHECKOUT #{leg} #{page.text[/Total\s*\S+/]}"
    %w[desktop mobile].product(%w[light dark]).each { |s, t| shot("checkout", s, t) }
  end

  it "settings" do
    login_as @seller
    visit settings_payments_path
    label = leg == "after" ? "Show rounded prices in other currencies" : "Keep price endings in local currency"
    expect(page).to have_text(label)
    puts "SETTING #{leg} #{find(:xpath, "//*[@aria-label='#{label}']", visible: :all).checked?}"
    %w[desktop mobile].product(%w[light dark]).each do |s, t|
      shot("settings", s, t) { page.execute_script("document.querySelector('[aria-label=\"#{label}\"]').scrollIntoView({block: 'center'})") }
    end
  end
end
