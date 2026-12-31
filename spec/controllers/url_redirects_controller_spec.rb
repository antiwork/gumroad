# frozen_string_literal: true

require "spec_helper"
require "inertia_rails/rspec"

describe UrlRedirectsController, inertia: true do
  render_views

  before do
    @product = create(:product_with_pdf_file)
    @url_redirect = create(:url_redirect, purchase: create(:purchase, email: "abCabC@abc.com", link: @product))
    @token = @url_redirect.token
    @url = @url_redirect.referenced_link.product_files.alive.first.url
  end

  describe "GET 'download_page'", inertia: true do
    it "adds X-Robots-Tag response header to avoid page indexing" do
      get :download_page, params: { id: @token }
      expect(response.headers["X-Robots-Tag"]).to eq("noindex")
    end

    it "renders correctly" do
      get :download_page, params: { id: @token }
      expect(response).to be_successful
      expect_inertia.to render_component("UrlRedirects/DownloadPage")

      expected_props = UrlRedirectPresenter.new(
        url_redirect: @url_redirect,
        logged_in_user: nil
      ).download_page_with_content_props.merge(
        is_mobile_app_web_view: false,
        content_unavailability_reason_code: nil,
        add_to_library_option: "signup_form",
        dropbox_api_key: DROPBOX_PICKER_API_KEY,
      )
      expect(inertia.props).to include(expected_props)
    end

    it "shows the purchased files without a product page link when the product has no creator" do
      buyer = create(:user)
      @url_redirect.purchase.update!(purchaser: buyer)
      sign_in buyer
      @product.update_column(:user_id, nil)

      get :download_page, params: { id: @token }

      expect_inertia.to render_component("UrlRedirects/DownloadPage")
      expect(inertia.props[:content][:content_items]).to be_present
      expect(inertia.props[:purchase][:product_long_url]).to be_nil
      expect(inertia.props[:product_has_third_party_analytics]).to be_nil
    end

    describe "iPhone app banner" do
      let(:app_banner) { Nokogiri::HTML(response.body).at_css("meta[name='apple-itunes-app']") }

      it "is offered by default" do
        get :download_page, params: { id: @token }

        expect(app_banner["content"]).to eq("app-id=#{IOS_APP_ID}, app-argument=#{@url_redirect.download_page_url}")
      end

      it "is left off when the seller hides links to the Gumroad app" do
        @product.user.update!(hide_gumroad_app_links: true)

        get :download_page, params: { id: @token }

        expect(response).to be_successful
        expect(app_banner).to be_nil
      end

      it "is left off a post sent to followers when the seller hides links to the Gumroad app" do
        post = create(:follower_installment, seller: create(:user, hide_gumroad_app_links: true))

        get :download_page, params: { id: create(:installment_url_redirect, installment: post).token }

        expect(response).to be_successful
        expect(app_banner).to be_nil
      end
    end

    it "sends the seller's store theme only when the flag is on for the seller" do
      create(:seller_profile, seller: @product.user, highlight_color: "#009a49")

      get :download_page, params: { id: @token }
      expect(inertia.props[:custom_styles]).to be_nil

      Feature.activate_user(:download_page_store_theme, @product.user)
      get :download_page, params: { id: @token }
      expect(inertia.props[:custom_styles]).to eq(@product.user.reload.seller_profile.custom_styles_with_visible_indicator)

      get :download_page, params: { id: @token, display: "mobile_app" }
      expect(inertia.props[:custom_styles]).to be_nil
    end

    describe "expired stamped PDFs" do
      let(:stampable_file) { create(:pdf_product_file, link: @product, pdf_stamp_enabled: true) }

      # Expiry is deliberate (ExpireStampedPdfsJob bounds the per-purchase duplicate copies), but
      # a stream_only file has no Download click to restamp one, so the page has to recover it.
      it "restamps an expired stamped PDF so the row keeps its actions" do
        stamped_pdf = create(:stamped_pdf, url_redirect: @url_redirect, product_file: stampable_file)
        stamped_pdf.mark_deleted!

        get :download_page, params: { id: @token }

        expect(StampPdfForPurchaseJob).to have_enqueued_sidekiq_job(@url_redirect.purchase_id)
      end

      it "does not restamp while the stamped PDF is alive" do
        create(:stamped_pdf, url_redirect: @url_redirect, product_file: stampable_file)

        get :download_page, params: { id: @token }

        expect(StampPdfForPurchaseJob).not_to have_enqueued_sidekiq_job
      end

      it "does not restamp a file whose stamped PDF was never created" do
        get :download_page, params: { id: @token }

        expect(StampPdfForPurchaseJob).not_to have_enqueued_sidekiq_job
      end
    end

    context "with access revoked for purchase" do
      before do
        @url_redirect.purchase.update!(is_access_revoked: true)
      end

      it "redirects to expired page" do
        expect do
          get :download_page, params: { id: @token }
        end.not_to change(ConsumptionEvent, :count)

        expect(response).to redirect_to(url_redirect_expired_page_path(id: @url_redirect.token))
      end
    end

    it "creates consumption event" do
      expect do
        get :download_page, params: { id: @token }
      end.to change(ConsumptionEvent, :count).by(1)

      expect(response).to be_successful
      event = ConsumptionEvent.last
      expect(event.event_type).to eq(ConsumptionEvent::EVENT_TYPE_VIEW)
      expect(event.product_file_id).to be_nil
      expect(event.url_redirect_id).to eq @url_redirect.id
      expect(event.purchase_id).not_to be_nil
      expect(event.link_id).to eq @product.id
      expect(event.platform).to eq Platform::WEB
    end

    context "when mobile view param is passed" do
      it "renders correctly" do
        get :download_page, params: { id: @token, display: "mobile_app" }
        expect(response).to be_successful
        expect(inertia.props[:is_mobile_app_web_view]).to eq(true)
      end
    end

    describe "licenses" do
      before do
        @seller = create(:user)
        @product = create(:product, user: @seller, is_licensed: true)
        @purchase = create(:purchase, link: @product, price_cents: 100, license: create(:license))
        @url_redirect = create(:url_redirect, purchase: @purchase)
        @token = @url_redirect.token
      end

      it "displays the license key for the purchase" do
        get :download_page, params: { id: @token }
        expect(inertia.props.dig(:content, :license, :license_key)).to eq @purchase.license.serial
      end
    end

    context "posts" do
      let(:url_redirect) { create(:url_redirect, purchase:) }
      let(:token) { url_redirect.token }
      let(:subject) { inertia.props.dig(:content, :posts) }

      context "for products" do
        let(:seller) { create(:named_seller) }
        let(:user) { create(:user) }
        let(:product) { create(:product, user: seller, is_licensed: true) }
        let(:purchase) { create(:purchase, purchaser: user, email: user.email, link: product, price_cents: 100, license: create(:license)) }
        let(:installment_1) { create(:installment, link: purchase.link, published_at: Time.current) }

        before do
          create(:creator_contacting_customers_email_info, purchase:, installment: installment_1)
        end

        it "returns updates from that purchase" do
          get :download_page, params: { id: token }

          expect(response).to be_successful
          post_names = inertia.props.dig(:content, :posts).map { |p| p[:name] }
          expect(post_names).to include(installment_1.displayed_name)
        end

        it "returns updates from those other purchases if they've bought the same product multiple times" do
          purchase_2 = create(:purchase, purchaser: user, email: user.email, link: purchase.link)
          installment_2 = create(:installment, link: purchase.link, published_at: Time.current)
          create(:creator_contacting_customers_email_info, purchase: purchase_2, installment: installment_2)

          purchase_3 = create(:purchase, purchaser: user, email: user.email, link: purchase.link)
          installment_3 = create(:installment, link: purchase.link, published_at: Time.current)
          create(:creator_contacting_customers_email_info, purchase: purchase_3, installment: installment_3)

          sign_in user
          get :download_page, params: { id: token }

          expect(response).to be_successful
          post_names = inertia.props.dig(:content, :posts).map { |p| p[:name] }
          expect(post_names).to include(installment_1.displayed_name)
          expect(post_names).to include(installment_2.displayed_name)
          expect(post_names).to include(installment_3.displayed_name)
        end

        it "does not break if the user has been sent a post for a product they have not purchased" do
          # this should not occur, but has in the past
          installment_2 = create(:installment, published_at: Time.current)
          create(:creator_contacting_customers_email_info, purchase:, installment: installment_2)

          get :download_page, params: { id: token }

          expect(response).to be_successful
        end

        shared_examples "not returns post" do
          let(:installment_2) { create(:installment, link: product, published_at: Time.current) }
          before do
            create(:creator_contacting_customers_email_info, purchase: purchase_1, installment: installment_2)
          end

          it "does not return posts" do
            get :download_page, params: { id: token }
            expect(subject).to match_array(a_hash_including(name: installment_1.name))
          end
        end

        shared_examples "returns post" do
          let(:installment_2) { create(:installment, link: product, published_at: Time.current) }
          before do
            create(:creator_contacting_customers_email_info, purchase: purchase_1, installment: installment_2)
          end

          it "does return posts" do
            get :download_page, params: { id: token }
            expect(subject).to match_array(
              [
                a_hash_including(name: installment_1.name),
                a_hash_including(name: installment_2.name)
              ]
            )
          end
        end

        context "for not purchased products" do
          let(:purchase_1) { create(:purchase, link: product) }

          include_examples "not returns post"
        end

        context "for a failed product purchase" do
          let(:purchase_1) { create(:failed_purchase, purchaser: user, email: user.email, link: product) }

          include_examples "not returns post"
        end

        context "for a fully refunded product purchase" do
          let(:purchase_1) { create(:refunded_purchase, purchaser: user, email: user.email, link: product) }

          include_examples "not returns post"
        end

        context "for a chargedback product purchase" do
          let(:purchase_1) { create(:purchase, purchaser: user, email: user.email, link: product, chargeback_date: Time.current) }

          include_examples "not returns post"
        end

        context "for a gift sent purchase" do
          let(:purchase_1) { create(:purchase, purchaser: user, email: user.email, link: product, is_gift_sender_purchase: true) }

          include_examples "not returns post"
        end

        context "for a chargedback reversed purchase" do
          let(:purchase_1) { create(:purchase, purchaser: user, email: user.email, link: product, chargeback_date: Time.current, chargeback_reversed: true) }

          include_examples "returns post"
        end

        context "for a partially refunded purchase" do
          let(:purchase_1) { create(:purchase, purchaser: user, email: user.email, link: product, stripe_partially_refunded: true) }

          include_examples "returns post"
        end

        context "for a test purchase" do
          let(:purchase_1) { create(:test_purchase, purchaser: user, email: user.email, link: product) }

          include_examples "returns post"
        end

        context "for a received gift purchase" do
          let(:purchase_1) { create(:purchase, purchaser: user, email: user.email, link: product, is_gift_receiver_purchase: true) }

          include_examples "returns post"
        end
      end

      context "for subscriptions", :vcr do
        let(:product) { create(:subscription_product) }
        let(:subscription) { create(:subscription, user: create(:user, credit_card: create(:credit_card)), link: product) }
        let(:purchase) do create(:purchase, link: product, email: subscription.user.email,
                                            is_original_subscription_purchase: true,
                                            subscription:, created_at: 2.days.ago) end
        let(:installment) { create(:installment, link: purchase.link, published_at: 1.day.ago) }

        before do
          create(:creator_contacting_customers_email_info_sent, purchase:, installment:, sent_at: 1.hour.ago)
        end

        it "returns posts" do
          get :download_page, params: { id: token }
          expect(subject).to match_array(a_hash_including(name: installment.name))
        end

        context "when it is deactivated" do
          let(:subscription) { create(:subscription, user: create(:user, credit_card: create(:credit_card)), link: product, deactivated_at: Time.current) }

          context "and access is blocked on cancellation" do
            let(:product) { create(:subscription_product, block_access_after_membership_cancellation: true) }

            it "does not return posts" do
              get :download_page, params: { id: token }
              expect(subject).to be_empty
            end
          end

          context "when access not blocked on cancellation" do
            let(:product) { create(:subscription_product, block_access_after_membership_cancellation: false) }

            it "does return posts" do
              get :download_page, params: { id: token }
              expect(subject).to match_array(a_hash_including(name: installment.name))
            end
          end
        end
      end

      context "with a bundle purchase" do
        # A buyer with an account, which is what makes the /library redirect a real destination.
        # The guest (purchaser_id nil) case is its own context below.
        let(:purchase) { create(:purchase, link: create(:product, :bundle), is_bundle_purchase: true, purchaser: create(:user)) }

        before do
          purchase.create_url_redirect!
          # The redirect sends the buyer to the library filtered by `bundles`, which matches on
          # the member purchases' `bundle_id` — so the member rows have to exist for the
          # destination to have anything in it.
          purchase.create_artifacts_and_send_receipt!
        end

        it "redirects to the library page without creating consumption event" do
          expect do
            get :download_page, params: { id: purchase.url_redirect.token }
          end.not_to change(ConsumptionEvent, :count)
          expect(response).to redirect_to(library_url({ bundles: purchase.link.external_id, host: DOMAIN, protocol: PROTOCOL }))
        end

        it "redirects to the library page on the app domain even when requested from the seller's subdomain" do
          # Regression test: /library requires authentication, and /login is not routed on
          # seller subdomains or custom domains. If this redirect kept the seller's host, a
          # signed-out buyer would be bounced to /login on that host and get a 404.
          @request.host = "#{purchase.seller.username}.test.gumroad.com"
          get :download_page, params: { id: purchase.url_redirect.token }
          expect(response).to redirect_to(library_url({ bundles: purchase.link.external_id, host: DOMAIN, protocol: PROTOCOL }))
        end

        it "opens the files of a post sent to the bundle's buyers" do
          post = create(:published_installment, link: purchase.link)
          file = create(:product_file, link: nil, installment: post)
          sign_in purchase.purchaser

          get :download_page, params: { id: create(:url_redirect, installment: post, purchase:, link: purchase.link).token }

          expect(response).to be_successful
          expect(inertia.props.dig(:content, :content_items).map { _1[:id] }).to eq([file.external_id])
          expect(inertia.props.dig(:content, :bundle_products)).to be_empty
        end

        it "redirects a post without files to the library page" do
          post = create(:published_installment, link: purchase.link)

          get :download_page, params: { id: create(:url_redirect, installment: post, purchase:, link: purchase.link).token }

          expect(response).to redirect_to(library_url({ bundles: purchase.link.external_id, host: DOMAIN, protocol: PROTOCOL }))
        end

        it "returns 401 for a rejected mobile app token instead of redirecting over it" do
          get :download_page, params: {
            id: purchase.url_redirect.token,
            access_token: "invalid_token",
            mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN,
          }

          expect(response).to have_http_status(:unauthorized)
        end

        context "when the url_redirect doesn't belong to a product" do
          before do
            # This seems to be the case for (some) purchases that have is_bundle_purchase set to true
            # Production UrlRedirect record for reference: 314046200
            purchase.url_redirect.update!(link: nil)
          end

          it "redirects to the library page" do
            expect do
              get :download_page, params: { id: purchase.url_redirect.token }
            end.not_to change(ConsumptionEvent, :count)
            expect(response).to redirect_to(library_url({ bundles: purchase.link.external_id, host: DOMAIN, protocol: PROTOCOL }))
          end
        end

        context "when opened from the mobile app" do
          let(:application) { create(:oauth_application, owner: create(:user)) }
          let(:token) { create("doorkeeper/access_token", application:, resource_owner_id: purchase.purchaser.id, scopes: "mobile_api") }

          it "starts a session so the library redirect is authenticated" do
            get :download_page, params: { id: purchase.url_redirect.token, access_token: token.token, mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN }

            expect(response).to redirect_to(library_url({ bundles: purchase.link.external_id, host: DOMAIN, protocol: PROTOCOL }))
            expect(controller.send(:logged_in_user)).to eq(purchase.purchaser)
          end

          it "does not sign in without the mobile token" do
            get :download_page, params: { id: purchase.url_redirect.token, access_token: token.token, mobile_token: "wrong" }

            expect(controller.send(:logged_in_user)).to be_nil
          end
        end

        context "when the receipt parameter is present" do
          it "includes the purchase_id parameter when redirecting" do
            get :download_page, params: { id: purchase.url_redirect.token, receipt: true }
            expect(response).to redirect_to(library_url({ bundles: purchase.link.external_id, purchase_id: purchase.external_id, host: DOMAIN, protocol: PROTOCOL }))
          end
        end

        context "when the bundle has a page with its own files" do
          let!(:own_file) { create(:product_file, link: purchase.link) }

          before do
            Feature.activate_user(:bundle_pages, purchase.seller)
            sign_in purchase.purchaser
          end

          def bundle_product_urls
            inertia.props.dig(:content, :bundle_products).map { _1[:url] }
          end

          it "opens the page, with the bundle's own files and its products" do
            get :download_page, params: { id: purchase.url_redirect.token }

            expect(response).to be_successful
            expect(inertia.props.dig(:content, :is_bundle_page)).to be(true)
            expect(inertia.props.dig(:content, :content_items).map { _1[:id] }).to eq([own_file.external_id])
            expect(bundle_product_urls).to match_array(purchase.product_purchases.map { _1.url_redirect.download_page_url })
          end

          it "lists only the products that are in the buyer's Library" do
            kept, moved = purchase.product_purchases.to_a
            moved.update!(purchaser: create(:user))

            get :download_page, params: { id: purchase.url_redirect.token }
            expect(bundle_product_urls).to eq([kept.url_redirect.download_page_url])

            kept.update!(is_deleted_by_buyer: true)

            get :download_page, params: { id: purchase.url_redirect.token }
            expect(response).to be_successful
            expect(bundle_product_urls).to be_empty
          end

          it "redirects to the library page when the seller does not have the feature" do
            Feature.deactivate_user(:bundle_pages, purchase.seller)

            get :download_page, params: { id: purchase.url_redirect.token }

            expect(response).to redirect_to(library_url({ bundles: purchase.link.external_id, host: DOMAIN, protocol: PROTOCOL }))
          end
        end

        context "when the buyer checked out as a guest" do
          let(:purchase) { create(:purchase, link: create(:product, :bundle), is_bundle_purchase: true) }

          # Guest checkout mints no User row, so purchaser_id stays nil and /library — which
          # requires an account — would offer a login for an account that never existed.
          it "renders the download page instead of redirecting to a login the buyer cannot pass" do
            expect(purchase.purchaser_id).to be_nil

            get :download_page, params: { id: purchase.url_redirect.token }

            expect(response).to have_http_status(:ok)
            expect(response).to_not be_redirect
          end

          it "lists every member purchase's own download page" do
            get :download_page, params: { id: purchase.url_redirect.token }

            bundle_products = inertia.props.dig(:content, :bundle_products)
            expect(bundle_products.map { _1[:name] }).to match_array(purchase.product_purchases.map { _1.link.name })
            expect(bundle_products.map { _1[:url] })
              .to match_array(purchase.product_purchases.map { _1.url_redirect.download_page_url })
          end
        end

        it "closes an included product once the bundle's installment plan fails" do
          buyer = create(:user)
          plan_purchase = create(:installment_plan_purchase, link: create(:product, :bundle, :with_installment_plan), purchaser: buyer)
          plan_purchase.create_artifacts_and_send_receipt!
          included = plan_purchase.product_purchases.first
          file = create(:readable_document, link: included.link)
          token = included.url_redirect.token
          sign_in buyer

          get :download_page, params: { id: token }
          expect(response).to be_successful

          plan_purchase.subscription.unsubscribe_and_fail!

          get :download_page, params: { id: token }
          expect(response).to redirect_to(url_redirect_membership_inactive_page_path(token))

          post :send_to_kindle, params: { id: token, email: "reader@kindle.com", file_external_id: file.external_id }
          expect(response).to have_http_status(:not_found)
        end

        it "shows the original content when the purchase was made before the product became a bundle" do
          purchase.create_artifacts_and_send_receipt!
          purchase.update_columns(created_at: 1.year.ago)

          get :download_page, params: { id: purchase.url_redirect.token }

          expect(response).to be_successful
        end

        context "when the bundle has no member purchases" do
          before do
            purchase.product_purchases.each(&:destroy!)
            purchase.reload
          end

          it "renders the download page instead of redirecting to an empty filtered library" do
            get :download_page, params: { id: purchase.url_redirect.token }

            expect(response).to have_http_status(:ok)
            expect(response).to_not be_redirect
          end
        end

        context "when every member purchase exists but is excluded from the library" do
          before do
            purchase.product_purchases.each { _1.update!(is_deleted_by_buyer: true) }
          end

          it "renders the download page instead of redirecting to an empty filtered library" do
            get :download_page, params: { id: purchase.url_redirect.token }

            expect(response).to have_http_status(:ok)
            expect(response).to_not be_redirect
          end
        end

        context "when only some member purchases are excluded from the library" do
          before do
            purchase.product_purchases.first.update!(is_deleted_by_buyer: true)
          end

          it "still redirects to the filtered library, which has the surviving members" do
            get :download_page, params: { id: purchase.url_redirect.token }

            expect(response).to redirect_to(library_url({ bundles: purchase.link.external_id, host: DOMAIN, protocol: PROTOCOL }))
          end
        end

        context "when the members were reassigned to another account" do
          before do
            buyer = create(:user, email: purchase.email)
            purchase.update!(purchaser: buyer)
            # Only the parent moved. The library filters on `purchaser_id`, so the members are
            # still `visible_in_library` yet render in nobody's library here.
            purchase.product_purchases.each { _1.update!(purchaser: create(:user)) }
            sign_in buyer
          end

          it "renders the download page instead of redirecting to an empty filtered library" do
            get :download_page, params: { id: purchase.url_redirect.token }

            expect(response).to have_http_status(:ok)
            expect(response).to_not be_redirect
          end
        end

        context "when the members belong to the purchaser" do
          before do
            buyer = create(:user, email: purchase.email)
            purchase.update!(purchaser: buyer)
            purchase.product_purchases.each { _1.update!(purchaser: buyer) }
            sign_in buyer
          end

          it "redirects to the filtered library" do
            get :download_page, params: { id: purchase.url_redirect.token }

            expect(response).to redirect_to(library_url({ bundles: purchase.link.external_id, host: DOMAIN, protocol: PROTOCOL }))
          end
        end

        context "when a team member views a purchase belonging to someone else" do
          before do
            buyer = create(:user, email: purchase.email)
            purchase.update!(purchaser: buyer)
            purchase.product_purchases.each { _1.update!(purchaser: buyer) }
            # Pins the anchor: the guard asks whose library the MEMBERS render in, which is the
            # purchaser's, not the viewer's. Keying on `logged_in_user` would render the bundle's
            # own page here and silently disagree with the library it is supposed to mirror.
            sign_in create(:user, is_team_member: true)
          end

          it "still redirects to the purchaser's filtered library" do
            get :download_page, params: { id: purchase.url_redirect.token }

            expect(response).to redirect_to(library_url({ bundles: purchase.link.external_id, host: DOMAIN, protocol: PROTOCOL }))
          end
        end

        context "when the purchaser claims the bundle parent" do
          # Claiming the parent also claims same-email members, so the library has the rows
          # this redirect points at. A parent attached without that callback is the context below.
          let(:purchase) { create(:purchase, link: create(:product, :bundle), is_bundle_purchase: true) }

          before do
            buyer = create(:user, email: purchase.email)
            purchase.update!(purchaser: buyer)
            sign_in buyer
          end

          it "attaches the members and redirects to the filtered library" do
            expect(purchase.product_purchases.reload.map(&:purchaser_id).uniq).to eq([purchase.purchaser_id])

            get :download_page, params: { id: purchase.url_redirect.token }

            expect(response).to redirect_to(library_url({ bundles: purchase.link.external_id, host: DOMAIN, protocol: PROTOCOL }))
          end
        end

        context "when the seller made a test purchase of their own bundle" do
          let(:purchase) do
            bundle = create(:product, :bundle)
            create(:purchase, link: bundle, purchaser: bundle.user, is_bundle_purchase: true, purchase_state: "in_progress")
          end

          before do
            purchase.mark_test_successful!
            sign_in purchase.purchaser
          end

          it "lists every product, because the Library shows no test purchase" do
            get :download_page, params: { id: purchase.url_redirect.token }

            expect(response).to have_http_status(:ok)
            expect(purchase.product_purchases.map(&:purchaser_id).uniq).to eq([purchase.purchaser_id])
            bundle_products = inertia.props.dig(:content, :bundle_products)
            expect(bundle_products).to be_present
            expect(bundle_products.map { _1[:url] })
              .to match_array(purchase.product_purchases.map { _1.url_redirect.download_page_url })
          end
        end

        context "when only the bundle parent was attached" do
          let(:purchase) { create(:purchase, link: create(:product, :bundle), is_bundle_purchase: true) }

          before do
            buyer = create(:user, email: purchase.email)
            # Bypass the claim callback so this stays the historical row: parent attached, members not.
            purchase.update_columns(purchaser_id: buyer.id)
            sign_in buyer
          end

          it "lists each unclaimed member instead of an empty download page" do
            get :download_page, params: { id: purchase.url_redirect.token }

            expect(response).to have_http_status(:ok)
            expect(response).to_not be_redirect
            bundle_products = inertia.props.dig(:content, :bundle_products)
            expect(bundle_products.map { _1[:url] })
              .to match_array(purchase.product_purchases.map { _1.url_redirect.download_page_url })
          end

          it "does not list a member that already belongs to another account" do
            taken = purchase.product_purchases.first
            taken.update_columns(purchaser_id: create(:user).id)

            get :download_page, params: { id: purchase.url_redirect.token }

            urls = inertia.props.dig(:content, :bundle_products).map { _1[:url] }
            expect(urls).not_to include(taken.url_redirect.download_page_url)
            expect(urls).to match_array(purchase.product_purchases.where(purchaser_id: nil).map { _1.url_redirect.download_page_url })
          end

          it "does not list an unclaimed member whose email does not match" do
            mismatched = purchase.product_purchases.first
            mismatched.update_columns(email: "other@example.com")

            get :download_page, params: { id: purchase.url_redirect.token }

            urls = inertia.props.dig(:content, :bundle_products).map { _1[:url] }
            expect(urls).not_to include(mismatched.url_redirect.download_page_url)
            expect(urls).to match_array(
              purchase.product_purchases.where.not(id: mismatched.id).map { _1.url_redirect.download_page_url }
            )
          end
        end
      end
    end

    describe "when user is signed in" do
      before do
        @user = create(:user, email: @url_redirect.purchase.email)
        sign_in @user
      end

      describe "with purchase purchaser is nil" do
        it "renders add to library" do
          get :download_page, params: { id: @token }
          expect(inertia.props[:add_to_library_option]).to eq "add_to_library_button"
        end

        it "does not offer add to library to the seller of a customer's purchase" do
          sign_in @product.user
          get :download_page, params: { id: @token }
          expect(inertia.props[:add_to_library_option]).to eq "none"
        end
      end

      describe "with purchase purchaser set to signed in user" do
        before do
          @url_redirect.purchase.purchaser = @user
          @url_redirect.purchase.save!
        end

        it "does not render add to library" do
          get :download_page, params: { id: @token }
          expect(inertia.props[:add_to_library_option]).to eq "none"
        end
      end

      it "redirects to check purchaser if signed in user is not purchaser" do
        @url_redirect.purchase.purchaser = create(:user)
        @url_redirect.purchase.save!
        get :download_page, params: { id: @token }
        expect(response).to redirect_to "#{url_redirect_check_purchaser_path(@url_redirect.token)}?next=#{CGI.escape request.path}"
      end
    end

    describe "when user does not exist with purchase email" do
      it "renders signup form" do
        get :download_page, params: { id: @token }
        expect(inertia.props[:add_to_library_option]).to eq "signup_form"
      end
    end

    it "increments the view count on the url_redirect" do
      expect { get :download_page, params: { id: @token } }.to change {
        @url_redirect.reload.uses
      }.by(1)
    end

    describe "installments" do
      before do
        @seller = create(:user)
        @product = create(:product, user: @seller)
        @seller_installment = create(:installment, seller: @seller, installment_type: "seller", link: nil)
        @seller_installment.product_files.create!(url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/specs/magic.mp3")
        @url_redirect = create(:url_redirect, installment: @seller_installment, purchase: nil, link: @product)
        @token = @url_redirect.token
        allow_any_instance_of(Aws::S3::Object).to receive(:content_length).and_return(1_000_000)
        travel_to(Time.current)
      end

      it "renders the download page properly for a product installment with files" do
        get :download_page, params: { id: @token }
        download_url = url_redirect_download_product_files_path(@url_redirect.token, { product_file_ids: [ProductFile.last.external_id] })
        expect(inertia.props.dig(:content, :content_items).any? { |item| item[:download_url] == download_url }).to be true
      end

      it "renders the download page properly for a variant installment with files" do
        category = create(:variant_category, link: @product, title: "Color")
        variant = create(:variant, variant_category: category, name: "Blue")
        @url_redirect.update(link: @product)
        @seller_installment.update!(installment_type: Installment::VARIANT_TYPE, base_variant_id: variant.id)

        get :download_page, params: { id: @token }
        download_url = url_redirect_download_product_files_path(@url_redirect.token, { product_file_ids: [ProductFile.last.external_id] })
        expect(inertia.props.dig(:content, :content_items).any? { |item| item[:download_url] == download_url }).to be true
      end

      it "renders the download page properly for a follower installment with files" do
        @seller_installment.update!(installment_type: Installment::FOLLOWER_TYPE)

        get :download_page, params: { id: @token }
        download_url = url_redirect_download_product_files_path(@url_redirect.token, { product_file_ids: [ProductFile.last.external_id] })
        expect(inertia.props.dig(:content, :content_items).any? { |item| item[:download_url] == download_url }).to be true
      end

      it "renders the download page properly for an affiliate installment with files" do
        @seller_installment.update!(installment_type: Installment::AFFILIATE_TYPE)

        get :download_page, params: { id: @token }
        download_url = url_redirect_download_product_files_path(@url_redirect.token, { product_file_ids: [ProductFile.last.external_id] })
        expect(inertia.props.dig(:content, :content_items).any? { |item| item[:download_url] == download_url }).to be true
      end

      it "renders the download page properly for an audience installment with files" do
        @seller_installment.update!(installment_type: Installment::AUDIENCE_TYPE)

        get :download_page, params: { id: @token }
        download_url = url_redirect_download_product_files_path(@url_redirect.token, { product_file_ids: [ProductFile.last.external_id] })
        expect(inertia.props.dig(:content, :content_items).any? { |item| item[:download_url] == download_url }).to be true
      end

      it "renders the download page properly for a membership installment that used to have files and now does not" do
        @product.update!(is_recurring_billing: true)
        @url_redirect.update!(link: @product)
        @seller_installment.product_files.last.mark_deleted!

        get :download_page, params: { id: @token }
        expect(response).to be_successful
        expect_inertia.to render_component("UrlRedirects/DownloadPage")
      end

      it "returns a 404 if the url redirect is not found" do
        expect do
          get :download_page, params: { id: "some non-existent id" }
        end.to raise_error(ActionController::RoutingError)
      end

      it "returns 404 if the url redirect is for a membership installment that is now deleted" do
        @product.update!(is_recurring_billing: true)
        @url_redirect.update!(link: @product)
        @seller_installment.mark_deleted!

        expect do
          get :download_page, params: { id: @token }
        end.to raise_error(ActionController::RoutingError)
      end

      it "returns 404 if the url redirect is for a creator (not product) installment that is now deleted" do
        @seller_installment.mark_deleted!
        expect do
          get :download_page, params: { id: @token }
        end.to raise_error(ActionController::RoutingError)
      end

      it "404s if the url redirect is for a creator (not product) installment that used to have files and now does not" do
        @seller_installment.product_files.last.mark_deleted
        expect do
          get :download_page, params: { id: @token }
        end.to raise_error(ActionController::RoutingError)
      end

      it "renders the download page properly for a product installment without files that was purchased" do
        @url_redirect.update(link: @product, purchase: create(:purchase, link: @product))
        @seller_installment.product_files.last.mark_deleted
        @seller_installment.update!(installment_type: Installment::PRODUCT_TYPE, link: @product)

        get :download_page, params: { id: @token }
        expect(response).to be_successful
        expect_inertia.to render_component("UrlRedirects/DownloadPage")
      end

      it "renders the download page properly for a variant installment without files that was purchased" do
        category = create(:variant_category, link: @product, title: "Color")
        variant = create(:variant, variant_category: category, name: "Blue")
        @url_redirect.update(link: @product, purchase: create(:purchase, link: @product))
        @seller_installment.product_files.last.mark_deleted
        @seller_installment.update!(installment_type: Installment::VARIANT_TYPE, base_variant_id: variant.id)

        get :download_page, params: { id: @token }
        expect(response).to be_successful
        expect_inertia.to render_component("UrlRedirects/DownloadPage")
      end

      it "returns 404 error if the url redirect is for a product installment without files and was not purchased" do
        @url_redirect.update(link: @product)
        @seller_installment.product_files.last.mark_deleted
        @seller_installment.update!(installment_type: Installment::PRODUCT_TYPE)

        expect do
          get :download_page, params: { id: @token }
        end.to raise_error(ActionController::RoutingError)
      end

      it "returns 404 error if the url redirect is for a variant installment without files and was not purchased" do
        category = create(:variant_category, link: @product, title: "Color")
        variant = create(:variant, variant_category: category, name: "Blue")
        @url_redirect.update(link: @product)
        @seller_installment.product_files.last.mark_deleted
        @seller_installment.update!(installment_type: Installment::VARIANT_TYPE, base_variant_id: variant.id)

        expect do
          get :download_page, params: { id: @token }
        end.to raise_error(ActionController::RoutingError)
      end

      it "returns 404 error if the url redirect is for a follower installment without files" do
        @seller_installment.product_files.last.mark_deleted
        @seller_installment.update!(installment_type: Installment::FOLLOWER_TYPE)

        expect do
          get :download_page, params: { id: @token }
        end.to raise_error(ActionController::RoutingError)
      end

      it "returns 404 error if the url redirect is for an affiliate installment without files" do
        @seller_installment.product_files.last.mark_deleted
        @seller_installment.update!(installment_type: Installment::AFFILIATE_TYPE)

        expect do
          get :download_page, params: { id: @token }
        end.to raise_error(ActionController::RoutingError)
      end

      it "returns 404 error if the url redirect is for an audience installment without files" do
        @seller_installment.product_files.last.mark_deleted
        @seller_installment.update!(installment_type: Installment::AUDIENCE_TYPE)

        expect do
          get :download_page, params: { id: @token }
        end.to raise_error(ActionController::RoutingError)
      end

      it "returns 404 error if the url redirect is for a physical product installment that used to have files and now does not" do
        @product.is_physical = true
        # bypassing physical product validations.
        @product.update_column(:flags, @product.flags)
        @seller_installment.link = @product
        @seller_installment.save!
        @seller_installment.product_files.last.mark_deleted
        expect do
          get :download_page, params: { id: @token }
        end.to raise_error(ActionController::RoutingError)
      end
    end

    describe "streaming" do
      before do
        @product = create(:product_with_video_file)
        @url_redirect = create(:url_redirect, link: @product, purchase: nil)
      end

      it "only increments uses once" do
        expect { get :download_page, params: { id: @url_redirect.token } }.to change {
          @url_redirect.reload.uses
        }.by(1)
      end

      it "redirects to the expiration page if the rental has expired" do
        @url_redirect.update(is_rental: true, rental_first_viewed_at: 10.days.ago)
        @url_redirect.purchase = create(:purchase, is_rental: true)
        @url_redirect.save!
        ExpireRentalPurchasesWorker.new.perform
        get :stream, params: { id: @url_redirect.token }
        expect(response).to redirect_to(url_redirect_rental_expired_page_path(id: @url_redirect.token))
      end

      context "when 'product_file_id' is missing from the params", inertia: true do
        before do
          @product.product_files << create(:product_file, link: @product)
          stub_const("UrlRedirect::GUID_GETTER_FROM_S3_URL_REGEX", /(specs)/)
        end

        it "renders the stream page with the first streamable product file" do
          get :stream, params: { id: @url_redirect.token }

          expect(response).to have_http_status(:ok)
          expect(inertia.component).to eq("UrlRedirects/Stream")
          expect(inertia.props[:url_redirect_id]).to eq(@url_redirect.external_id)
          expect(inertia.props[:purchase_id]).to be_nil
          expect(inertia.props[:should_show_transcoding_notice]).to eq(false)
          expect(inertia.props[:transcode_on_first_sale]).to eq(false)

          playlist = inertia.props.fetch(:playlist)
          expect(playlist).to be_present
          expect(inertia.props[:index_to_play]).to eq(0)

          streamable_product_file = @product.product_files.find(&:streamable?)
          first_external_id = playlist.first[:external_id] || playlist.first["external_id"]
          expect(first_external_id).to eq(streamable_product_file.external_id)
        end
      end

      context "when there are no streamable files" do
        before do
          @product.product_files.each(&:mark_deleted!)
        end

        it "raises 404 error" do
          expect do
            get :stream, params: { id: @url_redirect.token, product_file_id: @product.product_files.first.external_id }
          end.to raise_error(ActionController::RoutingError)
        end
      end

      context "when 'product_file_id' points to a non-streamable file" do
        it "raises 404 error" do
          non_streamable_product_file = create(:product_file, link: @product)

          expect do
            get :stream, params: { id: @url_redirect.token, product_file_id: non_streamable_product_file.external_id }
          end.to raise_error(ActionController::RoutingError)
        end
      end

      context "when url redirect has a purchase", inertia: true do
        before do
          @url_redirect.update!(purchase: create(:purchase, link: @product))
          stub_const("UrlRedirect::GUID_GETTER_FROM_S3_URL_REGEX", /(specs)/)
        end

        it "includes purchase_id in stream props" do
          get :stream, params: { id: @url_redirect.token }

          expect(response).to have_http_status(:ok)
          expect(inertia.component).to eq("UrlRedirects/Stream")
          expect(inertia.props[:purchase_id]).to eq(@url_redirect.purchase.external_id)
        end
      end

      it "creates consumption event" do
        @url_redirect.update!(purchase: create(:purchase, link: @product))
        expect do
          get :download_page, params: { id: @url_redirect.token }
        end.to change(ConsumptionEvent, :count).by(1)

        expect(response).to be_successful
        event = ConsumptionEvent.last
        expect(event.event_type).to eq(ConsumptionEvent::EVENT_TYPE_VIEW)
        expect(event.product_file_id).to be_nil
        expect(event.url_redirect_id).to eq @url_redirect.id
        expect(event.purchase_id).not_to be_nil
        expect(event.link_id).to eq @product.id
        expect(event.platform).to eq Platform::WEB
      end

      context "with custom domain route", type: :request do
        let!(:custom_domain) { create(:custom_domain, user: @product.user) }

        it "renders stream page via custom domain" do
          stub_const("UrlRedirect::GUID_GETTER_FROM_S3_URL_REGEX", /(specs)/)

          get "/s/#{@url_redirect.token}",
              headers: { "HOST" => custom_domain.domain }

          expect(response).to have_http_status(:ok)
          expect(response.body).to include("data-page=")

          page_data_match = response.body.match(/data-page="([^"]*)"/)
          expect(page_data_match).to be_present, "Expected Inertia.js data-page attribute"

          page_data = JSON.parse(CGI.unescapeHTML(page_data_match[1]))
          expect(page_data.fetch("component")).to eq("UrlRedirects/Stream")

          props = page_data.fetch("props")
          expect(props).to include(
            "playlist",
            "index_to_play",
            "url_redirect_id",
            "purchase_id",
            "should_show_transcoding_notice",
            "transcode_on_first_sale",
          )

          expect(props.fetch("url_redirect_id")).to eq(@url_redirect.external_id)
          expect(props.fetch("purchase_id")).to be_nil
          expect(props.fetch("should_show_transcoding_notice")).to eq(false)
          expect(props.fetch("transcode_on_first_sale")).to eq(false)

          playlist = props.fetch("playlist")
          expect(playlist).to be_present
          expect(props.fetch("index_to_play")).to eq(0)

          streamable_product_file = @product.product_files.find(&:streamable?)
          expect(playlist.first.fetch("external_id")).to eq(streamable_product_file.external_id)
        end
      end

      context "with custom subdomain", inertia: true do
        before do
          stub_const("UrlRedirect::GUID_GETTER_FROM_S3_URL_REGEX", /(specs)/)
          @request.host = URI.parse(@product.user.subdomain_with_protocol).host
        end

        it "renders stream page via custom subdomain" do
          get :stream, params: { id: @url_redirect.token }

          expect(response).to have_http_status(:ok)
          expect(inertia.component).to eq("UrlRedirects/Stream")
          expect(inertia.props[:playlist]).to be_present
          expect(inertia.props[:index_to_play]).to eq(0)
          expect(inertia.props[:url_redirect_id]).to eq(@url_redirect.external_id)
          expect(inertia.props[:purchase_id]).to be_nil
          expect(inertia.props[:should_show_transcoding_notice]).to eq(false)
          expect(inertia.props[:transcode_on_first_sale]).to eq(false)
        end

        it "renders stream page with product_file_id via custom subdomain" do
          get :stream, params: { id: @url_redirect.token, product_file_id: @product.product_files.first.external_id }

          expect(response).to have_http_status(:ok)
          expect(inertia.component).to eq("UrlRedirects/Stream")
          expect(inertia.props[:playlist]).to be_present
          expect(inertia.props[:index_to_play]).to eq(0)
          expect(inertia.props[:url_redirect_id]).to eq(@url_redirect.external_id)
          expect(inertia.props[:purchase_id]).to be_nil
          expect(inertia.props[:should_show_transcoding_notice]).to eq(false)
          expect(inertia.props[:transcode_on_first_sale]).to eq(false)
        end
      end
    end

    describe "memberships" do
      it "allows the subscription owner to view a renewal purchase from another purchaser" do
        product = create(:membership_product, price_cents: 100)
        create(:readable_document, link: product)
        subscription_owner = create(:user)
        previous_owner = create(:user)
        subscription = create(:subscription, link: product, user: subscription_owner)
        # A transferred membership: the signup moved to the new owner, the renewal kept the old one.
        create(:purchase, price_cents: 100, purchaser: subscription_owner, link: product, subscription:, is_original_subscription_purchase: true)
        renewal = create(:purchase, price_cents: 100, purchaser: previous_owner, link: product, subscription:)
        url_redirect = create(:url_redirect, link: product, purchase: renewal)

        sign_in subscription_owner
        get :download_page, params: { id: url_redirect.token }

        expect(response).to have_http_status(:ok)
        expect(response).to_not be_redirect
      end

      it "redirects signed-in users who are neither the purchaser nor subscription owner to check purchaser" do
        product = create(:membership_product, price_cents: 100)
        subscription = create(:subscription, link: product, user: create(:user))
        create(:purchase, price_cents: 100, purchaser: subscription.user, link: product, subscription:, is_original_subscription_purchase: true)
        renewal = create(:purchase, price_cents: 100, purchaser: create(:user), link: product, subscription:)
        url_redirect = create(:url_redirect, link: product, purchase: renewal)

        sign_in create(:user)
        get :download_page, params: { id: url_redirect.token }

        expect(response).to redirect_to "#{url_redirect_check_purchaser_path(url_redirect.token)}?next=#{CGI.escape request.path}"
      end

      # The email-confirmation gate lower down only accepts the purchase's own email, so a renewal
      # the previous owner had already opened has to clear both gates or the fix changes nothing.
      it "allows the subscription owner to view a renewal that has already been seen" do
        product = create(:membership_product, price_cents: 100)
        create(:readable_document, link: product)
        subscription_owner = create(:user)
        subscription = create(:subscription, link: product, user: subscription_owner)
        create(:purchase, price_cents: 100, purchaser: subscription_owner, link: product, subscription:, is_original_subscription_purchase: true)
        renewal = create(:purchase, price_cents: 100, purchaser: create(:user), link: product, subscription:)
        url_redirect = create(:url_redirect, link: product, purchase: renewal, has_been_seen: true)

        sign_in subscription_owner
        get :download_page, params: { id: url_redirect.token }

        expect(response).to have_http_status(:ok)
        expect(response).to_not be_redirect
      end

      # Gift::ConvertToNonGiftService re-points subscription.user at the payer to move billing
      # ownership; its scope note is explicit that the giftee keeps the seat.
      it "does not let a gifted membership's payer open the giftee's purchase after conversion" do
        product = create(:membership_product, price_cents: 100)
        create(:readable_document, link: product)
        giftee = create(:user)
        payer = create(:user)
        subscription = create(:subscription, link: product, user: payer)
        receiver_purchase = create(:purchase, price_cents: 0, purchaser: giftee, link: product, subscription:,
                                              is_gift_receiver_purchase: true)
        url_redirect = create(:url_redirect, link: product, purchase: receiver_purchase)

        sign_in payer
        get :download_page, params: { id: url_redirect.token }

        expect(response).to redirect_to "#{url_redirect_check_purchaser_path(url_redirect.token)}?next=#{CGI.escape request.path}"
      end

      # send_to_kindle does not run check_permissions — it carries its own copy of the purchaser
      # gate, so the owner cleared above would still be refused here. The file itself does not
      # resolve for this fixture; what is pinned is that the request gets past that gate.
      it "lets the subscription owner past the purchaser gate on a renewal's Send to Kindle" do
        product = create(:membership_product, price_cents: 100)
        create(:readable_document, link: product)
        subscription_owner = create(:user)
        subscription = create(:subscription, link: product, user: subscription_owner)
        create(:purchase, price_cents: 100, purchaser: subscription_owner, link: product, subscription:, is_original_subscription_purchase: true)
        renewal = create(:purchase, price_cents: 100, purchaser: create(:user), link: product, subscription:)
        url_redirect = create(:url_redirect, link: product, purchase: renewal, has_been_seen: true)

        sign_in subscription_owner
        post :send_to_kindle, params: { id: url_redirect.token, email: "reader@kindle.com", file_external_id: product.product_files.first.external_id }

        expect(response.parsed_body["error"]).to_not eq("Not found")
      end

      # A renewal charged while the membership was still gifted keeps the giftee as purchaser but
      # carries no gift flag; the conversion clears the sender flag and leaves only the Gift row
      # on the original purchase to mark the subscription's gift origin.
      it "does not let a converted gift's payer open a renewal charged while the giftee held the membership" do
        product = create(:membership_product, price_cents: 100)
        create(:readable_document, link: product)
        giftee = create(:user)
        payer = create(:user)
        subscription = create(:subscription, link: product, user: payer)
        original_purchase = create(:purchase, price_cents: 100, purchaser: payer, link: product, subscription:, is_original_subscription_purchase: true)
        receiver_purchase = create(:purchase, price_cents: 0, purchaser: giftee, link: product, subscription:,
                                              is_gift_receiver_purchase: true)
        create(:gift, link: product, gifter_purchase: original_purchase, giftee_purchase: receiver_purchase)
        renewal = create(:purchase, price_cents: 100, purchaser: giftee, link: product, subscription:)
        url_redirect = create(:url_redirect, link: product, purchase: renewal, has_been_seen: true)

        sign_in payer
        get :download_page, params: { id: url_redirect.token }

        expect(response).to redirect_to "#{url_redirect_check_purchaser_path(url_redirect.token)}?next=#{CGI.escape request.path}"
      end

      it "redirects to the expiration page if the membership inactive" do
        product = create(:membership_product, price_cents: 100)
        subscription = create(:subscription, link: product, user: create(:user), failed_at: Time.current)
        purchase = create(:purchase, price_cents: 100, purchaser: subscription.user, link: product, subscription:, is_original_subscription_purchase: true)
        product.update_attribute(:block_access_after_membership_cancellation, true)
        url_redirect = create(:url_redirect, link: product, purchase:)

        sign_in subscription.user
        get :download_page, params: { id: url_redirect.token }
        expect(response).to redirect_to(url_redirect_membership_inactive_page_path(id: url_redirect.token))
      end

      # Pins the ordering: authorizing the subscription owner must not let them past the
      # membership-inactive branch on a renewal another purchaser paid for.
      it "redirects the subscription owner to the expiration page when the membership is inactive and the purchase is another purchaser's" do
        product = create(:membership_product, price_cents: 100)
        subscription = create(:subscription, link: product, user: create(:user), failed_at: Time.current)
        purchase = create(:purchase, price_cents: 100, purchaser: create(:user), link: product, subscription:, is_original_subscription_purchase: true)
        product.update_attribute(:block_access_after_membership_cancellation, true)
        url_redirect = create(:url_redirect, link: product, purchase:)

        sign_in subscription.user
        get :download_page, params: { id: url_redirect.token }
        expect(response).to redirect_to(url_redirect_membership_inactive_page_path(id: url_redirect.token))
      end

      it "does not redirect to login page if no user signed in" do
        product = create(:subscription_product, price_cents: 100)
        subscription = create(:subscription, link: product, user: create(:user), failed_at: Time.current)
        purchase = create(:purchase, price_cents: 100, purchaser: subscription.user, link: product, subscription:, is_original_subscription_purchase: true)
        product.update_attribute(:block_access_after_membership_cancellation, true)
        url_redirect = create(:url_redirect, link: product, purchase:)

        get :download_page, params: { id: url_redirect.token }
        expect(response).to_not redirect_to(login_url(next: request.path))
      end
    end

    describe "needs to be confirmed" do
      before do
        @url_redirect = create(:url_redirect, uses: 1, has_been_seen: true, purchase: create(:purchase, email: "abCabC@abc.com"))
        cookies.encrypted[:confirmed_redirect] = nil
        @request.remote_ip = "123.4.5.6"
      end

      it "redirects to confirm page with correct parameters" do
        get :download_page, params: { id: @url_redirect.token, display: "mobile_app" }
        expect(response).to redirect_to(confirm_page_path(id: @url_redirect.token, destination: "download_page", display: "mobile_app"))
      end
    end

    describe "seller's own test purchase" do
      let(:seller) { @product.user }

      before do
        @url_redirect.purchase.update!(purchaser: seller, email: seller.email, purchase_state: "test_successful")
        @url_redirect.update!(has_been_seen: true)
        @request.remote_ip = @url_redirect.purchase.ip_address
        cookies.encrypted[:confirmed_redirect] = @token
      end

      it "sends a visitor to app-domain login even with the confirmation cookie and the purchase IP" do
        get :download_page, params: { id: @token }
        expect(response).to redirect_to(login_url(next: request.fullpath, host: DOMAIN, protocol: PROTOCOL))
      end

      it "404s for another signed-in user instead of offering the purchase claim" do
        sign_in create(:user)
        expect { get :download_page, params: { id: @token } }.to raise_error(ActionController::RoutingError)
      end

      it "404s for a mobile API token belonging to another user" do
        other = create(:user)
        token = create("doorkeeper/access_token", application: create(:oauth_application, owner: other), resource_owner_id: other.id, scopes: "mobile_api")
        expect do
          get :download_page, params: { id: @token, access_token: token.token, mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN }
        end.to raise_error(ActionController::RoutingError)
      end

      it "lets a team member in" do
        sign_in create(:admin_user)
        get :download_page, params: { id: @token }
        expect(response).to be_successful
      end

      it "does not let another user claim the purchase with the seller's email" do
        sign_in create(:user)
        expect do
          post :change_purchaser, params: { id: @token, email: seller.email }
        end.to raise_error(ActionController::RoutingError)
        expect(@url_redirect.purchase.reload.purchaser).to eq(seller)
      end

      it "does not return media URLs to a visitor" do
        get :media_urls, params: { id: @token, file_ids: [@product.product_files.first.external_id] }, format: :json
        expect(response).to have_http_status(:not_found)
      end

      it "does not start a rental when a visitor requests the stream manifest" do
        @url_redirect.update!(is_rental: true)

        expect do
          get :smil, params: { id: @token, product_file_id: @product.product_files.first.external_id }
        end.to raise_error(ActionController::RoutingError)

        expect(@url_redirect.reload.rental_first_viewed_at).to be_nil
      end

      it "starts a rental when the signed-in seller requests the stream manifest" do
        @url_redirect.update!(is_rental: true)
        sign_in seller
        allow_any_instance_of(UrlRedirect).to receive(:smil_xml_for_product_file).and_return("<smil/>")

        get :smil, params: { id: @token, product_file_id: @product.product_files.first.external_id }

        expect(response).to be_successful
        expect(@url_redirect.reload.rental_first_viewed_at).to be_present
      end

      it "lets the signed-in seller in" do
        sign_in seller
        get :download_page, params: { id: @token }
        expect(response).to be_successful
      end
    end

    describe "coffee product" do
      let(:url_redirect) { create(:url_redirect, purchase: create(:purchase, link: create(:coffee_product))) }

      it "redirects to the coffee page and forwards the purchase_email parameter" do
        get :download_page, params: { id: url_redirect.token, purchase_email: "test@gumroad.com" }

        expect(response).to redirect_to(custom_domain_coffee_url(host: url_redirect.seller.subdomain_with_protocol, purchase_email: "test@gumroad.com"))
      end

      it "forwards purchase_free, so a free sign-up gets its own confirmation" do
        get :download_page, params: { id: url_redirect.token, purchase_email: "test@gumroad.com", purchase_free: "true" }

        expect(response).to redirect_to(custom_domain_coffee_url(host: url_redirect.seller.subdomain_with_protocol, purchase_email: "test@gumroad.com", purchase_free: "true"))
      end

      it "hands the finished purchase to the coffee page after checkout" do
        get :download_page, params: { id: url_redirect.token, purchase_email: "test@gumroad.com" }

        expect(flash[:coffee_purchase_id]).to eq(url_redirect.purchase.external_id)
      end

      it "does not hand over the purchase when the buyer opens the receipt email's link" do
        get :download_page, params: { id: url_redirect.token }

        expect(flash[:coffee_purchase_id]).to be_nil
      end
    end

    describe "mobile app webview" do
      let(:purchaser) { create(:user) }
      let(:oauth_app) { create(:oauth_application, owner: purchaser) }

      before do
        @url_redirect.purchase.update!(purchaser:)
      end

      context "with valid mobile_api token for the purchaser" do
        let(:access_token) { create("doorkeeper/access_token", application: oauth_app, resource_owner_id: purchaser.id, scopes: "mobile_api") }

        it "grants access when the token owner is the purchaser and mobile_token is present" do
          get :download_page, params: { id: @token, access_token: access_token.token, mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN }

          expect(response).to be_successful
        end

        context "when impersonating the purchaser" do
          let(:admin_user) { create(:admin_user) }
          let(:access_token) { create("doorkeeper/access_token", application: oauth_app, resource_owner_id: admin_user.id, scopes: "mobile_api") }

          before do
            $redis.set(RedisKey.impersonated_user(admin_user.id), purchaser.id)
          end

          it "grants access when the token owner is the impersonated user and mobile_token is present" do
            get :download_page, params: { id: @token, access_token: access_token.token, mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN }

            expect(response).to be_successful
          end

          it "grants access through the staff member's brand token without selecting the brand" do
            brand = create(:user)
            membership = create(:team_membership, user: admin_user, seller: brand, role: TeamMembership::ROLE_ADMIN)
            brand_token = MobileAccountToken.issue!(application: oauth_app, scopes: "mobile_api", expires_in: nil, resource_owner: brand, team_membership: membership)

            get :download_page, params: { id: @token, access_token: brand_token.token, mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN }

            expect(response).to be_successful
            expect(controller.current_user).to eq(admin_user)
            expect(controller.send(:logged_in_user)).to eq(purchaser)
            expect(controller.current_seller).to eq(purchaser)
            expect(cookies.encrypted[:current_seller_id]).to be_nil
          end
        end

        it "requires mobile_token to match the expected value" do
          @url_redirect.update!(has_been_seen: true)

          get :download_page, params: { id: @token, access_token: access_token.token, mobile_token: "wrong_token" }

          expect(response).to redirect_to(confirm_page_path(id: @url_redirect.token, destination: "download_page"))
        end
      end

      context "with valid token but user is not the purchaser" do
        let(:other_user) { create(:user) }
        let(:access_token) { create("doorkeeper/access_token", application: oauth_app, resource_owner_id: other_user.id, scopes: "mobile_api") }

        it "redirects to confirm page" do
          @url_redirect.update!(has_been_seen: true)

          get :download_page, params: { id: @token, access_token: access_token.token, mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN }

          expect(response).to redirect_to(confirm_page_path(id: @url_redirect.token, destination: "download_page"))
        end
      end

      context "with invalid token" do
        it "returns 401" do
          get :download_page, params: { id: @token, access_token: "invalid_token", mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN }

          expect(response).to have_http_status(:unauthorized)
        end

        it "returns 401 when the url redirect has already been seen" do
          @url_redirect.update!(has_been_seen: true)

          get :download_page, params: { id: @token, access_token: "invalid_token", mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN }

          expect(response).to have_http_status(:unauthorized)
        end
      end

      context "with token that has wrong scope" do
        let(:access_token) { create("doorkeeper/access_token", application: oauth_app, resource_owner_id: purchaser.id, scopes: "creator_api") }

        it "returns 403" do
          get :download_page, params: { id: @token, access_token: access_token.token, mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN }

          expect(response).to have_http_status(:forbidden)
        end

        it "returns 403 when the url redirect has already been seen" do
          @url_redirect.update!(has_been_seen: true)

          get :download_page, params: { id: @token, access_token: access_token.token, mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN }

          expect(response).to have_http_status(:forbidden)
        end
      end

      context "with valid token but no purchase is attached to the url redirect" do
        let(:access_token) { create("doorkeeper/access_token", application: oauth_app, resource_owner_id: purchaser.id, scopes: "mobile_api") }

        it "does not require redirect" do
          @url_redirect.update!(purchase: nil, has_been_seen: true)

          get :download_page, params: { id: @url_redirect.token, access_token: access_token.token, mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN }

          expect(response).to be_successful
        end
      end
    end
  end

  describe "GET download_archive" do
    it "redirects to the download URL for the requested installment archive when the format is HTML" do
      installment = create(:follower_installment, seller: create(:follower, follower_user_id: create(:user).id).user)
      token = create(:installment_url_redirect, installment:).token
      archive = installment.product_files_archives.new(product_files: installment.product_files.alive.to_a)
      archive.set_url_if_not_present
      archive.save!
      archive.mark_in_progress!
      archive.mark_ready!

      allow(controller).to(
        receive(:signed_download_url_for_s3_key_and_filename)
          .with(archive.s3_key, archive.s3_filename)
          .and_return("https://example.com/the-entity-zip-url"))

      get :download_archive, format: :html, params: { id: token }

      expect(response).to redirect_to("https://example.com/the-entity-zip-url")
      expect(ConsumptionEvent.where(event_type: ConsumptionEvent::EVENT_TYPE_DOWNLOAD_ALL).count).to eq(1)
    end

    # A post's ZIP is built only when asked for, like a folder's.
    context "for a post with files" do
      let(:seller_post) { create(:follower_installment, seller: create(:follower, follower_user_id: create(:user).id).user) }
      let(:token) { create(:installment_url_redirect, installment: seller_post).token }

      it "starts the build on the first poll and serves the ZIP once it is ready" do
        get :download_archive, format: :json, params: { id: token }
        expect(response.parsed_body).to eq("url" => nil, "status" => "preparing", "progress" => nil)
        expect(GeneratePostArchiveJob.jobs.map { _1["args"] }).to eq([[seller_post.id]])

        GeneratePostArchiveJob.drain
        archive = seller_post.product_files_archives.alive.sole
        archive.mark_in_progress!
        archive.mark_ready!

        get :download_archive, format: :json, params: { id: token }
        expect(response.parsed_body).to eq("url" => url_redirect_download_archive_url(token), "status" => "ready", "progress" => 1.0, "filename" => archive.s3_filename)

        allow(controller).to receive(:signed_download_url_for_s3_key_and_filename).with(archive.s3_key, archive.s3_filename).and_return("https://example.com/post.zip")
        get :download_archive, format: :html, params: { id: token }
        expect(response).to redirect_to("https://example.com/post.zip")
        expect(archive.reload.last_downloaded_at).to be_present
      end

      it "downloads the existing ZIP under the current post title" do
        get :download_archive, format: :json, params: { id: token }
        GeneratePostArchiveJob.drain
        archive = seller_post.product_files_archives.alive.sole
        archive.mark_in_progress!
        archive.mark_ready!
        seller_post.update!(name: "Updated title")

        get :download_archive, format: :json, params: { id: token }
        expect(response.parsed_body["filename"]).to eq("Updated_title.zip")

        stub_const("USING_MINIO", false)
        stub_const("FILE_DOWNLOAD_DISTRIBUTION_URL", "https://files.example.com/")
        allow_any_instance_of(Aws::S3::Object).to receive(:content_length).and_return(1000)
        get :download_archive, format: :html, params: { id: token }

        location = URI(response.location)
        expect(CGI.unescape(location.path)).to end_with("/#{archive.s3_filename}")
        expect(CGI.parse(location.query).fetch("response-content-disposition").sole).to include('filename="Updated_title.zip"')
        expect(GeneratePostArchiveJob.jobs).to be_empty
      end

      it "signs the current downloadable post files without listing every ID in the URL" do
        file = seller_post.product_files.sole
        external = create(:external_link, link: nil, installment: seller_post, url: "https://example.com/notes.pdf")
        create(:streamable_video, link: nil, installment: seller_post, stream_only: true)
        create(:product_file, link: nil, installment: seller_post, deleted_at: Time.current)
        allow_any_instance_of(UrlRedirect).to receive(:signed_location_for_file).with(file).and_return("https://example.com/post.pdf")

        get :download_product_files, format: :json, params: { id: token, all_post_files: true }

        expect(response.parsed_body.fetch("files")).to match_array([
                                                                     { "url" => "https://example.com/post.pdf", "filename" => file.filename_with_extension },
                                                                     { "url" => external.url, "filename" => nil },
                                                                   ])
      end

      it "fails the poll when none of the post's files can be zipped" do
        seller_post.product_files.each(&:mark_deleted!)
        create(:streamable_video, link: nil, installment: seller_post, stream_only: true)

        get :download_archive, format: :json, params: { id: token }

        expect(response.parsed_body).to eq("url" => nil, "status" => "failed", "progress" => nil)
        expect(GeneratePostArchiveJob.jobs.size).to eq(0)
      end
    end

    it "returns the download URL for the requested folder archive" do
      folder_id = SecureRandom.uuid
      folder_archive = @url_redirect.product_files_archives.new(folder_id:, product_files_archive_state: "ready")
      folder_archive.set_url_if_not_present
      folder_archive.save!

      get :download_archive, format: :json, params: { id: @token, folder_id: }

      expect(response).to have_http_status(:success)
      expect(response.parsed_body).to eq("url" => url_redirect_download_archive_url(@token, folder_id:), "status" => "ready", "progress" => 1.0, "filename" => folder_archive.s3_filename)
    end

    it "returns nil if the folder archive is not ready" do
      folder_id = SecureRandom.uuid
      folder_archive = @url_redirect.product_files_archives.new(folder_id:, product_files_archive_state: "queueing")
      folder_archive.set_url_if_not_present
      folder_archive.save!

      get :download_archive, format: :json, params: { id: @token, folder_id: }

      expect(response).to have_http_status(:success)
      expect(response.parsed_body["url"]).to be_nil
      expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)
    end

    # Folder ZIPs are built only when asked for: the download page's poll enqueues the build.
    context "when the requested folder has no alive archive" do
      def folder_group(name, files, uid: SecureRandom.uuid)
        {
          "type" => "fileEmbedGroup",
          "attrs" => { "name" => name, "uid" => uid },
          "content" => files.map { |file| { "type" => "fileEmbed", "attrs" => { "id" => file.external_id, "uid" => SecureRandom.uuid } } },
        }
      end

      let(:seller) { create(:user) }
      let(:product) { create(:product, user: seller) }
      let(:files) { 2.times.map { |i| create(:product_file, link: product, display_name: "File #{i}") } }
      let(:folder_id) { SecureRandom.uuid }
      let!(:page) { create(:rich_content, entity: product, title: "Page 1", description: [folder_group("One", files, uid: folder_id)]) }
      let(:url_redirect) { create(:url_redirect, link: product, purchase: create(:purchase, link: product)) }

      def poll_download_archive(token, folder_id)
        get :download_archive, format: :json, params: { id: token, folder_id: }
        expect(response).to have_http_status(:success)
        response.parsed_body["url"]
      end

      it "enqueues a build of that folder and still answers with a nil url" do
        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil

        expect(GenerateProductFilesArchivesJob.jobs.size).to eq(1)
        expect(GenerateProductFilesArchivesJob).to have_enqueued_sidekiq_job(product.id, folder_id, nil)
      end

      it "serves the built archive on a later poll once the job has run and the zip is ready" do
        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil

        GenerateProductFilesArchivesJob.drain

        archive = product.product_files_archives.folder_archives.alive.find_by(folder_id:)
        expect(archive).to be_present
        expect(archive.product_files.map(&:id)).to match_array(files.map(&:id))
        # Still queueing: a second poll must not enqueue another build.
        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
        expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)

        archive.mark_in_progress!
        archive.mark_ready!

        expect(poll_download_archive(url_redirect.token, folder_id)).to eq(url_redirect_download_archive_url(url_redirect.token, folder_id:))
        expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)
      end

      it "returns the ZIP if it finishes between the first lookup and the status check" do
        archive = product.product_files_archives.create!(folder_id:, product_files: files)
        archive.mark_in_progress!
        allow(GenerateProductFilesArchivesJob).to receive(:enqueue_for).and_wrap_original do |original, *args|
          archive.mark_ready!
          original.call(*args)
        end

        get :download_archive, format: :json, params: { id: url_redirect.token, folder_id: }

        expect(response.parsed_body).to eq(
          "url" => url_redirect_download_archive_url(url_redirect.token, folder_id:),
          "filename" => archive.s3_filename, "status" => "ready", "progress" => 1.0
        )
      end

      it "enqueues for a version-level folder and the job builds the version's archive, not the product's" do
        variant = create(:variant, variant_category: create(:variant_category, link: product), product_files: files)
        variant_folder_id = SecureRandom.uuid
        create(:rich_content, entity: variant, title: "Version page", description: [folder_group("Version folder", files, uid: variant_folder_id)])
        variant_url_redirect = create(:url_redirect, link: product, purchase: create(:purchase, link: product, variant_attributes: [variant]))

        expect(poll_download_archive(variant_url_redirect.token, variant_folder_id)).to be_nil
        expect(GenerateProductFilesArchivesJob).to have_enqueued_sidekiq_job(product.id, variant_folder_id, variant.id)

        GenerateProductFilesArchivesJob.drain

        expect(product.product_files_archives.folder_archives.alive.count).to eq(0)
        archive = variant.product_files_archives.folder_archives.alive.find_by(folder_id: variant_folder_id)
        expect(archive).to be_present
        archive.mark_in_progress!
        archive.mark_ready!

        expect(poll_download_archive(variant_url_redirect.token, variant_folder_id)).to eq(url_redirect_download_archive_url(variant_url_redirect.token, folder_id: variant_folder_id))
      end

      it "reports the build's progress while the folder's archive is building" do
        archive = product.product_files_archives.create!(folder_id:, product_files: files)
        archive.mark_in_progress!
        $redis.set(UpdateProductFilesArchiveWorker.progress_key(archive.id), "300/1000")

        get :download_archive, format: :json, params: { id: url_redirect.token, folder_id: }

        expect(response.parsed_body).to eq("url" => nil, "status" => "preparing", "progress" => 0.3)
      end

      it "reports a failed build so the download page stops waiting" do
        product.product_files_archives.create!(folder_id:, product_files: files).mark_failed!

        get :download_archive, format: :json, params: { id: url_redirect.token, folder_id: }

        expect(response.parsed_body).to eq("url" => nil, "status" => "failed", "progress" => nil)
      end

      it "does not enqueue for a folder that is not in the buyer's current content" do
        expect(poll_download_archive(url_redirect.token, SecureRandom.uuid)).to be_nil

        expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)
      end

      it "does not enqueue for a folder the job would not archive because it holds a single archivable file" do
        page.update!(description: [folder_group("One", files.first(1), uid: folder_id)])

        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil

        expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)
      end

      it "does not enqueue a second build while a queued archive row exists for the folder" do
        product.product_files_archives.create!(folder_id:)

        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil

        expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)
      end

      it "does not retry a folder whose archive just failed, and tells the page to stop waiting" do
        product.product_files_archives.create!(folder_id:).mark_failed!

        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil

        expect(response.parsed_body).to eq("url" => nil, "status" => "failed", "progress" => nil)
        expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)
      end

      it "reports failure when the build worker could not be pushed after the archive row committed" do
        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
        allow(UpdateProductFilesArchiveWorker).to receive(:client_push).and_raise(RedisClient::CannotConnectError)

        expect { GenerateProductFilesArchivesJob.drain }.to raise_error(RedisClient::CannotConnectError)

        archive = product.product_files_archives.folder_archives.alive.find_by!(folder_id:)
        expect(archive).to be_failed
        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
        expect(response.parsed_body).to eq("url" => nil, "status" => "failed", "progress" => nil)
      end

      it "reports a new failure even while the enqueue reservation is still active" do
        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
        GenerateProductFilesArchivesJob.drain
        product.product_files_archives.folder_archives.alive.find_by!(folder_id:).mark_failed!

        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
        expect(response.parsed_body).to eq("url" => nil, "status" => "failed", "progress" => nil)
      end

      it "rebuilds a failed folder on the first poll after its cooldown, once" do
        # travel_to drops the fraction of a second, so the failure is stamped on a whole one.
        failed = travel_to(Time.current) { product.product_files_archives.create!(folder_id:, product_files: files).tap(&:mark_failed!) }

        travel_to(ProductFilesArchive::FAILED_REBUILD_COOLDOWN.from_now) do
          3.times { expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil }
          expect(response.parsed_body).to eq("url" => nil, "status" => "preparing", "progress" => nil)
          expect(GenerateProductFilesArchivesJob.jobs.map { _1["args"] }).to eq([[product.id, folder_id, nil]])

          GenerateProductFilesArchivesJob.drain
          expect(failed.reload).to be_deleted
          archive = product.product_files_archives.folder_archives.alive.find_by!(folder_id:)
          archive.mark_in_progress!
          archive.mark_ready!

          expect(poll_download_archive(url_redirect.token, folder_id)).to eq(url_redirect_download_archive_url(url_redirect.token, folder_id:))
          expect(response.parsed_body["status"]).to eq("ready")
        end
      end

      it "tells the page that a folder is too large to zip, and never rebuilds it" do
        product.product_files_archives.create!(folder_id:, product_files: files).mark_too_large!

        travel_to(1.month.from_now) do
          expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
          expect(response.parsed_body).to eq("url" => nil, "status" => "failed", "reason" => "too_large", "progress" => nil)
        end
        expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)
      end

      it "reports a queued and a running build as preparing" do
        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
        expect(response.parsed_body).to eq("url" => nil, "status" => "preparing", "progress" => nil)

        GenerateProductFilesArchivesJob.drain
        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
        expect(response.parsed_body).to eq("url" => nil, "status" => "preparing", "progress" => nil)

        product.product_files_archives.folder_archives.alive.find_by!(folder_id:).mark_in_progress!
        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
        expect(response.parsed_body).to eq("url" => nil, "status" => "preparing", "progress" => nil)
      end

      it "tells the page to stop waiting for a folder that will never get a ZIP" do
        expect(poll_download_archive(url_redirect.token, SecureRandom.uuid)).to be_nil

        expect(response.parsed_body).to eq("url" => nil, "status" => "failed", "progress" => nil)
      end

      it "answers with a nil url while Redis is down and enqueues on the next poll once it is back" do
        allow(GenerateProductFilesArchivesJob).to receive(:perform_async).and_raise(Redis::CannotConnectError, "redis is down")
        expect(ErrorNotifier).not_to receive(:notify)

        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
        expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)

        allow(GenerateProductFilesArchivesJob).to receive(:perform_async).and_call_original

        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
        expect(GenerateProductFilesArchivesJob.jobs.size).to eq(1)
      end

      it "treats a nil jid from the job's unique lock as an already-queued build, not a failure" do
        allow(GenerateProductFilesArchivesJob).to receive(:perform_async).and_return(nil)
        expect(ErrorNotifier).not_to receive(:notify)

        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
      end

      it "reports an unexpected enqueue error without changing the buyer's response" do
        allow(GenerateProductFilesArchivesJob).to receive(:perform_async).and_raise(RuntimeError, "boom")
        expect(ErrorNotifier).to receive(:notify).with(
          instance_of(RuntimeError),
          hash_including(product_id: product.id, folder_id:, folder_archive_build_enqueue_failed: true)
        )

        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
      end

      it "does not enqueue for a deleted product" do
        product.mark_deleted!

        expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil

        expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)
      end

      it "does not enqueue for another version's folder that the buyer's purchase does not include" do
        category = create(:variant_category, link: product)
        bought_variant = create(:variant, variant_category: category, product_files: files)
        other_variant = create(:variant, variant_category: category, product_files: files)
        other_folder_id = SecureRandom.uuid
        create(:rich_content, entity: bought_variant, title: "Bought", description: [folder_group("Bought folder", files)])
        create(:rich_content, entity: other_variant, title: "Other", description: [folder_group("Other folder", files, uid: other_folder_id)])
        buyer_url_redirect = create(:url_redirect, link: product, purchase: create(:purchase, link: product, variant_attributes: [bought_variant]))

        expect(poll_download_archive(buyer_url_redirect.token, other_folder_id)).to be_nil

        expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)
      end

      # The unique lock is disabled in test, so these exercise the cooldown alone: it is the
      # only thing holding repeated polls once the job has started and released its lock.
      context "cooldown" do
        let(:cooldown_key) { GenerateProductFilesArchivesJob.cooldown_key(product.id, nil, folder_id) }

        it "reserves the window before the enqueue and holds repeated polls to one until it lapses" do
          5.times { expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil }
          expect(GenerateProductFilesArchivesJob.jobs.size).to eq(1)
          expect($redis.ttl(cooldown_key)).to be_between(1, GenerateProductFilesArchivesJob::ENQUEUE_COOLDOWN.to_i)

          # The job ran without producing a row for this folder: nothing but the cooldown
          # separates the next poll from another enqueue.
          GenerateProductFilesArchivesJob.clear
          3.times { expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil }
          expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)

          # Redis expiry is wall-clock; the window lapsing is stood in for by deleting the key.
          $redis.del(cooldown_key)
          expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
          expect(GenerateProductFilesArchivesJob.jobs.size).to eq(1)
        end

        it "keeps the reservation on a nil jid, since the folder's job is already queued" do
          allow(GenerateProductFilesArchivesJob).to receive(:perform_async).and_return(nil)

          3.times { expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil }

          expect(GenerateProductFilesArchivesJob).to have_received(:perform_async).once
          expect($redis.exists?(cooldown_key)).to be(true)
        end

        it "releases the reservation on a raised enqueue, so repeated outages neither storm nor block the retry" do
          expect(ErrorNotifier).not_to receive(:notify)

          allow(GenerateProductFilesArchivesJob).to receive(:perform_async).and_raise(Redis::CannotConnectError, "redis is down")
          3.times { expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil }
          expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)
          expect($redis.exists?(cooldown_key)).to be(false)

          allow(GenerateProductFilesArchivesJob).to receive(:perform_async).and_call_original
          expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
          expect(GenerateProductFilesArchivesJob.jobs.size).to eq(1)
          expect($redis.exists?(cooldown_key)).to be(true)
        end

        # A second poll runs inside the first poll's perform_async, i.e. after the first has
        # reserved the window but before its push has landed. A read-then-write cooldown sees
        # no key there and enqueues a second job; the SET NX reservation turns it away.
        it "collapses a poll that lands between another poll's reservation and its push into one enqueue" do
          racing_poll_ran = false
          allow(GenerateProductFilesArchivesJob).to receive(:perform_async).and_wrap_original do |original, *args|
            unless racing_poll_ran
              racing_poll_ran = true
              UrlRedirect.find(url_redirect.id).folder_archive(folder_id)
            end
            original.call(*args)
          end

          expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil

          expect(racing_poll_ran).to be(true)
          expect(GenerateProductFilesArchivesJob.jobs.size).to eq(1)
          expect($redis.exists?(cooldown_key)).to be(true)
        end

        it "releases only its own reservation, never one a later poll has taken in the meantime" do
          expect(ErrorNotifier).not_to receive(:notify)
          # The reservation lapsed and a later poll re-reserved before this push reported back.
          allow(GenerateProductFilesArchivesJob).to receive(:perform_async) do
            $redis.set(cooldown_key, "later-poll")
            nil
          end

          expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
          expect($redis.get(cooldown_key)).to eq("later-poll")

          $redis.del(cooldown_key)
          allow(GenerateProductFilesArchivesJob).to receive(:perform_async) do
            $redis.set(cooldown_key, "later-poll")
            raise Redis::CannotConnectError, "redis is down"
          end

          expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
          expect($redis.get(cooldown_key)).to eq("later-poll")
        end

        it "answers with a nil url and skips the enqueue while the cooldown store itself is down" do
          allow($redis).to receive(:set).and_wrap_original do |original, *args, **kwargs|
            raise Redis::CannotConnectError, "redis is down" if args.first == cooldown_key
            original.call(*args, **kwargs)
          end
          expect(ErrorNotifier).not_to receive(:notify)

          expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil

          expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)
          expect($redis.exists?(cooldown_key)).to be(false)
        end

        # The documented limit of the bound: a release that cannot reach Redis leaves the
        # reservation in place, so the retry waits out the window instead of being lost.
        it "keeps the reservation when the release itself cannot reach Redis, so the retry waits out the window" do
          expect(ErrorNotifier).not_to receive(:notify)
          allow(GenerateProductFilesArchivesJob).to receive(:perform_async).and_raise(Redis::CannotConnectError, "redis is down")
          allow($redis).to receive(:eval).and_wrap_original do |original, *args|
            raise Redis::CannotConnectError, "redis is down" if args.last.is_a?(Hash) && args.last[:keys] == [cooldown_key]
            original.call(*args)
          end

          expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
          expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)
          expect($redis.exists?(cooldown_key)).to be(true)

          allow(GenerateProductFilesArchivesJob).to receive(:perform_async).and_call_original
          allow($redis).to receive(:eval).and_call_original
          expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
          expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)

          $redis.del(cooldown_key)
          expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
          expect(GenerateProductFilesArchivesJob.jobs.size).to eq(1)
        end
      end

      # Same setup as the job spec: the initializer disables SidekiqUniqueJobs in test, so the
      # lock middleware and its Lua scripts are run for real here, against the test Redis.
      context "with the job's unique lock enabled" do
        around do |example|
          SidekiqUniqueJobs.use_config(enabled: true) do
            Sidekiq::Testing.server_middleware { |chain| chain.add SidekiqUniqueJobs::Middleware::Server }
            example.run
          ensure
            Sidekiq::Testing.server_middleware { |chain| chain.remove SidekiqUniqueJobs::Middleware::Server }
          end
        end

        let(:cooldown_key) { GenerateProductFilesArchivesJob.cooldown_key(product.id, nil, folder_id) }

        def lock_key_for(job)
          SidekiqUniqueJobs::Key.new(job["lock_digest"])
        end

        def lock_held?(key)
          Sidekiq.redis { |conn| conn.exists(key.digest, key.locked) }.positive?
        end

        def expire_lock!(key)
          Sidekiq.redis do |conn|
            [key.digest, key.locked, key.info].each { |redis_key| conn.pexpire(redis_key, 1) }
          end
          Timeout.timeout(2) { sleep 0.005 while lock_held?(key) }
        end

        it "recovers a stranded lock from the buyer's polls once the ttl elapses, with no seller action" do
          expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
          job = GenerateProductFilesArchivesJob.jobs.last
          expect(job).to be_present
          key = lock_key_for(job)

          # The lock was written; the push never reached Redis; the process died.
          Sidekiq::Queues.delete_for(job["jid"], job["queue"], GenerateProductFilesArchivesJob.name)
          expect(GenerateProductFilesArchivesJob.jobs).to be_empty
          expect(lock_held?(key)).to be(true)

          # Cooldown lapsed: the next poll hits the stranded lock, gets a nil jid, and holds the window.
          $redis.del(cooldown_key)
          3.times { expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil }
          expect(GenerateProductFilesArchivesJob.jobs).to be_empty
          expect($redis.exists?(cooldown_key)).to be(true)

          expire_lock!(key)
          $redis.del(cooldown_key)

          expect(poll_download_archive(url_redirect.token, folder_id)).to be_nil
          expect(GenerateProductFilesArchivesJob.jobs.size).to eq(1)
          expect($redis.exists?(cooldown_key)).to be(true)

          GenerateProductFilesArchivesJob.drain

          archive = Link.find(product.id).product_files_archives.folder_archives.alive.find_by(folder_id:)
          expect(archive).to be_present
          archive.mark_in_progress!
          archive.mark_ready!

          expect(poll_download_archive(url_redirect.token, folder_id)).to eq(url_redirect_download_archive_url(url_redirect.token, folder_id:))
          expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)
        end
      end

      # End to end through both controllers: the seller's save drops the stale archive without
      # building a new one, and the buyer's poll builds the renamed folder's ZIP.
      context "after an editor save renames the folder", type: :request do
        include Devise::Test::IntegrationHelpers

        let(:editor_params) do
          {
            id: product.unique_permalink,
            name: product.name,
            description: "A description",
            price_currency_type: "usd",
            price_cents: product.price_cents,
            customizable_price: false,
            covers: [],
            files: files.each_with_index.map { |f, i| { external_id: f.external_id, url: f.url, display_name: f.display_name, description: "", position: i } },
            has_same_rich_content_for_all_variants: true,
            rich_content: [{ id: page.external_id, title: page.title, description: { type: "doc", content: [folder_group("One renamed", files, uid: folder_id)] } }],
            variants: [],
            confirmed_removed_variant_ids: [],
            confirmed_removed_rich_content_ids: [],
            preserved_rich_content_ids: [page.external_id],
            rich_content_provenance_version: 2,
          }
        end

        # protect_from_forgery null-sessions an unverified POST, which would drop the
        # signed-in seller. The editor save is not the subject here, so skip the check.
        around do |example|
          original = ActionController::Base.allow_forgery_protection
          ActionController::Base.allow_forgery_protection = false
          example.run
        ensure
          ActionController::Base.allow_forgery_protection = original
        end

        before { host! DOMAIN }

        it "builds the renamed folder's archive from the buyer's poll" do
          ready_archive = product.product_files_archives.create!(folder_id:, product_files: files)
          ready_archive.set_url_if_not_present
          ready_archive.mark_in_progress!
          ready_archive.mark_ready!
          expect(product.product_files_archives.latest_ready_folder_archive(folder_id)).to eq(ready_archive)

          sign_in seller
          post link_path(product.unique_permalink), params: editor_params, as: :json

          expect(response).to be_successful
          expect(product.reload.rich_content_folder_name(folder_id)).to eq("One renamed")
          expect(ready_archive.reload).not_to be_alive
          expect(product.product_files_archives.folder_archives.alive).to be_empty
          expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)

          sign_out seller

          get url_redirect_download_archive_path(url_redirect.token, folder_id:, format: :json)

          expect(response).to have_http_status(:success)
          expect(response.parsed_body["url"]).to be_nil
          expect(GenerateProductFilesArchivesJob.jobs.size).to eq(1)
          expect(GenerateProductFilesArchivesJob).to have_enqueued_sidekiq_job(product.id, folder_id, nil)

          GenerateProductFilesArchivesJob.drain

          rebuilt = Link.find(product.id).product_files_archives.folder_archives.alive.find_by(folder_id:)
          expect(rebuilt).to be_present
          expect(rebuilt.id).not_to eq(ready_archive.id)
          rebuilt.mark_in_progress!
          rebuilt.mark_ready!
          expected_entries = files.map { |file| "#{folder_id}/One renamed/#{file.external_id}/#{file.display_name}" }.sort
          expect(rebuilt.digest).to eq(Digest::SHA1.hexdigest(expected_entries.join("\n")))

          get url_redirect_download_archive_path(url_redirect.token, folder_id:, format: :json)

          expect(response).to have_http_status(:success)
          expect(response.parsed_body["url"]).to eq(url_redirect_download_archive_url(url_redirect.token, folder_id:))
          expect(GenerateProductFilesArchivesJob.jobs.size).to eq(0)
        end
      end
    end

    it "redirects to the download URL for the requested entity archive when the format is HTML" do
      entity_archive = @url_redirect.product_files_archives.new(product_files_archive_state: "ready")
      entity_archive.set_url_if_not_present
      entity_archive.save!

      allow(controller).to(
        receive(:signed_download_url_for_s3_key_and_filename)
          .with(entity_archive.s3_key, entity_archive.s3_filename)
          .and_return("https://example.com/the-entity-zip-url"))

      get :download_archive, format: :html, params: { id: @token }

      expect(response).to redirect_to("https://example.com/the-entity-zip-url")
      expect(ConsumptionEvent.where(event_type: ConsumptionEvent::EVENT_TYPE_DOWNLOAD_ALL).count).to eq(1)
      expect(ConsumptionEvent.where(event_type: ConsumptionEvent::EVENT_TYPE_FOLDER_DOWNLOAD).count).to eq(0)
    end

    it "serves the bundle archive that matches this purchase when a newer bundle archive exists" do
      buyer = create(:user)
      bundle = create(:product, :bundle)
      bundle.bundle_products.each_with_index do |bundle_product, index|
        create(:product_file, link: bundle_product.product, display_name: "owned-#{index}")
      end
      bundle_purchase = create(:purchase, purchaser: buyer, link: bundle)
      bundle_purchase.create_artifacts_and_send_receipt!
      url_redirect = bundle_purchase.url_redirect
      owned_files = url_redirect.bundle_archive_product_files.to_a

      matching_archive = url_redirect.product_files_archives.new(product_files_archive_state: "ready")
      matching_archive.product_files = owned_files
      matching_archive.url = "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments_zipped/matching-bundle.zip"
      matching_archive.save!

      extra_file = create(:product_file, link: create(:product), display_name: "later-file")
      newer_archive = url_redirect.product_files_archives.new(product_files_archive_state: "ready")
      newer_archive.product_files = owned_files + [extra_file]
      newer_archive.url = "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments_zipped/newer-bundle.zip"
      newer_archive.save!

      allow(controller).to(
        receive(:signed_download_url_for_s3_key_and_filename)
          .with(matching_archive.s3_key, matching_archive.s3_filename)
          .and_return("https://example.com/matching-bundle-zip")
      )
      allow(controller).to(
        receive(:signed_download_url_for_s3_key_and_filename)
          .with(newer_archive.s3_key, newer_archive.s3_filename)
          .and_return("https://example.com/newer-bundle-zip")
      )

      get :download_archive, format: :html, params: { id: url_redirect.token }

      expect(response).to redirect_to("https://example.com/matching-bundle-zip")
    end

    context "with a bundle ZIP that is built on request" do
      let(:bundle) { create(:product, :bundle, name: "Big bundle") }
      let(:bundle_redirect) do
        bundle.bundle_products.each_with_index { |bundle_product, index| create(:product_file, link: bundle_product.product, display_name: "member-#{index}", size: member_file_size) }
        purchase = create(:purchase, purchaser: create(:user), link: bundle)
        purchase.create_artifacts_and_send_receipt!
        purchase.url_redirect
      end
      let(:member_file_size) { 1.megabyte }
      let(:build) { bundle.product_files_archives.alive.entity_archives.sole }

      it "starts the build on the first poll and serves the ZIP once it is ready" do
        get :download_archive, format: :json, params: { id: bundle_redirect.token }

        expect(response.parsed_body).to eq("url" => nil, "status" => "preparing", "progress" => nil)
        build.mark_in_progress!
        build.mark_ready!

        get :download_archive, format: :json, params: { id: bundle_redirect.token }

        expect(response.parsed_body).to eq("url" => url_redirect_download_archive_url(bundle_redirect.token), "status" => "ready", "progress" => 1.0, "filename" => build.s3_filename)
      end

      it "tells a buyer waiting on a large ZIP that it will be emailed" do
        stub_const("UrlRedirect::BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES", 1.megabyte)

        get :download_archive, format: :json, params: { id: bundle_redirect.token }

        expect(response.parsed_body).to eq("url" => nil, "status" => "preparing", "progress" => nil, "email" => true)
        expect(build.waiting_buyer_ids(2)).to eq([bundle_redirect.id])
      end

      it "starts the build for a buyer following a ZIP link and sends them to the Library to wait for the email" do
        stub_const("UrlRedirect::BUNDLE_ARCHIVE_EMAIL_AFTER_BYTES", 1.megabyte)

        get :download_archive, format: :html, params: { id: bundle_redirect.token }

        expect(response).to redirect_to(library_url(bundles: bundle.external_id, host: DOMAIN, protocol: PROTOCOL))
        expect(flash[:notice]).to eq("We're preparing a ZIP of Big bundle. We'll email you a link when it's ready.")
        expect(build).to be_queueing
        expect(build.waiting_buyer_ids(2)).to eq([bundle_redirect.id])
      end

      it "sends a guest, who has no Library, to the bundle's download page" do
        bundle_redirect.purchase.update_column(:purchaser_id, nil)

        get :download_archive, format: :html, params: { id: bundle_redirect.token }

        expect(response).to redirect_to(bundle_redirect.download_page_url)
        expect(flash[:notice]).to eq("We're preparing a ZIP of Big bundle. Please try again in a minute.")
      end

      it "says so when the ZIP cannot be built" do
        bundle_redirect.request_bundle_archive
        build.mark_too_large!

        get :download_archive, format: :html, params: { id: bundle_redirect.token }

        expect(response).to redirect_to(library_url(bundles: bundle.external_id, host: DOMAIN, protocol: PROTOCOL))
        expect(flash[:warning]).to eq("We couldn't prepare a ZIP of Big bundle. Please download its products one by one instead.")
      end
    end

    it "redirects to the download URL for the requested folder archive when the format is HTML" do
      folder_id = SecureRandom.uuid
      folder_archive = @url_redirect.product_files_archives.new(folder_id:, product_files_archive_state: "ready")
      folder_archive.set_url_if_not_present
      folder_archive.save!

      allow(controller).to(
        receive(:signed_download_url_for_s3_key_and_filename)
          .with(folder_archive.s3_key, folder_archive.s3_filename)
          .and_return("https://example.com/the-folder-zip-url"))

      get :download_archive, format: :html, params: { id: @token, folder_id: }

      expect(response).to redirect_to("https://example.com/the-folder-zip-url")
      expect(ConsumptionEvent.where(event_type: ConsumptionEvent::EVENT_TYPE_DOWNLOAD_ALL).count).to eq(0)

      folder_events = ConsumptionEvent.where(event_type: ConsumptionEvent::EVENT_TYPE_FOLDER_DOWNLOAD)
      expect(folder_events.count).to eq(1)
      expect(folder_events.first.folder_id).to eq(folder_id)
      expect(folder_archive.reload.last_downloaded_at).to be_within(1.minute).of(Time.current)
    end

    it "triggers archive regeneration and redirects to download page when the S3 object is missing" do
      entity_archive = @url_redirect.product_files_archives.new(product_files_archive_state: "ready")
      entity_archive.set_url_if_not_present
      entity_archive.save!

      allow(controller).to(
        receive(:signed_download_url_for_s3_key_and_filename)
          .with(entity_archive.s3_key, entity_archive.s3_filename)
          .and_raise(Aws::S3::Errors::NotFound.new(nil, "Not Found")))
      expect_any_instance_of(ProductFilesArchive).to receive(:generate_zip_archive!)

      get :download_archive, format: :html, params: { id: @token }

      expect(response).to redirect_to(@url_redirect.download_page_url)
      expect(flash[:warning]).to eq("We are preparing the file for download. Please try again shortly.")
      expect(entity_archive.reload.product_files_archive_state).to eq("in_progress")
    end

    context "when accessed via custom domain and S3 object is missing", type: :request do
      it "redirects to download page without raising UnsafeRedirectError" do
        entity_archive = @url_redirect.product_files_archives.new(product_files_archive_state: "ready")
        entity_archive.set_url_if_not_present
        entity_archive.save!
        custom_domain = create(:custom_domain, user: @product.user)

        allow_any_instance_of(ProductFilesArchive).to receive(:generate_zip_archive!)
        allow_any_instance_of(UrlRedirectsController).to receive(:signed_download_url_for_s3_key_and_filename).and_raise(Aws::S3::Errors::NotFound.new(nil, "Not Found"))

        get url_redirect_download_archive_path(@token),
            headers: { "HOST" => custom_domain.domain }

        expect(response).to redirect_to(@url_redirect.download_page_url)
      end
    end
  end

  describe "GET download_product_files" do
    before do
      @product = create(:product, user: create(:user))
      @token = create(:url_redirect, purchase: create(:purchase, link: @product)).token
    end

    context "when a file typed from its bytes is stored without an extension" do
      let(:file) do
        key = "attachments/#{SecureRandom.hex}/original/Synthetic Book"
        Aws::S3::Resource.new.bucket(S3_BUCKET).object(key).put(body: File.binread(Rails.root.join("spec/support/fixtures/billion-dollar-company-chapter-0.pdf")))
        create(:product_file, link: @product, url: "#{S3_BASE_URL}#{key}").tap(&:analyze)
      end

      it "downloads under a name with the detected extension" do
        get :download_product_files, params: { product_file_ids: [file.external_id], id: @token }

        download = Net::HTTP.get_response(URI(response.location))
        expect(download).to be_a(Net::HTTPOK)
        expect(download["Content-Disposition"]).to eq('attachment; filename="Synthetic Book.pdf"')
      end

      it "returns the name with the extension for Dropbox" do
        get :download_product_files, format: :json, params: { product_file_ids: [file.external_id], id: @token }

        expect(response.parsed_body["files"].sole["filename"]).to eq("Synthetic Book.pdf")
      end
    end

    it "returns a 404 if no files exist" do
      expect { get :download_product_files, format: :json, params: { product_file_ids: [], id: @token } }.to raise_error(ActionController::RoutingError)
      expect { get :download_product_files, format: :json, params: { product_file_ids: ["non-existent"], id: @token } }.to raise_error(ActionController::RoutingError)
    end

    it "returns the file download info for all requested files" do
      file1 = create(:readable_document, link: @product, display_name: "file1")
      file2 = create(:streamable_video, link: @product, display_name: "file2")
      allow_any_instance_of(UrlRedirect).to receive(:signed_location_for_file).with(file1).and_return("https://example.com/file1.pdf")
      allow_any_instance_of(UrlRedirect).to receive(:signed_location_for_file).with(file2).and_return("https://example.com/file2.pdf")
      get :download_product_files, format: :json, params: { product_file_ids: [file1.external_id, "non-existent-id", file2.external_id], id: @token }

      expect(response).to have_http_status(:success)
      expect(response.parsed_body["files"]).to eq(@product.product_files.map { { "url" => "https://example.com/#{_1.display_name}.pdf", "filename" => _1.s3_filename } })
    end

    context "when this buyer was granted the download for a stream-only file" do
      let(:stream_only_file) { create(:streamable_video, link: @product, stream_only: true) }
      let(:url_redirect) { UrlRedirect.find_by(token: @token) }

      before do
        create(:product_file_download_grant, url_redirect:, product_file: stream_only_file)
        allow_any_instance_of(UrlRedirect).to receive(:signed_location_for_file).with(stream_only_file).and_return("https://example.com/granted.mp4")
      end

      it "serves the download" do
        get :download_product_files, format: :json, params: { product_file_ids: [stream_only_file.external_id], id: @token }

        expect(response).to have_http_status(:success)
        expect(response.parsed_body["files"].sole["url"]).to eq("https://example.com/granted.mp4")
      end

      it "refuses a second buyer of the same product" do
        other_token = create(:url_redirect, purchase: create(:purchase, link: @product)).token

        expect do
          get :download_product_files, format: :json, params: { product_file_ids: [stream_only_file.external_id], id: other_token }
        end.to raise_error(ActionController::RoutingError)
      end

      it "refuses after the purchase is refunded" do
        url_redirect.purchase.update!(stripe_refunded: true)

        expect do
          get :download_product_files, format: :json, params: { product_file_ids: [stream_only_file.external_id], id: @token }
        end.to raise_error(ActionController::RoutingError)
      end

      it "refuses after access is revoked" do
        url_redirect.purchase.update!(is_access_revoked: true)

        get :download_product_files, format: :json, params: { product_file_ids: [stream_only_file.external_id], id: @token }

        expect(response).to redirect_to(url_redirect_expired_page_path(@token))
      end

      it "refuses after a chargeback" do
        url_redirect.purchase.update!(chargeback_date: Time.current)

        expect do
          get :download_product_files, format: :json, params: { product_file_ids: [stream_only_file.external_id], id: @token }
        end.to raise_error(ActionController::RoutingError)
      end

      it "refuses once the file is deleted" do
        stream_only_file.mark_deleted!

        expect do
          get :download_product_files, format: :json, params: { product_file_ids: [stream_only_file.external_id], id: @token }
        end.to raise_error(ActionController::RoutingError)
      end

      # Save to Dropbox asks for a folder's files in one request.
      it "serves the granted file alongside a normal one" do
        normal_file = create(:readable_document, link: @product)
        allow_any_instance_of(UrlRedirect).to receive(:signed_location_for_file).with(normal_file).and_return("https://example.com/normal.pdf")

        get :download_product_files, format: :json, params: { product_file_ids: [normal_file.external_id, stream_only_file.external_id], id: @token }

        expect(response.parsed_body["files"].map { _1["url"] }).to contain_exactly("https://example.com/normal.pdf", "https://example.com/granted.mp4")
      end

      it "refuses a request that adds a stream-only file this buyer was not granted" do
        ungranted_file = create(:streamable_video, link: @product, stream_only: true)

        expect do
          get :download_product_files, format: :json, params: { product_file_ids: [stream_only_file.external_id, ungranted_file.external_id], id: @token }
        end.to raise_error(ActionController::RoutingError)
      end
    end

    it "redirects to the first product file if the format is HTML" do
      file = create(:product_file, link: @product)
      expect_any_instance_of(UrlRedirect).to receive(:signed_location_for_file).with(file).and_return("https://example.com/file.srt")
      get :download_product_files, format: :html, params: { id: @token, product_file_ids: [file.external_id] }

      expect(response).to redirect_to("https://example.com/file.srt")
    end

    context "when the S3 object is missing" do
      it "returns a 404 JSON error for JSON requests" do
        file = create(:product_file, link: @product)
        allow_any_instance_of(UrlRedirect).to receive(:signed_location_for_file).with(file).and_raise(Aws::S3::Errors::NotFound.new(nil, "Not Found"))

        get :download_product_files, format: :json, params: { product_file_ids: [file.external_id], id: @token }

        expect(response).to have_http_status(:not_found)
        expect(response.parsed_body["error"]).to eq("The file is no longer available.")
      end

      it "redirects to the download page with a warning for HTML requests" do
        file = create(:product_file, link: @product)
        url_redirect = UrlRedirect.find_by(token: @token)
        allow_any_instance_of(UrlRedirect).to receive(:signed_location_for_file).with(file).and_raise(Aws::S3::Errors::NotFound.new(nil, "Not Found"))

        get :download_product_files, format: :html, params: { id: @token, product_file_ids: [file.external_id] }

        expect(response).to redirect_to(url_redirect.download_page_url)
        expect(flash[:warning]).to eq("The file is no longer available. Please contact the seller.")
      end

      context "when accessed via custom domain", type: :request do
        it "redirects to download page without raising UnsafeRedirectError" do
          file = create(:product_file, link: @product)
          url_redirect = UrlRedirect.find_by(token: @token)
          custom_domain = create(:custom_domain, user: @product.user)

          allow_any_instance_of(UrlRedirect).to receive(:signed_location_for_file).and_raise(Aws::S3::Errors::NotFound.new(nil, "Not Found"))

          get url_redirect_download_product_files_path(url_redirect.token, product_file_ids: [file.external_id]),
              headers: { "HOST" => custom_domain.domain }

          expect(response).to redirect_to(url_redirect.download_page_url)
        end
      end
    end

    context "when a PDF must be stamped and stamped file is missing" do
      it "shows alert, enqueues job (critical, notify=true), and redirects to download page" do
        product_file = create(:readable_document, link: @product, pdf_stamp_enabled: true)
        url_redirect = UrlRedirect.find_by(token: @token)

        StampPdfForPurchaseJob.jobs.clear

        get :download_product_files, format: :html, params: { id: @token, product_file_ids: [product_file.external_id] }

        expect(response).to redirect_to(url_redirect.download_page_url)
        expect(flash[:warning]).to eq("We are preparing the file for download. You will receive an email when it is ready.")
        expect(StampPdfForPurchaseJob).to have_enqueued_sidekiq_job(url_redirect.purchase_id, true).on("critical")
        expect(PdfStampingService.buyer_notification_requested?(url_redirect.purchase_id)).to be(true)
      end

      it "does not return a signed original URL for a JSON download" do
        product_file = create(:readable_document, link: @product, pdf_stamp_enabled: true)
        allow_any_instance_of(UrlRedirect).to receive(:signed_location_for_file).and_return("https://example.com/unstamped.pdf")

        get :download_product_files, format: :json, params: { id: @token, product_file_ids: [product_file.external_id] }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["error"]).to eq("We are preparing the file for download. You will receive an email when it is ready.")
        expect(response.body).not_to include("unstamped.pdf")
      end

      context "when accessed via custom domain", type: :request do
        it "redirects to download page without raising UnsafeRedirectError" do
          product_file = create(:readable_document, link: @product, pdf_stamp_enabled: true)
          url_redirect = UrlRedirect.find_by(token: @token)
          custom_domain = create(:custom_domain, user: @product.user)

          get url_redirect_download_product_files_path(url_redirect.token, product_file_ids: [product_file.external_id]),
              headers: { "HOST" => custom_domain.domain }

          expect(response).to redirect_to(url_redirect.download_page_url)
        end
      end
    end
  end

  describe "GET download_subtitle_file" do
    before do
      @product_file = @product.product_files.last
      @subtitle_file = create(:subtitle_file, product_file: @product_file)

      allow_any_instance_of(UrlRedirect).to(
        receive(:signed_download_url_for_s3_key_and_filename)
          .with(@subtitle_file.s3_key, @subtitle_file.s3_filename, is_video: true)
          .and_return("https://example.com/the-subtitle-url"))
    end

    it "redirects to the subtitle file URL" do
      get :download_subtitle_file, params: { id: @token, subtitle_file_id: @subtitle_file.external_id,
                                             product_file_id: @product_file.external_id }

      expect(response).to redirect_to("https://example.com/the-subtitle-url")
    end

    it "returns 404 when the stored subtitle file is missing from S3" do
      allow_any_instance_of(UrlRedirect).to(
        receive(:signed_download_url_for_s3_key_and_filename)
          .with(@subtitle_file.s3_key, @subtitle_file.s3_filename, is_video: true)
          .and_raise(Aws::S3::Errors::NotFound.new(nil, "Not Found")))

      expect do
        get :download_subtitle_file, params: { id: @token, subtitle_file_id: @subtitle_file.external_id,
                                               product_file_id: @product_file.external_id }
      end.to raise_error(ActionController::RoutingError)
    end

    it "returns 404 for a subtitle row whose url is not in storage" do
      # A legacy row from before the subtitle URL was checked (Sentry GUMROAD-2H5) has no key to sign.
      @subtitle_file.update_column(:url, "undefined")

      expect do
        get :download_subtitle_file, params: { id: @token, subtitle_file_id: @subtitle_file.external_id,
                                               product_file_id: @product_file.external_id }
      end.to raise_error(ActionController::RoutingError)
    end
  end

  describe "GET subtitle_file_vtt" do
    let(:srt_content) do
      <<~SRT
        1
        00:00:01,000 --> 00:00:04,000
        Hello there!
      SRT
    end

    before do
      @product_file = @product.product_files.last
      @subtitle_file = create(:subtitle_file, product_file: @product_file)

      s3_body = double("s3 body", read: srt_content)
      s3_response = double("s3 response", body: s3_body)
      s3_object = double("s3 object", get: s3_response)
      allow_any_instance_of(SubtitleFile).to receive(:s3_object).and_return(s3_object)
    end

    it "serves the stored SRT converted to WebVTT with centered cue settings" do
      get :subtitle_file_vtt, params: { id: @token, subtitle_file_id: @subtitle_file.external_id,
                                        product_file_id: @product_file.external_id }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/vtt")
      expect(response.body).to eq(<<~VTT)
        WEBVTT

        00:00:01.000 --> 00:00:04.000 align:center position:50%
        Hello there!
      VTT
    end

    it "caches the converted output" do
      allow(Rails.cache).to receive(:fetch).and_call_original
      expect(Rails.cache).to receive(:fetch)
        .with("subtitle_file_vtt/#{@subtitle_file.cache_key_with_version}", expires_in: 1.day)
        .and_return("WEBVTT\n")

      get :subtitle_file_vtt, params: { id: @token, subtitle_file_id: @subtitle_file.external_id,
                                        product_file_id: @product_file.external_id }

      expect(response.body).to eq("WEBVTT\n")
    end

    it "returns 404 when the subtitle file is deleted" do
      @subtitle_file.mark_deleted
      @subtitle_file.save!

      expect do
        get :subtitle_file_vtt, params: { id: @token, subtitle_file_id: @subtitle_file.external_id,
                                          product_file_id: @product_file.external_id }
      end.to raise_error(ActionController::RoutingError)
    end

    it "returns 404 when the stored file is missing from S3" do
      allow_any_instance_of(SubtitleFile).to receive(:s3_object)
        .and_raise(Aws::S3::Errors::NoSuchKey.new(nil, "no such key"))

      expect do
        get :subtitle_file_vtt, params: { id: @token, subtitle_file_id: @subtitle_file.external_id,
                                          product_file_id: @product_file.external_id }
      end.to raise_error(ActionController::RoutingError)
    end

    it "returns 404 for a subtitle row whose url is not in storage" do
      # A legacy row from before the subtitle URL was checked (Sentry GUMROAD-2H5) has no object to read.
      allow_any_instance_of(SubtitleFile).to receive(:s3_object).and_call_original
      @subtitle_file.update_column(:url, "undefined")

      expect do
        get :subtitle_file_vtt, params: { id: @token, subtitle_file_id: @subtitle_file.external_id,
                                          product_file_id: @product_file.external_id }
      end.to raise_error(ActionController::RoutingError)
    end
  end

  describe "GET 'show'" do
    it "returns http success" do
      get :show, params: { id: @token }

      s3_path = @url.sub("#{AWS_S3_ENDPOINT}/#{S3_BUCKET}", "")
      loc = response.location
      expect(loc.include?(FILE_DOWNLOAD_DISTRIBUTION_URL)).to be(true)
      expect(loc.include?(s3_path)).to be(true)
      expect(loc.include?("X-Amz-Signature=")).to be(true)
    end

    it "redirects to the download page with a warning when the only file is missing from storage" do
      allow_any_instance_of(UrlRedirect).to receive(:redirect_or_s3_location)
        .and_raise(Aws::S3::Errors::NotFound.new(nil, "Not Found"))

      expect do
        get :show, params: { id: @token }
      end.to_not change(ConsumptionEvent, :count)

      expect(response).to redirect_to(@url_redirect.download_page_url)
      expect(flash[:warning]).to eq("The file is no longer available. Please contact the seller.")
      expect(@url_redirect.reload.uses).to eq(0)
    end

    it "marks the url_redirect as seen" do
      expect { get :show, params: { id: @url_redirect.token } }.to change { @url_redirect.reload.has_been_seen }.from(false).to(true)
    end

    it "creates consumption event" do
      expect do
        get :show, params: { id: @url_redirect.token }
      end.to change(ConsumptionEvent, :count).by(1)

      event = ConsumptionEvent.last
      expect(event.event_type).to eq(ConsumptionEvent::EVENT_TYPE_DOWNLOAD)
      expect(event.product_file_id).to be_nil
      expect(event.url_redirect_id).to eq @url_redirect.id
      expect(event.purchase_id).to eq @url_redirect.purchase_id
      expect(event.link_id).to eq @url_redirect.purchase.link_id
      expect(event.platform).to eq Platform::WEB
    end

    it "renders confirm if has been seen and no cookie" do
      @url_redirect = create(:url_redirect, uses: 1, has_been_seen: true,
                                            purchase: create(:purchase, email: "abCabC@abc.com", link: create(:product_with_pdf_file)))
      cookies.encrypted[:confirmed_redirect] = nil
      @request.remote_ip = "123.4.5.6"
      get :show, params: { id: @url_redirect.token }
      expect(response).to redirect_to(confirm_page_path(id: @url_redirect.token, destination: "show"))
    end

    it "does not render confirm if has_been_seen is false and no cookie and different ip" do
      @url_redirect = create(:url_redirect, uses: 5, has_been_seen: false,
                                            purchase: create(:purchase, email: "abCabC@abc.com", link: create(:product_with_pdf_file)))
      cookies.encrypted[:confirmed_redirect] = nil
      @request.remote_ip = "123.4.5.6"
      get :show, params: { id: @url_redirect.token }
      expect(response).to_not redirect_to(confirm_page_path(id: @url_redirect.token))
    end

    it "increments uses if purchaser is the same" do
      @user = create(:user)
      @purchase = create(:purchase, purchaser: @user, link: create(:product_with_pdf_file))
      @url_redirect = create(:url_redirect, purchase: @purchase)
      sign_in @user
      expect { get :show, params: { id: @url_redirect.token } }.to change { @url_redirect.reload.uses }.from(0).to(1)
    end

    it "increments uses if ip is the same" do
      @purchase = create(:purchase, ip_address: "123.0.0.1", link: create(:product_with_pdf_file))
      @url_redirect = create(:url_redirect, purchase: @purchase)
      @request.remote_ip = "123.0.0.1"
      expect { get :show, params: { id: @url_redirect.token } }.to change { @url_redirect.reload.uses }.from(0).to(1)
    end

    it "increments the uses if ip_address or purchaser don't match" do
      @purchase = create(:purchase, ip_address: "123.0.0.1", link: create(:product_with_pdf_file))
      @url_redirect = create(:url_redirect, purchase: @purchase)
      @request.remote_ip = "123.4.4.1"
      expect { get :show, params: { id: @url_redirect.token } }.to change { @url_redirect.reload.uses }.from(0).to(1)
    end

    it "404s if url id does not exist" do
      expect do
        get :show, params: { id: "monkey" }
      end.to raise_error(ActionController::RoutingError)
    end

    it "does not ask user to confirm if there is no purchase" do
      url_redirect = create(:url_redirect, purchase: nil, link: create(:product_with_video_file))
      3.times { get :show, params: { id: url_redirect.token } }
      expect(response).to_not render_template(:confirm)
    end

    describe "streaming" do
      it "renders correctly for stream-only files" do
        travel_to(Time.current) do
          @product = create(:product)
          product_file = create(:product_file,
                                url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/test.mp4",
                                filegroup: "video",
                                stream_only: true,
                                width: 1920,
                                height: 1080,
                                bitrate: 3000)
          @product.product_files << product_file
          @url_redirect = create(:url_redirect, link: @product, purchase: nil)
          allow_any_instance_of(Aws::S3::Object).to receive(:content_length).and_return(1_000_000)

          get :show, params: { id: @url_redirect.token }

          expect(response).to redirect_to @url_redirect.signed_location_for_file(@product.product_files.first)
        end
      end

      describe "hls", inertia: true do
        before do
          @multifile_product = create(:product)
          @video_file_1 = create(:product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/2/original/chapter2.mp4", is_transcoded_for_hls: true, display_name: "Chapter 2", position: 2)
          @multifile_product.product_files << @video_file_1
          @transcoded_video = create(:transcoded_video, link: @multifile_product, streamable: @video_file_1, original_video_key: @video_file_1.s3_key,
                                                        transcoded_video_key: "attachments/2_1/original/chapter2/hls/index.m3u8", is_hls: true,
                                                        state: "completed")
          @multifile_url_redirect = create(:url_redirect, link: @multifile_product, purchase: nil)
          allow_any_instance_of(Aws::S3::Object).to receive(:content_length).and_return(1_000_000)
        end

        it "sets the m3u8 playlist url and the original video url in sources for hls-transcoded video" do
          get :stream, params: { id: @multifile_url_redirect.token, product_file_id: @video_file_1.external_id }
          video_urls = inertia.props[:playlist]

          expect(response).to be_successful
          expect(inertia.component).to eq("UrlRedirects/Stream")
          expect(video_urls.size).to eq 1
          expect(video_urls[0][:sources][0]).to include "index.m3u8"
          expect(video_urls[0][:sources][1]).to include @video_file_1.s3_filename
          expect(inertia.props[:index_to_play]).to eq 0
        end

        it "sets the smil url and the original video url in sources if the video is not HLS-transcoded yet" do
          @video_file_1.update(is_transcoded_for_hls: false)
          @transcoded_video.mark_deleted!
          get :stream, params: { id: @multifile_url_redirect.token }
          video_urls = inertia.props[:playlist]

          expect(response).to be_successful
          expect(inertia.component).to eq("UrlRedirects/Stream")
          expect(video_urls.size).to eq 1
          expect(video_urls[0][:sources][0]).to include "stream.smil"
          expect(video_urls[0][:sources][1]).to include @video_file_1.s3_filename
          expect(inertia.props[:index_to_play]).to eq 0
        end

        it "sets the m3u8 playlist url and the original video url in sources when the flag is stale but the video has an HLS rendition" do
          @video_file_1.update(is_transcoded_for_hls: false)

          get :stream, params: { id: @multifile_url_redirect.token, product_file_id: @video_file_1.external_id }
          video_urls = inertia.props[:playlist]

          expect(response).to be_successful
          expect(video_urls[0][:sources][0]).to include "index.m3u8"
          expect(video_urls[0][:sources][1]).to include @video_file_1.s3_filename
        end

        context "when the product has rich content" do
          it "sets the correct source urls for all video files in the product and returns the index of the file that should be played on load" do
            pdf_file = create(:product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachment/manual.pdf")
            video_file_2 = create(:product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/chapter1.mp4", position: 2)
            subtitle_file_en = create(:subtitle_file, language: "English", url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachment/english.srt", product_file: video_file_2)
            subtitle_file_es = create(:subtitle_file, language: "Spanish", url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachment/spanish.srt", product_file: video_file_2)
            video_file_3 = create(:product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/chapter3.mp4", position: 1)
            @multifile_product.product_files << pdf_file
            @multifile_product.product_files << video_file_2
            @multifile_product.product_files << video_file_3
            create(:product_rich_content, entity: @multifile_product, description: [
                     { "type" => "fileEmbed", "attrs" => { "id" => video_file_2.external_id, "uid" => SecureRandom.uuid } },
                     { "type" => "fileEmbed", "attrs" => { "id" => @video_file_1.external_id, "uid" => SecureRandom.uuid } },
                     { "type" => "fileEmbed", "attrs" => { "id" => video_file_3.external_id, "uid" => SecureRandom.uuid } }
                   ])

            get :stream, params: { id: @multifile_url_redirect.token, product_file_id: video_file_2.external_id }

            video_urls = inertia.props[:playlist]
            expect(response).to be_successful
            expect(video_urls.size).to eq 3
            expect(video_urls[0][:sources][0]).to include "stream.smil"
            expect(video_urls[0][:sources][1]).to include video_file_2.s3_filename
            expect(video_urls[0][:title]).to eq video_file_2.s3_display_name
            expect(video_urls[0][:tracks].size).to eq 2
            expect(video_urls[0][:tracks][0][:label]).to eq subtitle_file_en.language
            expect(video_urls[0][:tracks][1][:label]).to eq subtitle_file_es.language
            expect(video_urls[1][:sources][0]).to include "index.m3u8"
            expect(video_urls[1][:sources][1]).to include @video_file_1.s3_filename
            expect(video_urls[1][:title]).to eq @video_file_1.display_name
            expect(video_urls[2][:sources][0]).to include "stream.smil"
            expect(video_urls[2][:sources][1]).to include video_file_3.s3_filename
            expect(video_urls[2][:title]).to eq "chapter3"
            expect(inertia.props[:index_to_play]).to eq 0
          end
        end

        it "sets the correct source urls for all video attachments of an installment and returns the index of the file that should be played on load" do
          installment = create(:installment)
          pdf_file = create(:product_file, link: nil, installment:, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachment/manual.pdf")
          video_file_1 = create(:product_file, link: nil, installment:, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/2/original/chapter2.mp4", is_transcoded_for_hls: true, display_name: "Chapter 2", position: 2)
          video_file_2 = create(:product_file, link: nil, installment:, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/chapter1.mp4", position: 1)
          subtitle_file_en = create(:subtitle_file, language: "English", url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachment/english.srt", product_file: video_file_2)
          subtitle_file_fr = create(:subtitle_file, language: "Français", url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachment/french.srt", product_file: video_file_2)
          video_file_3 = create(:product_file, link: nil, installment:, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/2/original/chapter_2_no_spaces.mp4", display_name: "Chapter 2 No Spaces", position: 0)
          mp3_file = create(:product_file, link: nil, installment:, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/specs/magic.mp3")
          installment.product_files << video_file_1 << video_file_2 << pdf_file << video_file_3 << mp3_file
          url_redirect = create(:installment_url_redirect, installment:)
          get :stream, params: { id: url_redirect.token, product_file_id: video_file_3.external_id }
          video_urls = inertia.props[:playlist]
          expect(response).to be_successful
          expect(inertia.component).to eq("UrlRedirects/Stream")
          expect(video_urls.size).to eq(3)
          expect(video_urls[2][:sources][0]).to include "index.m3u8"
          expect(video_urls[2][:sources][1]).to include video_file_1.s3_filename
          expect(video_urls[2][:title]).to eq video_file_1.display_name
          expect(video_urls[1][:sources][0]).to include "stream.smil"
          expect(video_urls[1][:sources][1]).to include video_file_2.s3_filename
          expect(video_urls[1][:title]).to eq video_file_2.s3_display_name
          expect(video_urls[1][:tracks].size).to eq 2
          expect(video_urls[1][:tracks][0][:label]).to eq subtitle_file_en.language
          expect(video_urls[1][:tracks][1][:label]).to eq subtitle_file_fr.language
          expect(video_urls[0][:sources][0]).to include "stream.smil"
          expect(video_urls[0][:sources][1]).to include video_file_3.s3_filename
          expect(video_urls[0][:title]).to eq video_file_3.display_name
          expect(inertia.props[:index_to_play]).to eq 0
        end
      end

      describe "GET hls_playlist" do
        before do
          @multifile_product = create(:product)
          @file_1 = create(:product_file, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/2/original/chapter2.mp4", is_transcoded_for_hls: true)
          @multifile_product.product_files << @file_1
          @transcoded_video = create(:transcoded_video, link: @multifile_product, streamable: @file_1, original_video_key: @file_1.s3_key,
                                                        transcoded_video_key: "attachments/2_1/original/chapter2/hls/index.m3u8",
                                                        is_hls: true, state: "completed")
          @multifile_url_redirect = create(:url_redirect, link: @multifile_product, purchase: nil)

          s3_new = double("s3_new")
          s3_bucket = double("s3_bucket")
          s3_object = double("s3_object")
          allow(Aws::S3::Resource).to receive(:new).and_return(s3_new)
          allow(s3_new).to receive(:bucket).and_return(s3_bucket)
          allow(s3_bucket).to receive(:object).and_return(s3_object)
          hls = "#EXTM3U\n#EXT-X-STREAM-INF:PROGRAM-ID=1,RESOLUTION=854x480,CODECS=\"avc1.4d001f,mp4a.40.2\",BANDWIDTH=1191000\nhls_480p_.m3u8\n"
          hls += "#EXT-X-STREAM-INF:PROGRAM-ID=1,RESOLUTION=1280x720,CODECS=\"avc1.4d001f,mp4a.40.2\",BANDWIDTH=2805000\nhls_720p_.m3u8\n"
          allow(s3_object).to receive(:get).and_return(double(body: double(read: hls)))
        end

        it "replaces the links to the playlists with signed urls" do
          travel_to(Date.parse("2014-01-27")) do
            get :hls_playlist, params: { id: @multifile_url_redirect.token, product_file_id: @file_1.id }
          end
          expect(response).to be_successful
          url = "#EXTM3U\n#EXT-X-STREAM-INF:PROGRAM-ID=1,RESOLUTION=854x480,CODECS=\"avc1.4d001f,mp4a.40.2\",BANDWIDTH=1191000\n"
          url += "https://d1jmbc8d0c0hid.cloudfront.net/attachments/2_1/original/chapter2/hls/hls_480p_.m3u8?Expires=1390824000&"
          url += "Signature=N/2AAyNvQKOmKTUsHWlhmjZZLU7F5ShwCBe6UY+gGSFU9aB1baTzCSDdXqaC5D5E91rxjhx+mPwUHL5vlDvxOA==&"
          url += "Key-Pair-Id=APKAISH5PKOS7WQUJ6SA\n"
          url += "#EXT-X-STREAM-INF:PROGRAM-ID=1,RESOLUTION=1280x720,CODECS=\"avc1.4d001f,mp4a.40.2\",BANDWIDTH=2805000\n"
          url += "https://d1jmbc8d0c0hid.cloudfront.net/attachments/2_1/original/chapter2/hls/hls_720p_.m3u8?Expires=1390824000&"
          url += "Signature=dwQHj9bMxNUPKJxShSwXkuES8RjWE1V+nE7PkY8dFexMkPDn/retT5m1WFuccIlSY4cv0OMV+wLFjEaQbMoJcQ==&"
          url += "Key-Pair-Id=APKAISH5PKOS7WQUJ6SA\n"
          expect(response.body).to eq url
        end

        it "urls encode the playlist urls" do
          @file_1.update_column(:url, "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/2/original/chapter 2 of 5 (1280*720).mp4")
          @transcoded_video.update_column(:transcoded_video_key, "attachments/2_1/original/chapter 2 of 5 (1280*720)/hls/index.m3u8")
          travel_to(Date.parse("2014-01-27")) do
            get :hls_playlist, params: { id: @multifile_url_redirect.token, product_file_id: @file_1.id }
          end
          expect(response).to be_successful
          url = "#EXTM3U\n#EXT-X-STREAM-INF:PROGRAM-ID=1,RESOLUTION=854x480,CODECS=\"avc1.4d001f,mp4a.40.2\",BANDWIDTH=1191000\n"
          url += "https://d1jmbc8d0c0hid.cloudfront.net/attachments/2_1/original/chapter+2+of+5+%281280%2A720%29/hls/hls_480p_.m3u8?Expires=1390824000&"
          url += "Signature=CfWQL7x5JTw/TwtqRrzDP48cgyrDnH0dvZW64vWCTS3KOBJzCNGo5eXVpgnJdjZ1m5EJZ35SVXYe1oYgtoZ0lA==&"
          url += "Key-Pair-Id=APKAISH5PKOS7WQUJ6SA\n#EXT-X-STREAM-INF:PROGRAM-ID=1,RESOLUTION=1280x"
          url += "720,CODECS=\"avc1.4d001f,mp4a.40.2\",BANDWIDTH=2805000\nhttps://d1jmbc8d0c0hid.cloudfront.net/attachments/2_1/original/chapter+2+of+5+"
          url += "%281280%2A720%29/hls/hls_720p_.m3u8?Expires=1390824000&"
          url += "Signature=GeRM3ECQCMokXeWv7ldhYmCebQBkWLjWEJUMF8qhTxITJJMx10LIi+QJs8U+hkTWcRJmTyZXlboN+nDwG6l/xg==&"
          url += "Key-Pair-Id=APKAISH5PKOS7WQUJ6SA\n"
          expect(response.body).to eq url
        end

        it "escapes RFC 3986 2.2 reserved characters in the file name" do
          @file_1.update_column(:url, "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/2/original/me+you.mp4")
          @transcoded_video.update_column(:transcoded_video_key, "attachments/2_1/original/me+you/hls/index.m3u8")
          travel_to(Date.parse("2014-01-27")) do
            get :hls_playlist, params: { id: @multifile_url_redirect.token, product_file_id: @file_1.id }
          end
          expect(response).to be_successful
          file = "#EXTM3U\n#EXT-X-STREAM-INF:PROGRAM-ID=1,RESOLUTION=854x480,CODECS=\"avc1.4d001f,mp4a.40.2\",BANDWIDTH=1191000\nhttps"
          file += "://d1jmbc8d0c0hid.cloudfront.net/attachments/2_1/original/me%2Byou/hls/hls_480p_.m3u8?Expires=1390824000&Signature="
          file += "EM9uQ7+I2rw9eZduFM4Hn4c8hpaVaIhad1g4Z8AeyZFNk4R459PnLwtRvJnWuBHZ3oC0Y6yU8DpZpFxlL/RHCg=="
          file += "&Key-Pair-Id=APKAISH5PKOS7WQUJ6SA\n#EXT-X-STREAM-INF:PROGRAM-ID=1,RESOLUTION"
          file += "=1280x720,CODECS=\"avc1.4d001f,mp4a.40.2\",BANDWIDTH=2805000\nhttps://d1jmbc8d0c0hid.cloudfront.net/attachments/2_1/original/me"
          file += "%2Byou/hls/hls_720p_.m3u8?Expires=1390824000&Signature=bPtg2QpyCYmq/zsKnxoQAxmUyqR9mcBImiXPD1fDMNzPEv3yoUCiXGa"
          file += "05YYro89CWG9JtmQVyvnCqUVuzIU+1w==&Key-Pair-Id=APKAISH5PKOS7WQUJ6SA\n"
          expect(response.body).to eq file
        end

        it "sets the rental_first_viewed_at property" do
          @multifile_url_redirect.update!(is_rental: true)
          travel_to(Date.parse("2014-01-27")) do
            get :hls_playlist, params: { id: @multifile_url_redirect.token, product_file_id: @file_1.id }
          end
          expect(response).to be_successful
          expect(@multifile_url_redirect.reload.rental_first_viewed_at).to be_present
        end
      end
    end

    describe "GET smil" do
      let(:product_file) do
        create(
          :product_file,
          url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/2/original/chapter2.mp4",
          is_transcoded_for_hls: true
        )
      end
      let!(:transcoded_video) do
        create(
          :transcoded_video,
          link: product,
          streamable: product_file,
          original_video_key: product_file.s3_key,
          transcoded_video_key: "attachments/2_1/original/chapter2/hls/index.m3u8",
          is_hls: true,
          state: "completed"
        )
      end
      let(:product) { create(:product, product_files: [product_file]) }
      let(:url_redirect) { create(:url_redirect, link: product, purchase: nil) }

      it "creates consumption event" do
        expect do
          get :smil, params: { id: url_redirect.token, product_file_id: product_file.external_id }
        end.to change(ConsumptionEvent, :count).by(1)
        expect(response).to be_successful

        event = ConsumptionEvent.last
        expect(event.event_type).to eq(ConsumptionEvent::EVENT_TYPE_WATCH)
        expect(event.product_file_id).to eq product_file.id
        expect(event.url_redirect_id).to eq url_redirect.id
        expect(event.purchase_id).to be(nil)
        expect(event.link_id).to eq product.id
        expect(event.platform).to eq Platform::WEB
      end
    end

    describe "multiple files" do
      before do
        @product = create(:product)
        ch1 = "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/chapter1.mp4"
        ch2 = "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/chapter2.mp4"
        @product.product_files << create(:product_file, url: ch1)
        @product.product_files << create(:product_file, url: ch2)
        @product.save!
        @url_redirect = create(:url_redirect, link: @product, purchase: nil)
        allow_any_instance_of(Aws::S3::Object).to receive(:content_length).and_return(1_000_000)
      end

      it "show the proper download page for multiple files" do
        get :download_page, params: { id: @url_redirect.token }
        expect(response).to be_successful
        file_names = inertia.props.dig(:content, :content_items).map { |item| item[:file_name] }
        expect(file_names).to include("chapter1")
        expect(file_names).to include("chapter2")
      end

      it "redirects to the correct url for downloading a specific file" do
        file = "attachments/43a5363194e74e9ee75b6203eaea6705/original/chapter1.mp4"
        url = "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/chapter1.mp4?"
        url += "AWSAccessKeyId=AKIAIKFZLOLAPOKIC6EA&Expires=1386261022&Signature=FxVDOkutrgrGFLWXISp0JroWFLo%3D"
        url += "&response-content-disposition=attachment"
        allow_any_instance_of(UrlRedirect).to receive(:signed_download_url_for_s3_key_and_filename).with(file, "chapter1.mp4", { is_video: true }).and_return(url)
        get :download_product_files, params: { id: @url_redirect.token, product_file_ids: [@product.product_files.first.external_id] }
        expect(response).to redirect_to @url_redirect.signed_location_for_file(@product.product_files.first)
      end

      it "creates the proper consumption event" do
        get :download_product_files, params: { id: @url_redirect.token, product_file_ids: [@product.product_files.first.external_id] }
        expect(ConsumptionEvent.count).to eq 1
        event = ConsumptionEvent.last
        expect(event.product_file_id).to eq @product.product_files.first.id
        expect(event.url_redirect_id).to eq @url_redirect.id
        expect(event.purchase_id).to eq nil
        expect(event.event_type).to eq ConsumptionEvent::EVENT_TYPE_DOWNLOAD
        expect(event.platform).to eq Platform::WEB
      end

      describe "licenses" do
        before do
          @product = create(:product)
          ch1 = "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/chapter1.mp4"
          ch2 = "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/43a5363194e74e9ee75b6203eaea6705/original/chapter2.mp4"
          @product.product_files << create(:product_file, url: ch1)
          @product.product_files << create(:product_file, url: ch2)
          @product.is_licensed = true
          @product.save!
          @purchase = create(:purchase, link: @product, price_cents: 100, license: create(:license))
          @url_redirect = create(:url_redirect, link: @product, purchase: @purchase)
          @token = @url_redirect.token
        end

        it "displays license information" do
          get :download_page, params: { id: @url_redirect.token }
          expect(response).to be_successful
          file_names = inertia.props.dig(:content, :content_items).map { |item| item[:file_name] }
          expect(file_names).to include("chapter1")
          expect(file_names).to include("chapter2")
          expect(inertia.props.dig(:content, :license, :license_key)).to eq @purchase.license.serial
        end
      end
    end

    describe "unavailable" do
      describe "chargeback" do
        before do
          @purchase = create(:purchase, chargeback_date: Date.today)
          @url_redirect = create(:url_redirect, purchase: @purchase, link: @purchase.link)
        end

        it "404s" do
          expect do
            get :show, params: { id: @url_redirect.token }
          end.to raise_error(ActionController::RoutingError)
        end
      end

      describe "refund" do
        before do
          @purchase = create(:purchase, chargeback_date: Date.today)
          @url_redirect = create(:url_redirect, purchase: @purchase, link: @purchase.link)
        end

        it "404s" do
          expect do
            get :show, params: { id: @url_redirect.token }
          end.to raise_error(ActionController::RoutingError)
        end
      end
    end

    describe "chargeback reversed" do
      before do
        @purchase = create(:purchase, chargeback_date: Date.today, link: create(:product_with_pdf_file))
        @purchase.chargeback_reversed = true
        @purchase.save!
        @url_redirect = create(:url_redirect, purchase: @purchase, link: @purchase.link)
      end

      it "allows product to be accessed" do
        expect do
          expect do
            get :show, params: { id: @url_redirect.token }
            expect(response.code).to_not eq(404)
          end.to change  { @url_redirect.reload.has_been_seen }.from(false).to(true)
        end.to change { ConsumptionEvent.count }.by(1)
      end
    end
  end

  describe "GET 'confirm_page'", inertia: true do
    before do
      @url_redirect = create(:url_redirect)
    end

    it "adds X-Robots-Tag response header to avoid page indexing" do
      get :confirm_page, params: { id: @url_redirect.token }
      expect(response.headers["X-Robots-Tag"]).to eq("noindex")
    end


    it "renders the confirm page correctly" do
      get :confirm_page, params: { id: @url_redirect.token }
      expect(response).to be_successful
      expect(inertia.component).to eq("UrlRedirects/ConfirmPage")
      expect(inertia.props[:token]).to eq(@url_redirect.token)
      expect(inertia.props[:redirect_id]).to eq(@url_redirect.external_id)
      expect(inertia.props[:content_unavailability_reason_code]).to eq(UrlRedirectPresenter::CONTENT_UNAVAILABILITY_REASON_CODES[:email_confirmation_required])
      expect(inertia.props[:is_mobile_app_web_view]).to eq(false)
      expect(inertia.props[:add_to_library_option]).to eq("none")
      expect(inertia.props[:confirmation_info]).to eq({
                                                        id: @url_redirect.token,
                                                        destination: nil,
                                                        display: nil,
                                                        email: nil,
                                                        is_gift: false,
                                                      })
    end

    it "assigns the url_redirect correctly" do
      get :confirm_page, params: { id: @url_redirect.token }
      expect(assigns(:url_redirect)).to eq @url_redirect
    end

    context "when the url redirect belongs to a gift receiver purchase" do
      before do
        @url_redirect.purchase.update!(is_gift_receiver_purchase: true)
      end

      it "marks the confirmation info as a gift" do
        get :confirm_page, params: { id: @url_redirect.token }
        expect(inertia.props[:confirmation_info][:is_gift]).to eq(true)
      end
    end

    context "when params[:destination] is set" do
      it "assigns @destination with params[:destination]" do
        get :confirm_page, params: { id: @url_redirect.token, destination: "stream" }

        expect(inertia.props[:confirmation_info][:destination]).to eq "stream"
      end
    end

    context "when params[:destination] is not set" do
      context "when the purchased product has rich content" do
        before do
          product = @url_redirect.purchase.link
          create(:rich_content, entity: product, description: [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Hello world" }] }])
        end

        it "assigns @destination with 'download_page'" do
          get :confirm_page, params: { id: @url_redirect.token }

          expect(inertia.props[:confirmation_info][:destination]).to eq "download_page"
        end
      end

      it "assigns @destination with nil value for an installment" do
        installment = create(:installment)
        installment.product_files << create(:product_file, link: nil, installment:)
        url_redirect = create(:installment_url_redirect, installment:)

        get :confirm_page, params: { id: url_redirect.token }

        expect(inertia.props[:confirmation_info][:destination]).to be_nil
      end
    end

    it "renders the confirm page when the url redirect has no product, like a post sent to followers" do
      url_redirect = create(:installment_url_redirect, installment: create(:follower_installment))

      get :confirm_page, params: { id: url_redirect.token }

      expect(response).to be_successful
      expect(inertia.component).to eq("UrlRedirects/ConfirmPage")
    end
  end

  describe "POST 'confirm'" do
    describe "download page" do
      it "redirects and reset counter if email is correct" do
        post :confirm, params: { id: @token, email: @url_redirect.purchase.email, destination: "download_page" }
        expect(response).to redirect_to(url_redirect_download_page_path(@url_redirect.token))
      end
    end

    it "returns to the web build player when the email is correct" do
      post :confirm, params: { id: @token, email: @url_redirect.purchase.email, destination: "play" }

      expect(response).to redirect_to(url_redirect_play_path(@url_redirect.token))
    end

    it "keeps the mobile app's display when it returns to the web build player" do
      post :confirm, params: { id: @token, email: @url_redirect.purchase.email, destination: "play", display: "mobile_app" }

      expect(response).to redirect_to(url_redirect_play_path(@url_redirect.token, display: "mobile_app"))
    end

    it "redirects and reset counter if email is correct" do
      post :confirm, params: { id: @token, email: @url_redirect.purchase.email }
      expect(response).to redirect_to(url_redirect_path(@url_redirect.token))
    end

    it "forwards the 'display' query parameter while redirecting" do
      post :confirm, params: { id: @token, email: @url_redirect.purchase.email, display: "mobile_app" }
      expect(response).to redirect_to(url_redirect_path(@url_redirect.token, display: "mobile_app"))
    end

    it "renders confirm again if the email address is bad" do
      post :confirm, params: { id: @token, email: "incorrect@email.com" }
      expect(response).to redirect_to confirm_page_path(id: @url_redirect.token)
    end

    it "ignores case" do
      post :confirm, params: { id: @token, email: "abcabc@abc.com" }
      expect(response).to redirect_to(url_redirect_path(@url_redirect.token))
      post :confirm, params: { id: @token, email: "abcABC@abc.com" }
      expect(response).to redirect_to(url_redirect_path(@url_redirect.token))
      post :confirm, params: { id: @token, email: "ABCabc@Abc.cOM" }
      expect(response).to redirect_to(url_redirect_path(@url_redirect.token))
    end

    it "ignores spaces" do
      post :confirm, params: { id: @token, email: "abcabc@abc.com " }
      expect(response).to redirect_to(url_redirect_path(@url_redirect.token))

      post :confirm, params: { id: @token, email: " abcabc@abc.com" }
      expect(response).to redirect_to(url_redirect_path(@url_redirect.token))

      post :confirm, params: { id: @token, email: "  abcabc@abc.com  " }
      expect(response).to redirect_to(url_redirect_path(@url_redirect.token))
    end

    it "does not raise an exception when the email is absent" do
      expect { post :confirm, params: { id: @token, email: nil } }.not_to raise_error
      expect(response).to redirect_to confirm_page_path(id: @url_redirect.token)
    end

    it "does not accept the purchase email for the seller's own test purchase" do
      seller = @product.user
      @url_redirect.purchase.update!(purchaser: seller, email: seller.email, purchase_state: "test_successful")

      post :confirm, params: { id: @token, email: seller.email, destination: "download_page" }

      expect(response).to redirect_to(login_url(next: confirm_page_path(id: @token, destination: "download_page"), host: DOMAIN, protocol: PROTOCOL))
      expect(cookies.encrypted[:confirmed_redirect]).to be_nil

      sign_in seller
      post :confirm, params: { id: @token, email: seller.email, destination: "download_page" }
      expect(response).to redirect_to(url_redirect_download_page_path(@token))
    end
  end

  describe "GET send_to_kindle" do
    let(:product) { create(:product_with_pdf_file) }
    let(:purchase) { create(:purchase, link: product) }
    let!(:url_redirect) { create(:url_redirect, link: product, purchase:) }
    let(:product_file) { product.product_files.alive.last }

    it "refuses the seller's own test purchase unless the seller is signed in" do
      purchase.update!(purchaser: product.user, email: product.user.email, purchase_state: "test_successful")
      params = { id: url_redirect.token, file_external_id: product_file.external_id, email: "dude@kindle.com" }

      post(:send_to_kindle, params:)
      expect(response).to have_http_status(:not_found)

      sign_in product.user
      post(:send_to_kindle, params:)
      expect(response.parsed_body["success"]).to eq(true)
    end

    it "queues send_to_kindle for a valid kindle email and creates consumption event" do
      expect do
        expect do
          post :send_to_kindle, params: {
            id: url_redirect.token, file_external_id: product_file.external_id, email: "dude@kindle.com"
          }
        end.to change(ConsumptionEvent, :count).by(1)
      end.to have_enqueued_mail(CustomerMailer, :send_to_kindle).with("dude@kindle.com", product_file.id, url_redirect.id)

      event = ConsumptionEvent.last
      expect(event.event_type).to eq(ConsumptionEvent::EVENT_TYPE_READ)
      expect(event.product_file_id).to eq product_file.id
      expect(event.url_redirect_id).to eq url_redirect.id
      expect(event.purchase_id).to eq purchase.id
      expect(event.link_id).to eq product.id
      expect(event.platform).to eq Platform::WEB
    end

    [true, false].each do |stream_only|
      it "does not email the file when the seller hid Send to Kindle and stream_only is #{stream_only}" do
        product_file.update!(hide_kindle_and_read_buttons: true, stream_only:)

        expect do
          post :send_to_kindle, params: {
            id: url_redirect.token, file_external_id: product_file.external_id, email: "dude@kindle.com"
          }
        end.not_to have_enqueued_mail(CustomerMailer, :send_to_kindle)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to eq("success" => false, "error" => "This file cannot be sent to Kindle")
      end
    end

    it "emails a downloads-disabled file when the seller shows Send to Kindle" do
      product_file.update!(hide_kindle_and_read_buttons: false, stream_only: true)

      expect do
        post :send_to_kindle, params: {
          id: url_redirect.token, file_external_id: product_file.external_id, email: "dude@kindle.com"
        }
      end.to have_enqueued_mail(CustomerMailer, :send_to_kindle).with("dude@kindle.com", product_file.id, url_redirect.id)
    end

    context "when the file is stamp-enabled" do
      before do
        product_file.update!(pdf_stamp_enabled: true)
      end

      context "when the stamped PDF exists" do
        let!(:stamped_pdf) { create(:stamped_pdf, url_redirect:, product_file:) }

        it "queues send_to_kindle with the url_redirect" do
          expect do
            post :send_to_kindle, params: {
              id: url_redirect.token, file_external_id: product_file.external_id, email: "dude@kindle.com"
            }
          end.to have_enqueued_mail(CustomerMailer, :send_to_kindle).with("dude@kindle.com", product_file.id, url_redirect.id)

          expect(response.parsed_body["success"]).to be(true)
        end
      end

      context "when the stamped PDF does not exist yet" do
        it "enqueues stamping and does not send the email" do
          expect do
            expect do
              post :send_to_kindle, params: {
                id: url_redirect.token, file_external_id: product_file.external_id, email: "dude@kindle.com"
              }
            end.to_not have_enqueued_mail(CustomerMailer, :send_to_kindle)
          end.to_not change { ConsumptionEvent.count }

          expect(StampPdfForPurchaseJob).to have_enqueued_sidekiq_job(purchase.id, true)
          expect(response).to have_http_status(:unprocessable_entity)
          expect(response.parsed_body["success"]).to be(false)
          expect(response.parsed_body["error"]).to eq("We are preparing the file. Please try again in a few minutes.")
        end
      end
    end

    context "when file_external_id belongs to a different product" do
      let(:other_product) { create(:product_with_pdf_file) }
      let(:other_file) { other_product.product_files.alive.last }

      it "returns not found" do
        expect do
          post :send_to_kindle, params: {
            id: url_redirect.token, file_external_id: other_file.external_id, email: "dude@kindle.com"
          }
        end.to_not change { ConsumptionEvent.count }

        expect(response).to have_http_status(:not_found)
        expect(response.parsed_body["success"]).to be(false)
        expect(response.parsed_body["error"]).to eq("File not found")
      end
    end

    context "when file_external_id is missing" do
      it "returns not found" do
        expect do
          post :send_to_kindle, params: {
            id: url_redirect.token, email: "dude@kindle.com"
          }
        end.to_not change { ConsumptionEvent.count }

        expect(response).to have_http_status(:not_found)
        expect(response.parsed_body["success"]).to be(false)
        expect(response.parsed_body["error"]).to eq("File not found")
      end
    end

    context "when file_external_id is invalid" do
      it "returns not found" do
        expect do
          post :send_to_kindle, params: {
            id: url_redirect.token, file_external_id: "nonexistent", email: "dude@kindle.com"
          }
        end.to_not change { ConsumptionEvent.count }

        expect(response).to have_http_status(:not_found)
        expect(response.parsed_body["success"]).to be(false)
        expect(response.parsed_body["error"]).to eq("File not found")
      end
    end

    context "when the file is not eligible for Kindle" do
      before do
        product_file.update!(size: Link::MAX_ALLOWED_FILE_SIZE_FOR_SEND_TO_KINDLE + 1)
      end

      it "returns unprocessable entity" do
        expect do
          post :send_to_kindle, params: {
            id: url_redirect.token, file_external_id: product_file.external_id, email: "dude@kindle.com"
          }
        end.to_not change { ConsumptionEvent.count }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body["success"]).to be(false)
        expect(response.parsed_body["error"]).to eq("This file cannot be sent to Kindle")
      end
    end

    context "when purchase is refunded" do
      before do
        purchase.update!(stripe_refunded: true)
      end

      it "returns JSON not found" do
        expect do
          post :send_to_kindle, params: {
            id: url_redirect.token, file_external_id: product_file.external_id, email: "dude@kindle.com"
          }
        end.to_not change { ConsumptionEvent.count }

        expect(response).to have_http_status(:not_found)
        expect(response.parsed_body["success"]).to be(false)
      end
    end

    context "when purchase has chargeback" do
      before do
        purchase.update!(chargeback_date: Time.current)
      end

      it "returns JSON not found" do
        expect do
          post :send_to_kindle, params: {
            id: url_redirect.token, file_external_id: product_file.external_id, email: "dude@kindle.com"
          }
        end.to_not change { ConsumptionEvent.count }

        expect(response).to have_http_status(:not_found)
        expect(response.parsed_body["success"]).to be(false)
      end
    end

    context "when access is revoked" do
      before do
        purchase.update!(is_access_revoked: true)
      end

      it "returns JSON not found" do
        expect do
          post :send_to_kindle, params: {
            id: url_redirect.token, file_external_id: product_file.external_id, email: "dude@kindle.com"
          }
        end.to_not change { ConsumptionEvent.count }

        expect(response).to have_http_status(:not_found)
        expect(response.parsed_body["success"]).to be(false)
      end
    end

    context "when a different user is signed in" do
      before do
        purchase.update!(purchaser: create(:user))
        sign_in create(:user)
      end

      it "returns JSON not found" do
        expect do
          post :send_to_kindle, params: {
            id: url_redirect.token, file_external_id: product_file.external_id, email: "dude@kindle.com"
          }
        end.to_not change { ConsumptionEvent.count }

        expect(response).to have_http_status(:not_found)
        expect(response.parsed_body["success"]).to be(false)
      end
    end

    context "when identity is not verified" do
      before do
        url_redirect.update!(has_been_seen: true)
        purchase.update!(purchaser: create(:user), ip_address: "1.2.3.4")
      end

      it "returns JSON not found" do
        expect do
          post :send_to_kindle, params: {
            id: url_redirect.token, file_external_id: product_file.external_id, email: "dude@kindle.com"
          }
        end.to_not change { ConsumptionEvent.count }

        expect(response).to have_http_status(:not_found)
        expect(response.parsed_body["success"]).to be(false)
      end
    end

    describe "invalid kindle emails" do
      it "cannot create a user with a bad kindle email address" do
        expect do
          expect do
            expect do
              create(:user, kindle_email: "there_is_no_way_this_will_work@nonkindle.com")
            end.to raise_error(ActiveRecord::RecordInvalid, "Validation failed: Kindle email is invalid")
          end.to_not change { User.count }
        end.to_not change { ConsumptionEvent.count }
      end

      context "with invalid email address" do
        before do
          expect(CustomerMailer).to_not receive(:send_to_kindle)
        end

        context "when the email is not provided" do
          it "returns error" do
            expect do
              post(:send_to_kindle, params: { id: url_redirect.token, file_external_id: product_file.external_id })
            end.to_not change { ConsumptionEvent.count }
            expect(response.parsed_body["success"]).to be(false)
            expect(response.parsed_body["error"]).to eq("Please enter a valid Kindle email address")
          end
        end

        context "when the email provided is invalid" do
          it "returns error" do
            expect do
              post :send_to_kindle, params: {
                id: url_redirect.token,
                file_external_id: product_file.external_id,
                email: "I don't see this working either"
              }
            end.to_not change { ConsumptionEvent.count }
            expect(response.parsed_body["success"]).to be(false)
            expect(response.parsed_body["error"]).to eq("Please enter a valid Kindle email address")
          end
        end

        context "when the user is signed in" do
          before do
            sign_in create(:user)
          end

          it "returns the correct error" do
            expect do
              post :send_to_kindle, params: {
                id: url_redirect.token,
                file_external_id: product_file.external_id,
                email: "I don't see this working either"
              }
            end.to_not change { ConsumptionEvent.count }
            expect(response.parsed_body["success"]).to be(false)
            expect(response.parsed_body["error"]).to eq("Kindle email is invalid")
          end
        end
      end
    end
  end

  describe "reading", inertia: true do
    describe "Product" do
      before do
        @product = create(:product_with_pdf_file)
        @purchase = create(:purchase, link: @product, purchaser: create(:user))
        @url_redirect = create(:url_redirect, purchase: @purchase)
        @token = @url_redirect.token
      end

      context "when user is not signed in" do
        it "renders the download page with read url" do
          get :download_page, params: { id: @token }
          expect(response).to be_successful
          expect_inertia.to render_component("UrlRedirects/DownloadPage")
          read_url = url_redirect_read_for_product_file_path(@token, @product.product_files.first.external_id)
          expect(inertia.props.dig(:content, :content_items).any? { |item| item[:read_url] == read_url }).to be true
        end
      end

      context "when user is signed in" do
        before do
          sign_in(@purchase.purchaser)
        end

        it "has a a read button for a PDF product file" do
          get :download_page, params: { id: @token }
          expect(response).to be_successful
          expect_inertia.to render_component("UrlRedirects/DownloadPage")
          read_url = url_redirect_read_for_product_file_path(@token, @product.product_files.first.external_id)
          expect(inertia.props.dig(:content, :content_items).any? { |item| item[:read_url] == read_url }).to be true
        end

        it "can be read with proper file download URL" do
          get :read, params: { id: @token, product_file_id: @product.product_files.first.external_id }
          expect(response).to be_successful
          expect_inertia.to render_component("UrlRedirects/Read")
          expect(inertia.props[:url]).to include("X-Amz-Signature=")
          expect(inertia.props[:url]).to include(S3_BUCKET)
          expect(inertia.props[:title]).to eq("The Works of Edgar Gumstein")
          expect(inertia.props[:read_id]).to eq(@product.product_files.first.external_id)
          expect(inertia.props[:url_redirect_id]).to eq(@url_redirect.external_id)
          expect(inertia.props[:purchase_id]).to eq(@purchase.external_id)
          expect(inertia.props[:product_file_id]).to eq(@product.product_files.first.external_id)
          expect(inertia.props[:latest_media_location]).to be_nil
        end

        it "does not sign the original PDF while the stamp is missing" do
          product_file = create(:readable_document, link: @product, pdf_stamp_enabled: true)

          get :read, params: { id: @token, product_file_id: product_file.external_id }

          expect(response).to redirect_to(@url_redirect.download_page_url)
          expect(flash[:warning]).to eq("We are preparing the file for download. You will receive an email when it is ready.")
          expect(StampPdfForPurchaseJob).to have_enqueued_sidekiq_job(@purchase.id, true).on("critical")
          expect(PdfStampingService.buyer_notification_requested?(@purchase.id)).to be(true)
          expect(response.body).not_to include("billion-dollar-company-chapter-0.pdf")
        end

        it "signs the stamped copy instead of the original upload" do
          product_file = create(:readable_document, link: @product, pdf_stamp_enabled: true)
          stamped = create(:stamped_pdf, url_redirect: @url_redirect, product_file:)
          allow_any_instance_of(UrlRedirectsController).to receive(:signed_download_url_for_s3_key_and_filename) do |_controller, key, _filename, **|
            "https://signed.example/#{key}"
          end

          get :read, params: { id: @token, product_file_id: product_file.external_id }

          expect(response).to be_successful
          expect(inertia.props[:url]).to include("manual_stamped.pdf")
          expect(inertia.props[:url]).not_to include("billion-dollar-company-chapter-0.pdf")
          expect(inertia.props[:url]).to include(stamped.s3_key)
        end

        it "creates the proper consumption event" do
          get :read, params: { id: @token, product_file_id: @product.product_files.first.external_id }
          expect(ConsumptionEvent.count).to eq 1
          event = ConsumptionEvent.last
          expect(event.product_file_id).to eq @product.product_files.first.id
          expect(event.url_redirect_id).to eq @url_redirect.id
          expect(event.purchase_id).to eq @url_redirect.purchase.id
          expect(event.link_id).to eq @product.id
          expect(event.event_type).to eq ConsumptionEvent::EVENT_TYPE_READ
          expect(event.platform).to eq Platform::WEB
        end

        it "redirects to library if something goes awry" do
          get :read, params: { id: "this is not my beautiful URL Redirect Token" }
          expect(response).to redirect_to(library_path)
        end

        it "redirects to library if no product file found" do
          readable_external_id = @product.product_files.first.external_id
          @product.product_files.delete_all

          get :read, params: { id: @token, product_file_id: readable_external_id }

          expect(response).to redirect_to(library_path)
        end

        it "redirects to home if something goes awry and not logged in" do
          sign_out User.last
          get :read, params: { id: "I don't even have a beautiful URL Redirect Token" }
          expect(response).to redirect_to(root_path)
        end

        it "gets current product file if replaced" do
          @product.product_files.each(&:mark_deleted)
          create(:product_file, link: @product, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/specs/test.pdf", filetype: "pdf")
          get(:read, params: { id: @url_redirect.token })
          expect(inertia.props[:url]).to include("test.pdf")
        end

        it "recovers from an S3 error" do
          expect(Aws::S3::Resource).to receive(:new).and_raise(ArgumentError)
          get(:read, params: { id: @token, product_file_id: @product.product_files.first.external_id })
          expect(response).to redirect_to("/library")
        end
      end
    end

    describe "Installment" do
      before do
        follower = create(:user)
        creator = create(:follower, follower_user_id: follower.id).user
        @post = create(:follower_installment, seller: creator)
        @url_redirect = create(:installment_url_redirect, installment: @post)
        @token = @url_redirect.token
        sign_in(follower)
      end

      it "has a readable Product File for a PDF installment with no associated product" do
        get :download_page, params: { id: @token }
        read_url = url_redirect_read_for_product_file_path(@token, @post.product_files.first.external_id)
        expect(inertia.props.dig(:content, :content_items).any? { |item| item[:read_url] == read_url }).to be true
      end

      it "can be read" do
        get :read, params: { id: @token, product_file_id: @post.product_files.first.external_id }
        expect_inertia.to render_component("UrlRedirects/Read")
        expect(inertia.props[:title]).to eq("A new file!")
        expect(inertia.props[:read_id]).to eq(@post.product_files.first.external_id)
        expect(inertia.props[:url_redirect_id]).to eq(@url_redirect.external_id)
        expect(inertia.props[:purchase_id]).to be_nil
        expect(inertia.props[:product_file_id]).to eq(@post.product_files.first.external_id)
        expect(inertia.props[:latest_media_location]).to be_nil
      end
    end
  end

  describe "change_purchaser" do
    it "changes the purchaser to current user and redirect" do
      user = create(:user)

      expect do
        sign_in user
        post :change_purchaser, params: { id: @token, next: "/r/#{@token}", email: @url_redirect.purchase.email }
      end.to change { @url_redirect.purchase.reload.purchaser }.to(user)

      expect(response).to redirect_to("/r/#{@token}")
    end

    it "claims a successful purchase with incomplete charge fields without re-running charge validation" do
      user = create(:user)
      # Older/migrated or imported purchases can be successful and paid (price_cents > 0) while
      # missing charge fields, which fails `financial_transaction_validation` on a `save!`. Write
      # the row directly to bypass that validator exactly like production's legacy rows.
      @url_redirect.purchase.update_columns(
        price_cents: 100,
        stripe_transaction_id: nil,
        stripe_fingerprint: nil,
        merchant_account_id: nil,
        charge_processor_id: nil
      )

      expect do
        sign_in user
        post :change_purchaser, params: { id: @token, next: "/r/#{@token}", email: @url_redirect.purchase.email }
      end.to change { @url_redirect.purchase.reload.purchaser }.to(user)

      expect(response).to redirect_to("/r/#{@token}")
    end

    it "requires sign-in and does not clear the existing purchaser for signed-out claims" do
      owner = create(:user)
      @url_redirect.purchase.update!(purchaser: owner)

      expect do
        post :change_purchaser, params: { id: @token, next: "/r/#{@token}", email: @url_redirect.purchase.email }
      end.not_to change { @url_redirect.purchase.reload.purchaser }

      expect(response).to redirect_to(login_url(
        next: url_redirect_check_purchaser_path(id: @token, next: "/r/#{@token}"),
        host: DOMAIN,
        protocol: PROTOCOL
      ))
    end

    it "redirects to root path when next param is missing" do
      user = create(:user)

      sign_in user
      post :change_purchaser, params: { id: @token, email: @url_redirect.purchase.email }

      expect(response).to redirect_to(root_path)
    end

    it "redirects to the check_purchaser page if the email is incorrect" do
      user = create(:user)

      expect do
        sign_in user
        post :change_purchaser, params: { id: @token, next: "/r/#{@token}", email: "wrong@example.com" }
      end.not_to change { @url_redirect.purchase.reload.purchaser }

      expect(response).to redirect_to(url_redirect_check_purchaser_path(@token, next: "/r/#{@token}"))
      expect(flash[:alert]).to eq("Please enter the correct email address used to purchase this product")
    end

    it "does not change the purchaser of a reassignment-locked purchase even when the email is correct" do
      user = create(:user)
      @url_redirect.purchase.update!(is_reassignment_locked: true)

      expect do
        sign_in user
        post :change_purchaser, params: { id: @token, next: "/r/#{@token}", email: @url_redirect.purchase.email }
      end.not_to change { @url_redirect.purchase.reload.purchaser }

      expect(response).to redirect_to(url_redirect_check_purchaser_path(@token, next: "/r/#{@token}"))
      expect(flash[:alert]).to eq("This purchase is under review and cannot be moved to another account. Please contact support for help.")
    end

    it "does not move a customer's purchase into the seller's account" do
      buyer = create(:user, email: @url_redirect.purchase.email)
      @url_redirect.purchase.update!(purchaser: buyer)

      expect do
        sign_in @product.user
        post :change_purchaser, params: { id: @token, next: "/r/#{@token}", email: @url_redirect.purchase.email }
      end.not_to change { @url_redirect.purchase.reload.purchaser }

      expect(response).to redirect_to(url_redirect_check_purchaser_path(@token, next: "/r/#{@token}"))
      expect(flash[:alert]).to eq("This is your customer's purchase, so it can't be moved into your account.")
    end

    it "does not let the previous owner take back a purchase they transferred" do
      new_owner = create(:user)
      @url_redirect.purchase.update!(purchaser: new_owner, email: new_owner.email, library_transferred_at: Time.current.iso8601)

      expect do
        sign_in create(:user)
        post :change_purchaser, params: { id: @token, next: "/r/#{@token}", email: new_owner.email }
      end.not_to change { @url_redirect.purchase.reload.purchaser }

      expect(response).to redirect_to(url_redirect_check_purchaser_path(@token, next: "/r/#{@token}"))
      expect(flash[:alert]).to eq("This product was transferred to another account. Please log in to that account to use it.")
    end

    it "does not let the seller take a buyer's purchase that was made with the seller's email" do
      buyer = create(:user)
      @url_redirect.purchase.update!(email: @product.user.email, purchaser: buyer)

      expect do
        sign_in @product.user
        post :change_purchaser, params: { id: @token, next: "/r/#{@token}", email: @product.user.email }
      end.not_to change { @url_redirect.purchase.reload.purchaser }

      expect(flash[:alert]).to eq("This is your customer's purchase, so it can't be moved into your account.")
    end

    it "lets the seller claim a signed-out checkout made with their own email" do
      @url_redirect.purchase.update!(email: @product.user.email)

      expect do
        sign_in @product.user
        post :change_purchaser, params: { id: @token, next: "/r/#{@token}", email: @product.user.email }
      end.to change { @url_redirect.purchase.reload.purchaser }.to(@product.user)
    end
  end

  describe "GET membership_inactive_page", inertia: true do
    let(:product) { create(:membership_product) }
    let(:subscription) { create(:subscription, link: product) }
    let(:purchase) do create(:purchase, link: product, email: subscription.user.email,
                                        is_original_subscription_purchase: true,
                                        purchaser: create(:user), subscription:, created_at: 2.days.ago) end
    let(:url_redirect) { create(:url_redirect, purchase:, link: product) }

    it "renders the Inertia component" do
      get :membership_inactive_page, params: { id: url_redirect.token }

      expect(response).to be_successful
      expect(inertia.component).to eq("UrlRedirects/MembershipInactive")
      expect(inertia.props[:content_unavailability_reason_code]).to eq("inactive_membership")
    end

    it "includes purchase data for subscriptions that can be restarted" do
      get :membership_inactive_page, params: { id: url_redirect.token }

      expect(response).to be_successful
      expect(inertia.props[:purchase][:membership][:is_alive_or_restartable]).to eq(true)
      expect(inertia.props[:purchase][:membership][:subscription_id]).to eq(subscription.external_id)
    end

    it "includes purchase data for subscriptions that cannot be restarted" do
      allow_any_instance_of(Subscription).to receive(:alive_or_restartable?).and_return(false)

      get :membership_inactive_page, params: { id: url_redirect.token }

      expect(response).to be_successful
      expect(inertia.props[:purchase][:membership][:is_alive_or_restartable]).to eq(false)
      expect(inertia.props[:purchase][:product_long_url]).to eq(product.long_url)
    end
  end

  describe "GET rental_expired_page", inertia: true do
    it "renders the Inertia component" do
      get :rental_expired_page, params: { id: @url_redirect.token }

      expect(response).to be_successful
      expect(inertia.component).to eq("UrlRedirects/RentalExpired")
      expect(inertia.props[:content_unavailability_reason_code]).to eq("rental_expired")
    end
  end

  describe "GET expired", inertia: true do
    it "renders the Inertia component" do
      get :expired, params: { id: @url_redirect.token }

      expect(response).to be_successful
      expect(inertia.component).to eq("UrlRedirects/Expired")
      expect(inertia.props[:content_unavailability_reason_code]).to eq("access_expired")
    end
  end

  describe "buyer email and email digest on pages served before the email gate", inertia: true do
    let(:purchase) { @url_redirect.purchase }

    before do
      purchase.update!(ip_address: "198.51.100.7")
      @url_redirect.update!(has_been_seen: true)
    end

    it "withholds both on the confirm page" do
      get :confirm_page, params: { id: @url_redirect.token }

      expect(inertia.props[:purchase][:email]).to be_nil
      expect(inertia.props[:purchase][:email_digest]).to be_nil
    end

    %i[expired rental_expired_page membership_inactive_page].each do |action|
      context "on #{action}" do
        it "withholds both from a visitor holding only the token" do
          get action, params: { id: @url_redirect.token }

          expect(response).to be_successful
          expect(inertia.props[:purchase][:email]).to be_nil
          expect(inertia.props[:purchase][:email_digest]).to be_nil
        end

        it "serves both once the email gate is cleared by the confirmed-email cookie" do
          cookies.encrypted[:confirmed_redirect] = @url_redirect.token

          get action, params: { id: @url_redirect.token }

          expect(inertia.props[:purchase][:email]).to eq(purchase.email)
          expect(inertia.props[:purchase][:email_digest]).to eq(purchase.email_digest)
        end

        it "serves both to the signed-in purchaser" do
          purchaser = create(:user)
          purchase.update!(purchaser:)
          sign_in purchaser

          get action, params: { id: @url_redirect.token }

          expect(inertia.props[:purchase][:email_digest]).to eq(purchase.email_digest)
        end

        it "serves both on a link that has never been opened" do
          @url_redirect.update!(has_been_seen: false)

          get action, params: { id: @url_redirect.token }

          expect(inertia.props[:purchase][:email_digest]).to eq(purchase.email_digest)
        end
      end
    end

    it "withholds both from a signed-in seller viewing its own sale without clearing the gate" do
      sign_in purchase.seller

      get :expired, params: { id: @url_redirect.token }

      expect(inertia.props[:purchase][:email]).to be_nil
      expect(inertia.props[:purchase][:email_digest]).to be_nil
    end
  end

  describe "download_page polling", inertia: true do
    let(:polling_headers) do
      {
        "X-Inertia" => "true",
        "X-Inertia-Partial-Component" => "UrlRedirects/DownloadPage",
      }
    end

    describe "audio_durations partial prop" do
      it "returns audio durations via Inertia partial request" do
        product = create(:product)
        audio1 = create(:listenable_audio, duration: 100)
        audio2 = create(:listenable_audio, duration: nil)
        product.product_files << audio1
        product.product_files << audio2
        product.save!
        purchase = create(:purchase, link: product)
        url_redirect = create(:url_redirect, link: product, purchase:)

        request.headers.merge!(polling_headers.merge("X-Inertia-Partial-Data" => "audio_durations"))
        get :download_page, params: { id: url_redirect.token }

        expect(response).to be_successful
        expect(inertia.props["audio_durations"]).to eq(audio1.external_id => 100, audio2.external_id => nil)
      end

      it "returns updated durations for processing files" do
        product = create(:product)
        audio = create(:listenable_audio, duration: nil)
        product.product_files << audio
        product.save!
        purchase = create(:purchase, link: product)
        url_redirect = create(:url_redirect, link: product, purchase:)

        request.headers.merge!(polling_headers.merge("X-Inertia-Partial-Data" => "audio_durations"))
        get :download_page, params: { id: url_redirect.token }
        expect(inertia.props["audio_durations"]).to eq(audio.external_id => nil)

        audio.update!(duration: 200)

        request.headers.merge!(polling_headers.merge("X-Inertia-Partial-Data" => "audio_durations"))
        get :download_page, params: { id: url_redirect.token }
        expect(inertia.props["audio_durations"]).to eq(audio.external_id => 200)
      end
    end

    describe "latest_media_locations partial prop" do
      it "returns latest media locations via Inertia partial request" do
        product = create(:product)
        video = create(:streamable_video)
        audio = create(:listenable_audio)
        readable_document = create(:readable_document)
        epub = create(:epub_product_file, pagelength: 13)
        non_readable_document = create(:non_readable_document)
        product.product_files = [video, audio, readable_document, epub, non_readable_document]
        product.save!
        purchase = create(:purchase, link: product)
        url_redirect = create(:url_redirect, link: product, purchase:)

        audio_consumption_timestamp = Time.current.change(usec: 0)
        create(:media_location, url_redirect_id: url_redirect.id, purchase_id: url_redirect.purchase.id,
                                product_file_id: audio.id, product_id: url_redirect.referenced_link.id, location: 5, consumed_at: audio_consumption_timestamp)
        readable_document_consumption_timestamp = Time.current.change(usec: 0) + 5.minutes
        create(:media_location, url_redirect_id: url_redirect.id, purchase_id: url_redirect.purchase.id, platform: Platform::ANDROID,
                                product_file_id: readable_document.id, product_id: url_redirect.referenced_link.id, location: 3, consumed_at: readable_document_consumption_timestamp)
        epub_consumption_timestamp = Time.current.change(usec: 0) + 10.minutes
        create(:media_location, url_redirect_id: url_redirect.id, purchase_id: url_redirect.purchase.id, platform: Platform::ANDROID,
                                product_file_id: epub.id, product_id: url_redirect.referenced_link.id, location: 13, consumed_at: epub_consumption_timestamp)

        request.headers.merge!(polling_headers.merge("X-Inertia-Partial-Data" => "latest_media_locations"))
        get :download_page, params: { id: url_redirect.token }

        expect(response).to be_successful
        expect(inertia.props["latest_media_locations"]).to eq(
          video.external_id => nil,
          audio.external_id => { "location" => 5, "timestamp" => audio_consumption_timestamp.as_json, "unit" => "seconds" },
          readable_document.external_id => { "location" => 3, "timestamp" => readable_document_consumption_timestamp.as_json, "unit" => "page_number" },
          epub.external_id => { "location" => 99, "timestamp" => epub_consumption_timestamp.as_json, "unit" => "percentage" },
          non_readable_document.external_id => nil
        )
      end

      it "returns empty hash for installment url redirects" do
        seller = create(:user)
        product = create(:product, user: seller)
        seller_installment = create(:installment, seller:, installment_type: "seller", link: nil)
        seller_installment.product_files.create!(url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/specs/magic.mp3")
        url_redirect = create(:url_redirect, installment: seller_installment, purchase: nil, link: product)

        request.headers.merge!(polling_headers.merge("X-Inertia-Partial-Data" => "latest_media_locations"))
        get :download_page, params: { id: url_redirect.token }

        expect(response).to be_successful
        expect(inertia.props["latest_media_locations"]).to eq({})
      end
    end

    describe "combined polling" do
      it "returns both props when both are requested" do
        product = create(:product)
        audio = create(:listenable_audio, duration: 120)
        product.product_files << audio
        product.save!
        purchase = create(:purchase, link: product)
        url_redirect = create(:url_redirect, link: product, purchase:)

        request.headers.merge!(polling_headers.merge("X-Inertia-Partial-Data" => "audio_durations,latest_media_locations"))
        get :download_page, params: { id: url_redirect.token }

        expect(response).to be_successful
        expect(inertia.props["audio_durations"]).to eq(audio.external_id => 120)
        expect(inertia.props["latest_media_locations"]).to eq(audio.external_id => nil)
      end
    end

    describe "side effects" do
      it "does not create consumption events during polling" do
        expect do
          request.headers.merge!(polling_headers.merge("X-Inertia-Partial-Data" => "audio_durations"))
          get :download_page, params: { id: @token }
        end.not_to change(ConsumptionEvent, :count)
      end

      it "does not increment usage count during polling" do
        expect do
          request.headers.merge!(polling_headers.merge("X-Inertia-Partial-Data" => "audio_durations"))
          get :download_page, params: { id: @token }
        end.not_to change { @url_redirect.reload.uses }
      end

      it "does not include dropbox_api_key during polling" do
        request.headers.merge!(polling_headers.merge("X-Inertia-Partial-Data" => "audio_durations"))
        get :download_page, params: { id: @token }

        expect(inertia.props).not_to have_key("dropbox_api_key")
      end
    end

    describe "non-polling requests" do
      it "includes dropbox_api_key on full load" do
        get :download_page, params: { id: @token }

        expect(response).to be_successful
        expect(inertia.props[:dropbox_api_key]).to eq(DROPBOX_PICKER_API_KEY)
      end

      it "creates consumption events and increments usage on full load" do
        expect do
          get :download_page, params: { id: @token }
        end.to change(ConsumptionEvent, :count).by(1)
          .and change { @url_redirect.reload.uses }.by(1)
      end

      it "treats partial requests with non-polling props as full page loads" do
        expect do
          request.headers.merge!(polling_headers.merge("X-Inertia-Partial-Data" => "audio_durations,content"))
          get :download_page, params: { id: @token }
        end.to change(ConsumptionEvent, :count).by(1)
          .and change { @url_redirect.reload.uses }.by(1)

        expect(inertia.props[:dropbox_api_key]).to eq(DROPBOX_PICKER_API_KEY)
      end
    end

    # The content page's polls are the only thing that re-checks access while the buyer sits on
    # the page — the player's position POSTs check nothing, and its signed video URLs stay valid
    # for hours. The page keeps a slower poll running during playback for exactly this reason,
    # so each way access can end has to actually move the buyer off the page.
    describe "access checks on a polling request" do
      let(:product) { create(:product) }
      let(:purchase) { create(:purchase, link: product) }
      let(:url_redirect) { create(:url_redirect, link: product, purchase:) }

      def poll_for_media_locations
        request.headers.merge!(polling_headers.merge("X-Inertia-Partial-Data" => "latest_media_locations"))
        get :download_page, params: { id: url_redirect.token }
      end

      # A refund or chargeback is the one termination the controller answers with a 404 rather
      # than a redirect. The page deliberately drops a non-Inertia response that comes back from
      # the URL it polled (that is what an edge challenge looks like), so a 404 here would be
      # swallowed and access would never actually end. Polls get the expired page instead.
      it "redirects a poll to the expired page when the purchase was refunded" do
        purchase.update!(stripe_refunded: true)

        poll_for_media_locations

        expect(response).to redirect_to(url_redirect_expired_page_path(url_redirect.token))
      end

      it "redirects a poll to the expired page after a chargeback" do
        purchase.update!(chargeback_date: Time.current)

        poll_for_media_locations

        expect(response).to redirect_to(url_redirect_expired_page_path(url_redirect.token))
      end

      it "still 404s a refunded purchase on an ordinary page load" do
        purchase.update!(stripe_refunded: true)

        # Controller specs let the routing error escape rather than rendering the 404 page.
        expect { get :download_page, params: { id: url_redirect.token } }
          .to raise_error(ActionController::RoutingError)
      end

      it "redirects a poll to the expired page when access was revoked" do
        purchase.update!(is_access_revoked: true)

        poll_for_media_locations

        expect(response).to redirect_to(url_redirect_expired_page_path(url_redirect.token))
      end

      it "redirects a poll to the rental-expired page when the rental ran out" do
        purchase.update!(is_rental: true)
        url_redirect.update!(is_rental: true, rental_first_viewed_at: 100.days.ago)
        ExpireRentalPurchasesWorker.new.perform

        poll_for_media_locations

        expect(response).to redirect_to(url_redirect_rental_expired_page_path(url_redirect.token))
      end

      it "redirects a poll to the membership-inactive page when the membership lapsed" do
        allow_any_instance_of(Subscription).to receive(:grant_access_to_product?).and_return(false)
        subscription = create(:subscription, link: product)
        purchase.update!(subscription:, is_original_subscription_purchase: true)

        poll_for_media_locations

        expect(response).to redirect_to(url_redirect_membership_inactive_page_path(url_redirect.token))
      end
    end

    # The content itself going away is the other terminal state that used to be answered with a
    # 404 at the same URL the poll asked for — the exact shape the client drops. A buyer with the
    # page already open would have kept seeing withdrawn content indefinitely.
    describe "withdrawn content on a polling request" do
      let(:seller) { create(:user) }
      let(:product) { create(:product, user: seller) }
      let(:installment) { create(:installment, seller:, installment_type: "seller", link: nil) }
      let(:url_redirect) { create(:url_redirect, installment:, purchase: nil, link: product) }

      before do
        installment.product_files.create!(url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/specs/magic.mp3")
        url_redirect
      end

      def poll_for_media_locations
        request.headers.merge!(polling_headers.merge("X-Inertia-Partial-Data" => "latest_media_locations"))
        get :download_page, params: { id: url_redirect.token }
      end

      it "redirects a poll to the expired page when the installment was deleted" do
        installment.mark_deleted!

        poll_for_media_locations

        expect(response).to redirect_to(url_redirect_expired_page_path(url_redirect.token))
      end

      it "redirects a poll to the expired page when the installment's files were removed" do
        installment.product_files.last.mark_deleted!

        poll_for_media_locations

        expect(response).to redirect_to(url_redirect_expired_page_path(url_redirect.token))
      end

      it "still 404s a deleted installment on an ordinary page load" do
        installment.mark_deleted!

        expect { get :download_page, params: { id: url_redirect.token } }
          .to raise_error(ActionController::RoutingError)
      end

      it "404s the download page and file delivery when the seller is suspended" do
        seller.update!(user_risk_state: "suspended_for_tos_violation")

        expect { get :download_page, params: { id: url_redirect.token } }
          .to raise_error(ActionController::RoutingError)
        expect { get :download_product_files, params: { id: url_redirect.token, product_file_ids: [installment.product_files.last.external_id] } }
          .to raise_error(ActionController::RoutingError)
      end

      it "redirects a poll to the expired page when the seller is suspended" do
        seller.update!(user_risk_state: "suspended_for_fraud")

        poll_for_media_locations

        expect(response).to redirect_to(url_redirect_expired_page_path(url_redirect.token))
      end

      it "still 404s an installment without files on an ordinary page load" do
        installment.product_files.last.mark_deleted!

        expect { get :download_page, params: { id: url_redirect.token } }
          .to raise_error(ActionController::RoutingError)
      end

      # The redirect target runs through the same before_action, and an XHR carries the original
      # request's headers when it follows a redirect. If the expired page also classified that as
      # a poll it would redirect to itself forever, so the pages that exist to explain missing
      # content skip the withdrawn-content check entirely.
      it "renders the expired page for a request carrying the polling headers" do
        installment.mark_deleted!
        request.headers.merge!(polling_headers.merge("X-Inertia-Partial-Data" => "latest_media_locations"))

        get :expired, params: { id: url_redirect.token }

        expect(response).to be_successful
        expect_inertia.to render_component("UrlRedirects/Expired")
      end

      # Only the content page itself sends these polls. Every other action goes through the same
      # permission check, so the poll classification is scoped to the action rather than trusting
      # headers a client could send anywhere.
      it "still 404s another action that carries the polling headers" do
        purchase = create(:purchase, link: product, stripe_refunded: true)
        other_redirect = create(:url_redirect, link: product, purchase:)
        request.headers.merge!(polling_headers.merge("X-Inertia-Partial-Data" => "latest_media_locations"))

        expect { get :show, params: { id: other_redirect.token } }
          .to raise_error(ActionController::RoutingError)
      end
    end

    # A post emailed to a creator's followers is the one content page with no product and no
    # purchase behind it: `Installment#generate_url_redirect_for_follower` creates the redirect
    # with nothing but the post itself. So this is the case where sending a poll to the expired
    # page can land on a page that has no product to name, and it has to render anyway.
    describe "withdrawn follower post on a polling request" do
      let(:follower) { create(:user) }
      let(:creator) { create(:follower, follower_user_id: follower.id).user }
      let(:installment) { create(:follower_installment, seller: creator, name: "Chapter 12") }
      # Exactly what a follower gets: no link, no purchase.
      let(:url_redirect) { installment.generate_url_redirect_for_follower }

      before do
        sign_in(follower)
        url_redirect
      end

      # Inertia ships the page's meta tags as a prop, so the rendered <title> is readable here.
      # A partial-reload request gets the JSON page object instead of the prop hash, so read
      # whichever one this request produced.
      def page_title_meta_tag
        Array(inertia.props[:_inertia_meta]).find { |tag| tag[:head_key] == "title" }&.[](:inner_content) ||
          JSON.parse(response.body).dig("props", "_inertia_meta")&.find { |tag| tag["headKey"] == "title" }&.dig("innerContent")
      end

      it "has neither a product nor a purchase behind it" do
        expect(url_redirect.link).to be_nil
        expect(url_redirect.purchase).to be_nil
        expect(url_redirect.referenced_link).to be_nil
      end

      it "sends a poll to the expired page, which renders with the post's name as the title" do
        installment.mark_deleted!
        request.headers.merge!(polling_headers.merge("X-Inertia-Partial-Data" => "latest_media_locations"))

        get :download_page, params: { id: url_redirect.token }
        expect(response).to redirect_to(url_redirect_expired_page_path(url_redirect.token))

        # Follow the redirect the way the browser would, headers and all: an XHR keeps the
        # original request's headers when it follows one.
        get :expired, params: { id: url_redirect.token }

        expect(response).to be_successful
        expect_inertia.to render_component("UrlRedirects/Expired")
        expect(page_title_meta_tag).to eq("Chapter 12 - Access expired")
      end

      # A post can be published with no name at all — the app shows a truncated excerpt of its
      # message instead — so the title has to hold up when there is nothing to name either.
      it "renders the expired page for an unnamed post" do
        installment.update!(name: nil)
        installment.mark_deleted!

        get :expired, params: { id: url_redirect.token }

        expect(response).to be_successful
        expect(page_title_meta_tag).to eq("#{installment.displayed_name} - Access expired")
      end

      it "renders the rental-expired and membership-inactive pages too" do
        installment.mark_deleted!

        get :rental_expired_page, params: { id: url_redirect.token }
        expect(response).to be_successful
        expect(page_title_meta_tag).to eq("Chapter 12 - Your rental has expired")

        get :membership_inactive_page, params: { id: url_redirect.token }
        expect(response).to be_successful
        expect(page_title_meta_tag).to eq("Chapter 12 - Your membership is inactive")
      end
    end
  end

  describe "GET 'media_urls" do
    before do
      @product = create(:product)
      @audio = create(:listenable_audio)
      @video = create(:streamable_video)
      @product.product_files << @audio
      @product.product_files << @video
      @product.save!
      @purchase = create(:purchase, link: @product)
      @url_redirect = create(:url_redirect, link: @product, purchase: @purchase)
    end

    it "returns empty hash if the 'file_ids' parameter is blank" do
      get :media_urls, params: { id: @url_redirect.token, file_ids: [] }

      expect(response).to be_successful
      expect(response.parsed_body).to eq({})
    end

    it "returns the media urls for the given file ids" do
      freeze_time do
        get :media_urls, params: { id: @url_redirect.token, file_ids: [@audio.external_id, @video.external_id] }

        expect(response).to be_successful
        expect(response.parsed_body.count).to eq(2)
        expect(response.parsed_body[@audio.external_id]).to eq([@url_redirect.signed_location_for_file(@audio)])
        expect(response.parsed_body[@video.external_id]).to eq([@url_redirect.hls_playlist_or_smil_xml_path(@video), @url_redirect.signed_location_for_file(@video)])
      end
    end
  end

  describe "player routes after access has ended" do
    let(:product) { create(:product) }
    let(:video) { create(:streamable_video) }
    let(:purchase) { create(:purchase, link: product) }
    let!(:url_redirect) { create(:url_redirect, link: product, purchase:) }

    before { product.product_files << video }

    def request_media_urls
      get :media_urls, params: { id: url_redirect.token, file_ids: [video.external_id] }, format: :json
    end

    def request_smil
      get :smil, params: { id: url_redirect.token, product_file_id: video.external_id }
    end

    it "serves both routes while access is open" do
      request_media_urls
      expect(response).to be_successful
      expect(response.parsed_body).to have_key(video.external_id)

      expect { request_smil }.to change(ConsumptionEvent, :count).by(1)
      expect(response).to be_successful
    end

    {
      "a refund" => ->(purchase, _url_redirect) { purchase.update!(stripe_refunded: true) },
      "a chargeback" => ->(purchase, _url_redirect) { purchase.update!(chargeback_date: Time.current) },
      "revoked access" => ->(purchase, _url_redirect) { purchase.update!(is_access_revoked: true) },
    }.each do |reason, end_access|
      context "after #{reason}" do
        before { end_access.call(purchase, url_redirect) }

        it "does not return media urls" do
          request_media_urls

          expect(response).to have_http_status(:not_found)
          expect(response.body).not_to include("Signature")
        end

        it "does not return the manifest or log a watch event" do
          expect do
            expect { request_smil }.to raise_error(ActionController::RoutingError)
          end.not_to change(ConsumptionEvent, :count)
        end
      end
    end

    it "keeps serving after a chargeback was reversed" do
      purchase.update!(chargeback_date: Time.current, chargeback_reversed: true)

      request_media_urls

      expect(response).to be_successful
    end

    it "does not serve an expired rental" do
      purchase.update_column(:rental_expired, true)

      request_media_urls
      expect(response).to have_http_status(:not_found)

      expect { request_smil }.to raise_error(ActionController::RoutingError)
    end
  end

  describe "POST 'save_last_content_page'" do
    let(:product) { create(:product_with_pdf_file) }
    let(:purchase) { create(:purchase, link: product) }
    let!(:url_redirect) { create(:url_redirect, link: product, purchase:) }

    it "saves the last content page id for the purchase" do
      expect do
        post :save_last_content_page, params: { id: url_redirect.token, page_id: "page_123" }
      end.to change { purchase.reload.last_content_page_id }.from(nil).to("page_123")

      expect(response).to be_successful
      expect(response.parsed_body).to eq("success" => true)
    end

    it "updates an existing last content page id" do
      purchase.update!(last_content_page_id: "old_page")

      expect do
        post :save_last_content_page, params: { id: url_redirect.token, page_id: "new_page" }
      end.to change { purchase.reload.last_content_page_id }.from("old_page").to("new_page")

      expect(response).to be_successful
    end

    it "keeps every json_data key when the saved value grows past 255 characters" do
      purchase.update!(locale: "pt-BR", perceived_price_cents: 129_900, recommender_model_name: RecommendedProductsService::MODEL_SALES,
                       default_offer_code_id: 48_213_907, pre_discount_unit_price_cents: 149_900, custom_fee_per_thousand: 25,
                       card_country_source: "stripe")
      saved_json_data = purchase.reload.json_data

      post :save_last_content_page, params: { id: url_redirect.token, page_id: "Xq3fT9LmP2vRk8NwZ5bHcA==" }

      expect(response).to be_successful
      purchase.reload
      expect(purchase.read_attribute_before_type_cast(:json_data).length).to be > 255
      expect(purchase.json_data).to eq(saved_json_data.merge("last_content_page_id" => "Xq3fT9LmP2vRk8NwZ5bHcA=="))
    end

    it "rejects a page id that is too long or not a string and leaves the purchase unchanged" do
      purchase.update!(last_content_page_id: "Xq3fT9LmP2vRk8NwZ5bHcA==")
      stored_json_data = purchase.reload.read_attribute_before_type_cast(:json_data)

      [{ page_id: "p" * (UrlRedirectsController::MAX_CONTENT_PAGE_ID_LENGTH + 1) }, { page_id: { "nested" => "value" } }, { page_id: ["a", "b"] }].each do |page_params|
        post :save_last_content_page, params: { id: url_redirect.token, **page_params }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to eq("success" => false, "error" => "Invalid page")
        expect(purchase.reload.read_attribute_before_type_cast(:json_data)).to eq(stored_json_data)
      end
    end

    context "when there is no purchase" do
      let!(:url_redirect_without_purchase) { create(:url_redirect, link: product, purchase: nil) }

      it "returns an error" do
        post :save_last_content_page, params: { id: url_redirect_without_purchase.token, page_id: "page_123" }

        expect(response).to have_http_status(:unprocessable_entity)
        expect(response.parsed_body).to eq("success" => false, "error" => "Purchase not found")
      end
    end

    it "handles missing page_id parameter by setting nil" do
      purchase.update!(last_content_page_id: "existing_page")

      expect do
        post :save_last_content_page, params: { id: url_redirect.token }
      end.to change { purchase.reload.last_content_page_id }.from("existing_page").to(nil)

      expect(response).to be_successful
    end

    context "when access is revoked for purchase" do
      before do
        purchase.update!(is_access_revoked: true)
      end

      it "redirects to expired page" do
        post :save_last_content_page, params: { id: url_redirect.token, page_id: "page_123" }

        expect(response).to redirect_to(url_redirect_expired_page_path(id: url_redirect.token))
      end
    end

    context "when purchase is refunded" do
      before do
        purchase.update!(stripe_refunded: true)
      end

      it "raises an e404" do
        expect do
          post :save_last_content_page, params: { id: url_redirect.token, page_id: "page_123" }
        end.to raise_error(ActionController::RoutingError)
      end
    end

    context "with custom domain route", type: :request do
      let!(:custom_domain) { create(:custom_domain, user: product.user) }

      it "saves the last content page id via custom domain" do
        expect do
          post "/r/#{url_redirect.token}/save_last_content_page",
               params: { page_id: "page_123" },
               headers: { "HOST" => custom_domain.domain }
        end.to change { purchase.reload.last_content_page_id }.from(nil).to("page_123")

        expect(response).to be_successful
        expect(response.parsed_body).to eq("success" => true)
      end
    end
  end

  describe "GET cast_source" do
    let(:seller) { create(:named_seller) }
    let(:product) { create(:product, user: seller) }
    let!(:video) { create(:streamable_video, link: product) }
    let(:url_redirect) { create(:url_redirect, link: product, purchase: nil) }

    before { Feature.activate_user(:video_casting, seller) }

    it "answers a cast playlist URL with a token for a video that has an HLS rendition" do
      video.update!(is_transcoded_for_hls: true)

      get :cast_source, params: { id: url_redirect.token, product_file_id: video.external_id }

      expect(response).to be_successful
      expect(response.parsed_body["content_type"]).to eq("application/x-mpegurl")
      path = URI.parse(response.parsed_body["url"]).path
      expect(path).to match(%r{\A/cast/[^/]+/#{video.external_id}/index\.m3u8\z})
      token = path.split("/")[2]
      expect(UrlRedirect.find_by_cast_token(token)).to eq(url_redirect)
    end

    it "answers the signed file URL for a video with no HLS rendition" do
      get :cast_source, params: { id: url_redirect.token, product_file_id: video.external_id }

      expect(response).to be_successful
      expect(response.parsed_body["content_type"]).to eq("video/mp4")
      expect(response.parsed_body["url"]).to be_present
      expect(response.parsed_body["url"]).not_to include("/cast/")
    end

    it "answers 404 when the flag is off for the seller" do
      Feature.deactivate_user(:video_casting, seller)

      get :cast_source, params: { id: url_redirect.token, product_file_id: video.external_id }

      expect(response).to have_http_status(:not_found)
    end

    it "answers 404 for a file that cannot be streamed" do
      pdf = create(:product_file, link: product)

      get :cast_source, params: { id: url_redirect.token, product_file_id: pdf.external_id }

      expect(response).to have_http_status(:not_found)
    end

    it "goes through the same access checks as the page" do
      purchase = create(:purchase, link: product, is_access_revoked: true)
      url_redirect.update!(purchase:)

      get :cast_source, params: { id: url_redirect.token, product_file_id: video.external_id }

      expect(response).to redirect_to(url_redirect_expired_page_path(url_redirect.token))
    end
  end
end
