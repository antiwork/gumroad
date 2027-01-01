# frozen_string_literal: true

require "spec_helper"
require "inertia_rails/rspec"

describe LinksController, :vcr, type: :controller do
  CUSTOM_HTML_CSP = LinksController::CUSTOM_HTML_CSP

  let(:seller) { create(:user) }
  let(:product) { create(:product, user: seller, custom_html: "<section><h1>Live landing page</h1></section>") }

  before do
    @request.host = URI.parse(seller.subdomain_with_protocol).host
    Feature.activate_user(:custom_html_pages, seller)
  end

  describe "GET show with custom_html" do
    it "renders a wrapper page with an iframe pointing at the landing endpoint" do
      get :show, params: { id: product.unique_permalink }
      expect(response).to be_successful
      expect(response.body).to include("<title>#{product.name}</title>")
      expect(response.body).to include(%(property="og:title"))
      expect(response.body).to include(%(src="/l/#{product.unique_permalink}/landing/embed"))
      expect(response.body).not_to include("<h1>Live landing page</h1>")
    end

    it "does not prepare the default product page before rendering the wrapper" do
      expect(controller).not_to receive(:prepare_product_page)

      get :show, params: { id: product.unique_permalink }

      expect(response).to be_successful
      expect(response.body).to include(%(src="/l/#{product.unique_permalink}/landing/embed"))
    end

    it "sandboxes the iframe without top-navigation and mediates checkout via postMessage" do
      get :show, params: { id: product.unique_permalink }
      expect(response.body).to include(%(sandbox="#{RendersCustomHtmlPages::CUSTOM_HTML_SANDBOX}"))
      expect(response.body).to include("allow-popups")
      expect(response.body).not_to include("allow-same-origin")
      expect(response.body).not_to include("allow-top-navigation")
      # The wrapper owns the base checkout URL; seller HTML sends either the
      # "gumroad:checkout" signal (string) or a structured payload with selection.
      expect(response.body).to include(%(BASE_CHECKOUT = "/l/#{product.unique_permalink}?wanted=true"))
      expect(response.body).to include('e.data === "gumroad:checkout"')
      expect(response.body).to include('e.data.type === "gumroad:checkout"')
      # Opaque-origin e.origin isn't usable (Chrome reports "null", other
      # engines report the frame URL). Gate on e.source only.
      expect(response.body).not_to include('e.origin !== "null"')
      # Script carries a nonce — script-src has no 'unsafe-inline', so without
      # it the listener would be CSP-blocked in the browser. It also opts out of
      # Rocket Loader so Cloudflare doesn't rewrite the inline handler and drop
      # the nonce before the browser sees it.
      expect(response.body).to match(/<script nonce="[^"]+" data-cfasync="false">/)
      # Only our own iframe can trigger checkout — gate on e.source so an
      # embedding page can't drive the navigation.
      expect(response.body).to include("e.source !== frame.contentWindow")
    end

    it "preserves URL offer codes when mediating checkout" do
      get :show, params: { id: product.unique_permalink, code: "DISCOUNT20" }

      expect(response.body).to include(%(BASE_CHECKOUT = "/l/#{product.unique_permalink}?wanted=true\\u0026code=DISCOUNT20"))
    end

    it "carries ?clear_cart=true to checkout" do
      get :show, params: { id: product.unique_permalink, clear_cart: "true" }

      expect(response.body).to include(%(BASE_CHECKOUT = "/l/#{product.unique_permalink}?wanted=true\\u0026clear_cart=true"))
    end

    describe "affiliate attribution" do
      let(:permalink) { product.unique_permalink }

      it "carries the page URL's affiliate id to checkout, which has no cookie to credit when the browser blocks them" do
        get :show, params: { id: permalink, affiliate_id: "12345" }

        expect(response.body).to include(%(BASE_CHECKOUT = "/l/#{permalink}?wanted=true\\u0026affiliate_id=12345"))
      end

      it "carries the short ?a= form as affiliate_id" do
        get :show, params: { id: permalink, a: "12345" }

        expect(response.body).to include(%(BASE_CHECKOUT = "/l/#{permalink}?wanted=true\\u0026affiliate_id=12345"))
      end

      it "carries the time of an earlier click so an expired one is not credited as new" do
        get :show, params: { id: permalink, affiliate_id: "12345", affiliate_clicked_at: "1700000000" }

        expect(response.body).to include(%(BASE_CHECKOUT = "/l/#{permalink}?wanted=true\\u0026affiliate_id=12345\\u0026affiliate_clicked_at=1700000000"))
      end

      it "ignores values that are not an id" do
        [{ affiliate_id: "abc" }, { affiliate_id: { key: "1" } }].each do |affiliate_params|
          get :show, params: { id: permalink, **affiliate_params }

          expect(response).to be_successful
          expect(response.body).to include(%(BASE_CHECKOUT = "/l/#{permalink}?wanted=true";))
        end
      end

      it "does not let the sandboxed page choose the affiliate" do
        get :show, params: { id: permalink, affiliate_id: "12345" }

        allowed_keys = JSON.parse(response.body[/ALLOWED_CHECKOUT_KEYS = (\[.*?\]);/, 1])
        expect(allowed_keys).to be_present
        expect(allowed_keys).not_to include("affiliate_id", "a", "affiliate_clicked_at")
      end
    end

    # The sandboxed document prices its own markers, so it needs the same code the wrapper
    # carries into checkout; otherwise the page shows full price beside a discounted checkout.
    it "passes the URL offer code to the sandboxed landing frame" do
      get :show, params: { id: product.unique_permalink, code: "DISCOUNT20" }

      expect(response.body).to include(%(src="/l/#{product.unique_permalink}/landing/embed?code=DISCOUNT20"))
    end

    # A reload swaps the frame's src to pick up an edited page; rebuilding it from the path alone
    # dropped the code and raised every price back to full price mid-edit.
    it "keeps the offer code when the frame reloads for an edited page" do
      sign_in seller
      get :show, params: { id: product.unique_permalink, code: "DISCOUNT20" }

      expect(response.body).to include(%(url.searchParams.set("version", current)))
      expect(response.body).not_to include(%(frame.src.split("#")[0].split("?")[0]))
    end

    it "only honors selection-state keys the checkout actually accepts in the structured postMessage form" do
      get :show, params: { id: product.unique_permalink }

      # The wrapper builds the final checkout URL by appending whitelisted keys
      # from the iframe payload to BASE_CHECKOUT. Any key not in this list is
      # ignored, even if the buy button claims it — defense in depth against a
      # compromised seller HTML page trying to redirect to arbitrary URLs.
      expect(response.body).to include(%(ALLOWED_CHECKOUT_KEYS = ["variant","option","quantity","price","recurrence"]))
    end

    describe "same-tab navigation to the seller's own pages" do
      it "installs the validating gumroad:navigate listener in the trusted wrapper" do
        get :show, params: { id: product.unique_permalink }

        # The sandbox blocks the iframe from navigating the top-level window, so
        # a plain link to the seller's storefront used to dead-end on an error
        # page unless the seller added target="_blank". The bridge lets the
        # trusted wrapper do the navigation after re-validating the hostname.
        expect(response.body).to include('e.data.type === "gumroad:navigate"')
        # The hostname check moved into the shared gumroadNavigationTarget
        # helper so the interceptor and the wrapper cannot disagree; the wrapper
        # still refuses anything the helper does not resolve.
        expect(response.body).to include("storeHostnames.indexOf(url.hostname) !== -1")
        expect(response.body).to include("gumroadNavigationTarget(url, STORE_HOSTNAMES)")
        expect(response.body).to include("if (destination === null) return;")
        expect(response.body).to include(%(STORE_HOSTNAMES = ["#{URI.parse(seller.subdomain_with_protocol).host}"]))
      end

      it "injects the click bridge into the sandboxed landing document" do
        get :landing_iframe_content, params: { id: product.unique_permalink }

        expect(response.body).to include("data-gumroad-navigation-bridge")
        expect(response.body).to include('type: "gumroad:navigate"')
      end

      it "allowlists the seller's live custom domain alongside their subdomain" do
        create(:custom_domain, :verified_with_certificate, user: seller, domain: "shop.example.com")

        get :show, params: { id: product.unique_permalink }

        expect(response.body).to include("shop.example.com")
      end

      it "does not allowlist a custom domain the seller never verified" do
        create(:custom_domain, user: seller, domain: "unproven.example.com")

        get :show, params: { id: product.unique_permalink }

        # Anyone can type a domain they don't own into the custom-domain field.
        # Until DNS verification passes, sending a visitor's tab there would be
        # navigating them to a host the seller hasn't shown they control.
        expect(response.body).not_to include("unproven.example.com")
      end

      it "never allowlists a shared Gumroad host" do
        @request.host = VALID_REQUEST_HOSTS.first

        get :show, params: { id: product.unique_permalink }

        # request.host is only trusted when it is one of the seller's own hosts.
        # Otherwise a seller's HTML could navigate the visitor's tab to any
        # gumroad.com path, which is exactly what the sandbox prevents.
        expect(response.body).not_to include(%("#{VALID_REQUEST_HOSTS.first}"))
      end
    end

    describe "social share image meta tags" do
      it "omits og:image and twitter:image when the product has no thumbnail or cover" do
        get :show, params: { id: product.unique_permalink }

        expect(response.body).not_to include(%(property="og:image"))
        expect(response.body).not_to include(%(property="twitter:image"))
      end

      it "uses the thumbnail when one is set" do
        thumbnail = create(:thumbnail, product:)

        get :show, params: { id: product.unique_permalink }

        expect(response.body).to include(%(<meta property="og:image" content="#{ERB::Util.h(thumbnail.url)}">))
        expect(response.body).to include(%(<meta property="twitter:card" content="summary_large_image">))
        expect(response.body).to include(%(<meta property="twitter:image" content="#{ERB::Util.h(thumbnail.url)}">))
      end

      it "falls back to the cover image when there is no thumbnail" do
        create(:asset_preview, link: product, unsplash_url: "https://images.unsplash.com/example.jpeg", attach: false)

        get :show, params: { id: product.unique_permalink }

        expect(response.body).to include(%(<meta property="og:image" content="https://images.unsplash.com/example.jpeg">))
        expect(response.body).to include(%(<meta property="twitter:image" content="https://images.unsplash.com/example.jpeg">))
      end

      it "falls back to the generated poster for an uploaded video cover" do
        product.preview = Rack::Test::UploadedFile.new(Rails.root.join("spec", "support", "fixtures", "thing.mov"), "video/quicktime")
        allow_any_instance_of(AssetPreview).to receive(:video_poster_url).and_return("https://files.example.com/poster.jpg")

        get :show, params: { id: product.unique_permalink }

        expect(response.body).to include(%(<meta property="og:image" content="https://files.example.com/poster.jpg">))
        expect(response.body).to include(%(<meta property="twitter:image" content="https://files.example.com/poster.jpg">))
      end

      it "prefers the thumbnail over the cover when both exist" do
        thumbnail = create(:thumbnail, product:)
        create(:asset_preview, link: product, unsplash_url: "https://images.unsplash.com/example.jpeg", attach: false)

        get :show, params: { id: product.unique_permalink }

        expect(response.body).to include(%(<meta property="og:image" content="#{ERB::Util.h(thumbnail.url)}">))
        expect(response.body).not_to include(%(content="https://images.unsplash.com/example.jpeg"))
      end
    end

    describe "search engine visibility (crawlable wrapper)" do
      it "includes a meta description derived from the product description" do
        product.update!(description: "<p>A hands-on guide to <strong>etching</strong> sliders.</p>")

        get :show, params: { id: product.unique_permalink }

        expect(response.body).to include(%(<meta name="description" content="A hands-on guide to etching sliders.">))
        expect(response.body).to include(%(<meta property="og:description" content="A hands-on guide to etching sliders.">))
      end

      it "caps the meta and og description at the standard product page's snippet length" do
        product.update!(description: "<p>#{'Long marketing copy about the product. ' * 40}</p>")

        get :show, params: { id: product.unique_permalink }

        plaintext = product.reload.plaintext_description
        expect(plaintext.length).to be > SnippetText::MAX_LENGTH
        capped = SnippetText.truncate(plaintext)
        expect(capped.length).to be <= SnippetText::MAX_LENGTH

        # Same cut as PageMeta::Product, so the two surfaces cannot disagree.
        expect(response.body).to include(%(<meta name="description" content="#{ERB::Util.h(capped)}">))
        expect(response.body).to include(%(<meta property="og:description" content="#{ERB::Util.h(capped)}">))
        # The uncapped description must not reach the head...
        expect(response.body).not_to include(%(<meta name="description" content="#{ERB::Util.h(plaintext)}">))
        expect(response.body).not_to include(%(<meta property="og:description" content="#{ERB::Util.h(plaintext)}">))
        # ...but the full text still reaches crawlers through the hidden summary.
        expect(response.body).to include("<p>#{ERB::Util.h(plaintext)}</p>")
      end

      it "falls back to the standard page's default description when the product has none" do
        product.update!(description: nil)

        get :show, params: { id: product.unique_permalink }

        expect(response.body).to include(%(<meta name="description" content="Available on Gumroad">))
      end

      it "falls back to the default description when the description is markup with no text" do
        product.update!(description: "<p><br></p>")

        get :show, params: { id: product.unique_permalink }

        expect(response.body).to include(%(<meta name="description" content="Available on Gumroad">))
      end

      it "escapes HTML-special characters in the meta description" do
        product.update!(description: %(Quotes " and <tags> & ampersands))

        get :show, params: { id: product.unique_permalink }

        expect(response.body).to include(%(<meta name="description" content="Quotes &quot; and &amp; ampersands">))
      end

      it "renders the same Product JSON-LD as the standard product page" do
        allow_any_instance_of(Link).to receive(:structured_data).and_return(
          { "@context" => "https://schema.org", "@type" => "Product", "name" => product.name }
        )

        get :show, params: { id: product.unique_permalink }

        expect(response.body).to include(%(<script type="application/ld+json">))
        expect(response.body).to include(%("@type":"Product"))
      end

      it "omits the JSON-LD script when the product has no structured data" do
        allow_any_instance_of(Link).to receive(:structured_data).and_return({})

        get :show, params: { id: product.unique_permalink }

        expect(response.body).not_to include("application/ld+json")
      end

      it "escapes closing script tags inside the JSON-LD payload" do
        allow_any_instance_of(Link).to receive(:structured_data).and_return(
          { "@type" => "Product", "description" => %(bad</script><script>alert(1)</script>) }
        )

        get :show, params: { id: product.unique_permalink }

        expect(response.body).not_to include(%(bad</script><script>alert(1)</script>))
        expect(response.body).to include("bad\\u003c/script\\u003e")
      end

      it "includes a visually-hidden crawlable summary with the product name and description" do
        product.update!(description: "<p>Crawlable summary text.</p>")

        get :show, params: { id: product.unique_permalink }

        expect(response.body).to include(%(<div class="seo-summary">))
        expect(response.body).to include("<h1>#{ERB::Util.h(product.name)}</h1>")
        expect(response.body).to include("<p>Crawlable summary text.</p>")
      end
    end

    it "escapes the checkout URL for JavaScript string context" do
      allow(product).to receive(:unique_permalink).and_return(%(abc</script><script>alert(1)</script>))

      html = controller.send(:product_custom_html_wrapper_document, product, nonce: "nonce")

      expect(html).to include("\\u003c/script\\u003e")
      expect(html).not_to include(%(abc</script><script>alert(1)</script>))
    end

    it "falls back to the default product page when custom_html is blank" do
      product.update!(custom_html: nil)
      get :show, params: { id: product.unique_permalink }
      expect(response.body).not_to include("<h1>Live landing page</h1>")
      expect(response.body).not_to include(%(src="/l/#{product.unique_permalink}/landing/embed"))
    end

    it "falls back to the default product page when the product is unpublished" do
      product.update!(purchase_disabled_at: Time.current)

      get :show, params: { id: product.unique_permalink }

      expect(response.body).not_to include("<h1>Live landing page</h1>")
      expect(response.body).not_to include(%(src="/l/#{product.unique_permalink}/landing/embed"))
    end

    it "serves the custom page to a team member of the store while the product is unpublished" do
      product.update!(purchase_disabled_at: Time.current)
      member = create(:user)
      create(:team_membership, user: member, seller:, role: TeamMembership::ROLE_ADMIN)
      sign_in member

      get :show, params: { id: product.unique_permalink }

      expect(response.body).to include(%(src="/l/#{product.unique_permalink}/landing/embed"))
    end

    it "skips the wrapper when ?wanted=true and lets the checkout redirect fire" do
      get :show, params: { id: product.unique_permalink, wanted: "true" }
      expect(response).to be_redirect
      expect(response.location).to include("/checkout")
      expect(response.body).not_to include(%(src="/l/#{product.unique_permalink}/landing/embed"))
    end

    describe "?native=true", inertia: true do
      it "serves the standard product page instead of the custom page" do
        get :show, params: { id: product.unique_permalink, native: "true" }

        expect(response).to be_successful
        expect(inertia).to render_component("Products/Show")
        expect(response.body).not_to include(%(src="/l/#{product.unique_permalink}/landing/embed"))
      end

      it "still serves the custom page for any other value" do
        get :show, params: { id: product.unique_permalink, native: "false" }

        expect(response.body).to include(%(src="/l/#{product.unique_permalink}/landing/embed"))
      end
    end

    describe "review-reminder links", inertia: true do
      let(:product) { create(:product, :bundle, user: seller, custom_html: "<section><h1>Live landing page</h1></section>") }
      let(:purchase) { create(:free_purchase, link: product, is_bundle_purchase: true) }
      let(:review_params) { { id: product.unique_permalink, purchase_id: purchase.external_id, purchase_email_digest: purchase.email_digest } }

      it "falls through to the standard page and hands the bundle purchase to the review form" do
        expect(controller).to receive(:prepare_product_page).and_call_original

        get :show, params: review_params

        expect(response).to be_successful
        expect(response.body).not_to include(%(src="/l/#{product.unique_permalink}/landing/embed"))
        expect(inertia).to render_component("Products/Show")
        expect(inertia.props[:purchase]).to include(id: purchase.external_id, email_digest: purchase.email_digest, review: nil)
      end

      it "verifies the link on the primary database" do
        pinned = nil
        allow_any_instance_of(Link).to receive(:review_link_purchase?).and_wrap_original do |method, *args|
          pinned = ApplicationRecord.connected_to_stack.any? do |entry|
            entry[:role] == :writing && entry[:klasses].include?(ApplicationRecord)
          end
          method.call(*args)
        end

        get :show, params: review_params

        expect(pinned).to eq(true)
      end

      it "still serves the custom page when the digest does not match the purchase" do
        get :show, params: review_params.merge(purchase_email_digest: "not-the-digest")

        expect(response.body).to include(%(src="/l/#{product.unique_permalink}/landing/embed"))
      end

      it "still serves the custom page when only the purchase id is present" do
        get :show, params: review_params.except(:purchase_email_digest)

        expect(response.body).to include(%(src="/l/#{product.unique_permalink}/landing/embed"))
      end
    end
  end

  describe "GET show for a coffee product" do
    let(:seller) { create(:user, :eligible_for_service_products) }
    let(:coffee) { create(:product, user: seller, native_type: Link::NATIVE_TYPE_COFFEE, custom_html: "<section><h1>Live landing page</h1></section>") }

    it "serves the custom landing page at the short link instead of redirecting to /coffee" do
      get :show, params: { id: coffee.unique_permalink }

      expect(response).to be_successful
      expect(response.body).to include(%(src="/l/#{coffee.unique_permalink}/landing/embed"))
    end

    it "carries ?wanted=true across the /coffee redirect so the buy button still reaches checkout" do
      get :show, params: { id: coffee.unique_permalink, wanted: "true" }

      expect(response).to redirect_to(custom_domain_coffee_path(wanted: "true"))
    end

    it "carries ?clear_cart=true across the /coffee redirect" do
      get :show, params: { id: coffee.unique_permalink, wanted: "true", clear_cart: "true" }

      expect(response).to redirect_to(custom_domain_coffee_path(wanted: "true", clear_cart: "true"))
    end

    it "carries the affiliate params across the /coffee redirect" do
      get :show, params: { id: coffee.unique_permalink, wanted: "true", affiliate_id: "12345", affiliate_clicked_at: "1700000000" }

      expect(Rack::Utils.parse_query(URI.parse(response.location).query)).to eq("wanted" => "true", "affiliate_id" => "12345", "affiliate_clicked_at" => "1700000000")
    end

    it "carries ?native=true across the /coffee redirect" do
      get :show, params: { id: coffee.unique_permalink, native: "true" }

      expect(response).to redirect_to(custom_domain_coffee_path(native: "true"))
    end

    # Same stub as the affiliate-confirmation pin: the custom-domain edge terminates TLS without
    # forwarding the scheme, so the Location has to come from the app's PROTOCOL.
    it "keeps the app protocol on the /coffee redirect behind the edge" do
      stub_const("PROTOCOL", "https")

      get :show, params: { id: coffee.unique_permalink, wanted: "true" }

      expect(response.location).to start_with("https://")
      expect(response.location).to end_with("/coffee?wanted=true")
    end
  end

  describe "GET landing_iframe_content" do
    it "skips the PPP lookup when the page has no price markers" do
      expect_any_instance_of(Link).not_to receive(:ppp_details)

      get :landing_iframe_content, params: { id: product.unique_permalink }

      expect(response).to be_successful
    end

    it "renders the seller's HTML inside a chromeless document" do
      get :landing_iframe_content, params: { id: product.unique_permalink }
      expect(response).to be_successful
      expect(response.body).to include("<h1>Live landing page</h1>")
      expect(response.body).to start_with("<!doctype html>")
    end

    context "with a discount code in the visitor's link" do
      let(:offer_code) { seller.offer_codes.create!(code: "half", amount_percentage: 50, products: [product]) }
      let(:product) { create(:product, user: seller, price_cents: 2000, custom_html: "<section><span data-gumroad-field=\"price\">$20</span><s data-gumroad-field=\"original-price\"></s></section>") }

      it "prices the page's markers with the code, as the native page would" do
        get :landing_iframe_content, params: { id: product.unique_permalink, code: offer_code.code }

        expect(response).to be_successful
        expect(response.body).to include(%(<span data-gumroad-field="price">$10</span>))
        expect(response.body).to include(%(<s data-gumroad-field="original-price">$20</s>))
      end

      it "reads ?offer_code= the same way as ?code=" do
        get :landing_iframe_content, params: { id: product.unique_permalink, offer_code: offer_code.code }

        expect(response.body).to include(%(<span data-gumroad-field="price">$10</span>))
      end

      it "marks the response uncacheable, since its body depends on the visitor's code" do
        get :landing_iframe_content, params: { id: product.unique_permalink, code: offer_code.code }

        expect(response.headers["Cache-Control"]).to include("private")
        expect(response.headers["Cache-Control"]).to include("no-store")
      end

      it "prices at full price when no code is in the URL" do
        get :landing_iframe_content, params: { id: product.unique_permalink }

        expect(response.body).to include(%(<span data-gumroad-field="price">$20</span>))
        expect(response.body).to include(%(<s data-gumroad-field="original-price"></s>))
      end
    end

    context "with a visitor from a purchasing power parity country" do
      let(:product) { create(:product, user: seller, price_cents: 2000, custom_html: "<section><span data-gumroad-field=\"price\">$20</span><s data-gumroad-field=\"original-price\"></s></section>") }

      def geoip_result(country_name, country_code)
        GeoIp::Result.new(country_name:, country_code:, region_name: nil, city_name: nil, postal_code: nil, latitude: nil, longitude: nil)
      end

      before do
        seller.update!(purchasing_power_parity_enabled: true)
        allow(GeoIp).to receive(:lookup).and_call_original
        allow(GeoIp).to receive(:lookup).with("203.0.113.60").and_return(geoip_result("India", "IN"))
        allow(GeoIp).to receive(:lookup).with("203.0.113.61").and_return(geoip_result("United States", "US"))
        allow_any_instance_of(PurchasingPowerParityService).to receive(:get_factor) { |_, country_code, _| country_code == "IN" ? 0.5 : 1 }
      end

      it "prices the markers at the PPP price the native page and checkout give that visitor" do
        request.remote_addr = "203.0.113.60"
        get :landing_iframe_content, params: { id: product.unique_permalink }

        expect(response.body).to include(%(<span data-gumroad-field="price">$10</span>))
        expect(response.body).to include(%(<s data-gumroad-field="original-price">$20</s>))
      end

      it "prices the next visitor from another country at their own price" do
        request.remote_addr = "203.0.113.60"
        get :landing_iframe_content, params: { id: product.unique_permalink }
        expect(response.body).to include(%(<span data-gumroad-field="price">$10</span>))

        request.remote_addr = "203.0.113.61"
        get :landing_iframe_content, params: { id: product.unique_permalink }
        expect(response.body).to include(%(<span data-gumroad-field="price">$20</span>))
        expect(response.body).to include(%(<s data-gumroad-field="original-price"></s>))
        expect(response.headers["Cache-Control"]).to include("no-store")
      end

      it "keeps the set price when the seller has PPP turned off" do
        seller.update!(purchasing_power_parity_enabled: false)
        request.remote_addr = "203.0.113.60"
        get :landing_iframe_content, params: { id: product.unique_permalink }

        expect(response.body).to include(%(<span data-gumroad-field="price">$20</span>))
      end
    end

    it "fetches the product for the landing page HTML on the primary" do
      pinned_during_fetch = nil
      allow(controller).to receive(:fetch_product_for_show).and_wrap_original do |method, *args|
        pinned_during_fetch = ApplicationRecord.connected_to_stack.any? do |entry|
          entry[:role] == :writing && entry[:klasses].include?(ApplicationRecord)
        end
        method.call(*args)
      end

      get :landing_iframe_content, params: { id: product.unique_permalink }

      expect(response).to be_successful
      expect(pinned_during_fetch).to eq(true)
    end

    it "applies the strict CSP and iframe-friendly response headers" do
      get :landing_iframe_content, params: { id: product.unique_permalink }
      expect(response.headers["Content-Security-Policy"]).to eq(CUSTOM_HTML_CSP)
      expect(response.headers["Content-Security-Policy"]).to include("sandbox #{RendersCustomHtmlPages::CUSTOM_HTML_SANDBOX}")
      expect(response.headers["Content-Security-Policy"]).not_to include("frame-src")
      # The shared Tailwind build loads from the asset host as an external
      # stylesheet, so style-src must allow it.
      expect(response.headers["Content-Security-Policy"]).to include("style-src 'unsafe-inline' #{RendersCustomHtmlPages::PAGES_TAILWIND_ASSET_HOST}")
      expect(response.headers["Content-Security-Policy"]).not_to include("allow-same-origin")
      expect(response.headers["Content-Security-Policy"]).not_to include("allow-top-navigation")
      expect(response.headers["X-Frame-Options"]).to eq("SAMEORIGIN")
      expect(response.headers["Referrer-Policy"]).to eq("no-referrer")
      expect(response.headers["Content-Type"]).to include("text/html")
      expect(response.headers["Content-Type"]).to include("charset=utf-8")
    end

    it "404s when the product has no custom_html" do
      product.update!(custom_html: nil)
      get :landing_iframe_content, params: { id: product.unique_permalink }
      expect(response).to have_http_status(:not_found)
    end

    it "404s when the product is unpublished" do
      product.update!(purchase_disabled_at: Time.current)

      get :landing_iframe_content, params: { id: product.unique_permalink }

      expect(response).to have_http_status(:not_found)
    end

    it "allows the seller to preview unpublished custom_html" do
      product.update!(purchase_disabled_at: Time.current)
      sign_in seller

      get :landing_iframe_content, params: { id: product.unique_permalink }

      expect(response).to be_successful
      expect(response.body).to include("<h1>Live landing page</h1>")
    end

    it "allows a team member of the store to preview unpublished custom_html" do
      product.update!(purchase_disabled_at: Time.current)
      member = create(:user)
      create(:team_membership, user: member, seller:, role: TeamMembership::ROLE_ADMIN)
      sign_in member

      get :landing_iframe_content, params: { id: product.unique_permalink }

      expect(response).to be_successful
      expect(response.body).to include("<h1>Live landing page</h1>")
    end

    it "404s for a signed-in visitor who is not on the store's team" do
      product.update!(purchase_disabled_at: Time.current)
      sign_in create(:user)

      get :landing_iframe_content, params: { id: product.unique_permalink }

      expect(response).to have_http_status(:not_found)
    end

    it "404s when requested through another seller's custom domain" do
      custom_domain = create(:custom_domain, user: create(:user), domain: "seller-a.example.com")
      @request.host = custom_domain.domain
      allow(controller).to receive(:fetch_product_for_show) { controller.instance_variable_set(:@product, product) }

      expect do
        get :landing_iframe_content, params: { id: product.unique_permalink }
      end.to raise_error(ActionController::RoutingError, "Not Found")
    end

    it "interpolates data-gumroad-field markers with live product values" do
      product.update!(custom_html: %(<h1 data-gumroad-field="name">placeholder</h1><a data-gumroad-action="buy" href="#">Buy</a>))

      get :landing_iframe_content, params: { id: product.unique_permalink }

      expect(response.body).to include(">#{product.name}<")
      expect(response.body).not_to include(">placeholder<")
      expect(response.body).to include(%(href="/l/#{product.unique_permalink}?wanted=true"))
    end

    it "writes a tier's live price into an option-scoped price element" do
      membership = create(:membership_product_with_preset_tiered_pricing, user: seller)
      membership.update!(custom_html: %(<span data-gumroad-field="price" data-gumroad-option="Second Tier">$0</span><a data-gumroad-action="buy">Buy</a>))

      get :landing_iframe_content, params: { id: membership.unique_permalink }

      expect(response.body).to include(%(data-gumroad-option="Second Tier">$5 a month</span>))
    end

    it "serves a Rocket Loader-safe delegated checkout bridge" do
      product.update!(custom_html: %(<button data-gumroad-action="buy">Buy</button>))

      get :landing_iframe_content, params: { id: product.unique_permalink }

      expect(response.body).to include(%(<script data-cfasync="false">))
      expect(response.body).to include(%(target.closest('[data-gumroad-action="buy"]')))
      expect(response.body).to include("e.preventDefault();")
      expect(response.body).not_to include("stopImmediatePropagation")
      expect(response.body).to include(%(parent.postMessage({type:"gumroad:checkout",params:params},"*");))
      expect(response.body).not_to include("onclick=")
    end
  end

  describe ".pages_tailwind_head" do
    let(:manifest_path) { Rails.root.join("public/pages-tailwind-manifest.json") }
    let(:css_path) { Rails.root.join("public/pages-tailwind.css") }
    let(:fingerprinted_path) { Rails.root.join("public", "assets/pages/pages-tailwind-0123456789ab.css") }

    before do
      described_class.remove_instance_variable(:@pages_tailwind_head) if described_class.instance_variable_defined?(:@pages_tailwind_head)
      allow(File).to receive(:exist?).and_call_original
      allow(File).to receive(:read).and_call_original
    end

    after do
      described_class.remove_instance_variable(:@pages_tailwind_head) if described_class.instance_variable_defined?(:@pages_tailwind_head)
    end

    it "links to the fingerprinted stylesheet on the asset host when the manifest and file exist" do
      allow(File).to receive(:exist?).with(manifest_path).and_return(true)
      allow(File).to receive(:read).with(manifest_path).and_return({ "pages-tailwind.css" => "assets/pages/pages-tailwind-0123456789ab.css" }.to_json)
      allow(File).to receive(:exist?).with(fingerprinted_path).and_return(true)

      expect(described_class.pages_tailwind_head).to eq(
        %(<link rel="stylesheet" href="#{RendersCustomHtmlPages::PAGES_TAILWIND_ASSET_HOST}/assets/pages/pages-tailwind-0123456789ab.css">)
      )
    end

    it "falls back to inlining the un-fingerprinted build when the manifest is missing" do
      allow(File).to receive(:exist?).with(manifest_path).and_return(false)
      allow(File).to receive(:exist?).with(css_path).and_return(true)
      allow(File).to receive(:read).with(css_path).and_return(".hero{display:block}")

      expect(described_class.pages_tailwind_head).to eq("<style>.hero{display:block}</style>")
    end

    it "falls back to inlining when the manifest points at a file that is not on disk" do
      allow(File).to receive(:exist?).with(manifest_path).and_return(true)
      allow(File).to receive(:read).with(manifest_path).and_return({ "pages-tailwind.css" => "assets/pages/pages-tailwind-0123456789ab.css" }.to_json)
      allow(File).to receive(:exist?).with(fingerprinted_path).and_return(false)
      allow(File).to receive(:exist?).with(css_path).and_return(true)
      allow(File).to receive(:read).with(css_path).and_return(".hero{display:block}")

      expect(described_class.pages_tailwind_head).to eq("<style>.hero{display:block}</style>")
    end

    it "ignores a manifest entry that does not look like a build output" do
      allow(File).to receive(:exist?).with(manifest_path).and_return(true)
      allow(File).to receive(:read).with(manifest_path).and_return({ "pages-tailwind.css" => "../../etc/passwd" }.to_json)
      allow(File).to receive(:exist?).with(css_path).and_return(true)
      allow(File).to receive(:read).with(css_path).and_return(".hero{display:block}")

      expect(described_class.pages_tailwind_head).to eq("<style>.hero{display:block}</style>")
    end

    it "does not memoize a missing Tailwind build artifact" do
      allow(File).to receive(:exist?).with(manifest_path).and_return(false)
      allow(File).to receive(:exist?).with(css_path).and_return(false, true)
      allow(File).to receive(:read).with(css_path).and_return(".hero{display:block}")

      expect(described_class.pages_tailwind_head).to eq("")
      expect(described_class.pages_tailwind_head).to eq("<style>.hero{display:block}</style>")
    end
  end

  describe ".tailwind_v3_gradient_compat_head" do
    # Regression coverage for gumroad-private#1357: our injected Tailwind v4
    # build registers the gradient custom properties as strictly <color> via
    # @property, which is document-global. Tailwind v3 (loaded from the CDN by
    # seller/agent pages) writes "<color> <position>" into those same
    # properties, so the browser rejects the declaration and substitutes the
    # registered initial-value #0000 — every v3 gradient silently renders
    # transparent. Re-registering with syntax:"*" accepts v3's value shape.
    it "emits the universal-syntax re-registration for a page that loads the v3 CDN" do
      html = described_class.tailwind_v3_gradient_compat_head(
        %(<script src="https://cdn.tailwindcss.com"></script><div class="bg-gradient-to-br from-red-500 to-blue-500"></div>)
      )

      expect(html).to include("@property --tw-gradient-from")
      expect(html).to include(%(syntax:"*"))
      # All six variables v3 writes into must be re-registered: the three color
      # stops and the three positions (v3 writes an empty value into the
      # position variables, which fails v4's <length-percentage> registration
      # the same way a "color position" pair fails its <color> registration).
      %w[
        --tw-gradient-from --tw-gradient-via --tw-gradient-to
        --tw-gradient-from-position --tw-gradient-via-position --tw-gradient-to-position
      ].each do |property|
        expect(html).to include("@property #{property}{")
      end
      expect(html).not_to include(%(syntax:"<color>"))
    end

    it "emits the shim when the CDN host is written in a different case" do
      # Hostnames are case-insensitive and the sanitizer downcases before
      # comparing, so this page really does load Tailwind v3 and needs the shim.
      expect(described_class.tailwind_v3_gradient_compat_head(
               %(<script src="https://CDN.Tailwindcss.com"></script><div class="bg-gradient-to-br from-red-500 to-blue-500"></div>)
             )).to include(%(@property --tw-gradient-from{syntax:"*"))
    end

    it "emits nothing for a page that does not load the v3 CDN" do
      expect(described_class.tailwind_v3_gradient_compat_head(
               %(<div class="bg-linear-to-br from-red-500 to-blue-500">no v3 here</div>)
             )).to eq("")
    end

    it "emits nothing for blank or nil page HTML" do
      expect(described_class.tailwind_v3_gradient_compat_head(nil)).to eq("")
      expect(described_class.tailwind_v3_gradient_compat_head("")).to eq("")
    end
  end

  describe "GET landing_iframe_content Tailwind v3 gradient compatibility" do
    it "injects the compatibility shim AFTER the platform stylesheet when the page loads the v3 CDN" do
      # The test environment has no built Tailwind artifact, so pages_tailwind_head
      # returns "" here and the real <link> never appears. Stub it, because the
      # ORDER of the two is the whole point of this test: for duplicate @property
      # rules the LAST registration wins, so a shim emitted before our v4
      # stylesheet would be overwritten by it and fix nothing.
      allow(described_class).to receive(:pages_tailwind_head)
        .and_return(%(<link rel="stylesheet" href="https://assets.example.com/pages-tailwind-abc.css">))
      product.update!(custom_html: %(<script src="https://cdn.tailwindcss.com"></script><div class="bg-gradient-to-br from-red-500 to-blue-500">panel</div>))

      get :landing_iframe_content, params: { id: product.unique_permalink }

      shim_position = response.body.index("@property --tw-gradient-from")
      tailwind_position = response.body.index("pages-tailwind-abc.css")
      expect(shim_position).to be_present
      expect(tailwind_position).to be_present
      expect(shim_position).to be > tailwind_position
    end

    it "does not inject the shim for a page with no v3 CDN script" do
      product.update!(custom_html: %(<div class="bg-linear-to-br from-red-500 to-blue-500">panel</div>))

      get :landing_iframe_content, params: { id: product.unique_permalink }

      expect(response.body).not_to include("@property --tw-gradient-from")
    end
  end

  describe "POST update (internal dashboard, session-authed Reset flow)" do
    before { sign_in seller }

    it "clears the landing page via the Reset button (custom_html: null)" do
      expect(product.reload.custom_html).to be_present

      post :update, params: { id: product.unique_permalink, custom_html: nil }

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(true)
      expect(product.reload.custom_html).to be_nil
    end

    it "does not clear other product fields during a custom_html-only reset" do
      product.update!(description: "Existing description")
      product.save_custom_attributes([{ name: "Material", value: "Cotton" }])
      product.save_tags!(["launch"])

      post :update, params: { id: product.unique_permalink, custom_html: nil }

      product.reload
      expect(response.parsed_body["success"]).to eq(true)
      expect(product.description).to eq("Existing description")
      expect(product.custom_attributes).to eq([{ "name" => "Material", "value" => "Cotton" }])
      expect(product.tags.pluck(:name)).to eq(["launch"])
    end

    it "rejects publishing custom_html through the internal update path" do
      post :update, params: { id: product.unique_permalink, custom_html: %(<section><script src="https://evil.com/x.js"></script><h1>Hi</h1></section>) }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error_message"]).to match(/use the api.*dashboard only supports removing/i)
      expect(product.reload.custom_html).to eq("<section><h1>Live landing page</h1></section>")
    end

    it "locks the product row before removing custom_html" do
      expect_any_instance_of(Link).to receive(:with_lock).and_call_original

      post :update, params: { id: product.unique_permalink, custom_html: nil }

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to eq(true)
      expect(product.reload.custom_html).to be_nil
    end

    it "rejects a mixed custom_html update so it can't reach the destructive partial-update path" do
      # The editor strips custom_html from its full-form save and the Remove
      # button sends custom_html on its own, so a request mixing custom_html with
      # other fields is not a real client flow. Reject it rather than let it fall
      # through to the partial-update path that would clear omitted collections
      # (rich content, covers, shipping); multi-field custom_html writes go
      # through the API v2 endpoint instead.
      product.update!(description: "Existing description")

      post :update, params: { id: product.unique_permalink, name: "Renamed", custom_html: "<section>New</section>" }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error_message"]).to match(/use the api.*dashboard only supports removing/i)
      product.reload
      expect(product.name).not_to eq("Renamed")
      expect(product.custom_html).to eq("<section><h1>Live landing page</h1></section>")
      expect(product.description).to eq("Existing description")
    end
  end

  describe "when the custom_html_pages feature is disabled" do
    before { Feature.deactivate_user(:custom_html_pages, seller) }

    it "renders the default product page instead of the custom_html wrapper" do
      get :show, params: { id: product.unique_permalink }

      expect(response).to be_successful
      expect(response.body).not_to include(%(src="/l/#{product.unique_permalink}/landing/embed"))
    end

    it "404s the landing embed endpoint" do
      get :landing_iframe_content, params: { id: product.unique_permalink }

      expect(response).to have_http_status(:not_found)
    end

    it "ignores custom_html on the internal update path, leaving the live page untouched" do
      sign_in seller

      post :update, params: { id: product.unique_permalink, name: "Renamed", custom_html: "<section>New HTML</section>" }

      expect(response).to be_successful
      product.reload
      expect(product.name).to eq("Renamed")
      expect(product.custom_html).to eq("<section><h1>Live landing page</h1></section>")
    end
  end

  describe "owner live-reload poll on the wrapper" do
    it "injects the version poll for the signed-in owner" do
      sign_in seller

      get :show, params: { id: product.unique_permalink }

      expect(response.body).to include("/l/#{product.unique_permalink}/landing/version")
    end

    it "omits the poll for anonymous visitors" do
      get :show, params: { id: product.unique_permalink }

      expect(response.body).not_to include("/landing/version")
    end
  end

  describe "GET landing_version" do
    it "reports the live page with a version token to the owner" do
      sign_in seller

      get :landing_version, params: { id: product.unique_permalink }

      expect(response).to be_successful
      expect(response.parsed_body["present"]).to be(true)
      expect(response.parsed_body["version"]).to be_a(Integer)
    end

    it "reports present:false once the custom_html is cleared" do
      sign_in seller
      product.update!(custom_html: "")

      get :landing_version, params: { id: product.unique_permalink }

      expect(response.parsed_body["present"]).to be(false)
    end

    it "reports present:false to an anonymous caller, never leaking the edit timestamp" do
      get :landing_version, params: { id: product.unique_permalink }

      expect(response.parsed_body["present"]).to be(false)
      expect(response.parsed_body["version"]).to be_nil
    end
  end
end
