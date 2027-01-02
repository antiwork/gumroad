# frozen_string_literal: true

require "spec_helper"
require "inertia_rails/rspec"

describe UsersController, :vcr, type: :controller do
  CUSTOM_HTML_CSP = RendersCustomHtmlPages::CUSTOM_HTML_CSP

  let(:seller) { create(:user, name: "Jane Doe", bio: "Maker of things") }

  before do
    @request.host = URI.parse(seller.subdomain_with_protocol).host
    seller.update!(custom_html: "<section><h1>Live profile page</h1></section>")
    Feature.activate_user(:custom_html_pages, seller)
  end

  describe "GET show with custom_html" do
    it "renders a wrapper page with an iframe pointing at the landing endpoint" do
      get :show
      expect(response).to be_successful
      expect(response.body).to include("<title>#{seller.name_or_username}</title>")
      expect(response.body).to include(%(property="og:title"))
      expect(response.body).to include(%(src="/landing/embed"))
      expect(response.body).not_to include("<h1>Live profile page</h1>")
    end

    it "adds no banner when the document carries no flash" do
      get :show
      expect(response).to be_successful
      # The flashed case is driven through the real confirm redirect in
      # spec/requests/profile_custom_html_spec.rb; a controller test cannot plant
      # a flash of its own, so this pins the other half: no chrome when empty.
      expect(response.body).not_to include(%(id="gumroad-flash-banner"))
    end

    describe "head tags on a custom domain" do
      before do
        CustomDomain.create(domain: "pinned-scheme.example.com", user: seller)
        @request.host = "pinned-scheme.example.com"
      end

      it "pins the canonical and og:url scheme to the app protocol, not the request's" do
        # the request arrives over http; only PROTOCOL may decide the emitted scheme
        stub_const("PROTOCOL", "https")

        get :show

        expect(response.body).to include(%(rel="canonical" href="https://pinned-scheme.example.com/"))
        expect(response.body).to include(%(property="og:url" content="https://pinned-scheme.example.com/"))
      end

      it "emits the same description the standard profile head does" do
        get :show

        expect(response.body).to include(%(<meta name="description" content="Maker of things">))
        expect(response.body).to include(%(property="og:description" content="Maker of things">))
      end

      it "uses the seller's SEO title and description over the name and bio" do
        seller.seller_profile.update!(seo_title: "Jane's studio", seo_description: "Posters & prints.")

        get :show

        expect(response.body).to include("<title>Jane&#39;s studio</title>")
        expect(response.body).to include(%(property="og:title" content="Jane&#39;s studio"))
        expect(response.body).to include(%(<meta name="description" content="Posters &amp; prints.">))
        expect(response.body).to include(%(property="og:description" content="Posters &amp; prints.">))
        expect(response.body).to include(%(title="Jane Doe"))
      end

      it "names the creator when the seller has no bio" do
        seller.update!(bio: nil)

        get :show

        description = "Get the latest products and updates from Jane Doe on Gumroad."
        expect(response.body).to include(%(<meta name="description" content="#{description}">))
        expect(response.body).to include(%(property="og:description" content="#{description}">))
      end
    end

    it "sandboxes the iframe without same-origin or top-navigation" do
      get :show
      expect(response.body).to include(%(sandbox="#{RendersCustomHtmlPages::CUSTOM_HTML_SANDBOX}"))
      expect(response.body).not_to include("allow-same-origin")
      expect(response.body).not_to include("allow-top-navigation")
    end

    it "does not embed a checkout bridge — a profile has no native buy button" do
      get :show
      expect(response.body).not_to include("gumroad:checkout")
      expect(response.body).not_to include("wanted=true")
    end

    it "embeds the gumroad:navigate listener so store links can reach the top-level window" do
      get :show
      expect(response.body).to include("gumroad:navigate")
      expect(response.body).to include("STORE_HOSTNAMES")
      # Opaque-origin e.origin isn't usable (Chrome reports "null", other
      # engines report the frame URL). Gate on e.source only.
      expect(response.body).not_to include('e.origin !== "null"')
      expect(response.body).to include("e.source !== frame.contentWindow")
    end

    describe "facebook-domain-verification meta tag" do
      before do
        seller.update!(
          enable_verify_domain_third_party_services: true,
          facebook_meta_tag: '<meta name="facebook-domain-verification" content="abc123verifycode" />'
        )
        CustomDomain.create(domain: "fb-verify-wrapper.example.com", user: seller)
        @request.host = "fb-verify-wrapper.example.com"
      end

      it "renders the tag in the hand-built wrapper head on a custom domain" do
        get :show

        expect(response.body).to include(%(src="/landing/embed"))
        expect(response.body).to include(%(<meta name="facebook-domain-verification" content="abc123verifycode">))
      end

      it "does not render the tag when domain verification is disabled" do
        seller.update!(enable_verify_domain_third_party_services: false)

        get :show

        expect(response.body).to include(%(src="/landing/embed"))
        expect(response.body).not_to include(%(name="facebook-domain-verification"))
      end

      it "renders the tag when the saved tag uses single quotes" do
        seller.update!(facebook_meta_tag: "<meta name='facebook-domain-verification' content='abc123verifycode' />")

        get :show

        expect(response.body).to include(%(src="/landing/embed"))
        expect(response.body).to include(%(<meta name="facebook-domain-verification" content="abc123verifycode">))
      end
    end

    describe "google-site-verification meta tag" do
      before do
        seller.update!(
          enable_verify_domain_third_party_services: true,
          google_meta_tag: "<meta name='google-site-verification' content='Kz9kR2q1Vw7t3YpLm8nB4sXc6Df0Gh5JjUaEiOx' />"
        )
        CustomDomain.create(domain: "google-verify-wrapper.example.com", user: seller)
        @request.host = "google-verify-wrapper.example.com"
      end

      it "renders the tag in the hand-built wrapper head on a custom domain" do
        get :show

        expect(response.body).to include(%(src="/landing/embed"))
        expect(response.body).to include(
          %(<meta name="google-site-verification" content="Kz9kR2q1Vw7t3YpLm8nB4sXc6Df0Gh5JjUaEiOx">)
        )
      end

      it "does not render the tag when domain verification is disabled" do
        seller.update!(enable_verify_domain_third_party_services: false)

        get :show

        expect(response.body).to include(%(src="/landing/embed"))
        expect(response.body).not_to include(%(name="google-site-verification"))
      end

      # The wrapper builds its own <head> instead of going through set_meta_tag,
      # so it is NOT behind CustomDomainConfig's GumroadDomainConstraint branch:
      # a custom-HTML storefront on its {username}.gumroad.com subdomain serves
      # the tag too. The settings copy and help article 174 said otherwise and
      # a support reply repeated it to a seller (2026-12-09, gp#5507).
      it "renders the tag on the subdomain, not only on a custom domain" do
        @request.host = URI.parse(seller.subdomain_with_protocol).host

        get :show

        expect(response.body).to include(%(src="/landing/embed"))
        expect(response.body).to include(
          %(<meta name="google-site-verification" content="Kz9kR2q1Vw7t3YpLm8nB4sXc6Df0Gh5JjUaEiOx">)
        )
      end

      # The other half of what help article 174 promises: the tag rides the
      # hand-built wrapper head, so a profile WITHOUT custom HTML gets none of
      # it on its subdomain, and Search Console cannot verify that address.
      it "does not render the tag on a standard subdomain profile" do
        seller.update!(custom_html: "")
        @request.host = URI.parse(seller.subdomain_with_protocol).host

        get :show

        expect(response.body).not_to include(%(src="/landing/embed"))
        expect(response.body).not_to include(%(name="google-site-verification"))
      end
    end

    it "embeds the trusted products-wrapper listener with the landing products endpoint" do
      get :show
      expect(response.body).to include("data-gumroad-products-wrapper")
      expect(response.body).to include("gumroad:products:result")
      expect(response.body).to include("/landing/products")
      # Opaque-origin e.origin isn't usable (Chrome reports "null", other
      # engines report the frame URL). Gate on e.source only.
      expect(response.body).not_to include('e.origin !== "null"')
      expect(response.body).to include("e.source !== frame.contentWindow")
    end

    it "echoes the asking document's token on the products reply" do
      get :show

      # The page-side bridge discards any reply whose documentToken isn't the
      # one it minted, so a reply omitting it never resolves the page's promise.
      reply_body = response.body[/function reply\(payload\) \{(.*?)\n\s*\}/m, 1]
      expect(reply_body).to include("documentToken")
    end

    it "falls back to the default profile page when custom_html is blank" do
      seller.update!(custom_html: nil)

      get :show

      expect(response.body).not_to include(%(src="/landing/embed"))
      expect(response).to be_successful
    end

    it "answers the JSON profile payload, not the custom-HTML wrapper" do
      get :show, format: :json

      expect(response).to be_successful
      expect(response.body).not_to include(%(src="/landing/embed"))
      expect(response.media_type).to eq("application/json")
    end
  end

  describe "GET coffee with a product custom_html" do
    let(:seller) { create(:user, :eligible_for_service_products, name: "Jane Doe", bio: "Maker of things") }

    let!(:coffee) do
      create(:product, name: "Buy me a coffee", user: seller, native_type: Link::NATIVE_TYPE_COFFEE,
                       custom_html: "<section><h1>Live coffee landing page</h1></section>")
    end

    it "serves the custom landing page at /coffee, the coffee product's canonical URL" do
      get :coffee

      expect(response).to be_successful
      expect(response.body).to include(%(id="gumroad-landing-frame"))
      expect(response.body).to include(%(src="/l/#{coffee.unique_permalink}/landing/embed"))
      expect(response.body).to include(%(sandbox="#{RendersCustomHtmlPages::CUSTOM_HTML_SANDBOX}"))
      expect(response.body).not_to include("Live coffee landing page")
    end

    it "carries ?clear_cart=true to checkout" do
      get :coffee, params: { clear_cart: "true" }

      expect(response.body).to include(%(BASE_CHECKOUT = "/l/#{coffee.unique_permalink}?wanted=true\\u0026clear_cart=true"))
    end

    it "carries the page URL's affiliate id to checkout" do
      get :coffee, params: { affiliate_id: "12345" }

      expect(response.body).to include(%(BASE_CHECKOUT = "/l/#{coffee.unique_permalink}?wanted=true\\u0026affiliate_id=12345"))
    end

    it "canonicalizes to the coffee URL rather than the short link" do
      get :coffee

      expect(response.body).to include(%(rel="canonical" href="#{custom_domain_coffee_url(host: seller.subdomain_with_protocol)}"))
    end

    it "renders the standard coffee page for the custom page's buy button (?wanted=true)", inertia: true do
      get :coffee, params: { wanted: "true" }

      expect(inertia.component).to eq("Users/Coffee")
      expect(response.body).not_to include("gumroad-landing-frame")
    end

    it "renders the standard coffee page for ?native=true", inertia: true do
      get :coffee, params: { native: "true" }

      expect(inertia.component).to eq("Users/Coffee")
      expect(response.body).not_to include("gumroad-landing-frame")
    end

    it "sends a buyer who just paid to the standard coffee page" do
      get :coffee, params: { purchase_email: "buyer@example.com" }

      expect(response).to redirect_to("/coffee?native=true")
    end

    it "renders the standard coffee page when the custom_html_pages feature is off", inertia: true do
      Feature.deactivate_user(:custom_html_pages, seller)

      get :coffee

      expect(inertia.component).to eq("Users/Coffee")
      expect(response.body).not_to include("gumroad-landing-frame")
    end
  end

  describe "GET landing_iframe_content" do
    it "renders the seller's HTML inside a chromeless document" do
      get :landing_iframe_content
      expect(response).to be_successful
      expect(response.body).to include("<h1>Live profile page</h1>")
      expect(response.body).to start_with("<!doctype html>")
    end

    it "fetches the seller for the landing page HTML on the primary" do
      pinned_during_fetch = nil
      allow(controller).to receive(:set_user_and_custom_domain_config).and_wrap_original do |method, *args|
        pinned_during_fetch = ApplicationRecord.connected_to_stack.any? do |entry|
          entry[:role] == :writing && entry[:klasses].include?(ApplicationRecord)
        end
        method.call(*args)
      end

      get :landing_iframe_content

      expect(response).to be_successful
      expect(pinned_during_fetch).to eq(true)
    end

    it "applies the strict CSP and iframe-friendly response headers" do
      get :landing_iframe_content
      expect(response.headers["Content-Security-Policy"]).to eq(CUSTOM_HTML_CSP)
      expect(response.headers["Content-Security-Policy"]).to include("sandbox #{RendersCustomHtmlPages::CUSTOM_HTML_SANDBOX}")
      expect(response.headers["Content-Security-Policy"]).not_to include("allow-same-origin")
      expect(response.headers["Content-Security-Policy"]).not_to include("allow-top-navigation")
      expect(response.headers["X-Frame-Options"]).to eq("SAMEORIGIN")
      expect(response.headers["Referrer-Policy"]).to eq("no-referrer")
      expect(response.headers["Content-Type"]).to include("text/html")
      expect(response.headers["Content-Type"]).to include("charset=utf-8")
    end

    it "404s when the profile has no custom_html" do
      seller.update!(custom_html: nil)
      get :landing_iframe_content
      expect(response).to have_http_status(:not_found)
    end

    it "interpolates data-gumroad-field markers with live profile values" do
      seller.update!(custom_html: %(<h1 data-gumroad-field="name">placeholder</h1><p data-gumroad-field="bio">x</p>))

      get :landing_iframe_content

      expect(response.body).to include(">#{seller.name_or_username}<")
      expect(response.body).to include(">#{seller.bio}<")
      expect(response.body).not_to include(">placeholder<")
    end

    it "embeds each option's live price in the gumroad-prices blob" do
      membership = create(:membership_product_with_preset_tiered_pricing, user: seller)
      seller.update!(custom_html: %(<div id="app"></div><script>document.getElementById("gumroad-prices")</script>))

      get :landing_iframe_content

      blob = Nokogiri::HTML(response.body).at_css("script#gumroad-prices").text
      options = JSON.parse(blob).dig(membership.general_permalink, "options")
      expect(options.map { _1.slice("name", "price") }).to eq([{ "name" => "First Tier", "price" => "$3 a month" },
                                                               { "name" => "Second Tier", "price" => "$5 a month" }])
    end

    it "fills an option-scoped price for a product's only option" do
      membership = create(:membership_product, user: seller, price_cents: 500)
      membership.tiers.sole.save_recurring_prices!("monthly" => { enabled: true, price_cents: 5_00 }, "yearly" => { enabled: true, price_cents: 50_00 })
      product = create(:product, user: seller, price_cents: 1000)
      create(:variant, variant_category: create(:variant_category, link: product), name: "Pro", price_difference_cents: 500)
      seller.update!(custom_html: %(<span data-gumroad-product="#{membership.general_permalink}" data-gumroad-option="#{membership.name}" data-gumroad-field="price">$0</span>) +
                                  %(<i data-gumroad-product="#{product.general_permalink}" data-gumroad-option="Pro" data-gumroad-field="price">$0</i>))

      get :landing_iframe_content

      expect(response.body).to include(%(data-gumroad-field="price">$5 a month</span>))
      expect(response.body).to include(%(data-gumroad-field="price">$15</i>))
    end

    it "does not embed a checkout bridge in the iframe document" do
      seller.update!(custom_html: %(<a data-gumroad-action="buy" href="/x">Buy</a>))

      get :landing_iframe_content

      expect(response.body).not_to include("gumroad:checkout")
      expect(response.body).not_to include("wanted=true")
    end

    it "embeds the store navigation bridge in the iframe document" do
      get :landing_iframe_content

      expect(response.body).to include("data-gumroad-navigation-bridge")
      expect(response.body).to include("gumroad:navigate")
    end

    it "embeds the products bridge in the iframe document" do
      get :landing_iframe_content

      expect(response.body).to include("data-gumroad-products-bridge")
      expect(response.body).to include("gumroad:products")
    end

    it "resolves the seller by username on the root domain" do
      @request.host = "app.test.gumroad.com"
      get :landing_iframe_content, params: { username: seller.username }
      expect(response).to be_successful
      expect(response.body).to include("<h1>Live profile page</h1>")
    end

    describe "name/bio live-update listener on ?preview" do
      it "injects the listener for the seller previewing their own page" do
        sign_in seller

        get :landing_iframe_content, params: { preview: true }

        expect(response.body).to include("gumroad:profile-fields")
      end

      it "injects the listener for a team member acting as the seller" do
        member = create(:user)
        create(:team_membership, user: member, seller:, role: TeamMembership::ROLE_ADMIN)
        cookies.encrypted[:current_seller_id] = seller.id
        sign_in member

        get :landing_iframe_content, params: { preview: true }

        expect(response.body).to include("gumroad:profile-fields")
      end

      it "omits the listener for a signed-in visitor who can't edit the profile" do
        sign_in create(:user)

        get :landing_iframe_content, params: { preview: true }

        expect(response.body).not_to include("gumroad:profile-fields")
      end

      it "omits the listener without the preview param" do
        sign_in seller

        get :landing_iframe_content

        expect(response.body).not_to include("gumroad:profile-fields")
      end
    end
  end

  describe "GET landing_products" do
    def create_products(count)
      # Deterministic distinct created_at values so ordering assertions can't flake on ties.
      count.times.map do |i|
        create(:product, user: seller, name: "Product #{i}", created_at: Time.utc(2026, 1, 1) + i.minutes)
      end
    end

    it "returns the requested slice with the catalogue total, newest first" do
      products = create_products(5)

      get :landing_products, params: { offset: 2, limit: 2 }

      expect(response).to be_successful
      body = response.parsed_body
      expect(body["success"]).to be(true)
      expect(body["offset"]).to eq(2)
      expect(body["limit"]).to eq(2)
      expect(body["products_total"]).to eq(5)
      expect(body["products"].map { |p| p["name"] }).to eq([products[2].name, products[1].name])
    end

    it "slices in the same order as the injected page 1 payload" do
      create_products(4)

      page_one = Pages::ProfileData.build(seller.reload)[:products].map { |p| p[:name] }
      get :landing_products, params: { offset: 2, limit: 2 }

      expect(response.parsed_body["products"].map { |p| p["name"] }).to eq(page_one[2..3])
    end

    it "slices the prices payload in lockstep when the page references prices" do
      seller.update!(custom_html: %(<div id="app"></div><script>document.getElementById("gumroad-prices")</script>))
      products = create_products(3)

      get :landing_products, params: { offset: 1, limit: 1 }

      prices = response.parsed_body["prices"]
      expect(prices.keys).to eq([products[1].general_permalink])
    end

    it "omits the prices build for pages that reference no price" do
      create_products(1)
      expect(Pages::ProductPrices).not_to receive(:build)

      get :landing_products, params: { offset: 0, limit: 1 }

      expect(response.parsed_body["prices"]).to eq({})
    end

    it "clamps the limit to MAX_ITEMS" do
      create_products(1)

      get :landing_products, params: { offset: 0, limit: 5000 }

      expect(response.parsed_body["limit"]).to eq(Pages::ProfileData::MAX_ITEMS)
    end

    it "rejects a non-integer or negative offset/limit" do
      aggregate_failures do
        [{ offset: -1, limit: 10 }, { offset: "abc", limit: 10 }, { offset: 0, limit: 0 },
         { offset: 0, limit: "abc" }, { offset: 1.5, limit: 10 }, { limit: 10 }, { offset: 0 }].each do |bad_params|
          get :landing_products, params: bad_params
          expect(response).to have_http_status(:bad_request), "expected 400 for #{bad_params.inspect}"
          expect(response.parsed_body["success"]).to be(false)
        end
      end
    end

    it "rejects an offset past the end of the catalogue, so a huge one cannot page the table" do
      create_products(2)

      aggregate_failures do
        # The last valid page starts at the total: it is legitimately empty, and a page asking for
        # it is how a client confirms it has read everything.
        get :landing_products, params: { offset: 2, limit: 2 }
        expect(response).to have_http_status(:ok)

        [3, 10_000, 10**12].each do |offset|
          get :landing_products, params: { offset:, limit: 2 }
          expect(response).to have_http_status(:bad_request), "expected 400 for offset #{offset}"
          expect(response.parsed_body["success"]).to be(false)
        end
      end
    end

    it "is never cacheable by shared caches — the prices half derives from the visitor's IP" do
      seller.update!(custom_html: %(<div data-gumroad-product="x"></div>))
      create_products(1)

      get :landing_products, params: { offset: 0, limit: 1 }

      expect(response.headers["Cache-Control"]).to include("private")
      expect(response.headers["Cache-Control"]).to include("no-store")
    end

    it "404s when the profile has no custom_html" do
      seller.update!(custom_html: nil)

      get :landing_products, params: { offset: 0, limit: 1 }

      expect(response).to have_http_status(:not_found)
    end

    # A slice served by a lagging replica can disagree with the first page the wrapper just
    # rendered, so this pins to primary before the seller lookup like the embed does.
    it "fetches the seller on the primary" do
      pinned_during_fetch = nil
      allow(controller).to receive(:set_user_and_custom_domain_config).and_wrap_original do |method, *args|
        pinned_during_fetch = ApplicationRecord.connected_to_stack.any? do |entry|
          entry[:role] == :writing && entry[:klasses].include?(ApplicationRecord)
        end
        method.call(*args)
      end

      get :landing_products, params: { offset: 0, limit: 1 }

      expect(response).to be_successful
      expect(pinned_during_fetch).to eq(true)
    end
  end

  describe "#profile_custom_html_wrapper_document" do
    it "points the iframe at the bare /landing/embed path on a custom/subdomain host" do
      controller.instance_variable_set(:@is_user_custom_domain, true)

      html = controller.send(:profile_custom_html_wrapper_document, seller)

      expect(html).to include(%(src="/landing/embed"))
    end

    it "points the iframe at the /:username/landing/embed path on the root domain" do
      controller.instance_variable_set(:@is_user_custom_domain, false)

      html = controller.send(:profile_custom_html_wrapper_document, seller)

      expect(html).to include(%(src="/#{seller.username}/landing/embed"))
    end

    it "escapes the seller's name for the title attribute" do
      seller.update!(name: %(Jane "</title><script>alert(1)</script>))
      controller.instance_variable_set(:@is_user_custom_domain, true)

      html = controller.send(:profile_custom_html_wrapper_document, seller)

      expect(html).not_to include("<script>alert(1)</script>")
    end

    it "paints the wrapper from the store theme before the iframe loads" do
      seller.seller_profile.update!(background_color: "#0a0d12")
      controller.instance_variable_set(:@is_user_custom_domain, true)

      html = controller.send(:profile_custom_html_wrapper_document, seller)

      expect(html).to include("html{background:#0a0d12}")
    end
  end

  describe "when the custom_html_pages feature is disabled" do
    before { Feature.deactivate_user(:custom_html_pages, seller) }

    it "renders the default profile page instead of the custom_html wrapper" do
      get :show

      expect(response).to be_successful
      expect(response.body).not_to include(%(src="/landing/embed"))
    end

    it "404s the landing embed endpoint" do
      get :landing_iframe_content

      expect(response).to have_http_status(:not_found)
    end
  end
end
