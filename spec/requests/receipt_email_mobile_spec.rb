# frozen_string_literal: true

require "spec_helper"

# The phone layout is a media query on top of the styles Premailer inlines on delivery, so only a
# browser that loads the delivered email shows it.
describe "Receipt email on a phone", type: :system, js: true do
  let(:purchase) { create(:purchase) }
  let(:receipt) { CustomerMailer.receipt(purchase.id).deliver_now.html_part.decoded }

  before { allow_any_instance_of(InvoicePdfGenerator).to receive(:call).and_return("%PDF-1.4 invoice") }
  after do
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [])
  end

  # The size comes after the visit: a driver that emulates a screen of its own sets it on every load.
  # It is tall enough for the whole email, because on Linux a scrollbar takes 15px of the width.
  def open_email(html, width:, color_scheme: "light")
    visit "data:text/html;charset=utf-8,#{ERB::Util.url_encode(html)}"
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width:, height: 3000, deviceScaleFactor: 1, mobile: width <= 480)
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [{ name: "prefers-color-scheme", value: color_scheme }])
  end

  def left_edge(element)
    element.evaluate_script("this.getBoundingClientRect().left")
  end

  def right_edge(element)
    element.evaluate_script("this.getBoundingClientRect().right")
  end

  it "keeps the order ID on one line, gives the invoice link room for a thumb and never scrolls sideways" do
    open_email(receipt, width: 320)

    order_id_lines = find("td", text: purchase.external_id).evaluate_script(<<~JS)
      ((cell) => {
        const text = document.createRange();
        text.selectNodeContents(cell);
        return new Set([...text.getClientRects()].map((rect) => Math.round(rect.top))).size;
      })(this)
    JS
    expect(order_id_lines).to eq(1)
    expect(find_link("Generate invoice").evaluate_script("this.getBoundingClientRect().height")).to be >= 36
    expect(page.evaluate_script("document.documentElement.scrollWidth")).to eq(320)
  end

  # Gmail on Android drops <style> for an account that is not Google's, and that is a phone too.
  it "draws the content from edge to edge under a line, with and without the <style> blocks" do
    [receipt, receipt.gsub(%r{<style.*?</style>}m, "")].each do |html|
      open_email(html, width: 375)

      content = find(".main")
      expect([left_edge(content), right_edge(content)]).to eq([0, 375])
      expect(content).to match_style(
        "border-top-width" => "1px",
        "border-left-width" => "0px",
        "border-right-width" => "0px",
        "border-top-left-radius" => "0px"
      )
      expect(left_edge(find(".header a"))).to eq(16)
      expect(left_edge(find("th", text: "Order ID:"))).to eq(16)
      expect(right_edge(find("td", text: purchase.external_id))).to eq(359)
    end
  end

  it "gives the purchased item the same side inset as the rest, in light and dark mode" do
    %w[light dark].each do |color_scheme|
      open_email(receipt, width: 375, color_scheme:)

      expect(left_edge(find(".product-thumbnail"))).to eq(16)
      expect(find(".card")).to match_style("background-color" => "rgba(0, 0, 0, 0)", "border-left-width" => "0px")
      expect(find(".items")).to match_style("border-bottom-width" => "1px")
    end
  end

  it "keeps the rounded card, and the item's panel in it, on desktop" do
    open_email(receipt, width: 1280)

    content = find(".main")
    expect([left_edge(content), right_edge(content)]).to eq([340, 940])
    expect(content).to match_style("border-left-width" => "1px", "border-top-left-radius" => "16px", "padding-left" => "32px")
    expect(find(".card")).to match_style("background-color" => "rgba(248, 248, 245, 1)", "border-top-left-radius" => "12px", "padding-left" => "15px")
    expect(find(".items")).to match_style("border-bottom-width" => "0px", "padding-bottom" => "0px")
  end

  it "gives a seller's post no card at any width" do
    post = create(:audience_installment, message: "<p>Hello from the studio.</p>")
    PostSendgridApi.new(post:, recipients: [{ email: "reader@example.com" }]).send_emails
    html = PostSendgridApi.mails["reader@example.com"][:content]

    { 375 => 16, 1280 => 340 }.each do |width, inset|
      open_email(html, width:)

      expect(left_edge(find("p", text: "Hello from the studio."))).to eq(inset)
      expect(find(".main")).to match_style("border-left-width" => "0px", "border-top-width" => "0px", "border-top-left-radius" => "0px")
    end
  end
end
