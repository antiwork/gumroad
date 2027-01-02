# frozen_string_literal: true

require "spec_helper"
require "shared_examples/paginated_api"

describe Api::Mobile::PurchasesController do
  before do
    @user = create(:user)
    @purchaser = create(:user)
    @app = create(:oauth_application, owner: @user)
    @params = {
      mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN,
      access_token: create("doorkeeper/access_token", application: @app, resource_owner_id: @purchaser.id, scopes: "mobile_api").token
    }
  end

  describe "unconfirmed account" do
    before do
      @purchaser.update_column(:confirmed_at, nil)
      @purchase = create(:purchase, purchaser: @purchaser)
    end

    it "refuses to list purchases" do
      get :index, params: @params

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to include(success: false)
      expect(response.parsed_body).not_to have_key(:products)
    end

    it "refuses to search purchases" do
      get :search, params: @params

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).not_to have_key(:purchases)
    end

    it "refuses to return, archive, unarchive or delete a purchase" do
      get :purchase_attributes, params: @params.merge(id: @purchase.external_id)
      expect(response).to have_http_status(:forbidden)

      post :archive, params: @params.merge(id: @purchase.external_id)
      expect(response).to have_http_status(:forbidden)

      post :unarchive, params: @params.merge(id: @purchase.external_id)
      expect(response).to have_http_status(:forbidden)

      delete :destroy, params: @params.merge(id: @purchase.external_id)
      expect(response).to have_http_status(:forbidden)

      expect(@purchase.reload).to have_attributes(is_archived: false, is_deleted_by_buyer: false)
    end

    it "serves the same purchases once the account is confirmed" do
      @purchaser.update_column(:confirmed_at, Time.current)

      get :index, params: @params

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body[:products].map { |p| p[:purchase_id] }).to eq([@purchase.external_id])
    end
  end

  describe "with a team member's brand token" do
    before do
      brand = create(:user)
      membership = create(:team_membership, user: @purchaser, seller: brand, role: TeamMembership::ROLE_ADMIN)
      @member_purchase = create(:purchase, purchaser: @purchaser)
      @brand_purchase = create(:purchase, purchaser: brand)
      @params[:access_token] = MobileAccountToken.issue!(application: @app, scopes: "mobile_api", expires_in: nil, resource_owner: brand, team_membership: membership).token
    end

    it "lists, searches and shows the member's own library" do
      get :index, params: @params
      expect(response.parsed_body).to include(success: true, user_id: @purchaser.external_id)
      expect(response.parsed_body[:products].map { |p| p[:purchase_id] }).to eq([@member_purchase.external_id])

      get :search, params: @params
      expect(response.parsed_body).to include(success: true, user_id: @purchaser.external_id)
      expect(response.parsed_body[:purchases].map { |p| p[:purchase_id] }).to eq([@member_purchase.external_id])

      get :purchase_attributes, params: @params.merge(id: @member_purchase.external_id)
      expect(response.parsed_body).to eq({ success: true, product: @member_purchase.json_data_for_mobile }.as_json)
    end

    it "refuses the brand's own purchases" do
      get :purchase_attributes, params: @params.merge(id: @brand_purchase.external_id)
      expect(response).to have_http_status(:not_found)

      post :archive, params: @params.merge(id: @brand_purchase.external_id)
      expect(response).to have_http_status(:not_found)

      expect(@brand_purchase.reload.is_archived).to eq(false)
    end

    it "refuses an unconfirmed member even though the brand is confirmed" do
      @purchaser.update_column(:confirmed_at, nil)

      get :index, params: @params

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).not_to have_key(:products)
    end
  end

  describe "GET index" do
    before do
      @mobile_friendly_pdf_product = create(:product, user: @user)
      create(:product_file, link_id: @mobile_friendly_pdf_product.id,
                            url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/23b2d41ac63a40b5afa1a99bf38a0982/original/nyt.pdf")
      @mobile_friendly_movie_product = create(:product, user: @user)
      create(:product_file, link_id: @mobile_friendly_movie_product.id, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/2/original/chapter2.mp4")
      @mobile_friendly_mp3_product = create(:product, user: @user)
      create(:product_file, link_id: @mobile_friendly_mp3_product.id, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/specs/magic.mp3")
      @subscription_product = create(:membership_product, subscription_duration: "monthly", user: @user)

      @mobile_zip_file_product = create(:product, user: @user)
      create(:product_file, link_id: @mobile_zip_file_product.id, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/specs/test.zip")
    end

    describe "successful response format" do
      it "returns product and file data" do
        product = create(:product, user: @user, name: "The Works of Edgar Gumstein", description: "A collection of works spanning 1984 — 1994")
        create(:product_file, link: product, description: "A song", url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/specs/magic.mp3")
        purchase = create(:purchase_with_balance, link: product, purchaser: @purchaser, seller: @user, is_rental: true)

        get :index, params: @params

        expect(response).to match_json_schema("api/mobile/purchases")
        expect(response.parsed_body).to include(success: true, user_id: @purchaser.external_id)
        expect(response.parsed_body[:products][0]).to include(name: "The Works of Edgar Gumstein",
                                                              description: "A collection of works spanning 1984 — 1994",
                                                              url_redirect_external_id: purchase.url_redirect.external_id,
                                                              url_redirect_token: purchase.url_redirect.token,
                                                              purchase_id: purchase.external_id,
                                                              has_rich_content: true,
                                                              purchase_email: purchase.email)
        expect(response.parsed_body[:products][0][:file_data][0]).to include(name_displayable: "magic", description: "A song")
      end
    end

    it "returns the product files in the correct order based on how they appear in the rich content" do
      product = create(:product, user: @user)
      page1_content = create(:product_rich_content, entity: product)
      page2_content = create(:product_rich_content, entity: product)

      file1 = create(:listenable_audio, display_name: "Summer times", link: product, position: 0)
      file2 = create(:product_file, display_name: "Extras", link: product, position: 1, created_at: 2.days.ago)
      file3 = create(:readable_document, display_name: "Tricks", link: product, position: 2)
      file4 = create(:streamable_video, display_name: "Watch: How do I make music?", link: product, position: 3, created_at: 1.day.ago)
      file5 = create(:listenable_audio, display_name: "Move on", link: product, position: 4, created_at: 3.days.ago)

      page1_content.update!(description: [
                              { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Page 1 content" }] },
                              { "type" => "image", "attrs" => { "src" => "https://example.com/album.jpg", "link" => nil } },
                              { "type" => "fileEmbed", "attrs" => { "id" => file2.external_id, "uid" => SecureRandom.uuid } },
                              { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "World" }] },
                              { "type" => "blockquote", "content" => [
                                { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Inside blockquote" }] },
                                { "type" => "fileEmbed", "attrs" => { "id" => file5.external_id, "uid" => SecureRandom.uuid } },
                              ] },
                              { "type" => "orderedList", "content" => [
                                { "type" => "listItem", "content" => [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Ordered list item 1" }] }] },
                                { "type" => "listItem", "content" => [
                                  { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Ordered list item 2" }] },
                                  { "type" => "fileEmbed", "attrs" => { "id" => file1.external_id, "uid" => SecureRandom.uuid } },
                                ] },
                                { "type" => "listItem", "content" => [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Ordered list item 3" }] }] },
                              ] },
                            ])
      page2_content.update!(description: [
                              { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Page 2 content" }] },
                              { "type" => "bulletList", "content" => [
                                { "type" => "listItem", "content" => [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Bullet list item 1" }] }] },
                                { "type" => "listItem", "content" => [
                                  { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Bullet list item 2" }] },
                                  { "type" => "fileEmbed", "attrs" => { "id" => file4.external_id, "uid" => SecureRandom.uuid } },
                                ] },
                                { "type" => "listItem", "content" => [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Bullet list item 3" }] }] },
                              ] },
                              { "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Lorem ipsum" }] },
                              { "type" => "fileEmbed", "attrs" => { "id" => file3.external_id, "uid" => SecureRandom.uuid } },
                            ])

      create(:purchase_with_balance, link: product, purchaser: @purchaser, seller: @user)

      get :index, params: @params

      expect(response.parsed_body["products"][0]["file_data"].map { _1["name_displayable"] }).to eq(["Extras", "Move on", "Summer times", "Watch: How do I make music?", "Tricks"])
    end

    it "includes thumbnail url if available" do
      product = create(:product, user: @user, name: "The Works of Edgar Gumstein", description: "A collection of works spanning 1984 — 1994")
      thumbnail = create(:thumbnail, product:)
      product.reload
      create(:purchase_with_balance, link: product, purchaser: @purchaser, seller: @user, is_rental: true)

      get :index, params: @params

      expect(response).to match_json_schema("api/mobile/purchases")
      expect(response.parsed_body[:products][0][:thumbnail_url]).to eq(thumbnail.url)
    end

    it "falls back to asset preview for thumbnail url when no thumbnail exists" do
      product = create(:product, user: @user)
      asset_preview = create(:asset_preview, link: product)
      create(:purchase_with_balance, link: product, purchaser: @purchaser, seller: @user)

      get :index, params: @params

      expect(response.parsed_body[:products][0][:thumbnail_url]).to eq(asset_preview.url)
    end

    # The expectation re-renders json_data_for_mobile after the request, and the payload
    # carries updated_at. Since prices touch their link (#6573), a write during setup or
    # the request can move it — freeze the whole example so every read agrees.
    it "displays subscription products", :freeze_time do
      # Alive Subscription
      subscription = create(:subscription, link: @subscription_product, user: @purchaser)
      subscription_purchase = create(:purchase, link: @subscription_product,
                                                subscription:,
                                                is_original_subscription_purchase: true,
                                                purchaser: @purchaser)
      create(:url_redirect, purchase: subscription_purchase)
      # Dead Subscription
      dead_sub_link = create(:membership_product, subscription_duration: "yearly", user: @user)
      dead_subscription = create(:subscription, link: dead_sub_link, user: @purchaser)
      dead_subscription_purchase = create(:purchase, link: dead_sub_link,
                                                     subscription: dead_subscription,
                                                     is_original_subscription_purchase: true,
                                                     purchaser: @purchaser)
      create(:url_redirect, purchase: dead_subscription_purchase)
      dead_subscription.cancel_effective_immediately!

      # Both subscriptions should appear in the response

      get :index, params: @params
      expect(response.parsed_body).to include({ success: true,
                                                products: [dead_subscription_purchase.json_data_for_mobile, subscription_purchase.json_data_for_mobile],
                                                user_id: @purchaser.external_id }.as_json(api_scopes: ["mobile_api"]))
    end

    it "does not return unsuccessful purchases" do
      created_at_minute_advance = 0
      purchases = [@mobile_friendly_pdf_product, @mobile_friendly_movie_product, @mobile_zip_file_product, @mobile_friendly_mp3_product].map do |product|
        created_at_minute_advance += 10
        purchase = create(:purchase_with_balance, link: product, purchaser: @purchaser, seller: @user)
        purchase.update_attribute("created_at", created_at_minute_advance.minutes.from_now)
        purchase
      end

      purchases.first.update_attribute(:stripe_refunded, true)
      purchases.last.update_attribute(:chargeback_date, Time.current)

      get :index, params: @params

      expect(response.parsed_body).to include({
        success: true,
        products: purchases[1..2].sort_by { -_1.id }.map { |purchase| purchase.json_data_for_mobile },
        user_id: @purchaser.external_id
      }.as_json(api_scopes: ["mobile_api"]))
    end

    it "does not return purchases that are expired rentals" do
      @mobile_friendly_movie_product.update!(rental_price_cents: 0)
      purchase = create(:purchase_with_balance, link: @mobile_friendly_movie_product, purchaser: @purchaser, seller: @user, is_rental: true)
      purchase.url_redirect.update!(is_rental: true, rental_first_viewed_at: 10.days.ago)
      ExpireRentalPurchasesWorker.new.perform

      get :index, params: @params

      expect(response.parsed_body).to include({
        success: true,
        products: [],
        user_id: @purchaser.external_id
      }.as_json(api_scopes: ["mobile_api"]))
    end

    it "does not include purchases that are deleted by the buyer" do
      create(:purchase_with_balance, link: @mobile_friendly_movie_product, purchaser: @purchaser, seller: @user, is_deleted_by_buyer: true)

      get :index, params: @params

      expect(response.parsed_body).to include({
        success: true,
        products: [],
        user_id: @purchaser.external_id
      }.as_json(api_scopes: ["mobile_api"]))
    end

    it "leaves out purchases whose access the seller revoked, as the web library does" do
      purchase = create(:purchase_with_balance, link: @mobile_friendly_movie_product, purchaser: @purchaser, seller: @user)
      create(:purchase_with_balance, link: @mobile_friendly_pdf_product, purchaser: @purchaser, seller: @user, is_access_revoked: true)

      get :index, params: @params

      expect(response.parsed_body[:products].pluck(:purchase_id)).to eq([purchase.external_id])
      expect(@purchaser.purchases.visible_in_library).to eq([purchase])
    end

    it "returns purchases that are archived" do
      @mobile_friendly_movie_product.update!(rental_price_cents: 0)
      archived_purchase = create(:purchase_with_balance, link: @mobile_friendly_movie_product, purchaser: @purchaser, seller: @user,
                                                         is_rental: true, is_archived: true)

      get :index, params: @params

      expect(response.parsed_body).to include({
        success: true,
        products: [archived_purchase.json_data_for_mobile],
        user_id: @purchaser.external_id
      }.as_json(api_scopes: ["mobile_api"]))
    end

    it "does not accept tokens without the mobile_api scope" do
      [@mobile_friendly_pdf_product, @mobile_friendly_movie_product, @mobile_zip_file_product, @mobile_friendly_mp3_product].map do |product|
        create(:purchase_with_balance, link: product, purchaser: @purchaser, seller: @user)
      end
      token = create("doorkeeper/access_token", application: @app, resource_owner_id: @purchaser.id, scopes: "edit_products")

      get :index, params: { mobile_token: Api::Mobile::BaseController::MOBILE_TOKEN, access_token: token.token }

      expect(response.code).to eq("403")
      expect(response.body).to be_blank
    end

    it "returns pagination metadata" do
      create(:purchase_with_balance, link: @mobile_friendly_pdf_product, purchaser: @purchaser, seller: @user)

      get :index, params: @params

      expect(response.parsed_body["meta"]["pagination"].keys).to match_array(%w[count items last next page pages prev])
    end

    it "applies default pagination when no pagination params are provided" do
      products = create_list(:product, 3, user: @user)
      products.each do |product|
        create(:purchase, link: product, purchaser: @purchaser)
      end

      get :index, params: @params

      expect(response.parsed_body[:success]).to be true
      expect(response.parsed_body[:products].size).to eq(3)
    end

    describe "show all products" do
      it "displays products without files in the api" do
        created_at_minute_advance = 0
        fileless_product = create(:physical_product, name: "physical product", user: @user)
        purchases = [@mobile_friendly_pdf_product, @mobile_friendly_movie_product, @mobile_zip_file_product, fileless_product].map do |product|
          created_at_minute_advance += 10
          purchase = if product.is_physical
            create(:physical_purchase, link: product, purchaser: @purchaser, seller: @user)
          else
            create(:purchase, link: product, purchaser: @purchaser, seller: @user)
          end
          purchase.update_attribute("created_at", created_at_minute_advance.minutes.from_now)
          purchase
        end

        get :index, params: @params

        expect(response.parsed_body).to include({ success: true,
                                                  products: purchases.sort_by { -_1.id }
                                                            .map { |purchase| purchase.json_data_for_mobile }.compact,
                                                  user_id: @purchaser.external_id }.as_json(api_scopes: ["mobile_api"]))
      end

      it "includes mobile unfriendly products" do
        created_at_minute_advance = 0
        fileless_product = create(:physical_product, name: "not mobile_friendly", user: @user)
        purchases = [@mobile_friendly_pdf_product, @mobile_friendly_movie_product, @mobile_zip_file_product, fileless_product].map do |product|
          created_at_minute_advance += 10
          purchase = if product.is_physical
            create(:physical_purchase, link: product, purchaser: @purchaser, seller: @user)
          else
            create(:purchase, link: product, purchaser: @purchaser, seller: @user)
          end
          purchase.update_attribute("created_at", created_at_minute_advance.minutes.from_now)
          purchase
        end

        get :index, params: @params

        expect(response.parsed_body).to include({ success: true,
                                                  products: purchases.sort_by { -_1.id }.map(&:json_data_for_mobile).compact,
                                                  user_id: @purchaser.external_id }.as_json(api_scopes: ["mobile_api"]))
      end

      it "includes preorder products", :vcr do
        created_at_minute_advance = 0
        purchases = [@mobile_friendly_pdf_product, @mobile_friendly_movie_product, @mobile_zip_file_product].map do |product|
          created_at_minute_advance += 10
          purchase = create(:purchase_with_balance, link: product, purchaser: @purchaser, seller: @user)
          purchase.update_attribute("created_at", created_at_minute_advance.minutes.from_now)
          purchase
        end
        product = create(:product, price_cents: 600, is_in_preorder_state: true, name: "preorder link")
        create(:product_file, link_id: product.id, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/specs/preorder.zip")
        preorder_link = create(:preorder_link, link: product, release_at: 2.days.from_now)
        good_card = build(:chargeable)
        authorization_purchase = create(:purchase,
                                        link: preorder_link.link,
                                        chargeable: good_card,
                                        purchase_state: "in_progress",
                                        is_preorder_authorization: true,
                                        created_at: 50.minutes.from_now,
                                        purchaser: @purchaser)
        preorder = preorder_link.build_preorder(authorization_purchase)
        preorder.authorize!
        preorder.mark_authorization_successful!
        purchases << authorization_purchase

        get :index, params: @params

        expect(response.parsed_body).to include({ success: true,
                                                  products: purchases.sort_by { -_1.id }
                                                       .map { |purchase| purchase.json_data_for_mobile }.compact,
                                                  user_id: @purchaser.external_id }.as_json(api_scopes: ["mobile_api"]))
      end

      it "paginates results when pagination params are given" do
        created_at_minute_advance = 0
        purchases = [@mobile_friendly_pdf_product, @mobile_friendly_movie_product, @mobile_zip_file_product].map do |product|
          create(:purchase_with_balance, link: product, purchaser: @purchaser, seller: @user,
                                         created_at: (created_at_minute_advance += 10).minutes.from_now)
        end

        get :index, params: @params.merge(page: 1, per_page: 2)

        expect(response.parsed_body).to include({ success: true,
                                                  products: purchases.sort_by { -_1.id }.map(&:json_data_for_mobile).compact.first(2),
                                                  user_id: @purchaser.external_id }.as_json(api_scopes: ["mobile_api"]))
      end
    end
  end

  describe "an order received as a gift" do
    let!(:purchase) { create(:purchase, :gift_receiver, purchaser: @purchaser) }

    it "opens from the library" do
      get :index, params: @params
      expect(response.parsed_body[:products].pluck(:purchase_id)).to eq([purchase.external_id])

      get :purchase_attributes, params: @params.merge(id: purchase.external_id)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({ success: true, product: purchase.json_data_for_mobile }.as_json)
    end

    it "can be archived, unarchived and deleted" do
      post :archive, params: @params.merge(id: purchase.external_id)
      expect(response).to have_http_status(:ok)
      expect(purchase.reload.is_archived).to eq(true)

      post :unarchive, params: @params.merge(id: purchase.external_id)
      expect(response).to have_http_status(:ok)
      expect(purchase.reload.is_archived).to eq(false)

      delete :destroy, params: @params.merge(id: purchase.external_id)
      expect(response).to have_http_status(:ok)
      expect(purchase.reload.is_deleted_by_buyer).to eq(true)
    end

    it "is refused after the sender's payment is refunded" do
      purchase.update!(stripe_refunded: true)

      get :purchase_attributes, params: @params.merge(id: purchase.external_id)
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST archive" do
    it "archives a product" do
      purchase = create(:purchase_with_balance, purchaser: @purchaser)

      post :archive, params: @params.merge(id: purchase.external_id)

      expect(response.parsed_body).to eq({ success: true, product: purchase.reload.json_data_for_mobile }.as_json)
      expect(purchase.reload.is_archived).to eq(true)
    end

    it "archives a refunded subscription" do
      subscription = create(:subscription, original_purchase: create(:refunded_purchase, purchaser: @purchaser))
      purchase = subscription.original_purchase

      post :archive, params: @params.merge(id: purchase.external_id)

      expect(response.parsed_body).to eq({ success: true, product: purchase.reload.json_data_for_mobile }.as_json)
      expect(purchase.reload.is_archived).to eq(true)
    end

    it "does not archive an unsuccessful purchase" do
      purchase = create(:purchase, purchaser: @purchaser, purchase_state: "failed")

      post :archive, params: @params.merge(id: purchase.external_id)

      expect(response.parsed_body).to eq({ success: false, message: "Could not find purchase" }.as_json)
      expect(purchase.reload.is_archived).to eq false
    end

    describe "subscription purchases" do
      let(:purchase) { create(:membership_purchase, purchaser: @purchaser) }

      it "archives a live subscription purchase" do
        post :archive, params: @params.merge(id: purchase.external_id)

        expect(response.parsed_body).to eq({ success: true, product: purchase.reload.json_data_for_mobile }.as_json)
        expect(purchase.reload.is_archived).to eq true
      end

      it "archives a lapsed subscription purchase" do
        purchase.subscription.update!(cancelled_at: 1.day.ago)

        post :archive, params: @params.merge(id: purchase.external_id)

        expect(response.parsed_body).to eq({ success: true, product: purchase.reload.json_data_for_mobile }.as_json)
        expect(purchase.reload.is_archived).to eq true
      end
    end

    context "when the purchase doesn't belong to the purchaser" do
      it "returns a 404 response" do
        purchase = create(:purchase_with_balance, purchaser: create(:user))
        post :archive, params: @params.merge(id: purchase.external_id)

        expect(response).to have_http_status :not_found
        expect(response.parsed_body).to eq({ success: false, message: "Could not find purchase" }.as_json)
      end
    end
  end

  describe "POST unarchive" do
    it "unarchives an archived product" do
      purchase = create(:purchase_with_balance, purchaser: @purchaser)
      purchase.is_archived = true
      purchase.save!

      post :unarchive, params: @params.merge(id: purchase.external_id)

      expect(response.parsed_body).to eq({ success: true, product: purchase.reload.json_data_for_mobile }.as_json)
      expect(purchase.reload.is_archived).to eq(false)
    end

    it "unarchives a refunded subscription" do
      subscription = create(:subscription, original_purchase: create(:refunded_purchase, purchaser: @purchaser, is_archived: true))
      purchase = subscription.original_purchase

      post :unarchive, params: @params.merge(id: purchase.external_id)

      expect(response.parsed_body).to eq({ success: true, product: purchase.reload.json_data_for_mobile }.as_json)
      expect(purchase.reload.is_archived).to eq(false)
    end

    it "does not unarchive an unsuccessful purchase" do
      purchase = create(:purchase, purchaser: @purchaser, purchase_state: "failed", is_archived: true)

      post :unarchive, params: @params.merge(id: purchase.external_id)

      expect(response.parsed_body).to eq({ success: false, message: "Could not find purchase" }.as_json)
      expect(purchase.reload.is_archived).to eq true
    end

    describe "subscription purchases" do
      let(:purchase) { create(:membership_purchase, purchaser: @purchaser, is_archived: true) }

      it "archives a live subscription purchase" do
        post :unarchive, params: @params.merge(id: purchase.external_id)

        expect(response.parsed_body).to eq({ success: true, product: purchase.reload.json_data_for_mobile }.as_json)
        expect(purchase.reload.is_archived).to eq false
      end

      it "archives a lapsed subscription purchase" do
        purchase.subscription.update!(cancelled_at: 1.day.ago)

        post :unarchive, params: @params.merge(id: purchase.external_id)

        expect(response.parsed_body).to eq({ success: true, product: purchase.reload.json_data_for_mobile }.as_json)
        expect(purchase.reload.is_archived).to eq false
      end
    end

    context "when the purchase doesn't belong to the purchaser" do
      it "returns a 404 response" do
        purchase = create(:purchase_with_balance, purchaser: create(:user))
        post :unarchive, params: @params.merge(id: purchase.external_id)

        expect(response).to have_http_status :not_found
        expect(response.parsed_body).to eq({ success: false, message: "Could not find purchase" }.as_json)
      end
    end
  end

  describe "DELETE destroy" do
    it "marks a purchase as deleted by buyer" do
      purchase = create(:purchase_with_balance, purchaser: @purchaser)

      delete :destroy, params: @params.merge(id: purchase.external_id)

      expect(response.parsed_body).to eq({ success: true, product: purchase.reload.json_data_for_mobile }.as_json)
      expect(purchase.reload.is_deleted_by_buyer).to eq(true)
    end

    it "returns 404 for a purchase that doesn't belong to the purchaser" do
      purchase = create(:purchase_with_balance, purchaser: create(:user))

      delete :destroy, params: @params.merge(id: purchase.external_id)

      expect(response).to have_http_status :not_found
      expect(response.parsed_body).to eq({ success: false, message: "Could not find purchase" }.as_json)
    end
  end

  describe "purchase_attributes" do
    it "returns details for a successful product" do
      purchase = create(:purchase, purchaser: @purchaser)

      get :purchase_attributes, params: @params.merge(id: purchase.external_id)

      expect(response.parsed_body).to eq({ success: true, product: purchase.json_data_for_mobile }.as_json)
    end

    it "does not return details for an unsuccessful product" do
      purchase = create(:purchase, purchaser: @purchaser, purchase_state: "failed")

      get :purchase_attributes, params: @params.merge(id: purchase.external_id)

      expect(response.parsed_body).to eq({ success: false, message: "Could not find purchase" }.as_json)
    end

    describe "subscription purchases" do
      let(:purchase) { create(:membership_purchase, purchaser: @purchaser) }

      it "returns details for a live subscription purchase" do
        get :purchase_attributes, params: @params.merge(id: purchase.external_id)

        expect(response.parsed_body).to eq({ success: true, product: purchase.reload.json_data_for_mobile }.as_json)
      end

      it "returns details for a lapsed subscription purchase" do
        purchase.subscription.update!(cancelled_at: 1.day.ago)

        get :purchase_attributes, params: @params.merge(id: purchase.external_id)

        expect(response.parsed_body).to eq({ success: true, product: purchase.reload.json_data_for_mobile }.as_json)
      end
    end

    context "when the purchase doesn't belong to the purchaser" do
      it "returns a 404 response" do
        purchase = create(:purchase_with_balance, purchaser: create(:user))
        get :purchase_attributes, params: @params.merge(id: purchase.external_id)

        expect(response).to have_http_status :not_found
        expect(response.parsed_body).to eq({ success: false, message: "Could not find purchase" }.as_json)
      end
    end
  end

  describe "GET search" do
    it "returns purchases for a given user" do
      purchase_1 = create(:purchase, purchaser: @purchaser)
      purchase_2 = create(:purchase, purchaser: @purchaser)
      create(:purchase)

      get :search, params: @params

      expect(response).to match_json_schema("api/mobile/purchases")

      expect(response.parsed_body[:purchases][1][:purchase_id]).to eq(purchase_1.external_id)
      expect(response.parsed_body[:purchases][0][:purchase_id]).to eq(purchase_2.external_id)
    end

    it "returns aggregation based on sellers" do
      seller_1 = create(:named_user)
      seller_2 = create(:named_user)
      create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_1))
      create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_2))
      create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_2))

      get :search, params: @params

      expect(response).to match_json_schema("api/mobile/purchases")

      expect(response.parsed_body).to include(success: true, user_id: @purchaser.external_id)
      expect(response.parsed_body[:sellers]).to match_array([
                                                              { purchases_count: 1, id: seller_1.external_id, name: seller_1.name },
                                                              { purchases_count: 2, id: seller_2.external_id, name: seller_2.name }
                                                            ])
    end

    it "builds only the sellers on the returned page, with their counts across the whole result" do
      seller_1 = create(:named_user)
      seller_2 = create(:named_user)
      create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_1), created_at: 3.days.ago)
      create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_1), created_at: 2.days.ago)
      create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_2), created_at: 1.day.ago)

      get :search, params: @params.merge(items: 1)

      expect(response.parsed_body[:purchases].size).to eq(1)
      expect(response.parsed_body[:sellers]).to match_array([{ id: seller_2.external_id, name: seller_2.name, purchases_count: 1 }])

      get :search, params: @params.merge(items: 1, page: 2)

      expect(response.parsed_body[:sellers]).to match_array([{ id: seller_1.external_id, name: seller_1.name, purchases_count: 2 }])
    end

    it "returns a page that includes a purchase carrying a Sku" do
      product = create(:product)
      create(:product_file, link: product)
      sku = create(:sku, link: product)
      create(:url_redirect, link: product, purchase: create(:purchase, purchaser: @purchaser, link: product, variant_attributes: [sku]))

      get :search, params: @params

      expect(response).to be_successful
      expect(response.parsed_body[:purchases].size).to eq(1)
    end

    it "caps the page size at MAX_SEARCH_RESULTS_SIZE" do
      stub_const("Api::Mobile::PurchasesController::MAX_SEARCH_RESULTS_SIZE", 2)
      create_list(:purchase, 3, purchaser: @purchaser)

      get :search, params: @params.merge(items: 1000)

      expect(response.parsed_body[:purchases].size).to eq(2)
      expect(response.parsed_body[:meta][:pagination][:items]).to eq(2)
    end

    it "does not run file queries per row" do
      products = Array.new(2) { create(:product) }
      products.each { |product| create(:product_file, link: product) }
      count_file_queries = lambda do
        queries = []
        counter = ->(*, payload) { queries << payload[:sql] if payload[:sql].to_s.start_with?("SELECT") && payload[:sql].include?("FROM `product_files`") }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get :search, params: @params }
        queries.size
      end
      products.each { |product| create(:url_redirect, link: product, purchase: create(:purchase, purchaser: @purchaser, link: product)) }
      baseline = count_file_queries.call

      4.times do
        product = create(:product)
        create(:product_file, link: product)
        create(:url_redirect, link: product, purchase: create(:purchase, purchaser: @purchaser, link: product))
      end

      expect(count_file_queries.call).to eq(baseline)
      expect(response.parsed_body[:purchases].size).to eq(6)
      expect(response.parsed_body[:purchases].map { _1[:file_data].size }).to all(eq(1))
    end

    it "does not run download grant queries per row" do
      create_purchase_with_stream_only_file = lambda do
        product = create(:product)
        file = create(:streamable_video, stream_only: true, link: product)
        url_redirect = create(:url_redirect, link: product, purchase: create(:purchase, purchaser: @purchaser, link: product))
        create(:product_file_download_grant, url_redirect:, product_file: file)
      end
      count_grant_queries = lambda do
        queries = []
        counter = ->(*, payload) { queries << payload[:sql] if payload[:sql].to_s.include?("product_file_download_grants") }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get :search, params: @params }
        queries.size
      end
      2.times { create_purchase_with_stream_only_file.call }
      baseline = count_grant_queries.call
      expect(baseline).to be <= 2

      2.times { create_purchase_with_stream_only_file.call }

      expect(count_grant_queries.call).to eq(baseline)
      expect(response.parsed_body[:purchases].size).to eq(4)
      expect(response.parsed_body[:purchases].map { _1[:file_data].first[:download_url] }).to all(be_present)
    end

    it "does not run thumbnail Active Storage queries per row" do
      count_thumbnail_storage_queries = lambda do
        queries = []
        counter = lambda do |*, payload|
          sql = payload[:sql].to_s
          queries << sql if sql.start_with?("SELECT") && sql.match?(/FROM `active_storage_(attachments|blobs|variant_records)`/)
        end
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get :search, params: @params }
        queries.size
      end

      products = Array.new(2) { create(:product) }
      products.each do |product|
        thumbnail = create(:thumbnail, product:)
        thumbnail.url # create the variant record once, so the request only reads
        create(:url_redirect, link: product, purchase: create(:purchase, purchaser: @purchaser, link: product))
      end
      baseline = count_thumbnail_storage_queries.call
      expect(response.parsed_body[:purchases].map { _1[:thumbnail_url] }).to all(be_present)

      4.times do
        product = create(:product)
        thumbnail = create(:thumbnail, product:)
        thumbnail.url
        create(:url_redirect, link: product, purchase: create(:purchase, purchaser: @purchaser, link: product))
      end

      expect(count_thumbnail_storage_queries.call).to eq(baseline)
      expect(response.parsed_body[:purchases].size).to eq(6)
      expect(response.parsed_body[:purchases].map { _1[:thumbnail_url] }).to all(be_present)
    end

    describe "filter by seller" do
      it "returns purchases for a given user and seller" do
        seller_1 = create(:named_user)
        seller_2 = create(:named_user)
        purchase_1 = create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_1))
        create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_2))
        create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_2))

        get :search, params: @params.merge(seller: seller_1.external_id)

        expect(response).to match_json_schema("api/mobile/purchases")
        expect(response.parsed_body).to include(success: true, user_id: @purchaser.external_id)
        expect(response.parsed_body[:purchases].size).to eq(1)
        expect(response.parsed_body[:purchases][0][:purchase_id]).to eq(purchase_1.external_id)
        expect(response.parsed_body[:sellers]).to match_array([{ purchases_count: 1, id: seller_1.external_id, name: seller_1.name }])

        # Can filter by multiple sellers
        get :search, params: @params.merge(seller: [seller_1.external_id, seller_2.external_id])

        expect(response).to match_json_schema("api/mobile/purchases")
        expect(response.parsed_body[:purchases].size).to eq(3)
      end

      it "returns no purchases when the seller external id does not match a user" do
        seller = create(:named_user)
        create(:free_purchase, purchaser: @purchaser, seller:, link: create(:product, user: seller, price_cents: 0))

        get :search, params: @params.merge(seller: "does-not-exist")

        expect(response).to match_json_schema("api/mobile/purchases")
        expect(response.parsed_body).to include(success: true)
        expect(response.parsed_body[:purchases]).to be_empty
        expect(response.parsed_body[:sellers]).to be_empty
      end

      it "filters on concrete seller ids instead of nesting a users subquery" do
        # The seller filter has to resolve external ids in its own query. When
        # the ids are nested as a subquery, MySQL plans the purchases lookup
        # seller-first and reads the seller's whole sales history before
        # filtering down to this buyer, which is slow enough on a large seller
        # to exhaust the request timeout. Passing concrete ids lets the
        # optimizer start from the buyer's own purchases instead.
        seller = create(:named_user)
        other_seller = create(:named_user)
        create(:free_purchase, purchaser: @purchaser, seller:, link: create(:product, user: seller, price_cents: 0))
        create(:free_purchase, purchaser: @purchaser, seller: other_seller, link: create(:product, user: other_seller, price_cents: 0))

        queries = []
        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*args|
          payload = ActiveSupport::Notifications::Event.new(*args).payload
          queries << payload[:sql].to_s if payload[:sql].to_s.include?("`purchases`")
        end
        begin
          get :search, params: @params.merge(seller: seller.external_id)
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end

        expect(response.parsed_body[:purchases].size).to eq(1)
        purchase_queries = queries.select { |sql| sql.include?("seller_id") }
        expect(purchase_queries).to be_present
        expect(purchase_queries.none? { |sql| sql.include?("SELECT `users`.`id` FROM `users`") }).to be(true)
      end
    end

    describe "filter by archived" do
      it "returns archived purchases for a given user" do
        seller_1 = create(:named_user)
        seller_2 = create(:named_user)
        purchase_1 = create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_1), is_archived: true)
        purchase_2 = create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_2))
        purchase_3 = create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_2))

        get :search, params: @params.merge(archived: "true")

        expect(response).to match_json_schema("api/mobile/purchases")
        expect(response.parsed_body).to include(success: true, user_id: @purchaser.external_id)
        expect(response.parsed_body[:purchases].size).to eq(1)
        expect(response.parsed_body[:purchases][0][:purchase_id]).to eq(purchase_1.external_id)

        get :search, params: @params.merge(archived: "false")

        expect(response).to match_json_schema("api/mobile/purchases")
        expect(response.parsed_body).to include(success: true, user_id: @purchaser.external_id)
        expect(response.parsed_body[:purchases].size).to eq(2)
        expect(response.parsed_body[:purchases][0][:purchase_id]).to eq(purchase_3.external_id)
        expect(response.parsed_body[:purchases][1][:purchase_id]).to eq(purchase_2.external_id)
      end
    end

    describe "filter by purchase_ids" do
      it "returns purchases for the specified purchase IDs" do
        purchase_1 = create(:purchase, purchaser: @purchaser, link: create(:product, user: create(:named_user)))
        purchase_2 = create(:purchase, purchaser: @purchaser, link: create(:product, user: create(:named_user)))
        create(:purchase, purchaser: @purchaser, link: create(:product, user: create(:named_user)))

        get :search, params: @params.merge(purchase_ids: [ObfuscateIds.encrypt(purchase_1.id), ObfuscateIds.encrypt(purchase_2.id)])

        expect(response).to match_json_schema("api/mobile/purchases")
        expect(response.parsed_body[:purchases].size).to eq(2)
        expect(response.parsed_body[:purchases].pluck(:purchase_id)).to match_array([purchase_1.external_id, purchase_2.external_id])
      end

      it "returns no purchases when all purchase IDs are invalid" do
        create(:purchase, purchaser: @purchaser, link: create(:product, user: create(:named_user)))

        get :search, params: @params.merge(purchase_ids: ["invalid_id_1", "invalid_id_2"])

        expect(response).to match_json_schema("api/mobile/purchases")
        expect(response.parsed_body[:purchases]).to be_empty
      end

      it "returns purchases for a single purchase ID" do
        purchase_1 = create(:purchase, purchaser: @purchaser, link: create(:product, user: create(:named_user)))
        create(:purchase, purchaser: @purchaser, link: create(:product, user: create(:named_user)))

        get :search, params: @params.merge(purchase_ids: ObfuscateIds.encrypt(purchase_1.id))

        expect(response).to match_json_schema("api/mobile/purchases")
        expect(response.parsed_body[:purchases].size).to eq(1)
        expect(response.parsed_body[:purchases][0][:purchase_id]).to eq(purchase_1.external_id)
      end
    end

    it "returns correct pagination count when purchases have multiple url redirects" do
      seller = create(:named_user, name: "Duplicated Seller")
      create(:purchase, purchaser: @purchaser, seller: seller, link: create(:product, user: seller))
      create(:purchase, purchaser: @purchaser, seller: seller, link: create(:product, user: seller))
      newest_purchase = create(:purchase, purchaser: @purchaser, seller: seller, link: create(:product, user: seller))
      create_list(:url_redirect, 5, purchase: newest_purchase)

      get :search, params: @params.merge(items: 3, q: "Duplicated")

      expect(response.parsed_body[:purchases].size).to eq(3)
      expect(response.parsed_body[:meta][:pagination][:count]).to eq(3)
    end

    it "excludes purchases deleted by buyer" do
      purchase = create(:purchase, purchaser: @purchaser)
      create(:purchase, purchaser: @purchaser, is_deleted_by_buyer: true)

      get :search, params: @params

      expect(response.parsed_body[:purchases].size).to eq(1)
      expect(response.parsed_body[:purchases][0][:purchase_id]).to eq(purchase.external_id)
    end

    it "excludes expired rental purchases" do
      purchase = create(:purchase, purchaser: @purchaser)
      rental_purchase = create(:purchase, purchaser: @purchaser)
      rental_purchase.update_columns(rental_expired: true)

      get :search, params: @params

      expect(response.parsed_body[:purchases].size).to eq(1)
      expect(response.parsed_body[:purchases][0][:purchase_id]).to eq(purchase.external_id)
    end

    describe "query by product details" do
      it "returns purchases matching product name or seller name" do
        seller_1 = create(:named_user, name: "Daniel")
        seller_2 = create(:named_user, name: "Julia")
        purchase_1 = create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_1, name: "Profit & Loss"))
        create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_2))

        get :search, params: @params.merge(q: "daniel")
        expect(response).to match_json_schema("api/mobile/purchases")
        expect(response.parsed_body).to include(success: true, user_id: @purchaser.external_id)
        expect(response.parsed_body[:purchases].size).to eq(1)
        expect(response.parsed_body[:purchases][0][:purchase_id]).to eq(purchase_1.external_id)

        get :search, params: @params.merge(q: "profit")
        expect(response.parsed_body[:purchases].size).to eq(1)
        expect(response.parsed_body[:purchases][0][:purchase_id]).to eq(purchase_1.external_id)

        get :search, params: @params.merge(q: "julia")
        expect(response.parsed_body[:purchases].size).to eq(1)
      end

      it "does not issue per-row queries for sellers and products when filtering by q" do
        seller_1 = create(:named_user, name: "EagerSeller")
        seller_2 = create(:named_user, name: "EagerSeller")
        create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_1, name: "Product A"))
        create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_2, name: "Product B"))
        create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_1, name: "Product C"))

        seller_ids = [seller_1.id, seller_2.id]
        per_row_queries = []
        counter = lambda do |*, payload|
          sql = payload[:sql].to_s
          next unless sql.start_with?("SELECT")
          next unless sql.match?(/LIMIT\s+1\z/)
          next unless (sql.include?("`users`") && seller_ids.any? { |id| sql.include?("`id` = #{id} ") }) ||
                      sql.include?("`links`")

          per_row_queries << sql
        end

        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
          get :search, params: @params.merge(q: "EagerSeller")
        end

        expect(response.parsed_body[:success]).to be true
        expect(response.parsed_body[:purchases].size).to eq(3)
        expect(per_row_queries).to be_empty,
                                   "Expected zero per-row SELECTs for sellers/products, got:\n#{per_row_queries.join("\n")}"
      end
    end

    it "does not issue per-row queries for product reviews" do
      product = create(:product, user: @user)
      create_list(:purchase, 3, :with_review, purchaser: @purchaser, seller: @user, link: product)

      per_row_review_queries = []
      counter = lambda do |*, payload|
        sql = payload[:sql].to_s
        next unless sql.start_with?("SELECT")
        next unless sql.include?("`product_reviews`")
        next unless sql.match?(/LIMIT\s+1\z/)

        per_row_review_queries << sql
      end

      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        get :search, params: @params
      end

      expect(response.parsed_body[:success]).to be true
      expect(response.parsed_body[:purchases].size).to eq(3)
      expect(response.parsed_body[:purchases]).to all(include(product_rating: 5))
      expect(per_row_review_queries).to be_empty,
                                        "Expected zero per-row SELECTs for product reviews, got:\n#{per_row_review_queries.join("\n")}"
    end

    it "does not issue per-row queries for product creator avatars" do
      seller_1 = create(:named_user, :with_avatar)
      seller_2 = create(:named_user, :with_avatar)
      seller_3 = create(:named_user, :with_avatar)
      create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_1))
      create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_2))
      create(:purchase, purchaser: @purchaser, link: create(:product, user: seller_3))

      per_row_avatar_queries = []
      counter = lambda do |*, payload|
        sql = payload[:sql].to_s
        next unless sql.start_with?("SELECT")
        next unless sql.include?("`active_storage_attachments`")
        next unless sql.include?("'avatar'")
        next unless sql.match?(/LIMIT\s+1\z/)

        per_row_avatar_queries << sql
      end

      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        get :search, params: @params
      end

      expect(response.parsed_body[:success]).to be true
      expect(response.parsed_body[:purchases].size).to eq(3)
      expect(per_row_avatar_queries).to be_empty,
                                        "Expected zero per-row SELECTs for creator avatars, got:\n#{per_row_avatar_queries.join("\n")}"
    end

    it "does not issue per-purchase refund SUM queries" do
      purchases = create_list(:purchase, 3, purchaser: @purchaser, seller: @user, link: create(:product, user: @user))
      # A real partial refund so the in-memory sum path has rows to aggregate and
      # amount_refundable_in_currency reflects it in the response below.
      create(:refund, purchase: purchases.first, amount_cents: 50)

      per_purchase_refund_sums = []
      counter = lambda do |*, payload|
        sql = payload[:sql].to_s
        next unless sql.start_with?("SELECT")
        next unless sql.include?("SUM(`refunds`")
        next unless sql.match?(/`refunds`\.`purchase_id` = \d+/)

        per_purchase_refund_sums << sql
      end

      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        get :search, params: @params
      end

      expect(response.parsed_body[:success]).to be true
      expect(response.parsed_body[:purchases].size).to eq(3)
      expect(per_purchase_refund_sums).to be_empty,
                                          "Expected zero per-purchase refund SUM queries, got:\n#{per_purchase_refund_sums.join("\n")}"
    end

    it "does not issue per-purchase media location queries" do
      product = create(:product, user: @user)
      product_file = create(:product_file, link: product, url: "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/specs/magic.mp3")
      purchases = create_list(:purchase, 3, purchaser: @purchaser, seller: @user, link: product)
      # Give each purchase a url_redirect + consumed media location so the
      # per-purchase max_consumed_at_by_file pattern below is reachable.
      purchases.each do |purchase|
        url_redirect = create(:url_redirect, purchase:, link: product)
        create(:media_location, purchase_id: purchase.id, product_id: product.id, product_file_id: product_file.id,
                                url_redirect_id: url_redirect.id, consumed_at: 1.day.ago)
      end

      per_purchase_media_location_queries = []
      counter = lambda do |*, payload|
        sql = payload[:sql].to_s
        next unless sql.start_with?("SELECT")
        next unless sql.include?("`media_locations`")
        # The batched preloader queries with purchase_id IN (...); the N+1 shape
        # queries one purchase_id at a time.
        next unless sql.match?(/`purchase_id` = \d+/)

        per_purchase_media_location_queries << sql
      end

      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        get :search, params: @params
      end

      expect(response.parsed_body[:success]).to be true
      expect(response.parsed_body[:purchases].size).to eq(3)
      expect(response.parsed_body[:purchases].flat_map { |p| p[:file_data] }.compact.filter_map { |f| f[:latest_media_location] }.size).to eq(3)
      expect(per_purchase_media_location_queries).to be_empty,
                                                     "Expected zero per-purchase media_locations queries, got:\n#{per_purchase_media_location_queries.join("\n")}"
    end

    describe "ordering" do
      it "returns purchases sorted by the requested order" do
        purchase_1 = create(:purchase, purchaser: @purchaser, link: create(:product, name: "money money money cash"))
        purchase_2 = create(:purchase, purchaser: @purchaser, link: create(:product, name: "money cash cash cash"))

        get :search, params: @params.merge(order: "date-asc")
        expect(response).to match_json_schema("api/mobile/purchases")
        expect(response.parsed_body).to include(success: true, user_id: @purchaser.external_id)
        expect(response.parsed_body[:purchases][0][:purchase_id]).to eq(purchase_1.external_id)
        expect(response.parsed_body[:purchases][1][:purchase_id]).to eq(purchase_2.external_id)

        get :search, params: @params.merge(order: "date-desc")
        expect(response).to match_json_schema("api/mobile/purchases")
        expect(response.parsed_body).to include(success: true, user_id: @purchaser.external_id)
        expect(response.parsed_body[:purchases][0][:purchase_id]).to eq(purchase_2.external_id)
        expect(response.parsed_body[:purchases][1][:purchase_id]).to eq(purchase_1.external_id)
      end

      it "defaults to date-desc ordering" do
        purchase_1 = create(:purchase, purchaser: @purchaser)
        purchase_2 = create(:purchase, purchaser: @purchaser)

        get :search, params: @params
        expect(response.parsed_body[:purchases][0][:purchase_id]).to eq(purchase_2.external_id)
        expect(response.parsed_body[:purchases][1][:purchase_id]).to eq(purchase_1.external_id)
      end
    end

    it_behaves_like "a paginated API" do
      before do
        @action = :search
        @response_key_name = "purchases"
        @records = create_list(:purchase, 2, purchaser: @purchaser)
      end
    end

    describe "product_updates_data" do
      before do
        @updates_product = create(:product, user: @user)
        @updates_purchase = create(:purchase_with_balance, link: @updates_product, purchaser: @purchaser, seller: @user)
        post = create(:installment, link: @updates_product, published_at: Time.current, name: "A post")
        create(:creator_contacting_customers_email_info_sent, purchase: @updates_purchase, installment: post)
      end

      it "is omitted from the response" do
        get :search, params: @params

        expect(response).to match_json_schema("api/mobile/purchases_search")
        expect(response.parsed_body[:purchases].size).to eq(1)
        expect(response.parsed_body[:purchases][0]).not_to have_key(:product_updates_data)
      end

      # json_data_for_mobile picks one of three branches depending on what the purchase has,
      # and each branch drops the field separately. The purchase above has a url_redirect, so
      # these two cover the other branches: without them, removing the guard from either one
      # leaves the field in the search response with the whole suite still green.
      it "is omitted for a purchase that has no url_redirect" do
        @updates_purchase.url_redirect.destroy!

        get :search, params: @params

        expect(response.parsed_body[:purchases].size).to eq(1)
        expect(response.parsed_body[:purchases][0]).not_to have_key(:product_updates_data)
      end

      it "is omitted for a preorder that has not been charged yet" do
        preorder_product = create(:product, user: @user, is_in_preorder_state: true)
        preorder_link = create(:preorder_link, link: preorder_product, release_at: 2.days.from_now)
        authorization_purchase = create(:preorder_authorization_purchase, link: preorder_product, purchaser: @purchaser, seller: @user, email: @purchaser.email)
        preorder = create(:preorder, preorder_link:, seller: @user, purchaser: @purchaser, state: "authorization_successful")
        authorization_purchase.update!(preorder:)
        post = create(:installment, link: preorder_product, published_at: Time.current, name: "A preorder post")
        create(:creator_contacting_customers_email_info_sent, purchase: authorization_purchase, installment: post)

        get :search, params: @params

        preorder_item = response.parsed_body[:purchases].find { _1[:purchase_id] == authorization_purchase.external_id }
        expect(preorder_item).to be_present
        expect(preorder_item).not_to have_key(:product_updates_data)
      end

      it "is omitted for a preorder whose charge purchase has no url_redirect" do
        preorder_product = create(:product, user: @user, is_in_preorder_state: true)
        preorder_link = create(:preorder_link, link: preorder_product, release_at: 2.days.from_now)
        authorization_purchase = create(:preorder_authorization_purchase, link: preorder_product, purchaser: @purchaser, seller: @user, email: @purchaser.email)
        preorder = create(:preorder, preorder_link:, seller: @user, purchaser: @purchaser, state: "charge_successful")
        authorization_purchase.update!(preorder:)
        charge_purchase = create(:purchase, link: preorder_product, preorder:, purchaser: @purchaser, seller: @user)

        get :search, params: @params

        expect(response).to have_http_status(:ok)
        expect(response).to match_json_schema("api/mobile/purchases_search")
        preorder_item = response.parsed_body[:purchases].find { _1[:purchase_id] == charge_purchase.external_id }
        expect(preorder_item).to be_present
        expect(preorder_item).not_to have_key(:product_updates_data)
      end

      it "does not run the queries that decide which posts the buyer can see" do
        expect(Purchase).not_to receive(:preload_product_updates_data!)
        expect(Installment).not_to receive(:profile_only_for_sellers)
        expect(Installment).not_to receive(:seller_with_sent_emails_for_purchases)

        get :search, params: @params

        expect(response.parsed_body[:success]).to be true
      end

      it "is still returned by purchase_attributes for the same purchase" do
        get :purchase_attributes, params: @params.merge(id: @updates_purchase.external_id)

        expect(response.parsed_body["product"]).to have_key("product_updates_data")
        expect(response.parsed_body["product"]["product_updates_data"].map { _1["name"] }).to eq(["A post"])
      end

      it "is still returned by index for the same purchase" do
        get :index, params: @params

        expect(response.parsed_body["products"][0]).to have_key("product_updates_data")
        expect(response.parsed_body["products"][0]["product_updates_data"].map { _1["name"] }).to eq(["A post"])
      end
    end
  end
end
