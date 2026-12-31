# frozen_string_literal: true

require "spec_helper"

describe "Checkout in a frame on the seller's site, in a browser that blocks third-party cookies", type: :request do
  let(:seller) { create(:named_seller) }
  let(:product) { create(:product, user: seller, price_range: "0+", price_cents: 0) }

  before do
    Feature.activate_user(:embedded_checkout, seller)
    seller.update!(embedded_checkout_sites: ["https://example.com", "http://localhost:3000"])
  end

  # A new session for each request: the browser sends back none of the cookies it was given.
  def without_cookies
    session = open_session { _1.host! DOMAIN }
    yield session
    session.response
  end

  def page_props(page) = JSON.parse(CGI.unescapeHTML(page.body[/data-page="([^"]+)"/, 1])).fetch("props")

  def save_line(line, **params)
    without_cookies do
      _1.patch checkout_path,
               params: { cart: { email: "buyer@example.com", items: [line], discountCodes: [] }, **params },
               headers: { "X-Inertia" => "true", "X-Inertia-Version" => InertiaRails.configuration.version, "X-Inertia-Partial-Component" => "Checkout/Show", "X-Inertia-Partial-Data" => "cart,checkout_payment,flash" },
               as: :json
    end
  end

  def order_line(line, **params)
    order = without_cookies { _1.post orders_path, params: { email: "buyer@example.com", line_items: [{ uid: "line", **line }], **params }, as: :json }
    order.parsed_body.dig("line_items", "line")
  end

  def frame_ancestors(headers: {}, **params)
    headers = without_cookies { _1.get checkout_path(product: product.unique_permalink, **params), headers: }.headers
    headers["Content-Security-Policy"][/frame-ancestors ([^;]+)/, 1]
  end

  it "tells the browser to show the frame only on the websites that the seller lists" do
    expect(frame_ancestors(embed: true)).to eq("'self' https://example.com https://www.example.com http://localhost:3000")
  end

  it "sets no limit on the checkout that is not in a frame" do
    expect(frame_ancestors).to be_nil
  end

  it "opens the usual checkout, on any website, for a seller who lists none" do
    seller.update!(embedded_checkout_sites: [])

    expect(frame_ancestors(embed: true)).to be_nil
    page = without_cookies { _1.get checkout_path(product: product.unique_permalink, embed: true) }
    expect(page_props(page)["embed"]).to be(false)
  end

  it "opens the usual checkout when the address of the frame is opened in a window of its own" do
    opened_as = ->(destination) { frame_ancestors(embed: true, headers: { "Sec-Fetch-Dest" => destination }) }

    expect(opened_as.call("document")).to be_nil
    expect(["iframe", "empty"].map(&opened_as)).to all(start_with("'self' https://example.com"))
  end

  it "opens, saves an edit and takes the order, all without a cookie" do
    page = without_cookies { _1.get checkout_path(product: product.unique_permalink, embed: true) }
    props = page_props(page)
    expect(page.headers.keys.map(&:downcase)).not_to include("x-frame-options")
    expect(props["embed"]).to be(true)
    expect(props.dig("checkout", "add_products").map { _1.dig("product", "permalink") }).to eq([product.unique_permalink])

    line = { product: { id: product.external_id }, price: 0, quantity: 2, rent: false, referrer: "direct", url_parameters: {} }
    saved = save_line(line, embed: true)
    expect(saved).to have_http_status(:ok)
    expect(saved.parsed_body.dig("props", "cart", "items").map { _1["quantity"] }).to eq([2])

    result = order_line({ permalink: product.unique_permalink, perceived_price_cents: 0, price_range: "0", quantity: 2 }, embed: true)
    expect(result).to include("success" => true)
    expect(product.sales.successful.sole).to have_attributes(email: "buyer@example.com", quantity: 2)
  end

  describe "for an email that already has the membership" do
    let(:membership) { create(:membership_product, user: seller, price_cents: 0) }
    let(:tier) { membership.tiers.sole }

    before do
      subscription = create(:subscription, link: membership, user: nil)
      create(:free_purchase, link: membership, email: "buyer@example.com", subscription:, is_original_subscription_purchase: true, variant_attributes: [tier])
    end

    # The order's answer, and whether the page, the saved line and the order all took the request for a new membership.
    def buy_again(embed:)
      page = without_cookies { _1.get checkout_path(product: membership.unique_permalink, force_new_subscription: true, embed:) }
      saved = save_line({ product: { id: membership.external_id }, option_id: tier.external_id, recurrence: "monthly", price: 0, quantity: 1, rent: false, referrer: "direct", url_parameters: {}, force_new_subscription: true }, embed:)
      result = order_line({ permalink: membership.unique_permalink, variants: [tier.external_id], price_id: membership.prices.alive.sole.external_id, perceived_price_cents: 0, quantity: 1, force_new_subscription: true }, embed:)
      lines = [page_props(page).dig("checkout", "add_products").sole, saved.parsed_body.dig("props", "cart", "items").sole]
      [result, lines.map { _1["force_new_subscription"] }]
    end

    it "sells a second one when the site around the checkout asks for it" do
      result, asked = buy_again(embed: true)

      expect(result).to include("success" => true)
      expect(asked).to eq([true, true])
      expect(membership.subscriptions.count).to eq(2)
    end

    it "refuses a second one in a checkout that is not in a frame, and for a seller without the feature" do
      refused = [buy_again(embed: false)]
      Feature.deactivate_user(:embedded_checkout, seller)
      refused << buy_again(embed: true)

      refused.each do |result, _|
        expect(result).to include("success" => false, "error_message" => a_string_starting_with("This email address already has an active subscription"))
      end
      expect(refused.first.last).to eq([false, false])
      expect(membership.subscriptions.count).to eq(1)
    end
  end
end
