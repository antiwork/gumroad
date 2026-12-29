# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe UsersController do
  render_views

  let(:creator) { create(:user, username: "creator") }
  let(:seller) { create(:named_seller) }

  describe "GET current_user_data" do
    context "when user is signed in" do
      before do
        sign_in seller
      end

      it "returns success with user data" do
        timezone_name = "America/Los_Angeles"
        timezone_offset = ActiveSupport::TimeZone[timezone_name].tzinfo.utc_offset

        get :current_user_data

        expect(response).to be_successful
        expect(response.parsed_body["success"]).to be true
        expect(response.parsed_body["user"]).to include(
          "id" => seller.external_id,
          "email" => seller.email,
          "name" => seller.display_name,
          "subdomain" => seller.subdomain,
          "avatar_url" => seller.avatar_url,
          "is_buyer" => seller.is_buyer?,
          "time_zone" => {
            "name" => timezone_name,
            "offset" => timezone_offset
          }
        )
      end
    end

    context "when user is not signed in" do
      it "returns unauthorized" do
        get :current_user_data

        expect(response).to have_http_status(:unauthorized)
        json = JSON.parse(response.body)
        expect(json["success"]).to be false
      end
    end
  end

  describe "#show" do
    it "404s if user isn't found in HTML format" do
      expect { get :show, params: { username: "creator" }, format: :html }
        .to raise_error(ActionController::RoutingError)
    end

    it "404s if user isn't found in JSON format" do
      get :show, params: { username: "creator" }, format: :json

      expect(response.status).to eq(404)
    end

    it "404s if no username is passed" do
      expect { get :show }.to raise_error(ActionController::RoutingError)
    end

    it "404s if the the extension isn't html or json" do
      create(:product, user: create(:user, username: "creator"), name: "onelolol")
      @request.host = "creator.test.gumroad.com"
      expect do
        get :show, params: { username: "creator", format: "txt" }
      end.to raise_error(ActionController::RoutingError)
    end

    it "sets a global affiliate cookie if affiliate_id is set in params" do
      affiliate = create(:user).global_affiliate
      user = create(:named_user)

      # skip redirection to profile page
      stub_const("ROOT_DOMAIN", "test.gumroad.com")
      @request.host = "#{user.username}.test.gumroad.com"

      get :show, params: { username: user.username, affiliate_id: affiliate.external_id_numeric }

      expect(response.cookies[affiliate.cookie_key]).to be_present
    end

    it "does not set an affiliate cookie if affiliate_id names a collaborator" do
      collaborator = create(:collaborator)
      user = create(:named_user)

      # skip redirection to profile page
      stub_const("ROOT_DOMAIN", "test.gumroad.com")
      @request.host = "#{user.username}.test.gumroad.com"

      get :show, params: { username: user.username, affiliate_id: collaborator.external_id_numeric }

      expect(response).to be_successful
      expect(response.cookies[collaborator.cookie_key]).to be_nil
    end

    describe "profile meta description" do
      before do
        stub_const("ROOT_DOMAIN", "test.gumroad.com")
        @request.host = "#{creator.username}.test.gumroad.com"
      end

      it "uses the creator's bio when they have one" do
        creator.update!(bio: "I write about woodworking.")

        get :show, params: { username: creator.username }

        html = Nokogiri::HTML.parse(response.body)
        expect(html.at_css('meta[name="description"]')["content"]).to eq("I write about woodworking.")
        expect(html.at_css('meta[property="og:description"]')["content"]).to eq("I write about woodworking.")
      end

      it "names the creator and the action when they have no bio" do
        creator.update!(bio: nil)

        get :show, params: { username: creator.username }

        html = Nokogiri::HTML.parse(response.body)
        expect(html.at_css('meta[name="description"]')["content"]).to eq("Get the latest products and updates from creator on Gumroad.")
        expect(html.at_css('meta[property="og:description"]')["content"]).to eq("Get the latest products and updates from creator on Gumroad.")
      end

      it "uses the seller's SEO title and description over the name and bio" do
        creator.update!(name: "Jane Doe", bio: "My bio")
        creator.seller_profile.update!(seo_title: "Hand-lettered posters", seo_description: "Posters and prints by Jane Doe.")

        get :show, params: { username: creator.username }

        html = Nokogiri::HTML.parse(response.body)
        expect(html.at_css("title").text).to eq("Hand-lettered posters")
        expect(html.at_css('meta[property="og:title"]')["content"]).to eq("Hand-lettered posters")
        expect(html.at_css('meta[name="description"]')["content"]).to eq("Posters and prints by Jane Doe.")
        expect(html.at_css('meta[property="og:description"]')["content"]).to eq("Posters and prints by Jane Doe.")
      end
    end

    context "when the user is deleted" do
      let(:creator) { create(:user, username: "creator", deleted_at: Time.current) }

      it "returns 404" do
        expect do
          get :show, params: { username: creator.username }
        end.to raise_error(ActionController::RoutingError)
      end
    end

    describe "json format" do
      let(:creator_user) { create(:user, username: "creator", name: "Creator Name", bio: "My bio") }

      before { @request.host = "creator.test.gumroad.com" }

      it "returns the public profile API payload" do
        product = create(:product, user: creator_user, name: "onelolol")
        section = create(:seller_profile_products_section, seller: creator_user, shown_products: [product.id])
        creator_user.seller_profile.update!(
          json_data: {
            "tabs" => [
              { "name" => "Products", "sections" => [section.id] },
            ],
          },
        )
        Link.import(force: true, refresh: true)

        get :show, params: { username: "creator", format: "json" }

        expect(response).to be_successful
        body = response.parsed_body
        expect(body["api_version"]).to eq(ProfilePresenter::PublicApiProps::API_VERSION)
        expect(body["id"]).to eq(creator_user.external_id)
        expect(body["username"]).to eq("creator")
        expect(body["name"]).to eq("Creator Name")
        expect(body["bio"]).to eq("My bio")
        expect(body["products"].map { _1["name"] }).to include("onelolol")
        expect(body["products"].first["id"]).to eq(product.external_id)
      end

      it "never leaks private seller fields" do
        create(:product, user: creator_user)

        get :show, params: { username: "creator", format: "json" }

        expect(response.parsed_body.keys).not_to include(
          "email", "password", "encrypted_password", "unpaid_balance_cents", "payment_address"
        )
      end
    end

    describe "redirection to subdomain for profile pages" do
      before do
        @user = create(:named_user)
      end

      context "when the request is from gumroad domain" do
        it "redirects to subdomain profile page" do
          get :show, params: { username: @user.username, sort: "price_asc" }

          expect(response).to redirect_to @user.subdomain_with_protocol + "/?sort=price_asc"
          expect(response).to have_http_status(:moved_permanently)
        end

        it "doesn't redirect JSON profile requests" do
          get :show, params: { username: @user.username, format: "json" }

          expect(response).to be_successful
          expect(response.parsed_body["username"]).to eq(@user.username)
        end
      end

      context "when the request is for the profile page on the custom domain" do
        before do
          create(:custom_domain, domain: "example.com", user: @user)
          @request.host = "example.com"
        end

        it "doesn't redirect to subdomain profile page" do
          get :show, params: { username: @user.username }

          expect(response).to be_successful
        end

        it "uses the custom domain in the public profile API payload" do
          product = create(:product, user: @user)
          section = create(:seller_profile_products_section, seller: @user, shown_products: [product.id])
          @user.seller_profile.update!(
            json_data: {
              "tabs" => [
                { "name" => "Products", "sections" => [section.id] },
              ],
            },
          )
          Link.import(force: true, refresh: true)

          get :show, params: { username: @user.username, format: "json" }

          expect(response.parsed_body["profile_url"]).to eq("http://example.com/")
          expect(response.parsed_body["products"].first["url"]).to eq("http://example.com/l/#{product.general_permalink}")
        end
      end

      context "when the request is for the profile page on the subdomain" do
        before do
          stub_const("ROOT_DOMAIN", "test.gumroad.com")
          @request.host = "#{@user.username}.test.gumroad.com"
        end

        it "doesn't redirect to subdomain profile page" do
          get :show, params: { username: @user.username }

          expect(response).to be_successful
        end
      end
    end

    describe "from subdomain" do
      before do
        stub_const("ROOT_DOMAIN", "test.gumroad.com")
      end

      context "when the subdomain is valid and present" do
        before do
          @user = create(:user, username: "testuser")
          create(:product, user: @user, name: "onelolol")
          @request.host = "testuser.test.gumroad.com"
          get :show
        end

        it "assigns the correct user based on the subdomain" do
          expect(assigns(:user)).to eq(@user)
        end

        it "renders the Inertia Users/Show page", inertia: true do
          expect(response).to be_successful
          expect(inertia.component).to eq("Users/Show")
        end
      end

      context "when the subdomain doesn't exist" do
        before do
          @request.host = "invalid.test.gumroad.com"
        end

        it "renders 404" do
          expect { get :show }.to raise_error(ActionController::RoutingError)
        end
      end
    end

    describe "from custom domain" do
      before do
        allow(Resolv::DNS).to receive_message_chain(:new, :getresources).and_return([double(name: "domains.gumroad.com")])
      end

      describe "when the custom domain is valid" do
        before do
          @user = create(:user, username: "dude")
          create(:product, user: @user, name: "onelolol")
          @domain = CustomDomain.create(domain: "www.example1.com", user: @user)
          @request.host = "www.example1.com"
          get :show
        end

        it "assigns the correct user based on the host" do
          expect(assigns(:user)).to eq(@user)
        end


        it "renders the Inertia Users/Show page", inertia: true do
          expect(response).to be_successful
          expect(inertia.component).to eq("Users/Show")
        end

        describe "when the host is another subdomain that is www with the same apex domain" do
          before do
            @request.host = "www.example1.com"
            get :show
          end

          it "correctly sets the user based on the apex domain" do
            expect(assigns(:user)).to eq(@user)
          end

          it "renders the Inertia Users/Show page", inertia: true do
            expect(response).to be_successful
            expect(inertia.component).to eq("Users/Show")
          end
        end

        describe "when the host is another subdomain that is not www with the same apex domain" do
          before do
            @request.host = "store.example1.com"
          end

          it "404s" do
            expect { get :show }.to raise_error(ActionController::RoutingError)
          end
        end
      end

      describe "when the domain requested is not saved as a custom domain" do
        before do
          @request.host = "not-example1.com"
        end

        it "404s" do
          expect { get :show }.to raise_error(ActionController::RoutingError)
        end
      end

      describe "facebook-domain-verification meta tag" do
        before do
          @user = create(:user, username: "fbverify")
          create(:product, user: @user)
          CustomDomain.create(domain: "fb-verify.example.com", user: @user)
          @request.host = "fb-verify.example.com"
        end

        it "renders the meta tag with the content extracted from the seller's facebook_meta_tag" do
          @user.update!(
            enable_verify_domain_third_party_services: true,
            facebook_meta_tag: '<meta name="facebook-domain-verification" content="abc123verifycode" />'
          )

          get :show

          expect(response.body).to include('content="abc123verifycode"')
          expect(response.body).not_to include('<meta name="facebook-domain-verification" inertia=')
        end

        it "does not render the meta tag when domain verification is disabled" do
          @user.update!(
            enable_verify_domain_third_party_services: false,
            facebook_meta_tag: '<meta name="facebook-domain-verification" content="abc123verifycode" />'
          )

          get :show

          expect(response.body).not_to include('name="facebook-domain-verification"')
        end
      end

      describe "google-site-verification meta tag" do
        before do
          @user = create(:user, username: "googleverify")
          create(:product, user: @user)
          CustomDomain.create(domain: "google-verify.example.com", user: @user)
          @request.host = "google-verify.example.com"
        end

        it "renders the meta tag next to the Facebook one" do
          @user.update!(
            enable_verify_domain_third_party_services: true,
            facebook_meta_tag: '<meta name="facebook-domain-verification" content="abc123verifycode" />',
            google_meta_tag: '<meta name="google-site-verification" content="Kz9kR2q1Vw7t3YpLm8nB4sXc6Df0Gh5JjUaEiOx" />'
          )

          get :show

          expect(response.body).to include('name="google-site-verification"')
          expect(response.body).to include('content="Kz9kR2q1Vw7t3YpLm8nB4sXc6Df0Gh5JjUaEiOx"')
          expect(response.body).to include('name="facebook-domain-verification"')
        end

        it "does not render the meta tag when domain verification is disabled" do
          @user.update!(
            enable_verify_domain_third_party_services: false,
            google_meta_tag: '<meta name="google-site-verification" content="Kz9kR2q1Vw7t3YpLm8nB4sXc6Df0Gh5JjUaEiOx" />'
          )

          get :show

          expect(response.body).not_to include('name="google-site-verification"')
        end
      end
    end

    context "with user signed in as admin for seller", inertia: true do
      let(:seller) { create(:named_seller) }
      let(:creator) { create(:user, username: "creator") }

      include_context "with user signed in as admin for seller"

      it "assigns the correct instance variables" do
        allow(ProfilePresenter).to receive(:new).and_call_original
        expect(ProfilePresenter).to receive(:new).with(seller: creator, pundit_user: controller.pundit_user).at_least(:once).and_call_original

        stub_const("ROOT_DOMAIN", "test.gumroad.com")
        @request.host = "#{creator.username}.test.gumroad.com"
        get :show, params: { username: creator.username }

        expect(inertia.props[:creator_profile][:external_id]).to eq(creator.external_id)
      end
    end

    context "with profile owner signed in", inertia: true do
      it "renders public profile props without inline section editing data" do
        product = create(:product, user: seller)
        section = create(:seller_profile_products_section, seller:, shown_products: [product.id])
        seller.seller_profile.update!(json_data: { tabs: [{ name: "", sections: [section.id] }] })
        sign_in seller
        stub_const("ROOT_DOMAIN", "test.gumroad.com")
        @request.host = "#{seller.username}.test.gumroad.com"

        get :show

        expect(inertia.props[:creator_profile][:can_edit]).to eq(true)
        expect(inertia.props).not_to have_key(:products)
        expect(inertia.props).not_to have_key(:posts)
        expect(inertia.props[:sections].sole).not_to have_key(:shown_products)
      end
    end

    describe "Elasticsearch queries cache", :sidekiq_inline, :elasticsearch_wait_for_refresh do
      it "caches @search_results and tracks cache hits/misses" do
        metrics_key = "#{ProfileSectionsPresenter::CACHE_KEY_PREFIX}-metrics"
        $redis.del(metrics_key)
        user = create(:user, username: "testuser")
        product = create(:product, user:)
        create(:seller_profile_products_section, seller: user, shown_products: [product.id])
        @request.host = "testuser.test.gumroad.com"

        get :show
        expect($redis.hgetall(metrics_key)).to eq("misses" => "1")

        get :show
        expect($redis.hgetall(metrics_key)).to eq("misses" => "1", "hits" => "1")

        product.update!(name: "something else")

        get :show
        expect($redis.hgetall(metrics_key)).to eq("misses" => "2", "hits" => "1")
      end
    end

    it "truncates the bio when it's longer than 300 characters" do
      @request.host = seller.subdomain
      seller.update!(bio: "f" * 301)
      get :show, params: { username: seller.username }
      expect(response.body).to have_selector("meta[name='description'][content='#{"f" * 300}']", visible: false)
    end

    describe "default font preload" do
      before { @request.host = seller.subdomain }

      it "preloads the default font from the asset host when the seller uses it" do
        original_asset_host = ActionController::Base.asset_host
        ActionController::Base.asset_host = "https://assets.example.com"

        get :show, params: { username: seller.username }

        expect(response.body).to have_selector(
          "head link[rel='preload'][as='font'][type='font/woff2'][crossorigin='anonymous']" \
          "[href='https://assets.example.com/fonts/ABCFavorit-Regular.woff2']",
          visible: false,
        )
      ensure
        ActionController::Base.asset_host = original_asset_host
      end

      it "does not preload the default font when the seller picked another font" do
        seller.seller_profile.update!(font: "Inter")

        get :show, params: { username: seller.username }

        expect(response.body).not_to have_selector("link[rel='preload'][as='font']", visible: false)
      end
    end

    describe "share card meta tags" do
      def meta_content(property)
        Nokogiri::HTML.parse(response.body).xpath("//meta[@property='#{property}']/@content").text
      end

      context "when the seller uploaded a storefront share image" do
        let!(:share_image_seller) { create(:named_seller, :with_subscribe_preview, username: "shareimageseller") }

        before do
          share_image_seller.seller_profile.share_image.attach(
            io: File.open(Rails.root.join("spec", "support", "fixtures", "smilie.png")),
            filename: "smilie.png",
            content_type: "image/png"
          )
          share_image_seller.seller_profile.save!
          @request.host = share_image_seller.subdomain
        end

        # The seller picked this image for their profile's previews, so it wins
        # over the generated card the same way the card wins over the avatar.
        it "serves it ahead of the generated card on og:image and twitter:image" do
          get :show, params: { username: share_image_seller.username }

          expect(share_image_seller.seller_profile.share_image_url).to be_present
          expect(meta_content("og:image")).to eq(share_image_seller.seller_profile.share_image_url)
          expect(meta_content("twitter:image")).to eq(share_image_seller.seller_profile.share_image_url)
          expect(meta_content("og:image")).to_not eq(share_image_seller.subscribe_preview_url)
        end

        it "describes the image with the seller's name and the uploaded type" do
          get :show, params: { username: share_image_seller.username }

          expect(meta_content("og:image:alt")).to eq(share_image_seller.name_or_username)
          expect(meta_content("og:image:type")).to eq("image/png")
        end

        it "serves the image even when the seller has no generated card" do
          share_image_seller.subscribe_preview.purge

          get :show, params: { username: share_image_seller.username }

          expect(share_image_seller.subscribe_preview_url).to be_nil
          expect(meta_content("og:image")).to eq(share_image_seller.seller_profile.share_image_url)
        end

        # The card's dimensions describe the generated PNG, not the seller's own
        # upload — advertising them here would lie to the crawler.
        it "does not advertise the generated card's dimensions" do
          get :show, params: { username: share_image_seller.username }

          expect(meta_content("og:image:width")).to be_empty
          expect(meta_content("og:image:height")).to be_empty
        end

        # "Subscribe to ..." describes the generated card, which the seller's own
        # image replaces, so the title carries their name instead.
        it "titles the card with the seller's name" do
          get :show, params: { username: share_image_seller.username }

          expect(meta_content("og:title")).to eq(share_image_seller.name)
        end

        it "keeps the seller's name as the title when there is no generated card behind the image" do
          share_image_seller.subscribe_preview.purge

          get :show, params: { username: share_image_seller.username }

          expect(meta_content("og:title")).to eq(share_image_seller.name)
        end

        it "restores the generated card when the seller removes the image" do
          share_image_seller.seller_profile.share_image.purge

          get :show, params: { username: share_image_seller.username }

          expect(meta_content("og:image")).to eq(share_image_seller.subscribe_preview_url)
          expect(meta_content("og:image:width")).to eq(SubscribePreviewGeneratorService::OUTPUT_WIDTH.to_s)
        end
      end

      context "when the seller has a subscribe preview" do
        let!(:preview_seller) { create(:named_seller, :with_subscribe_preview, username: "previewseller") }

        # Non-Twitter scrapers only read og:image, so serving the card on twitter:image alone left
        # them on Gumroad's global default (gumroad-private#1548).
        it "serves the branded card on og:image as well as twitter:image" do
          @request.host = preview_seller.subdomain
          get :show, params: { username: preview_seller.username }

          expect(preview_seller.subscribe_preview_url).to be_present
          expect(meta_content("og:image")).to eq(preview_seller.subscribe_preview_url)
          expect(meta_content("twitter:image")).to eq(preview_seller.subscribe_preview_url)
          expect(meta_content("og:image")).to_not include("opengraph_image")
        end

        it "describes the card with the seller's name on both og and twitter alts" do
          @request.host = preview_seller.subdomain
          get :show, params: { username: preview_seller.username }

          expect(meta_content("og:image:alt")).to eq(preview_seller.name_or_username)
          expect(meta_content("twitter:image:alt")).to eq(preview_seller.name_or_username)
        end

        # Without explicit dimensions Facebook's crawler processes the image
        # asynchronously and the first share after a scrape goes out imageless.
        it "advertises the card's pixel dimensions and type" do
          @request.host = preview_seller.subdomain
          get :show, params: { username: preview_seller.username }

          expect(meta_content("og:image:type")).to eq("image/png")
          expect(meta_content("og:image:width")).to eq(SubscribePreviewGeneratorService::OUTPUT_WIDTH.to_s)
          expect(meta_content("og:image:height")).to eq(SubscribePreviewGeneratorService::OUTPUT_HEIGHT.to_s)
        end

        # With only a preview attached either precedence order passes, so this is the
        # example that actually pins the card ahead of the avatar.
        it "prefers the card over an uploaded avatar when the seller has both" do
          preview_seller.avatar.attach(
            io: File.open(Rails.root.join("spec", "support", "fixtures", "smilie.png")),
            filename: "smilie.png",
            content_type: "image/png"
          )
          @request.host = preview_seller.subdomain
          get :show, params: { username: preview_seller.username }

          expect(meta_content("og:image")).to eq(preview_seller.subscribe_preview_url)
          expect(meta_content("og:image")).to_not eq(preview_seller.avatar_url)
        end
      end

      context "when the seller has no subscribe preview" do
        it "keeps the avatar fallback on og:image when the seller uploaded one" do
          avatar_seller = create(:named_seller, :with_avatar, username: "avatarseller")
          @request.host = avatar_seller.subdomain
          get :show, params: { username: avatar_seller.username }

          expect(avatar_seller.subscribe_preview_url).to be_nil
          expect(avatar_seller.avatar).to be_attached
          expect(meta_content("og:image")).to eq(avatar_seller.avatar_url)
          expect(meta_content("og:image:alt")).to eq("#{avatar_seller.name_or_username}'s profile picture")
          # An avatar is not the generated preview, so the title keeps the seller's
          # name rather than the "Subscribe to ..." phrasing.
          expect(meta_content("og:title")).to eq(avatar_seller.name)
          # The card's dimensions describe the generated PNG, not an arbitrary
          # avatar upload — advertising them here would lie to the crawler.
          expect(meta_content("og:image:width")).to be_empty
          expect(meta_content("og:image:height")).to be_empty
        end

        # avatar_url falls back to the default avatar, so a presence check here would
        # advertise Gumroad's grey placeholder as this seller's share image. Falling
        # through to PageMeta::Base's generic banner is the honest answer instead.
        it "falls back to Gumroad's generic banner when the seller has neither a card nor an avatar" do
          @request.host = seller.subdomain
          get :show, params: { username: seller.username }

          expect(seller.subscribe_preview_url).to be_nil
          expect(seller.avatar).to_not be_attached
          expect(meta_content("og:image")).to eq(ActionController::Base.helpers.image_path("opengraph_image.png"))
          expect(meta_content("og:image:alt")).to eq("Gumroad")
          # The page still renders a default avatar visually; what must not happen is
          # advertising that placeholder as the share image.
          expect(meta_content("og:image")).to_not include("gumroad-default-avatar")
        end
      end
    end
  end

  describe "#edit" do
    let(:seller) { create(:named_user) }

    before do
      stub_const("ROOT_DOMAIN", "test.gumroad.com")
    end

    it "redirects the profile owner from the subdomain shortcut to profile settings" do
      sign_in seller
      @request.host = "#{seller.username}.test.gumroad.com"

      get :edit

      expect(response).to redirect_to(profile_url(host: DOMAIN))
    end

    context "with user signed in as admin for seller" do
      include_context "with user signed in as admin for seller"

      it "redirects the selected seller's subdomain shortcut to profile settings" do
        @request.host = "#{seller.username}.test.gumroad.com"

        get :edit

        expect(response).to redirect_to(profile_url(host: DOMAIN))
      end
    end

    it "404s when the current seller is not the profile owner" do
      sign_in create(:user)
      @request.host = "#{seller.username}.test.gumroad.com"

      expect { get :edit }.to raise_error(ActionController::RoutingError)
    end

    it "redirects from the root-domain username shortcut to profile settings" do
      sign_in seller

      get :edit, params: { username: seller.username }

      expect(response).to redirect_to(profile_url(host: DOMAIN))
    end

    it "redirects from a custom domain shortcut to profile settings" do
      create(:custom_domain, domain: "example.com", user: seller)
      sign_in seller
      @request.host = "example.com"

      get :edit

      expect(response).to redirect_to(profile_url(host: DOMAIN))
    end
  end

  describe "GET coffee", inertia: true do
    let(:seller) { create(:user, :eligible_for_service_products) }

    context "user has coffee product" do
      let!(:product) { create(:product, name: "Buy me a coffee", user: seller, native_type: Link::NATIVE_TYPE_COFFEE, purchase_disabled_at: Time.current) }

      it "renders the Inertia Users/Coffee component with correct props" do
        get :coffee, params: { username: seller.username }

        expect(response).to be_successful
        expect(inertia.component).to eq("Users/Coffee")
        expect(inertia.props[:product][:name]).to eq("Buy me a coffee")
        expect(inertia.props[:creator_profile]).to be_present
      end

      it "redirects and sets the flash message when purchase_email is present" do
        get :coffee, params: { username: seller.username, purchase_email: "buyer@example.com" }

        expect(response).to redirect_to("/coffee")
        expect(flash[:notice]).to eq("Your purchase was successful! We sent a receipt to buyer@example.com.")
      end

      it "sets a free-signup flash message when purchase_free is present" do
        get :coffee, params: { username: seller.username, purchase_email: "buyer@example.com", purchase_free: "true" }

        expect(flash[:notice]).to eq("You signed up with #{seller.name_or_username} for free. We emailed the details to buyer@example.com.")
      end

      it "gives the page no finished purchase on an ordinary visit" do
        get :coffee, params: { username: seller.username }

        expect(inertia.props).to include(finished_purchase: nil)
      end

      it "gives the page the finished purchase it needs to report the sale" do
        seller.update!(google_analytics_id: "G-1234567")
        create(:third_party_analytic, user: seller, link: product, location: "receipt")
        purchase = create(:purchase, link: product, seller:)

        get :coffee, params: { username: seller.username }, flash: { coffee_purchase_id: purchase.external_id }

        expect(inertia.props[:finished_purchase]).to include(
          id: purchase.external_id,
          product_permalink: product.unique_permalink,
          product_has_third_party_analytics: true,
        )
        expect(inertia.props[:finished_purchase][:seller_analytics][:analytics]).to include(google_analytics_id: "G-1234567")
        expect(inertia.props[:finished_purchase][:seller_analytics][:purchase_event]).to include(purchase_external_id: purchase.external_id)
      end

      it "ignores a purchase from another seller" do
        purchase = create(:purchase)

        get :coffee, params: { username: seller.username }, flash: { coffee_purchase_id: purchase.external_id }

        expect(inertia.props).to include(finished_purchase: nil)
      end

      it "sets custom styles in page meta when user has custom_styles" do
        get :coffee, params: { username: seller.username }

        html = Nokogiri::HTML.parse(response.body)
        style_tag = html.at_css('style[inertia="custom_styles"]')
        expect(style_tag).to be_present
        expect(style_tag.text).to include(seller.seller_profile.custom_styles.to_s)
      end
    end

    context "user doesn't have coffee product" do
      let!(:product) { create(:coffee_product, user: seller, archived: true) }

      it "returns a 404" do
        expect do
          get :coffee, params: { username: seller.username }
        end.to raise_error(ActionController::RoutingError)
      end
    end
  end

  describe "GET session_info" do
    context "when user is not signed in" do
      it "returns json with is_signed_in: false" do
        get :session_info

        expect(response).to be_successful
        expect(response.parsed_body["is_signed_in"]).to eq false
      end
    end

    context "when user is signed in" do
      before do
        sign_in create(:user)
      end

      it "returns json with is_signed_in: true" do
        get :session_info

        expect(response).to be_successful
        expect(response.parsed_body["is_signed_in"]).to eq true
      end
    end
  end

  describe "#deactivate" do
    let(:user) { create(:user, username: "ohai") }

    it "redirects if user is not authenticated" do
      post :deactivate
      expect(response).to redirect_to login_url(next: request.path)
      expect(user.reload.deleted_at).to be(nil)
    end

    context "when user is authenticated" do
      context "when current user doesn't match current seller" do
        let (:other_user) { create(:user) }

        include_context "with user signed in as admin for seller"

        it "redirects" do
          post :deactivate
          expect(response).to redirect_to dashboard_path
          expect(flash[:alert]).to eq("Your current role as Admin cannot perform this action.")
          expect(user.deleted_at).to be(nil)
        end
      end

      context "when current user matches current seller" do
        before :each do
          sign_in user
        end

        it_behaves_like "authorize called for action", :post, :deactivate do
          let(:record) { user }
          let(:policy_method) { :deactivate? }
        end

        context "when user is successfully deactivated" do
          it "signs user out" do
            expect(controller).to receive(:sign_out)
            post :deactivate
          end

          it "succeeds" do
            post :deactivate
            expect(response.parsed_body["success"]).to be(true)
          end

          it "says why when an installment plan has payments due, without forfeiting the balance" do
            product = create(:product, :with_installment_plan, name: "Drawing Course")
            create(:installment_plan_purchase, link: product, purchaser: user)
            balance = create(:balance, user:, amount_cents: 1000)

            post :deactivate

            expect(response.parsed_body["success"]).to be(false)
            expect(response.parsed_body["message"]).to include("payments due on your installment plan for Drawing Course")
            expect(user.reload).not_to be_deleted
            expect(balance.reload).to be_unpaid
          end

          it "deletes all of the users products, product files, bank accounts, credit card, compliance infos.", :vcr, :elasticsearch_wait_for_refresh, :sidekiq_inline do
            create(:user_compliance_info, user:, individual_tax_id: "123456789")
            create(:ach_account, user:)
            link = create(:product, user:)
            link.product_files << create(:product_file, link:)
            link.product_files << create(:product_file, link:, is_linked_to_existing_file: true)
            link2 = create(:product, user:)
            link2.product_files << create(:product_file, link: link2)
            link2.product_files << create(:product_file, link: link2, is_linked_to_existing_file: true)
            create(:purchase, link: link2, purchase_state: "successful")
            user.credit_card = create(:credit_card)
            user.save!
            expect(user.reload.deleted_at).to be(nil)
            expect(user.user_compliance_infos.alive.size).to eq(1)
            expect(user.bank_accounts.alive.size).to eq(1)
            expect(user.links.alive.size).to eq(2)
            expect(link.product_files.alive.size).to eq(2)
            expect(link2.product_files.alive.size).to eq(2)
            expect(user.credit_card_id).not_to be(nil)

            post :deactivate

            [link, link2, user].each(&:reload)
            expect(user.deleted_at).not_to be(nil)
            expect(user.user_compliance_infos.alive.size).to eq(0)
            expect(user.bank_accounts.alive.size).to eq(0)
            expect(user.links.alive.size).to eq(0)
            expect(link.product_files.alive.size).to eq(0)
            expect(link2.product_files.alive.size).to eq(2)
            expect(user.credit_card_id).to be(nil)
          end

          it "forfeits a positive balance and blocks deletion on a negative balance" do
            stub_const("GUMROAD_ADMIN_ID", create(:admin_user).id) # For negative credits

            create(:balance, user:, amount_cents: -30, date: 2.days.ago)
            post :deactivate
            expect(response.parsed_body["success"]).to eq(false)
            expect(user.reload.deleted_at).to be(nil)

            create(:balance, user:, amount_cents: 10)
            create(:balance, user:, amount_cents: 11, date: 1.day.ago)
            create(:balance, user:, amount_cents: 9, date: 3.days.ago)
            post :deactivate
            expect(response.parsed_body["success"]).to eq(true)
            expect(user.reload.deleted_at).not_to be(nil)
          end

          it "sets deleted_at to non nil value" do
            post :deactivate
            expect(user.reload.deleted_at).to_not be(nil)
          end

          it "frees up the username" do
            post :deactivate
            expect(user.reload.read_attribute(:username)).to be(nil)
          end

          it "pauses payouts" do
            post :deactivate
            expect(user.reload.payouts_paused_internally?).to be(true)
          end

          it "logs out the user from all active sessions" do
            travel_to(DateTime.current) do
              expect do
                post :deactivate
              end.to change { user.reload.last_active_sessions_invalidated_at }.from(nil).to(DateTime.current)
            end
          end
        end

        context "when user is not successfully deactivated" do
          before :each do
            allow(controller.logged_in_user).to receive(:update!).and_raise
          end

          it "fails" do
            post :deactivate
            expect(response.parsed_body["success"]).to be(false)
          end

          it "does not set deleted_at to non nil value" do
            post :deactivate
            expect(user.reload.deleted_at).to be(nil)
          end
        end

        context "when the user has unpaid balances" do
          before :each do
            @balance = create(:balance, user:, amount_cents: 656)
            stub_const("GUMROAD_ADMIN_ID", create(:admin_user).id) # For negative credits
          end

          it "forfeits the balance and succeeds" do
            post :deactivate
            expect(user.reload.deleted_at).to_not be(nil)
            expect(@balance.reload.state).to eq("forfeited")
          end
        end
      end
    end
  end

  describe "#email_unsubscribe" do
    before do
      @user = create(:user, enable_payment_email: true, weekly_notification: true)
    end

    context "with secure external id" do
      it "allows access with valid secure external id" do
        secure_id = @user.secure_external_id(scope: "email_unsubscribe")
        get :email_unsubscribe, params: { email_type: "notify", id: secure_id }
        expect(@user.reload.enable_payment_email).to be(false)
        expect(response).to redirect_to(root_path)
      end
    end

    it "turns off free download emails for the free_downloads type" do
      secure_id = @user.secure_external_id(scope: "email_unsubscribe")
      get :email_unsubscribe, params: { email_type: "free_downloads", id: secure_id }
      expect(@user.reload.enable_free_downloads_email).to be(false)
      expect(@user.enable_payment_email).to be(true)
      expect(response).to redirect_to(root_path)
    end

    it "unsubscribes on a one-click POST with a secure external id" do
      @user.update!(announcement_notification_enabled: true)
      secure_id = @user.secure_external_id(scope: "email_unsubscribe")
      post :email_unsubscribe, params: { email_type: "product_update", id: secure_id }
      expect(@user.reload.announcement_notification_enabled).to be(false)
    end

    it "refuses a POST with a plain external id, even when signed in" do
      sign_in(@user)
      expect do
        post :email_unsubscribe, params: { email_type: "notify", id: @user.external_id }
      end.to raise_error(ActionController::RoutingError)
      expect(@user.reload.enable_payment_email).to be(true)
    end

    context "with regular external id when user exists" do
      it "redirects to secure redirect page for confirmation" do
        get :email_unsubscribe, params: { email_type: "notify", id: @user.external_id }

        expect(response).to be_redirect
        expect(response.location).to start_with(secure_url_redirect_url)
        expect(response.location).to include("encrypted_payload")
        expect(response.location).to include("message=Please+enter+your+email+address+to+unsubscribe")
        expect(response.location).to include("field_name=Email+address")
        expect(response.location).to include("error_message=Email+address+does+not+match")
      end

      it "includes correct destination URL in redirect params" do
        allow(SecureEncryptService).to receive(:encrypt).and_call_original

        get :email_unsubscribe, params: { email_type: "seller_update", id: @user.external_id }

        expect(SecureEncryptService).to have_received(:encrypt).once
        # Verify that the encrypted payload contains the expected data
        encrypted_payload = URI.decode_www_form(URI.parse(response.location).query).to_h["encrypted_payload"]
        decrypted_payload = JSON.parse(SecureEncryptService.decrypt(encrypted_payload))
        expect(decrypted_payload["destination"]).to match(%r{/unsubscribe/.*email_type=seller_update})
        expect(decrypted_payload["confirmation_texts"]).to include(@user.email)
      end

      it "includes encrypted user email for confirmation" do
        allow(SecureEncryptService).to receive(:encrypt).and_call_original

        get :email_unsubscribe, params: { email_type: "product_update", id: @user.external_id }

        expect(SecureEncryptService).to have_received(:encrypt).once
        # Verify that the encrypted payload contains the expected data
        encrypted_payload = URI.decode_www_form(URI.parse(response.location).query).to_h["encrypted_payload"]
        decrypted_payload = JSON.parse(SecureEncryptService.decrypt(encrypted_payload))
        expect(decrypted_payload["confirmation_texts"]).to include(@user.email)
      end
    end

    context "with signed in user matching the external id" do
      it "allows access without redirect" do
        sign_in(@user)
        get :email_unsubscribe, params: { email_type: "notify", id: @user.external_id }
        expect(@user.reload.enable_payment_email).to be(false)
        expect(response).to redirect_to(root_path)
      end
    end

    context "with invalid external id" do
      it "raises 404 error" do
        expect do
          get :email_unsubscribe, params: { email_type: "notify", id: "invalid_id" }
        end.to raise_error(ActionController::RoutingError)
      end
    end

    describe "payment_notifications" do
      it "redirects home, sets column correctly" do
        secure_id = @user.secure_external_id(scope: "email_unsubscribe")
        get :email_unsubscribe, params: { email_type: "notify", id: secure_id }
        expect(@user.reload.enable_payment_email).to be(false)
      end
    end

    describe "weekly notifications" do
      it "redirects home, sets column correctly" do
        secure_id = @user.secure_external_id(scope: "email_unsubscribe")
        get :email_unsubscribe, params: { email_type: "seller_update", id: secure_id }
        expect(@user.reload.weekly_notification).to be(false)
      end
    end

    describe "announcement notifications" do
      it "redirects home, sets column correctly" do
        secure_id = @user.secure_external_id(scope: "email_unsubscribe")
        get :email_unsubscribe, params: { email_type: "product_update", id: secure_id }
        expect(@user.reload.announcement_notification_enabled).to be(false)
      end
    end
  end

  describe "#add_purchase_to_library" do
    before do
      @user = create(:user, username: "dude", password: "password")
      @purchase = create(:purchase, email: @user.email)
      @params = {
        "user" => {
          "password" => "password",
          "purchase_id" => @purchase.external_id,
          "purchase_email" => @purchase.email
        }
      }
    end

    it "associates the purchase to the signed_in user" do
      sign_in(@user)
      post :add_purchase_to_library, params: @params
      expect(@purchase.reload.purchaser).to eq @user
    end

    it "returns a failure response instead of raising when the user param is missing" do
      post :add_purchase_to_library, params: { "purchase_id" => @purchase.external_id, "token" => "token" }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["success"]).to eq false
      expect(@purchase.reload.purchaser).to be_nil
    end

    it "returns a failure response instead of raising when the user param is not a hash" do
      post :add_purchase_to_library, params: { "user" => ["x"] }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["success"]).to eq false
      expect(@purchase.reload.purchaser).to be_nil
    end

    it "claims a successful purchase with incomplete charge fields without re-running charge validation" do
      # Older/migrated or imported purchases can be successful and paid while missing
      # charge fields, which fails financial_transaction_validation on a plain save.
      @purchase.update_columns(
        price_cents: 100,
        stripe_transaction_id: nil,
        stripe_fingerprint: nil,
        merchant_account_id: nil,
        charge_processor_id: nil
      )

      sign_in(@user)
      post :add_purchase_to_library, params: @params

      expect(@purchase.reload.purchaser).to eq @user
      expect(response.parsed_body["success"]).to eq true
    end

    it "associates the purchase to the user if the password is correct" do
      post :add_purchase_to_library, params: @params
      expect(@purchase.reload.purchaser).to eq @user
    end

    it "does not move a customer's purchase into the signed-in seller's account" do
      sign_in(@purchase.link.user)
      post :add_purchase_to_library, params: @params

      expect(@purchase.reload.purchaser).to be_nil
      expect(response.parsed_body["success"]).to eq false
      expect(response.parsed_body["error_message"]).to eq "This is your customer's purchase, so it can't be moved into your account."
    end

    it "does not let the seller take a buyer's purchase that was made with the seller's email" do
      seller = @purchase.link.user
      buyer = create(:user)
      @purchase.update!(email: seller.email, purchaser: buyer)
      @params["user"]["purchase_email"] = seller.email

      sign_in(seller)
      post :add_purchase_to_library, params: @params

      expect(@purchase.reload.purchaser).to eq buyer
      expect(response.parsed_body["success"]).to eq false
      expect(response.parsed_body["error_message"]).to eq "This is your customer's purchase, so it can't be moved into your account."
    end

    context "when the purchase was transferred to another account" do
      let(:new_owner) { create(:user) }

      before { @purchase.update!(purchaser: new_owner, library_transferred_at: Time.current.iso8601) }

      it "does not move it into another signed-in account" do
        sign_in(@user)
        post :add_purchase_to_library, params: @params

        expect(@purchase.reload.purchaser).to eq new_owner
        expect(response.parsed_body["success"]).to eq false
        expect(response.parsed_body["error_message"]).to eq "This product was transferred to another account. Please log in to that account to use it."
      end

      it "does not move it to another account that has the email now" do
        post :add_purchase_to_library, params: @params

        expect(@purchase.reload.purchaser).to eq new_owner
        expect(response.parsed_body["success"]).to eq false
      end
    end

    it "doesn't associate the purchase with the user if the password is incorrect" do
      @params["user"]["password"] = "wrong password"
      post :add_purchase_to_library, params: @params
      expect(@purchase.reload.purchaser).to be(nil)
    end

    it "doesn't associate the purchase if the email doesn't match" do
      @params["user"]["purchase_email"] = "wrong@example.com"
      post :add_purchase_to_library, params: @params
      expect(@purchase.reload.purchaser).to be(nil)
    end

    it "does not move a seller's own test purchase onto another signed-in user" do
      seller = @purchase.link.user
      @purchase.update!(purchaser: seller, email: seller.email, purchase_state: "test_successful")
      @params["user"]["purchase_email"] = seller.email

      sign_in(create(:user))
      post :add_purchase_to_library, params: @params

      expect(@purchase.reload.purchaser).to eq(seller)
      expect(response.parsed_body["success"]).to eq(false)
    end

    it "doesn't associate a reassignment-locked purchase with the signed_in user even when the email matches" do
      @purchase.update!(is_reassignment_locked: true)

      sign_in(@user)
      post :add_purchase_to_library, params: @params

      expect(@purchase.reload.purchaser).to be(nil)
      expect(response.parsed_body["success"]).to eq false
    end

    it "doesn't associate a reassignment-locked purchase or sign the user in when logged out" do
      @purchase.update!(is_reassignment_locked: true)

      post :add_purchase_to_library, params: @params

      expect(@purchase.reload.purchaser).to be(nil)
      expect(response.parsed_body["success"]).to eq false
      expect(controller.logged_in_user).to be(nil)
    end

    it "attaches a bundle's unclaimed member purchases to the same account" do
      bundle = create(:product, :bundle, user: @purchase.seller)
      @purchase.update!(link: bundle, is_bundle_purchase: true)
      member = create(:purchase, email: @purchase.email, purchaser: nil, seller: @purchase.seller, link: create(:product, user: @purchase.seller))
      create(:bundle_product_purchase, bundle_purchase: @purchase, product_purchase: member)

      sign_in(@user)
      post :add_purchase_to_library, params: @params

      expect(@purchase.reload.purchaser).to eq(@user)
      expect(member.reload.purchaser).to eq(@user)
    end

    context "when two factor authentication is enabled for the user" do
      before do
        @user.two_factor_authentication_enabled = true
        @user.save!
      end

      it "invokes sign_in_or_prepare_for_two_factor_auth" do
        expect(controller).to receive(:sign_in_or_prepare_for_two_factor_auth).with(@user).and_call_original

        @params["user"]["password"] = "password"
        post :add_purchase_to_library, params: @params
      end

      it "redirects to two_factor_authentication_with with next param set to library path" do
        @params["user"]["password"] = "password"
        post :add_purchase_to_library, params: @params

        expect(response.parsed_body["success"]).to eq true
        expect(response.parsed_body["redirect_location"]).to eq two_factor_authentication_path(next: library_path)
      end
    end
  end

  describe "GET subscribe", inertia: true do
    before do
      stub_const("ROOT_DOMAIN", "test.gumroad.com")
      @request.host = "#{creator.username}.test.gumroad.com"
    end

    it "renders the Inertia Users/Subscribe component with creator_profile only" do
      get :subscribe

      expect(response).to be_successful
      expect(inertia.component).to eq("Users/Subscribe")
      expect(inertia.props[:creator_profile]).to be_present
      expect(inertia.props).not_to have_key(:custom_styles)
    end

    it "sets custom styles in page meta when user has custom_styles" do
      get :subscribe

      html = Nokogiri::HTML.parse(response.body)
      style_tag = html.at_css('style[inertia="custom_styles"]')
      expect(style_tag).to be_present
      expect(style_tag.text).to include(creator.seller_profile.custom_styles.to_s)
    end

    it "does not set custom_styles meta when user has no custom_styles" do
      allow_any_instance_of(SellerProfile).to receive(:custom_styles).and_return("")

      get :subscribe

      html = Nokogiri::HTML.parse(response.body)
      style_tag = html.at_css('style[inertia="custom_styles"]')
      expect(style_tag).to be_nil
    end

    context "with user signed in as admin for seller" do
      include_context "with user signed in as admin for seller"

      it "assigns the correct page title and renders creator profile" do
        get :subscribe

        expect(controller.send(:page_title)).to eq("Subscribe to creator")
        expect(inertia.props[:creator_profile][:external_id]).to eq(creator.external_id)
      end
    end
  end

  describe "GET subscribe_preview", inertia: true do
    it "assigns subscribe preview props for the react component" do
      get :subscribe_preview, params: { username: creator.username }
      expect(response).to be_successful
      expect(inertia.component).to eq("Users/SubscribePreview")
      expect(inertia.props[:title]).to eq(creator.name_or_username)
      expect(inertia.props[:avatar_url]).to end_with(".png")
      expect(inertia.props[:bio]).to eq(creator.bio.presence)
    end

    it "passes the creator bio when present" do
      creator.update!(bio: "I write about woodworking.")

      get :subscribe_preview, params: { username: creator.username }

      expect(inertia.props[:bio]).to eq("I write about woodworking.")
    end

    it "sets custom styles in page meta when user has custom_styles" do
      get :subscribe_preview, params: { username: creator.username }

      html = Nokogiri::HTML.parse(response.body)
      style_tag = html.at_css('style[inertia="custom_styles"]')
      expect(style_tag).to be_present
      expect(style_tag.text).to include(creator.seller_profile.custom_styles.to_s)
    end
  end
end
