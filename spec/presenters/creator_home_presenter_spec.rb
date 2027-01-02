# frozen_string_literal: true

describe CreatorHomePresenter do
  let(:admin_for_seller) { create(:user, username: "adminforseller") }
  let(:marketing_for_seller) { create(:user, username: "marketingforseller") }
  let(:support_for_seller) { create(:user, username: "supportforseller") }
  let(:seller) { create(:user, created_at: 60.days.ago) }
  let(:pundit_user) { SellerContext.new(user: admin_for_seller, seller:) }
  let(:presenter) { described_class.new(pundit_user) }

  before do
    create(:team_membership, user: admin_for_seller, seller:, role: TeamMembership::ROLE_ADMIN)
    create(:team_membership, user: marketing_for_seller, seller:, role: TeamMembership::ROLE_MARKETING)
    create(:team_membership, user: support_for_seller, seller:, role: TeamMembership::ROLE_SUPPORT)
  end

  describe "#creator_home_props" do
    describe "optional social connections" do
      let(:pundit_user) { SellerContext.new(user: seller, seller:) }

      before do
        Feature.deactivate(:youtube_connect)
        Feature.deactivate(:instagram_connect)
        Feature.deactivate(:tiktok_connect)
      end

      it "offers X without offering gated providers" do
        expect(presenter.creator_home_props[:social_connections]).to eq([{ name: "X", connected: false }])
      end

      it "uses the current X link, not a handle or retained verification" do
        seller.update!(twitter_handle: "example_creator")
        seller.social_connect_verifications.create!(platform: "twitter", uid: "example-social-id", last_verified_at: Time.current)
        expect(presenter.creator_home_props[:social_connections]).to eq([{ name: "X", connected: false }])

        seller.update!(twitter_user_id: "example-social-id")
        expect(presenter.creator_home_props[:social_connections]).to eq([{ name: "X", connected: true }])

        seller.update!(twitter_user_id: nil)
        expect(presenter.creator_home_props[:social_connections]).to eq([{ name: "X", connected: false }])
      end

      it "offers providers enabled for this seller, not another seller" do
        Feature.activate_user(:youtube_connect, admin_for_seller)
        expect(presenter.creator_home_props[:social_connections]).to eq([{ name: "X", connected: false }])

        Feature.activate_user(:youtube_connect, seller)
        Feature.activate_user(:instagram_connect, seller)
        Feature.activate_user(:tiktok_connect, seller)
        expect(presenter.creator_home_props[:social_connections]).to eq([
                                                                          { name: "X", connected: false }, { name: "YouTube", connected: false }, { name: "TikTok", connected: false }
                                                                        ])
      end

      it "shows current identities even when new connections are gated and removes disconnected ones" do
        seller.create_youtube_identity!(channel_id: "example-channel")
        seller.create_instagram_identity!(instagram_user_id: "example-instagram")
        seller.create_tiktok_identity!(tiktok_open_id: "example-tiktok")
        expect(presenter.creator_home_props[:social_connections]).to eq([
                                                                          { name: "X", connected: false }, { name: "YouTube", connected: true }, { name: "TikTok", connected: true }
                                                                        ])

        seller.youtube_identity.destroy!
        seller.instagram_identity.destroy!
        seller.tiktok_identity.destroy!
        seller.reload
        expect(presenter.creator_home_props[:social_connections]).to eq([{ name: "X", connected: false }])
      end

      it "omits the prompt after checklist dismissal" do
        seller.update!(has_dismissed_getting_started_checklist: true)
        expect(presenter.creator_home_props).not_to have_key(:social_connections)
      end

      it "omits the prompt for team members, including admins who can see the checklist" do
        [admin_for_seller, marketing_for_seller, support_for_seller].each do |member|
          props = described_class.new(SellerContext.new(user: member, seller:)).creator_home_props
          expect(props).not_to have_key(:social_connections)
        end
      end
    end

    it "deduces creator name from payout info" do
      expect(presenter.creator_home_props[:name]).to match("")

      create(:user_compliance_info, user: seller)
      expect(presenter.creator_home_props[:name]).to match("Chuck")
    end

    it "when creator has made a sale" do
      expect(presenter.creator_home_props[:has_sale]).to eq(false)

      create(:purchase, :from_seller, seller:)
      expect(presenter.creator_home_props[:has_sale]).to eq(true)
    end

    describe "new_seller_path" do
      def make_sale
        create(:purchase, link: create(:product, user: seller, price_cents: 0), price_cents: 0, purchase_state: "successful")
      end

      it "is nil before the first sale" do
        expect(presenter.creator_home_props[:new_seller_path]).to be_nil
      end

      it "lists the four steps after the first sale, with the broadcast locked below $100" do
        make_sale
        steps = presenter.creator_home_props[:new_seller_path][:steps]
        expect(steps.map { _1["key"] }).to eq(%w[thank_buyers follow_form new_purchase_workflow first_broadcast])
        expect(steps.map { _1["done"] }).to eq([false, false, false, false])
        expect(steps.last["locked"]).to eq(true)
      end

      it "marks the follow form step done once the seller has a follower" do
        make_sale
        create(:follower, user: seller)
        steps = presenter.creator_home_props[:new_seller_path][:steps]
        expect(steps.find { _1["key"] == "follow_form" }["done"]).to eq(true)
      end

      it "unlocks the broadcast once the seller can send emails" do
        make_sale
        allow(seller).to receive(:eligible_to_send_emails?).and_return(true)
        expect(presenter.creator_home_props[:new_seller_path][:steps].last["locked"]).to eq(false)
      end

      it "keeps the broadcast locked at $100 in sales until a payout has cleared" do
        make_sale
        allow(seller).to receive(:sales_cents_total).and_return(100_00)
        allow(seller).to receive(:eligible_to_send_emails?).and_return(false)
        steps = presenter.creator_home_props[:new_seller_path][:steps]
        expect(steps.last["locked"]).to eq(true)
        expect(steps.last["description"]).to eq("Your $100 in sales is done — this unlocks once your first payout clears.")
      end

      it "says where the seller stands against the $100 while the broadcast is locked" do
        make_sale
        allow(seller).to receive(:sales_cents_total).and_return(42_00)
        allow(seller).to receive(:eligible_to_send_emails?).and_return(false)
        description = presenter.creator_home_props[:new_seller_path][:steps].last["description"]
        expect(description).to eq("Unlocks once you have $100 in sales and your first payout has cleared. You're at $42 in sales so far.")
      end
    end

    describe "relaunch_card" do
      let(:pundit_user) { SellerContext.new(user: seller, seller:) }

      def dormant_row(**attrs)
        SellerLifecycleDaily.create!({
          user_id: seller.id, state: "dormant", send_eligible: true,
          reachable_audience_count: 412, last_sale_at: Time.utc(2021, 6, 1), computed_at: Time.current,
        }.merge(attrs))
      end

      def open_relaunch_to(seller)
        create(:marketing_holdout_assignment,
               user: seller,
               program: Marketing::HoldoutAssignment::RELAUNCH_V1,
               prior_sales_bucket: "at_least_100",
               gmv_band: "1k_10k",
               dormancy_band: "lapsed_6_12m",
               marketing_holdout: false)
        Feature.activate_user(:relaunch, seller)
      end

      it "is nil for a seller with no lifecycle row" do
        expect(presenter.creator_home_props[:relaunch_card]).to be_nil
      end

      it "is nil while the Relaunch flag does not reach the seller" do
        dormant_row

        expect(presenter.creator_home_props[:relaunch_card]).to be_nil
      end

      it "is nil for a seller still selling" do
        dormant_row(state: "active")
        open_relaunch_to(seller)

        expect(presenter.creator_home_props[:relaunch_card]).to be_nil
      end

      it "is nil without an audience we can reach" do
        dormant_row(reachable_audience_count: 0)
        open_relaunch_to(seller)

        expect(presenter.creator_home_props[:relaunch_card]).to be_nil
      end

      it "is nil for a seller flagged after the nightly row was written" do
        dormant_row
        open_relaunch_to(seller)
        seller.update_column(:user_risk_state, "flagged_for_tos_violation")

        expect(presenter.creator_home_props[:relaunch_card]).to be_nil
      end

      it "gives a dormant seller the audience count, the last sale and the composer" do
        dormant_row
        open_relaunch_to(seller)

        expect(presenter.creator_home_props[:relaunch_card]).to eq(
          audience_count: 412,
          last_sale_at: Time.utc(2021, 6, 1).iso8601,
          composer_path: Rails.application.routes.url_helpers.new_email_path
        )
      end
    end

    describe "setup_guide" do
      let(:pundit_user) { SellerContext.new(user: seller, seller:) }

      def make_sale
        create(:purchase, link: create(:product, user: seller, price_cents: 0), price_cents: 0, purchase_state: "successful")
      end

      def steps_for(user = seller)
        described_class.new(SellerContext.new(user:, seller:)).creator_home_props[:setup_guide]&.fetch(:steps)
      end

      before do
        Feature.deactivate(:youtube_connect)
        Feature.deactivate(:instagram_connect)
        Feature.deactivate(:tiktok_connect)
      end

      it "goes to sellers on the trial, and is left out of everyone else's props" do
        expect(presenter.creator_home_props).not_to have_key(:setup_guide)

        Feature.activate_user(:dashboard_omnibar, seller)
        expect(steps_for).to be_present
      end

      context "on the trial" do
        before { Feature.activate_user(:dashboard_omnibar, seller) }

        it "lists the four steps to a first sale, then the optional connections" do
          steps = steps_for
          expect(steps.map { _1["key"] }).to eq(%w[first_product profile payouts first_sale social ai])
          expect(steps.map { _1["done"] }).to eq([false, false, true, false, false, false])
          expect(steps.map { _1["optional"] }).to eq([false, false, false, false, true, true])
          expect(steps.map { _1["locked"] }).to all(eq(false))
          expect(steps.first).to include("title" => "Create your first product", "link" => "/products/new", "cta" => "New product")
        end

        it "marks each step done as the seller gets to it" do
          create(:product, user: seller)
          seller.update!(name: "Gumbo")
          expect(steps_for.first(4).map { _1["done"] }).to eq([true, true, true, false])
        end

        it "adds the steps a first sale opens, each with its own action, and leaves the old path's payload alone" do
          make_sale
          props = presenter.creator_home_props
          steps = props[:setup_guide][:steps]
          expect(steps.map { _1["key"] }).to eq(%w[first_product profile payouts first_sale thank_buyers new_purchase_workflow first_broadcast social ai])
          expect(steps.first(4).map { _1["done"] }).to eq([true, false, true, true])
          expect(steps[4, 3].map { _1["cta"] }).to eq(["Write the email", "Create workflow", "Write the broadcast"])
          expect(steps[4, 3].map { _1["optional"] }).to all(eq(false))
          expect(steps[6]["locked"]).to eq(true)
          expect(props[:new_seller_path][:steps].map(&:keys).uniq).to eq([%w[key title description link done locked]])
        end

        it "is nil once nothing required is left, whatever is still unconnected" do
          seller.update!(name: "Gumbo")
          make_sale
          create_list(:published_installment, 2, seller:, link: seller.products.first)
          create(:follower, user: seller)
          create(:workflow, seller:)
          expect(presenter.creator_home_props).to include(setup_guide: nil)
        end

        it "is nil after the seller hides the checklist" do
          seller.update!(has_dismissed_getting_started_checklist: true)
          expect(presenter.creator_home_props).to include(setup_guide: nil)
        end

        it "goes to the owner and admins, and offers the social connection to the owner alone" do
          [admin_for_seller, marketing_for_seller, support_for_seller].each { Feature.activate_user(:dashboard_omnibar, _1) }
          expect(steps_for(admin_for_seller).map { _1["key"] }).to eq(%w[first_product profile payouts first_sale ai])
          expect(steps_for(marketing_for_seller)).to be_nil
          expect(steps_for(support_for_seller)).to be_nil
        end

        it "drops a connection from the list once it is made" do
          seller.update!(twitter_user_id: "example-social-id")
          expect(steps_for.map { _1["key"] }).to eq(%w[first_product profile payouts first_sale ai])

          seller.update!(has_used_cli: true)
          expect(steps_for.map { _1["key"] }).to eq(%w[first_product profile payouts first_sale])
        end
      end
    end

    it "returns only first_product in getting started stats when checklist is dismissed" do
      seller.update!(has_dismissed_getting_started_checklist: true)

      expect(presenter.creator_home_props[:getting_started_stats]).to eq({ "first_product" => false })
    end

    it "includes initial user getting started stats" do
      expect(presenter.creator_home_props[:getting_started_stats]).to match(
        {
          "customized_profile" => false,
          "first_email" => false,
          "first_follower" => false,
          "first_payout" => true,
          "first_product" => false,
          "first_sale" => false,
          "used_cli" => false,
          "connected_ai" => false,
        }
      )
    end

    describe "connected_ai" do
      def mcp_token(owner: seller, path: "/claude/v1/mcp", revoked_at: nil)
        create("doorkeeper/access_token",
               application: create(:oauth_application, owner: create(:user)),
               resource_owner_id: owner.id,
               scopes: "view_sales",
               resource: Mcp::DynamicClientOauth.resource_identifier(path),
               revoked_at:)
      end

      def connected_ai = presenter.creator_home_props[:getting_started_stats]["connected_ai"]

      it "is true when the seller has an active MCP token" do
        mcp_token(path: "/chatgpt/v1/mcp")

        expect(connected_ai).to eq(true)
      end

      it "is true for a Cursor token" do
        mcp_token(path: "/cursor/v1/mcp")

        expect(connected_ai).to eq(true)
      end

      it "is false when the seller's only MCP token is revoked" do
        mcp_token(revoked_at: 1.day.ago)

        expect(connected_ai).to eq(false)
      end

      it "is false when the MCP token belongs to another seller" do
        mcp_token(owner: create(:user))

        expect(connected_ai).to eq(false)
      end

      it "is false for a token that is not bound to an MCP resource" do
        create("doorkeeper/access_token", application: create(:oauth_application, owner: create(:user)), resource_owner_id: seller.id, scopes: "view_sales")

        expect(connected_ai).to eq(false)
      end
    end

    it "doesn't consider workflow installments for first_email" do
      create(:installment, seller:, workflow_id: 1)
      expect(presenter.creator_home_props[:getting_started_stats]["first_email"]).to eq(false)
    end

    it "doesn't consider bundle product purchases for first_sale" do
      create(:purchase, :from_seller, seller:, is_bundle_product_purchase: true)
      expect(presenter.creator_home_props[:getting_started_stats]["first_sale"]).to eq(false)
    end

    it "includes updated user getting started stats" do
      seller.update!(name: "Gumbo")
      create(:post, seller:)
      create(:active_follower, user: seller)
      create(:purchase, :from_seller, seller:)
      create(:payment_completed, user: seller)

      expect(presenter.creator_home_props[:getting_started_stats]).to match(
        {
          "customized_profile" => true,
          "first_email" => true,
          "first_follower" => true,
          "first_payout" => true,
          "first_product" => true,
          "first_sale" => true,
          "used_cli" => false,
          "connected_ai" => false,
        }
      )
    end

    describe "best selling products" do
      it "includes product data", :sidekiq_inline, :elasticsearch_wait_for_refresh  do
        recreate_model_index(Purchase)

        product1 = create(:product, user: seller)
        product2 = create(:product, user: seller)

        create(:purchase, link: product1, price_cents: 100, created_at: 30.days.ago)
        create(:purchase, link: product2, price_cents: 500, created_at: Time.current)
        create(:purchase, link: product2, price_cents: 1500, created_at: 6.days.ago)

        expect(presenter.creator_home_props[:sales]).to match(
          [
            {
              "id" => product2.unique_permalink,
              "name" => "The Works of Edgar Gumstein",
              "thumbnail" => nil,
              "revenue" => 2000.0,
              "sales" => 2,
              "visits" => 0,
              "today" => 500,
              "last_7" => 2000,
              "last_30" => 2000,
            },
            {
              "id" => product1.unique_permalink,
              "name" => "The Works of Edgar Gumstein",
              "thumbnail" => nil,
              "sales" => 1,
              "revenue" => 100.0,
              "visits" => 0,
              "today" => 0,
              "last_7" => 0,
              "last_30" => 100,
            },
          ]
        )
      end

      it "excludes soft-deleted thumbnails from product data" do
        product1 = create(:product, user: seller)
        product2 = create(:product, user: seller)
        thumbnail1 = create(:thumbnail, product: product1)
        thumbnail2 = create(:thumbnail, product: product2)
        thumbnail1.mark_deleted!

        sales_data = presenter.creator_home_props[:sales]

        product1_data = sales_data.find { |s| s["id"] == product1.unique_permalink }
        product2_data = sales_data.find { |s| s["id"] == product2.unique_permalink }

        expect(product1_data["thumbnail"]).to be_nil
        expect(product2_data["thumbnail"]).to eq(thumbnail2.url)
      end

      it "excludes deleted products from the Best Selling section", :sidekiq_inline, :elasticsearch_wait_for_refresh do
        active_product = create(:product, user: seller, price_cents: 1000)
        deleted_product = create(:product, user: seller, price_cents: 2000)

        create_list(:purchase, 3, link: active_product, price_cents: active_product.price_cents, created_at: 1.day.ago)
        create_list(:purchase, 5, link: deleted_product, price_cents: deleted_product.price_cents, created_at: 2.days.ago)

        deleted_product.update!(deleted_at: Time.current)

        sales_data = presenter.creator_home_props[:sales]
        expect(sales_data.map { |p| p["id"] }).to contain_exactly(active_product.unique_permalink)
        expect(sales_data).not_to include(hash_including("id" => deleted_product.unique_permalink))
      end

      it "shows the 3 most sold products in past 30 days", :sidekiq_inline, :elasticsearch_wait_for_refresh do
        product1 = create(:product, user: seller)
        product2 = create(:product, user: seller)
        product3 = create(:product, user: seller, price_cents: 1500)
        product4 = create(:product, user: seller, price_cents: 99)

        create_list(:purchase, 10, link: product1, price_cents: product1.price_cents, created_at: 31.days.ago)
        create_list(:purchase, 5, link: product2, price_cents: product2.price_cents, created_at: 3.days.ago)
        create_list(:purchase, 2, link: product3, price_cents: product3.price_cents, created_at: 6.days.ago)
        create_list(:purchase, 7, link: product4, price_cents: product4.price_cents, created_at: 1.day.ago)

        expect(presenter.creator_home_props[:sales]).to match(
          [
            {
              "id" => product4.unique_permalink,
              "name" => "The Works of Edgar Gumstein",
              "thumbnail" => nil,
              "sales" => 7,
              "revenue" => 693.0,
              "visits" => 0,
              "today" => 0,
              "last_7" => 693,
              "last_30" => 693,
            },
            {
              "id" => product2.unique_permalink,
              "name" => "The Works of Edgar Gumstein",
              "thumbnail" => nil,
              "revenue" => 500.0,
              "sales" => 5,
              "visits" => 0,
              "today" => 0,
              "last_7" => 500,
              "last_30" => 500,
            },
            {
              "id" => product3.unique_permalink,
              "name" => "The Works of Edgar Gumstein",
              "thumbnail" => nil,
              "sales" => 2,
              "revenue" => 3000.0,
              "visits" => 0,
              "today" => 0,
              "last_7" => 3000,
              "last_30" => 3000,
            },
          ]
        )
      end
    end

    context "when best sellers tie on sales" do
      let(:tied_products) { create_list(:product, 6, user: seller) }

      before { tied_products.each { create(:purchase, link: _1, price_cents: _1.price_cents, created_at: 2.days.ago) } }

      it "keeps the newest products", :sidekiq_inline, :elasticsearch_wait_for_refresh do
        tied_products.first(3).each { _1.update!(deleted_at: Time.current) }

        expect(presenter.creator_home_props[:sales].map { _1["id"] }).to match_array(tied_products.last(3).map(&:unique_permalink))
      end
    end

    context "when the only product with sales is archived and sold over 31 days ago" do
      let(:archived) { create(:product, user: seller, archived: true) }

      before { create(:purchase, link: archived, price_cents: archived.price_cents, created_at: 40.days.ago) }

      it "still lists it", :sidekiq_inline, :elasticsearch_wait_for_refresh do
        expect(presenter.creator_home_props[:sales].map { _1["id"] }).to eq([archived.unique_permalink])
      end
    end

    it "fills empty best-seller slots with the newest live products", :sidekiq_inline, :elasticsearch_wait_for_refresh do
      sold = create(:product, user: seller)
      older = create(:product, user: seller)
      newer = create(:product, user: seller)
      create(:product, user: seller, archived: true)
      create(:product, user: seller, deleted_at: Time.current)
      create(:purchase, link: sold, price_cents: sold.price_cents, created_at: 2.days.ago)

      expect(presenter.creator_home_props[:sales].map { _1["id"] }).to eq([sold, newer, older].map(&:unique_permalink))
    end

    it "skips the page view aggregation the card never shows" do
      expect(CreatorAnalytics::ProductPageViews).not_to receive(:new)

      presenter.creator_home_props
    end

    it "runs the same number of queries however many products the seller has", :sidekiq_inline, :elasticsearch_wait_for_refresh do
      # Both counts must come from the ranked path: a purchase not yet searchable would send the
      # first count through the fill query instead.
      create_list(:product, 3, user: seller).each { create(:purchase, link: _1, price_cents: _1.price_cents) }
      index_model_records(Purchase)
      described_class.new(pundit_user).creator_home_props # warm caches
      few = count_queries { described_class.new(pundit_user).creator_home_props }

      create_list(:product, 10, user: seller).each { create(:purchase, link: _1, price_cents: _1.price_cents) }
      index_model_records(Purchase)
      described_class.new(pundit_user).creator_home_props
      many = count_queries { described_class.new(pundit_user).creator_home_props }

      expect(many).to eq(few)
    end

    context "at a fixed point in time" do
      around do |example|
        travel_to Time.utc(2022, 5, 17) do
          example.run
        end
      end

      it "includes sorted interlaced activity items", :sidekiq_inline, :elasticsearch_wait_for_refresh do
        seller.update!(created_at: 60.days.ago)
        sales = [
          create(:purchase, :from_seller, seller:, created_at: 8.hours.ago),
          create(:purchase, :from_seller, seller:, created_at: 6.hours.ago),
          create(:purchase, :from_seller, seller:, created_at: 4.hours.ago),
          create(:purchase, :from_seller, seller:, created_at: 2.hours.ago),
          create(:purchase, :from_seller, seller:, created_at: 1.hour.ago, is_bundle_product_purchase: true)
        ]
        followers = [
          create(:follower, user: seller, confirmed_at: 7.hours.ago),
          create(:follower, user: seller, confirmed_at: 5.hours.ago),
          create(:follower, user: seller, confirmed_at: 3.hour.ago),
        ]
        followers.last.update!(confirmed_at: nil, deleted_at: 1.hour.ago) # fourth event

        # Limiting to 3 allows us to check that we're truncating the results from the correct end:
        # Grab the last 3 sales + last 3 followers events, then get the last 3 of that.
        stub_const("#{described_class}::ACTIVITY_ITEMS_LIMIT", 3)

        expect(presenter.creator_home_props[:activity_items]).to match_array(
          [
            {
              "type" => "follower_removed",
              "timestamp" => "2022-05-16T23:00:00Z",
              "details" => {
                "email" => followers.last.email,
                "name" => nil
              }
            },
            {
              "type" => "new_sale",
              "timestamp" => "2022-05-16T22:00:00Z",
              "details" => {
                "price_cents" => sales.second_to_last.price_cents,
                "email" => sales.second_to_last.email,
                "full_name" => nil,
                "product_name" => sales.second_to_last.link.name,
                "product_unique_permalink" => sales.second_to_last.link.unique_permalink
              }
            },
            {
              "type" => "follower_added",
              "timestamp" => "2022-05-16T21:00:00Z",
              "details" => {
                "email" => followers.last.email,
                "name" => nil
              }
            }
          ]
        )
      end
    end

    it "includes the verification error message from Stripe if there's an active Stripe account" do
      create(:merchant_account, user: seller)
      create(:user_compliance_info_request, user: seller, field_needed: UserComplianceInfoFields::Individual::STRIPE_IDENTITY_DOCUMENT_ID,
                                            verification_error: { code: "verification_document_fraudulent" })

      expect(seller.stripe_account).to be_present
      expect(presenter.creator_home_props[:stripe_verification_message]).to eq "The document might have been altered so it could not be verified."

      seller.stripe_account.delete_charge_processor_account!

      expect(seller.stripe_account).to be_nil
      expect(presenter.creator_home_props[:stripe_verification_message]).to be_nil
    end

    describe "email_confirmation" do
      it "is nil when the seller's email is confirmed" do
        expect(presenter.creator_home_props[:email_confirmation]).to be_nil
      end

      context "when the seller has never confirmed their email" do
        before do
          seller.update_columns(confirmed_at: nil)
        end

        it "includes the email needing confirmation" do
          expect(presenter.creator_home_props[:email_confirmation][:email]).to eq(seller.email)
        end

        it "allows resending for the account owner" do
          owner_pundit_user = SellerContext.new(user: seller, seller:)
          props = described_class.new(owner_pundit_user).creator_home_props
          expect(props[:email_confirmation][:can_resend]).to eq(true)
        end

        it "allows resending for an admin team member" do
          expect(presenter.creator_home_props[:email_confirmation][:can_resend]).to eq(true)
        end

        it "doesn't allow resending for other team member roles" do
          marketing_pundit_user = SellerContext.new(user: marketing_for_seller, seller:)
          props = described_class.new(marketing_pundit_user).creator_home_props
          expect(props[:email_confirmation][:can_resend]).to eq(false)
        end
      end

      context "when the seller has a pending email change" do
        before do
          seller.update_columns(unconfirmed_email: "new-address@example.com")
        end

        it "includes the pending email" do
          expect(presenter.creator_home_props[:email_confirmation][:email]).to eq("new-address@example.com")
        end
      end
    end

    describe "dashboard query cost" do
      # The dashboard reads four scalars out of :overview. Building the rest of the Payouts
      # payload, per-payment period aggregates especially, is work nobody reads.
      before do
        create(:balance, user: seller, amount_cents: 5_000, date: 3.days.ago)
        create(:balance, user: seller, amount_cents: 7_000, date: 2.days.ago)
        3.times { |i| create(:payment_completed, user: seller, created_at: (i + 1).weeks.ago) }
      end

      it "does not build the per-payment payout period data the dashboard never reads" do
        described_class.new(pundit_user).creator_home_props # warm caches

        queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          next if payload[:name] == "SCHEMA" || payload[:cached]
          queries << payload[:sql] if payload[:sql].to_s.start_with?("SELECT")
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          described_class.new(pundit_user).creator_home_props
        end

        purchase_queries = queries.grep(/FROM `purchases`/)
        expect(purchase_queries.size).to be < 30,
                                         "Expected the dashboard to stop building the Payouts payload, " \
                                         "got #{purchase_queries.size} queries against purchases"
      end
    end

    describe "balances" do
      before do
        allow_any_instance_of(UserBalanceStatsService).to receive(:fetch_overview).and_return(
          {
            balance: 10_000,
            last_seven_days_sales_total: 5_000,
            last_28_days_sales_total: 15_000,
            sales_cents_total: 50_000
          }
        )
      end

      it "includes formatted balance information" do
        balances = presenter.creator_home_props[:balances]

        expect(balances[:balance]).to eq "$100"
        expect(balances[:last_seven_days_sales_total]).to eq "$50"
        expect(balances[:last_28_days_sales_total]).to eq "$150"
        expect(balances[:total]).to eq "$500"
      end

      context "when seller should be shown currencies always" do
        before do
          allow(seller).to receive(:should_be_shown_currencies_always?).and_return(true)
        end

        it "includes currency in formatted balance information" do
          balances = presenter.creator_home_props[:balances]

          expect(balances[:balance]).to eq "$100 USD"
          expect(balances[:last_seven_days_sales_total]).to eq "$50 USD"
          expect(balances[:last_28_days_sales_total]).to eq "$150 USD"
          expect(balances[:total]).to eq "$500 USD"
        end
      end
    end

    describe "tax forms" do
      download_url = "#{AWS_S3_ENDPOINT}/#{S3_BUCKET}/attachments/23b2d41ac63a40b5afa1a99bf38a0982/original/nyt.pdf"

      around do |example|
        travel_to Time.utc(2022, 5, 17) do
          example.run
        end
      end

      before do
        seller.update!(created_at: 2.years.ago)
        allow(seller).to receive(:eligible_for_1099?).and_return(true)
        allow(seller).to receive(:tax_form_1099_download_url).and_return(download_url)
      end

      it "includes tax forms since the seller's account was created" do
        expect(presenter.creator_home_props[:tax_forms]).to eq(
          {
            2022 => download_url,
            2021 => download_url,
            2020 => download_url,
          }
        )
      end

      it "only includes years where the seller is eligible for a 1099" do
        allow(seller).to receive(:eligible_for_1099?) do |year|
          [2022, 2021].include?(year)
        end

        expect(presenter.creator_home_props[:tax_forms]).to eq(
          {
            2022 => download_url,
            2021 => download_url,
          })
      end

      it "only includes years that have downloadable tax forms" do
        allow(seller).to receive(:tax_form_1099_download_url) do |year:|
          year == 2021 ? download_url : nil
        end

        expect(presenter.creator_home_props[:tax_forms]).to eq(
          {
            2021 => download_url,
          }
        )
      end

      it "returns empty tax forms for a US user (tax center enabled)" do
        create(:user_compliance_info, user: seller)

        create(:user_tax_form, user: seller, tax_year: 2021, tax_form_type: "us_1099_k")

        props = presenter.creator_home_props

        expect(props[:tax_center_enabled]).to be(true)
        expect(props[:tax_forms]).to eq([])
        expect(props[:show_1099_download_notice]).to be(true)
      end

      it "limits tax form years to avoid timeouts for long-lived accounts" do
        seller.update!(created_at: 10.years.ago)
        allow(seller).to receive(:eligible_for_1099?).and_return(true)
        allow(seller).to receive(:tax_form_1099_download_url).and_return(download_url)

        tax_forms = presenter.creator_home_props[:tax_forms]
        expect(tax_forms.keys.length).to be <= 4
        expect(tax_forms.keys.min).to be >= Time.current.year - 3
      end

      it "disables tax center for non-US user" do
        create(:user_compliance_info_singapore, user: seller)

        props = presenter.creator_home_props

        expect(props[:tax_center_enabled]).to be(false)
      end
    end
  end
end
