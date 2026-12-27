# frozen_string_literal: true

require "spec_helper"

# The phone layout is a media query on top of the styles Premailer inlines on delivery, so only a
# browser that loads the delivered email shows it.
describe "Receipt email on a phone", type: :system, js: true do
  let(:purchase) { create(:purchase) }

  before { allow_any_instance_of(InvoicePdfGenerator).to receive(:call).and_return("%PDF-1.4 invoice") }
  after { page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride") }

  it "keeps the order ID on one line, gives the invoice link room for a thumb and never scrolls sideways" do
    receipt = CustomerMailer.receipt(purchase.id).deliver_now.html_part.decoded
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: 320, height: 812, deviceScaleFactor: 1, mobile: true)
    visit "data:text/html;charset=utf-8,#{ERB::Util.url_encode(receipt)}"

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
end
