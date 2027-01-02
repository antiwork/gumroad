# frozen_string_literal: true

require "spec_helper"

describe HomeController do
  render_views

  describe "GET about" do
    it "names the footer's newsletter controls and social links" do
      get :about

      document = Nokogiri::HTML(response.body)
      newsletter = document.at_css('form[action="https://gumroad.com/follow_from_embed_form"]')
      expect(newsletter.at_css('input[aria-label="Email address"]')&.[]("type")).to eq("email")
      expect(newsletter.at_css('button[aria-label="Subscribe"]')&.[]("type")).to eq("submit")
      %w[X YouTube Instagram Facebook Pinterest].each do |destination|
        expect(document.at_css(%(a[aria-label="Gumroad on #{destination}"] svg))&.[]("aria-hidden")).to eq("true")
      end
    end

    it "renders the figure held in Redis" do
      $redis.set(RedisKey.prev_week_payout_usd, "424242")

      get :about

      expect(response).to be_successful
      expect(response.body).to include("$424,242")
    end

    it "renders the default figure instead of failing when the Redis read times out" do
      allow($redis).to receive(:get).and_call_original
      allow($redis).to receive(:get).with(RedisKey.prev_week_payout_usd)
        .and_raise(RedisClient::ReadTimeoutError.new("Waited 1.0 seconds"))

      get :about

      expect(response).to be_successful
      expect(response.body).to include("$3,129,297")
    end

    it "describes the organization and the website as JSON-LD" do
      get :about

      blocks = Nokogiri::HTML.parse(response.body)
        .css("script[type='application/ld+json']")
        .map { JSON.parse(_1.text) }
      organization = blocks.find { _1["@type"] == "Organization" }
      website = blocks.find { _1["@type"] == "WebSite" }

      expect(organization).to include(
        "name" => "Gumroad",
        "url" => root_url,
        "sameAs" => HomeController::ORGANIZATION_SAME_AS
      )
      expect(organization["logo"]).to start_with("http")
      expect(website).to include(
        "name" => "Gumroad",
        "url" => root_url,
        "publisher" => { "@id" => organization["@id"] }
      )
    end
  end

  describe "GET features_md" do
    it "returns markdown with the feature list" do
      get :features_md

      expect(response).to be_successful
      expect(response.content_type).to include("text/markdown")
      expect(response.body).to include("# Gumroad features")
      expect(response.body).to include("Digital products")
      expect(response.body).to include("Memberships")
      expect(response.body).to include("REST API")
    end
  end

  describe "GET pricing" do
    def page_text
      Nokogiri::HTML(response.body).text.squish
    end

    it "states each fee from the constants that billing uses" do
      stub_const("Purchase::GUMROAD_FLAT_FEE_PER_THOUSAND", 125)
      stub_const("Purchase::GUMROAD_FIXED_FEE_CENTS", 60)
      stub_const("Purchase::GUMROAD_DISCOVER_FEE_PER_THOUSAND", 255)
      stub_const("Purchase::PROCESSOR_FEE_PER_THOUSAND", 31)
      stub_const("Purchase::PROCESSOR_FIXED_FEE_CENTS", 40)
      stub_const("User::HIGH_VOLUME_FEE_PER_THOUSAND", 70)
      stub_const("User::HIGH_VOLUME_FEE_THRESHOLD_CENTS", 30_000_00)

      get :pricing

      expect(page_text).to include("You bring the customer 12.5% + $0.60", "plus card processing (3.1% + $0.40) or PayPal fees")
      expect(page_text).to include("We bring the customer 25.5%")
      expect(page_text).to include("You sell a lot 7% + $0.60", "Reach $30,000 in sales in a calendar month")
      # $20 less 15.6% and $1.00 when the creator brings the buyer, and less 25.5% when Discover does.
      expect(page_text).to include("you keep $15.88 when you bring the customer and $14.90 when Discover does")
    end

    it "offers the yearly rate only while sellers can get it" do
      get :pricing
      expect(page_text).not_to match(/\$100,000|yearly rate/)

      Feature.activate(:annual_high_volume_seller_fee)
      get :pricing
      expect(page_text).to include("Reach $100,000 in a calendar year, and it stays there through December 31.")
      expect(page_text).to include("The yearly rate is introductory, and we may change or end it sooner.")
    end

    it "says who can sell physical products and who pays tax on them in the EU" do
      get :pricing

      expect(page_text).to include("You can also sell physical products and ship them yourself once your account is at least 90 days old and has one completed payout and $1,000 in total sales.")
      expect(page_text).to include("when you ship a physical product to an EU country, your customer pays the import VAT")
      expect(page_text).not_to include("Outside of physical goods")
    end

    it "sets the title, description, canonical link, and share tags" do
      get :pricing

      description = "No monthly fee. Direct sales: 10% + 50¢, or 5% + 50¢ after $20,000 in a month, plus card processing. Discover sales: 30%. We handle sales tax and VAT."
      document = Nokogiri::HTML(response.body)
      expect(controller.send(:page_title)).to eq("Gumroad pricing: 10% + 50¢ direct, 30% via Discover")
      expect(document.at_css(%(meta[name="description"]))["content"]).to eq(description)
      expect(document.at_css(%(meta[property="og:title"]))["content"]).to eq("Gumroad pricing: 10% + 50¢ direct, 30% via Discover")
      expect(document.at_css(%(meta[property="og:description"]))["content"]).to eq(description)
      expect(document.at_css(%(meta[property="og:url"]))["content"]).to eq(pricing_url)
      expect(document.at_css(%(link[rel="canonical"]))["href"]).to eq(pricing_url)
    end
  end

  describe "GET small_bets" do
    it "renders successfully" do
      get :small_bets

      expect(response).to be_successful
      expect(controller.send(:page_title)).to eq("Small Bets by Gumroad")
      expect(assigns(:hide_layouts)).to be(true)
    end
  end

  describe "GET saas" do
    it "renders successfully" do
      get :saas

      expect(response).to be_successful
      expect(controller.send(:page_title)).to include("Gumroad for SaaS")
      expect(assigns(:hide_layouts)).to be(true)
    end

    it "states the monthly sales threshold for the 5% rate" do
      get :saas

      document = Nokogiri::HTML(response.body)
      expect(document.at_css("#pricing").text).to include("After $20,000 in a month")
      expect(document.at_css("#faq").text).to include("Once your paid sales in a calendar month reach $20,000")
      expect(document.text).not_to match(/lifetime sales/i)
    end

    it "offers the yearly rate only while sellers can get it" do
      get :saas
      expect(Nokogiri::HTML(response.body).at_css("#faq").text).not_to match(/\$100,000|yearly rate/)

      Feature.activate(:annual_high_volume_seller_fee)
      get :saas
      expect(Nokogiri::HTML(response.body).at_css("#faq").text).to include(
        "If your paid sales in a calendar year reach $100,000, you keep the 5% rate through December 31. The yearly rate is introductory, and we may change or end it sooner."
      )
    end

    it "builds the fee copy from the constants that billing uses" do
      stub_const("Purchase::GUMROAD_FLAT_FEE_PER_THOUSAND", 125)
      stub_const("Purchase::GUMROAD_FIXED_FEE_CENTS", 60)
      stub_const("Purchase::PROCESSOR_FEE_PER_THOUSAND", 31)
      stub_const("Purchase::PROCESSOR_FIXED_FEE_CENTS", 40)
      stub_const("User::HIGH_VOLUME_FEE_PER_THOUSAND", 70)

      get :saas

      text = Nokogiri::HTML(response.body).text
      expect(text).to include("12.5% + $0.60 per sale to start", "Plus card processing (3.1% + $0.40).")
      expect(text).to include("then 7% + $0.60. Card processing is 3.1% + $0.40 per sale.")
      expect(text).to include("When does the rate drop to 7%?", "are 7% + $0.60 instead of 12.5% + $0.60")
      expect(text).not_to include("$0.50", "$0.30", "2.9%")
    end

    it "gives the calculator every fee that billing charges on a direct card sale" do
      get :saas

      calculator = Nokogiri::HTML(response.body).at_css("[data-saas-calc]")
      expect(JSON.parse(calculator["data-saas-calc-fees"])).to eq(
        "volumeThresholdCents" => User::HIGH_VOLUME_FEE_THRESHOLD_CENTS,
        "gumroadPerThousand" => Purchase::GUMROAD_FLAT_FEE_PER_THOUSAND,
        "volumePerThousand" => User::HIGH_VOLUME_FEE_PER_THOUSAND,
        "gumroadFixedCents" => Purchase::GUMROAD_FIXED_FEE_CENTS,
        "processorPerThousand" => Purchase::PROCESSOR_FEE_PER_THOUSAND,
        "processorFixedCents" => Purchase::PROCESSOR_FIXED_FEE_CENTS
      )
      expect(calculator.text).to include("Gumroad fee", "Card processing")
    end
  end

  describe "GET sell_3d" do
    let!(:three_d) { Taxonomy.find_or_create_by!(slug: "3d", parent: nil) }

    context "when the sell_3d_page flag is off" do
      it "returns 404" do
        expect { get :sell_3d }.to raise_error(ActionController::RoutingError)
      end

      it "returns 404 for a signed-in user" do
        sign_in create(:user)

        expect { get :sell_3d }.to raise_error(ActionController::RoutingError)
      end

      it "renders for a user the flag is on for" do
        user = create(:user)
        Feature.activate_user(:sell_3d_page, user)
        sign_in user

        get :sell_3d

        expect(response).to be_successful
      end
    end

    context "when the sell_3d_page flag is on" do
      before { Feature.activate(:sell_3d_page) }

      it "renders the dated earnings, the 3D subcategories, and a link to sign up" do
        assets = Taxonomy.find_or_create_by!(slug: "3d-assets", parent: three_d)
        Taxonomy.find_or_create_by!(slug: "blender", parent: assets)
        Taxonomy.find_or_create_by!(slug: "rigging", parent: three_d)

        get :sell_3d

        expect(response).to be_successful
        expect(controller.send(:page_title)).to eq("Sell 3D models and assets on Gumroad")
        expect(assigns(:hide_layouts)).to be(true)

        document = Nokogiri::HTML(response.body)
        expect(document.at_css("#earnings").text.squish).to include("$692,318 earned by 3D creators on Gumroad in the 30 days to December 6, 2026")
        links = document.css("#what-sells a").to_h { |link| [link.text.squish.delete_suffix(" →"), link["href"]] }
        # The test database may hold the whole seeded taxonomy, so the page can list more than these three.
        expect(links).to include(
          "3D Assets" => UrlService.discover_full_path("/3d/3d-assets"),
          "Blender" => UrlService.discover_full_path("/3d/3d-assets/blender"),
          "Rigging" => UrlService.discover_full_path("/3d/rigging"),
        )
        expect(document.css(%(a[href="#{signup_path}"])).map { _1.text.squish }).to include("Start selling")
      end

      it "states each fee from the constants that billing uses" do
        stub_const("Purchase::GUMROAD_FLAT_FEE_PER_THOUSAND", 125)
        stub_const("Purchase::GUMROAD_DISCOVER_FEE_PER_THOUSAND", 255)
        stub_const("Purchase::PROCESSOR_FEE_PER_THOUSAND", 31)
        stub_const("User::HIGH_VOLUME_FEE_PER_THOUSAND", 70)

        get :sell_3d

        text = Nokogiri::HTML(response.body).text.squish
        expect(text).to include("12.5% + $0.50 For each sale through your profile or a direct link, plus card processing (3.1% + $0.30) or PayPal fees.")
        expect(text).to include("Our fee drops to 7% + $0.50 after $20,000 in a month.")
        expect(text).to include("25.5% For each sale to someone who finds you on Discover.")
      end

      it "leaves out the subcategory section when 3D has none" do
        three_d.children.destroy_all

        get :sell_3d

        expect(response).to be_successful
        expect(Nokogiri::HTML(response.body).at_css("#what-sells")).to be_nil
      end

      it "is not marked cacheable by a shared cache" do
        get :sell_3d

        expect(response.headers["Cache-Control"].to_s).not_to include("public")
      end
    end
  end

  describe "GET sell_ebooks" do
    it "sets the title, description, canonical link, and share tags" do
      get :sell_ebooks

      title = "Sell ebooks online with Gumroad: PDF, EPUB, and print"
      description = "Sell your ebook as a PDF or EPUB, and printed copies from the same page. No monthly fee. You pay 10% + 50¢ plus card processing on sales you bring."
      document = Nokogiri::HTML(response.body)
      expect(response).to be_successful
      expect(assigns(:hide_layouts)).to be(true)
      expect(controller.send(:page_title)).to eq(title)
      expect(document.at_css(%(meta[name="description"]))["content"]).to eq(description)
      expect(document.at_css(%(meta[property="og:title"]))["content"]).to eq(title)
      expect(document.at_css(%(meta[property="og:description"]))["content"]).to eq(description)
      expect(document.at_css(%(meta[property="og:url"]))["content"]).to eq(sell_ebooks_url)
      expect(document.at_css(%(link[rel="canonical"]))["href"]).to eq(sell_ebooks_url)
    end

    it "compares what an author keeps from a direct sale, a Discover sale, and a Kindle sale" do
      get :sell_ebooks

      section = Nokogiri::HTML(response.body).at_css("#what-you-keep")
      expect(section.at_css("h2").text).to eq("Keep $12.26 of a $14.99 ebook")
      rows = section.css("tbody tr").map { |row| row.css("th, td").map { _1.text.squish }.join(" ") }
      expect(rows).to eq(["$4.99 $3.55 $3.49 $3.49", "$9.99 $7.90 $6.99 $6.99", "$14.99 $12.26 $10.49 $5.25", "$24.99 $20.97 $17.49 $8.75"])
      expect(section.text).to include("outside the US and Canada comes out of the price")
    end

    it "states our fees from the constants that billing uses" do
      stub_const("Purchase::GUMROAD_FLAT_FEE_PER_THOUSAND", 125)
      stub_const("Purchase::GUMROAD_DISCOVER_FEE_PER_THOUSAND", 255)
      stub_const("Purchase::PROCESSOR_FEE_PER_THOUSAND", 31)
      stub_const("User::HIGH_VOLUME_FEE_PER_THOUSAND", 70)

      get :sell_ebooks

      section = Nokogiri::HTML(response.body).at_css("#what-you-keep")
      expect(section.text.squish).to include(
        "Our fee on a direct sale like this is 12.5% + $0.50, plus 3.1% + $0.30 for card processing.",
        "After $20,000 in sales in a month, our fee on new direct sales drops to 7% + $0.50.",
        "the fee is a flat 25.5% with processing included"
      )
      expect(section.at_css("tbody tr").text.squish).to start_with("$4.99 $3.41 $3.72")
    end

    it "offers the yearly rate only while sellers can get it" do
      get :sell_ebooks
      expect(response.body).not_to include("$100,000")

      Feature.activate(:annual_high_volume_seller_fee)

      get :sell_ebooks
      expect(Nokogiri::HTML(response.body).at_css("#what-you-keep").text).to include("After $100,000 in a year, you keep that rate through December 31.")
    end

    it "says who can sell printed copies, from the limits that the product editor uses" do
      stub_const("User::MIN_ACCOUNT_AGE_FOR_PHYSICAL_PRODUCTS", 60.days)
      stub_const("User::MIN_SALES_CENTS_VALUE_FOR_PHYSICAL_PRODUCTS", 500_00)

      get :sell_ebooks

      section = Nokogiri::HTML(response.body).at_css("#printed-copies")
      expect(section.text.squish).to include("once your account is 60 days old, with one completed payout and $500 in total sales")
      expect(section.at_css("a")["href"]).to eq("/help/article/126-setting-up-versions-on-a-digital-product#printed")
    end

    it "links to sign up" do
      get :sell_ebooks

      expect(Nokogiri::HTML(response.body).css(%(a[href="#{signup_path}"])).map { _1.text.squish }).to include("Sign up for Gumroad")
      expect(response.body).not_to include("&lt;a href")
    end
  end

  describe "marketing footer" do
    it "links to the creator pages and the comparison pages" do
      get :pricing

      links = Nokogiri::HTML(response.body).css("a").to_h { [_1.text.squish, _1["href"]] }
      expect(links).to include(
        "Sell ebooks" => "/sell/ebooks",
        "Sell 3D models" => "/sell/3d",
        "Sell SaaS" => "/saas",
        "Patreon alternative" => "/patreon-alternative",
        "Lemon Squeezy alternative" => "/lemon-squeezy-alternative"
      )
    end
  end

  describe "GET alternative" do
    it "shows what creators can sell and how fans find them on Patreon" do
      Feature.activate(:alternative_pages)
      get :alternative, params: { competitor: "patreon" }

      document = Nokogiri::HTML(response.body)
      expect(document.at_css("#comparison table").text).to include("Gumroad", "Patreon", "Memberships and one-time purchases", "Explore")
      expect(document.at_css("h1").text).not_to include("more than memberships")
      expect(controller.send(:page_title)).not_to include("more than memberships")
    end

    it "shows the payment deadline and links to the Lemon Squeezy migration guide" do
      Feature.activate(:alternative_pages)

      travel_to(Time.utc(2027, 1, 15, 12)) { get :alternative, params: { competitor: "lemon-squeezy" } }

      document = Nokogiri::HTML(response.body)
      expect(document.at_css("h1").parent.text).to include("March 31, 2027", "recommends starting by mid-January.")
      expect(document.at_css('a[href="https://docs.lemonsqueezy.com/migration"]')).to be_present
    end

    it "tells sellers to start now after the recommended start date" do
      Feature.activate(:alternative_pages)

      travel_to(Time.utc(2027, 1, 16, 12)) { get :alternative, params: { competitor: "lemon-squeezy" } }

      expect(Nokogiri::HTML(response.body).at_css("h1").parent.text).to include("so start now.")
      expect(response.body).not_to include("mid-January")
    end

    it "shows Gumroad's fee to Lemon Squeezy sellers without a comparison table" do
      Feature.activate(:alternative_pages)
      get :alternative, params: { competitor: "lemon-squeezy" }

      document = Nokogiri::HTML(response.body)
      expect(document.at_css("#fees").text.squish).to include("10% + $0.50", "$41.88")
      expect(document.at_css("#comparison")).to be_nil
    end

    it "says next to each amount a seller keeps that VAT and GST come out of the price outside the US and Canada" do
      Feature.activate(:alternative_pages)

      get :alternative, params: { competitor: "lemon-squeezy" }
      expect(Nokogiri::HTML(response.body).at_css("#fees").text).to include("outside the US and Canada comes out of the price")

      get :alternative, params: { competitor: "patreon" }
      expect(Nokogiri::HTML(response.body).text).to include("outside the US and Canada comes out of the price")

      get :saas
      expect(Nokogiri::HTML(response.body).at_css("[data-saas-calc-result-panel]").text).to include("outside the US and Canada comes out of the price")

      get :pricing
      expect(Nokogiri::HTML(response.body).text).to include("outside the US and Canada comes out of the price")
    end

    it "offers the yearly rate only while sellers can get it" do
      Feature.activate(:alternative_pages)

      get :alternative, params: { competitor: "lemon-squeezy" }
      expect(response.body).not_to include("$100,000")
      get :alternative, params: { competitor: "patreon" }
      expect(response.body).not_to include("$100,000")

      Feature.activate(:annual_high_volume_seller_fee)

      get :alternative, params: { competitor: "lemon-squeezy" }
      document = Nokogiri::HTML(response.body)
      expect(document.at_css("#fees").text).to include("After $20,000 in monthly sales or $100,000 in yearly sales")
      expect(document.at_css("#faq").text).to include("After $20,000 in monthly sales or $100,000 in yearly sales")

      get :alternative, params: { competitor: "patreon" }
      document = Nokogiri::HTML(response.body)
      expect(document.at_css("#comparison").text).to include("After $100,000 in a year, you keep the 5% rate through December 31.")
      expect(document.at_css("#faq").text).to include("reach $20,000 in a calendar month or $100,000 in a calendar year")
    end

    it "counts down the days until Lemon Squeezy stops payments" do
      Feature.activate(:alternative_pages)

      travel_to(Time.utc(2027, 3, 30, 12)) { get :alternative, params: { competitor: "lemon-squeezy" } }

      expect(Nokogiri::HTML(response.body).at_css("header").text).to include("1 day left")
    end

    it "removes the countdown on the day Lemon Squeezy stops payments" do
      Feature.activate(:alternative_pages)

      travel_to(Time.utc(2027, 3, 31, 12)) { get :alternative, params: { competitor: "lemon-squeezy" } }

      expect(response).to be_successful
      expect(response.body).not_to match(/\d+ days? left/)
      document = Nokogiri::HTML(response.body)
      expect(document.at_css("header").text).to include("Payments and subscription renewals stop on March 31, 2027.")
      expect(document.at_css("#faq").text).to include("Tell them when renewals stop")
    end

    it "helps sellers move after the payment deadline without telling them to prepare for it" do
      Feature.activate(:alternative_pages)

      travel_to(Time.utc(2027, 4, 1, 12)) { get :alternative, params: { competitor: "lemon-squeezy" } }

      document = Nokogiri::HTML(response.body)
      expect(controller.send(:page_title)).to eq("Move from Lemon Squeezy to Gumroad")
      expect(document.at_css("h1").text).to include("Move from Lemon Squeezy to Gumroad")
      expect(document.at_css("header").text).to include("Replace your old sales links")
      expect(document.at_css("#faq").text).to include("Tell them when renewals stopped")
      expect(document.text).not_to match(/shutting down|start now|mid-January|days? left|will not extend|stops processing payments/i)
      expect(document.at_css("#move").text).to include("create each product")
    end

    it "describes the importer when the visitor can use it" do
      user = create(:user)
      Feature.activate(:alternative_pages)
      Feature.activate_user(:lemon_squeezy_import, user)
      sign_in user

      get :alternative, params: { competitor: "lemon-squeezy" }

      move = Nokogiri::HTML(response.body).at_css("#move")
      expect(move.text).to include("Import one-time products")
      expect(move.at_css(%(a[href="#{lemon_squeezy_import_path}"]))).to be_present
    end

    it "describes a manual move when the visitor cannot use the importer" do
      Feature.activate(:alternative_pages)

      get :alternative, params: { competitor: "lemon-squeezy" }

      document = Nokogiri::HTML(response.body)
      expect(document.at_css("#move").text).to include("create each product")
      expect(document.at_css("#move").text).not_to match(/import/i)
      expect(response.body).not_to include(lemon_squeezy_import_path)
    end

    it "follows the importer's own access rule when an admin impersonates a seller" do
      admin = create(:admin_user)
      seller = create(:user)
      Feature.activate(:alternative_pages)
      Feature.activate_user(:lemon_squeezy_import, seller)
      sign_in admin
      controller.impersonate_user(seller)

      get :alternative, params: { competitor: "lemon-squeezy" }

      expect(response.body).not_to include(lemon_squeezy_import_path)
    end

    it "shows the weekly payout figure" do
      Feature.activate(:alternative_pages)
      $redis.set(RedisKey.prev_week_payout_usd, "1234567")

      get :alternative, params: { competitor: "patreon" }

      expect(Nokogiri::HTML(response.body).at_css("#proof").text).to include("$1,234,567")
    ensure
      $redis.del(RedisKey.prev_week_payout_usd)
    end

    { "lemon-squeezy" => "Lemon Squeezy", "patreon" => "Patreon" }.each do |slug, name|
      context "for #{name}" do
        context "when the alternative_pages flag is off" do
          it "returns 404" do
            expect { get :alternative, params: { competitor: slug } }.to raise_error(ActionController::RoutingError)
          end

          it "returns 404 for a signed-in user" do
            sign_in create(:user)

            expect { get :alternative, params: { competitor: slug } }.to raise_error(ActionController::RoutingError)
          end

          it "renders for a user the flag is on for" do
            user = create(:user)
            Feature.activate_user(:alternative_pages, user)
            sign_in user

            get :alternative, params: { competitor: slug }

            expect(response).to be_successful
          end
        end

        context "when the alternative_pages flag is on" do
          before { Feature.activate(:alternative_pages) }

          it "renders the page with its meta tags and a link to sign up" do
            travel_to(Time.utc(2027, 1, 15, 12)) { get :alternative, params: { competitor: slug } }

            expect(response).to be_successful
            expect(response).to render_template("home/alternatives/#{slug.underscore}")
            expect(controller.send(:page_title)).to eq(HomeController::ALTERNATIVES.fetch(slug)[:title])
            expect(assigns(:hide_layouts)).to be(true)

            document = Nokogiri::HTML(response.body)
            expect(document.at_css("h1").text).to include(name)
            expect(document.text.squish).to include("our standard fee on new direct sales drops to 5% + $0.50")
            expect(document.at_css("#faq").text).to include("If you have a custom fee, it still applies.")
            expect(document.at_css(%(link[rel="canonical"]))["href"]).to eq(alternative_url(competitor: slug))
            expect(document.css(%(a[href="#{signup_path}"])).map { _1.text.squish }).to include("Sign up for Gumroad")
            expect(document.css(%(a[href="#{features_path}"])).map { _1.text.squish }).to include("See all features")
            expect(response.body).not_to include("&lt;a href")
          end

          it "is not marked cacheable by a shared cache" do
            get :alternative, params: { competitor: slug }

            expect(response.headers["Cache-Control"].to_s).not_to include("public")
          end
        end
      end
    end
  end

  describe "GET dpa" do
    it "renders successfully" do
      get :dpa

      expect(response).to be_successful
      expect(controller.send(:page_title)).to eq("Gumroad data processing addendum")
      expect(response.body).to include("Data Processing")
      expect(response.body).to include("Subprocessors")
      expect(response.body).to include("International Transfers")
    end
  end
end
