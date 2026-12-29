# frozen_string_literal: true

require "spec_helper"

describe "Checkout in a frame on the seller's site, in a browser that blocks third-party cookies", type: :request do
  let(:seller) { create(:named_seller) }
  let(:product) { create(:product, user: seller, price_range: "0+", price_cents: 0) }

  before { Feature.activate_user(:embedded_checkout, seller) }

  # A new session for each request: the browser sends back none of the cookies it was given.
  def without_cookies
    session = open_session { _1.host! DOMAIN }
    yield session
    session.response
  end

  def frame_ancestors(**params)
    headers = without_cookies { _1.get checkout_path(product: product.unique_permalink, **params) }.headers
    headers["Content-Security-Policy"][/frame-ancestors ([^;]+)/, 1]
  end

  it "tells the browser to show the frame only on the websites that the seller lists" do
    expect(frame_ancestors(embed: true)).to eq("'self'")

    seller.update!(embedded_checkout_sites: ["https://example.com", "http://localhost:3000"])
    expect(frame_ancestors(embed: true)).to eq("'self' https://example.com https://www.example.com http://localhost:3000")
  end

  it "sets no limit on the checkout that is not in a frame" do
    expect(frame_ancestors).to be_nil
  end

  it "opens, saves an edit and takes the order, all without a cookie" do
    page = without_cookies { _1.get checkout_path(product: product.unique_permalink, embed: true) }
    props = JSON.parse(CGI.unescapeHTML(page.body[/data-page="([^"]+)"/, 1])).fetch("props")
    expect(page.headers.keys.map(&:downcase)).not_to include("x-frame-options")
    expect(props["embed"]).to be(true)
    expect(props.dig("checkout", "add_products").map { _1.dig("product", "permalink") }).to eq([product.unique_permalink])

    line = { product: { id: product.external_id }, price: 0, quantity: 2, rent: false, referrer: "direct", url_parameters: {} }
    saved = without_cookies do
      _1.patch checkout_path,
               params: { embed: true, cart: { email: "buyer@example.com", items: [line], discountCodes: [] } },
               headers: { "X-Inertia" => "true", "X-Inertia-Version" => InertiaRails.configuration.version, "X-Inertia-Partial-Component" => "Checkout/Show", "X-Inertia-Partial-Data" => "cart,checkout_payment,flash" },
               as: :json
    end
    expect(saved).to have_http_status(:ok)
    expect(saved.parsed_body.dig("props", "cart", "items").map { _1["quantity"] }).to eq([2])

    order = without_cookies do
      _1.post orders_path,
              params: { embed: true, email: "buyer@example.com", line_items: [{ uid: "line", permalink: product.unique_permalink, perceived_price_cents: 0, price_range: "0", quantity: 2 }] },
              as: :json
    end
    expect(order.parsed_body.dig("line_items", "line")).to include("success" => true)
    expect(product.sales.successful.sole).to have_attributes(email: "buyer@example.com", quantity: 2)
  end
end
