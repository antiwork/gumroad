# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"
require "inertia_rails/rspec"

describe CustomersController, :vcr, type: :controller, inertia: true do
  render_views

  let(:seller) { create(:named_user) }

  include_context "with user signed in as admin for seller"

  describe "GET index" do
    let(:product1) { create(:product, user: seller, name: "Product 1", price_cents: 100) }
    let(:product2) { create(:product, user: seller, name: "Product 2", price_cents: 200) }
    let!(:purchase1) { create(:purchase, link: product1, full_name: "Customer 1", email: "customer1@gumroad.com", created_at: 1.day.ago, seller:) }
    let!(:purchase2) { create(:purchase, link: product2, full_name: "Customer 2", email: "customer2@gumroad.com", created_at: 2.days.ago, seller:) }

    before do
      Feature.activate_user(:react_customers_page, seller)
      index_model_records(Purchase)
    end

    it_behaves_like "authorize called for action", :get, :index do
      let(:record) { Purchase }
      let(:policy_klass) { Audience::PurchasePolicy }
      let(:policy_method) { :index? }
    end

    it "returns HTTP success and renders the correct inertia component and props" do
      get :index
      expect(response).to be_successful
      expect(inertia).to render_component("Customers/Index")
      expect(inertia.props[:customers_presenter][:pagination]).to eq(next: nil, page: 1, pages: 1)
      expect(inertia.props[:customers_presenter][:customers]).to match_array([hash_including(id: purchase1.external_id), hash_including(id: purchase2.external_id)])
      expect(inertia.props[:customers_presenter][:count]).to eq(2)
    end

    context "for a specific product" do
      it "renders the correct inertia component and props" do
        get :index, params: { link_id: product1.unique_permalink }
        expect(response).to be_successful
        expect(inertia).to render_component("Customers/Index")
        expect(inertia.props[:customers_presenter][:customers]).to match_array([hash_including(id: purchase1.external_id)])
        expect(inertia.props[:customers_presenter][:product_id]).to eq(product1.external_id)
      end
    end

    context "when seller is suspended for TOS violation" do
      let(:admin_user) { create(:user) }
      let!(:product) { create(:product, user: seller) }

      before do
        seller.flag_for_tos_violation(author_id: admin_user.id, product_id: product.id)
        seller.suspend_for_tos_violation(author_id: admin_user.id)
        sign_in seller
        cookies.encrypted[:current_seller_id] = seller.id
        # NOTE: The invalidate_active_sessions! callback from suspending the user, interferes
        # with the login mechanism, this is a hack get the `sign_in user` method work correctly
        request.env["warden"].session["last_sign_in_at"] = DateTime.current.to_i
        index_model_records(Purchase)
      end

      it "renders successfully" do
        get :index

        expect(response).to be_successful
        expect(inertia.component).to eq("Customers/Index")
      end
    end
  end

  describe "GET show" do
    let(:product) { create(:product, user: seller) }
    let(:purchase) { create(:purchase, seller:, link: product, email: "buyer@example.com", can_contact: true) }

    before { Feature.activate_user(:react_customers_page, seller) }

    it "exposes whether the seller can email customers" do
      get :show, params: { purchase_id: purchase.external_id }

      expect(response).to be_successful
      expect(inertia).to render_component("Customers/Show")
      expect(inertia.props[:can_email]).to eq(true)

      seller.audience_members.destroy_all

      get :show, params: { purchase_id: purchase.external_id }

      expect(response).to be_successful
      expect(inertia.props[:can_email]).to eq(false)
    end

    it "exposes gift sender and receiver flags" do
      gift_sender_purchase = create(:free_purchase, :gift_sender, seller:, link: product, email: "gifter@example.com")
      gift_receiver_purchase = create(:free_purchase, :gift_receiver, seller:, link: product, email: "giftee@example.com")
      create(
        :gift,
        gifter_purchase: gift_sender_purchase,
        giftee_purchase: gift_receiver_purchase,
        gifter_email: gift_sender_purchase.email,
        giftee_email: gift_receiver_purchase.email,
        link: product
      )

      get :show, params: { purchase_id: gift_receiver_purchase.external_id }

      expect(response).to be_successful
      expect(inertia.props[:customer]).to include(
        id: gift_receiver_purchase.external_id,
        email: gift_receiver_purchase.email,
        giftee_email: gift_receiver_purchase.reload.giftee_email,
        is_gift_sender_purchase: false,
        is_gift_receiver_purchase: true
      )
    end

    it "exposes the devices of a license key, also for a product in a bundle" do
      Feature.activate_user(:license_device_limit, seller)
      licensed_product = create(:product, user: seller, is_licensed: true, license_device_limit: 3)
      bundle_purchase = create(:purchase, seller:, link: create(:product, user: seller, is_bundle: true), is_bundle_purchase: true)
      product_purchase = create(:purchase, seller:, link: licensed_product, is_bundle_product_purchase: true)
      create(:bundle_product_purchase, bundle_purchase:, product_purchase:)
      create(:license_device, license: create(:license, link: licensed_product, purchase: product_purchase), name: "MacBook Pro")

      get :show, params: { purchase_id: product_purchase.external_id }
      expect(inertia.props[:customer][:license][:devices]).to include(limit: 3, count: 1, items: [include(name: "MacBook Pro")])

      get :show, params: { purchase_id: bundle_purchase.external_id }
      expect(inertia.props[:product_purchases].sole[:license][:devices]).to include(limit: 3, count: 1)
    end

    describe "purchase history" do
      let(:other_product) { create(:product, user: seller, name: "Second book") }
      let(:membership_product) { create(:membership_product, user: seller) }

      def purchase_history(shown_purchase = purchase)
        get :show, params: { purchase_id: shown_purchase.external_id }

        expect(response).to be_successful
        inertia.props[:purchase_history]
      end

      it "lists what the customer bought from the seller, newest first" do
        refunded = create(:refunded_purchase, seller:, link: other_product, email: "buyer@example.com", created_at: 2.months.ago)
        yesterday = create(:purchase, seller:, link: other_product, email: "buyer@example.com", created_at: 1.day.ago)
        create(:purchase, seller:, link: other_product, email: "someone-else@example.com")
        create(:purchase, email: "buyer@example.com")

        history = purchase_history

        expect(history[:count]).to eq(3)
        expect(history[:purchases].map { [_1[:id], _1[:product][:name], _1[:refunded]] }).to eq(
          [
            [purchase.external_id, product.name, false],
            [yesterday.external_id, "Second book", false],
            [refunded.external_id, "Second book", true],
          ]
        )
      end

      it "lists the purchases that the sales list finds for the same email" do
        email = purchase.email
        membership = create(:membership_purchase, seller:, link: membership_product, email:)
        create(:purchase, seller:, link: membership_product, email:, subscription: membership.subscription)
        trial = create(:free_trial_membership_purchase, seller:, link: create(:membership_product, :with_free_trial_enabled, user: seller), email:)
        create(:membership_purchase, seller:, link: membership_product, email:, is_archived_original_subscription_purchase: true)
        bundle = create(:purchase, seller:, link: other_product, email:, is_bundle_purchase: true)
        create(:purchase, seller:, link: product, email:, is_bundle_product_purchase: true)
        create(:purchase, seller:, link: product, email:, is_commission_completion_purchase: true)
        create(:free_purchase, :gift_receiver, seller:, link: product, email:)
        create(:failed_purchase, seller:, link: product, email:)
        index_model_records(Purchase)

        get :paged, params: { page: 1, query: email }
        listed = response.parsed_body["customers"].pluck("id")

        expect(listed).to match_array([purchase, membership, trial, bundle].map(&:external_id))
        history = purchase_history
        expect(history[:purchases].pluck(:id)).to match_array(listed)
        expect(history[:count]).to eq(4)
      end

      it "sends the newest rows and counts all of them" do
        stub_const("CustomersController::PURCHASE_HISTORY_SIZE", 2)
        create_list(:purchase, 2, seller:, link: other_product, email: purchase.email, created_at: 1.month.ago)

        history = purchase_history

        expect(history[:count]).to eq(3)
        expect(history[:purchases].size).to eq(2)
        expect(history[:purchases].first[:id]).to eq(purchase.external_id)
      end

      it "does not put purchases without an email together" do
        purchases = create_list(:purchase, 2, seller:, link: product)
        purchases.each { _1.update_columns(email: "") }

        expect(purchase_history(purchases.first)).to eq(count: 0, purchases: [])
      end

      it "loads the products and subscriptions of all rows at once" do
        email = purchase.email
        installment_product = create(:product, :with_installment_plan, user: seller)
        create_list(:purchase, 2, seller:, link: other_product, email:)
        create_list(:membership_purchase, 2, seller:, link: membership_product, email:)
        create_list(:installment_plan_purchase, 2, seller:, link: installment_product, email:)
        purchase_history

        queries = []
        callback = lambda do |*, payload|
          queries << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:cached]
        end
        history = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { purchase_history }

        expect(history[:purchases].size).to eq(7)
        # The shown purchase has no subscription and another product, and its own discount is left out,
        # so each match comes from a row of the history.
        {
          "product" => /FROM `links`.*`links`\.`id` = (#{[other_product, membership_product, installment_product].map(&:id).join("|")})\b/m,
          "subscription" => /FROM `subscriptions`.*`subscriptions`\.`id` = \d+/m,
          "payment option" => /FROM `payment_options`.*`payment_options`\.`(id|subscription_id)` = \d+/m,
          "installment plan snapshot" => /FROM `installment_plan_snapshots`.*`payment_option_id` = \d+/m,
          "original purchase" => /SELECT `purchases`\.\* FROM `purchases` WHERE `purchases`\.`subscription_id` = \d+ AND \(\(`purchases`\.`flags`/m,
          "discount" => /FROM `purchase_offer_code_discounts`.*`purchase_id` = (?!#{purchase.id}\b)\d+/m,
        }.each do |label, per_row_pattern|
          expect(label => queries.grep(per_row_pattern)).to eq(label => [])
        end
      end
    end

    context "when the signed-in user lacks email-creation permission" do
      let(:support_user) { create(:user) }

      before do
        create(:team_membership, user: support_user, seller:, role: TeamMembership::ROLE_SUPPORT)
        cookies.encrypted[:current_seller_id] = seller.id
        sign_in support_user
      end

      it "does not let support users email customers even when an audience exists" do
        get :show, params: { purchase_id: purchase.external_id }

        expect(response).to be_successful
        expect(inertia.props[:can_email]).to eq(false)
      end
    end
  end

  describe "GET paged" do
    let(:product) { create(:product, user: seller, name: "Product 1", price_cents: 100) }
    let!(:purchases) do
      create_list :purchase, 6, seller:, link: product do |purchase, i|
        purchase.update!(full_name: "Customer #{i}", email: "customer#{i}@gumroad.com", created_at: ActiveSupport::TimeZone[seller.timezone].parse("January #{i + 1} 2023"), license: create(:license, link: product, purchase:))
      end
    end

    before do
      index_model_records(Purchase)
      stub_const("CustomersController::CUSTOMERS_PER_PAGE", 3)
    end

    it "returns HTTP success and assigns the correct instance variables" do
      customer_ids = -> (res) { res.parsed_body.deep_symbolize_keys[:customers].map { _1[:id] } }

      get :paged, params: { page: 2, sort: { key: "created_at", direction: "asc" } }
      expect(response).to be_successful
      expect(customer_ids[response]).to eq(purchases[3..].map(&:external_id))

      get :paged, params: { page: 1, query: "customer0" }
      expect(response).to be_successful
      expect(customer_ids[response]).to eq([purchases.first.external_id])

      get :paged, params: { page: 1, query: purchases.first.license.serial }
      expect(response).to be_successful
      expect(customer_ids[response]).to eq([purchases.first.external_id])

      get :paged, params: { page: 1, created_after: ActiveSupport::TimeZone[seller.timezone].parse("January 3 2023"), created_before: ActiveSupport::TimeZone[seller.timezone].parse("January 4 2023") }
      expect(response).to be_successful
      expect(customer_ids[response]).to match_array([purchases.third.external_id, purchases.fourth.external_id])
    end

    it "ignores blank date filters instead of raising" do
      get :paged, params: { page: 1, created_after: "", created_before: "" }

      expect(response).to be_successful
      expect(response.parsed_body.deep_symbolize_keys[:customers].size).to eq(3)
    end

    it "ignores a nested page param instead of raising" do
      get :paged, params: { page: { a: "1" } }

      expect(response).to be_successful
      expect(response.parsed_body.deep_symbolize_keys[:customers].size).to eq(3)
    end

    # `?query[]=x` and `?query[a]=x` reach the service as an Array or ActionController::Parameters,
    # where the fulltext build's String methods do not exist.
    { "an array" => ["customer1"], "a hash" => { "a" => "customer1" } }.each do |label, shape|
      it "ignores a query param that arrives as #{label}" do
        get :paged, params: { page: 1, query: shape }

        expect(response).to be_successful
        expect(response.parsed_body.deep_symbolize_keys[:customers].size).to eq(3)
      end
    end

    # `?created_after[]=x` / `?created_before[a]=x` reach `TimeZone#parse` as an Array or
    # ActionController::Parameters and raise TypeError; `?sort[]=a` / `?sort=a` have no `dig`.
    it "ignores non-scalar date and sort params instead of raising" do
      get :paged, params: { page: 1, created_after: ["x"], created_before: { "a" => "x" } }
      expect(response).to be_successful
      expect(response.parsed_body.deep_symbolize_keys[:customers].size).to eq(3)

      get :paged, params: { page: 1, sort: ["a"] }
      expect(response).to be_successful

      get :paged, params: { page: 1, sort: "name" }
      expect(response).to be_successful
      expect(response.parsed_body.deep_symbolize_keys[:customers].size).to eq(3)
    end

    it "ignores a non-scalar minimum_license_uses filter instead of raising" do
      Feature.activate_user(:license_uses_sales_filter, seller)
      purchases.first.license.update!(uses: 10)

      get :paged, params: { page: 1, minimum_license_uses: ["5"] }
      expect(response).to be_successful
      expect(response.parsed_body.deep_symbolize_keys[:customers].size).to eq(3)
    end

    it "ignores a non-numeric amount filter instead of raising" do
      seller.update!(currency_type: Currency::EUR)
      allow(controller).to receive(:get_rate).and_return("1.0")

      get :paged, params: { page: 1, minimum_amount_cents: "1) or (1=1", maximum_amount_cents: "1) or (1=1" }

      expect(response).to be_successful
      expect(response.parsed_body.deep_symbolize_keys[:customers].size).to eq(3)
    end

    describe "failure pending filter" do
      let(:membership_product) { create(:membership_product, user: seller) }
      let!(:failing_subscription) do
        create(:membership_purchase, link: membership_product, seller:).subscription.tap do |subscription|
          travel(1.minute) { create(:membership_purchase, link: membership_product, seller:, subscription:, is_original_subscription_purchase: false, purchase_state: "failed") }
        end
      end

      before { index_model_records(Purchase) }

      it "returns only memberships inside the payment retry window" do
        get :paged, params: { page: 1, failure_pending_only: "true" }

        expect(response).to be_successful
        body = response.parsed_body.deep_symbolize_keys
        expect(body[:customers].map { _1[:id] }).to eq([failing_subscription.original_purchase.external_id])
        expect(body[:customers].first[:subscription][:status]).to eq("pending_failure")
        expect(body[:count]).to eq(1)
      end

      it "does not filter when the param is absent" do
        get :paged, params: { page: 1 }

        expect(response.parsed_body.deep_symbolize_keys[:count]).to eq(7)
      end
    end

    describe "minimum license uses filter" do
      before do
        purchases.first.license.update!(uses: 10)
        purchases.second.license.update!(uses: 5)
        purchases.third.license.update!(uses: 1)
        index_model_records(Purchase)
      end

      let(:customer_ids) { -> (res) { res.parsed_body.deep_symbolize_keys[:customers].map { _1[:id] } } }

      context "when the :license_uses_sales_filter feature is active for the seller" do
        before { Feature.activate_user(:license_uses_sales_filter, seller) }

        it "filters by minimum license uses" do
          get :paged, params: { page: 1, minimum_license_uses: 5 }
          expect(response).to be_successful
          expect(customer_ids[response]).to match_array([purchases.first.external_id, purchases.second.external_id])

          get :paged, params: { page: 1, minimum_license_uses: 10 }
          expect(response).to be_successful
          expect(customer_ids[response]).to match_array([purchases.first.external_id])
        end

        it "keeps sales without a license when the minimum is zero" do
          purchases.third.license.destroy!
          index_model_records(Purchase)

          get :paged, params: { page: 1, minimum_license_uses: 0 }
          expect(response).to be_successful
          expect(response.parsed_body["count"]).to eq(purchases.size)
        end
      end

      context "when the :license_uses_sales_filter feature is inactive for the seller" do
        it "ignores the minimum_license_uses param" do
          get :paged, params: { page: 1 }
          expect(response).to be_successful
          expected_customer_ids = customer_ids[response]

          get :paged, params: { page: 1, minimum_license_uses: 10 }
          expect(response).to be_successful
          expect(customer_ids[response]).to eq(expected_customer_ids)
        end
      end
    end

    describe "sorting by product name" do
      let(:customer_ids) { -> (res) { res.parsed_body.deep_symbolize_keys[:customers].map { _1[:id] } } }
      let(:banana_product) { create(:product, user: seller, name: "Banana Pack") }
      let(:apple_product) { create(:product, user: seller, name: "Apple Pack") }
      let!(:banana_purchase) { create(:purchase, seller:, link: banana_product) }
      let!(:apple_purchase) { create(:purchase, seller:, link: apple_product) }

      before do
        stub_const("CustomersController::CUSTOMERS_PER_PAGE", 10)
        index_model_records(Purchase)
      end

      it "sorts by product name in both directions" do
        get :paged, params: { page: 1, sort: { key: "product_name", direction: "asc" } }
        expect(response).to be_successful
        expect(customer_ids[response].first(2)).to eq([apple_purchase.external_id, banana_purchase.external_id])

        get :paged, params: { page: 1, sort: { key: "product_name", direction: "desc" } }
        expect(response).to be_successful
        expect(customer_ids[response].index(banana_purchase.external_id)).to be < customer_ids[response].index(apple_purchase.external_id)
      end

      it "falls back to the default sort for keys outside the whitelist" do
        get :paged, params: { page: 1, sort: { key: "email", direction: "asc" } }
        expect(response).to be_successful
        # Default is created_at desc — the two newest purchases come first.
        expect(customer_ids[response].first(2)).to match_array([banana_purchase.external_id, apple_purchase.external_id])
      end
    end

    context "N+1 query prevention" do
      # Purchase#linked_license short-circuits on link.is_licensed?, so without this override the
      # inherited purchases' licenses are never read and the license assertion passes vacuously.
      let(:product) { create(:product, user: seller, name: "Product 1", price_cents: 100, is_licensed: true) }
      let(:physical_product) { create(:physical_product, user: seller, name: "Physical product") }
      let(:membership_product) { create(:membership_product, user: seller, name: "Membership") }
      let(:installment_plan_product) { create(:product, :with_installment_plan, user: seller, name: "Installment plan product") }

      before do
        # Rails renders a single-owner preload as `WHERE x = <id>`, the same shape as the per-row
        # query asserted against below, so every association needs at least two owners on one page.
        stub_const("CustomersController::CUSTOMERS_PER_PAGE", 20)

        purchases.each { create(:purchase_custom_field, purchase: _1, name: "Company", value: "Acme") }

        # The SKU is a regression guard: preloading through variant_attributes raises
        # AssociationNotFoundError once a Sku is in the result set.
        3.times do
          physical_purchase = create(:physical_purchase, seller:, link: physical_product,
                                                         variant_attributes: [create(:sku, link: physical_product)])
          create(:shipment, purchase: physical_purchase)
        end
        3.times { create(:membership_purchase, seller:, link: membership_product) }
        # Subscription#recurrence takes the installment-plan branch for these, reading the payment
        # option's snapshot rather than its price.
        3.times { create(:installment_plan_purchase, seller:, link: installment_plan_product) }
        # cents_refundable reads amount_refunded_cents, which SUMs refunds per row unless preloaded.
        purchases.first(2).each { create(:refund, purchase: _1, amount_cents: 50) }
        # The lost-dispute pill reads the dispute on the purchase or on its charge.
        Feature.activate_user(CustomerPresenter::LOST_DISPUTE_PILL_FEATURE, seller)
        disputed = Purchase.where(link: [physical_product, membership_product]).order(:id).to_a
        disputed.each { _1.update!(chargeback_date: Time.current) }
        disputed.first(3).each { create(:dispute, purchase: _1, state: :lost, lost_at: Time.current) }
        disputed.last(3).each do |purchase|
          charge = create(:charge, seller:)
          charge.purchases << purchase
          create(:dispute_on_charge, charge:, state: :lost, lost_at: Time.current)
        end

        index_model_records(Purchase)
      end

      it "does not issue per-row association queries for the data every Sales row renders" do
        # Pre-warm feature flags, the policy's team membership lookup and AR column caches,
        # none of which repeat per row.
        get :paged, params: { page: 1 }
        expect(response).to be_successful

        queries = []
        callback = lambda do |_name, _start, _finish, _id, payload|
          sql = payload[:sql]
          next if payload[:name] == "SCHEMA" || payload[:cached]
          queries << sql if sql.present? && sql.start_with?("SELECT")
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          get :paged, params: { page: 1 }
        end

        expect(response).to be_successful
        # Guards every assertion below, which pass vacuously on a short page.
        expect(response.parsed_body["customers"].size).to eq(15)
        expect(response.parsed_body["customers"].count { _1["dispute_lost"] }).to eq(6)

        # A batched preload reads `... IN (...)`. A bare `= <id>` is the per-row shape
        # CustomerPresenter#customer triggers for an association load_sales does not preload.
        {
          "purchase custom field" => /FROM `purchase_custom_fields`.*`purchase_custom_fields`\.`purchase_id` = \d+/m,
          "license" => /FROM `licenses`.*`licenses`\.`purchase_id` = \d+/m,
          "subscription" => /FROM `subscriptions`.*`subscriptions`\.`id` = \d+/m,
          "shipment" => /FROM `shipments`.*`shipments`\.`purchase_id` = \d+/m,
          "payment option" => /FROM `payment_options`.*`payment_options`\.`id` = \d+/m,
          "installment plan snapshot" => /FROM `installment_plan_snapshots`.*`payment_option_id` = \d+/m,
          "dispute of purchase" => /FROM `disputes`.*`disputes`\.`purchase_id` = \d+/m,
          "dispute of charge" => /FROM `disputes`.*`disputes`\.`charge_id` = \d+/m,
          "charge" => /FROM `charges`.*`(?:charge_purchases`\.`purchase_id|charges`\.`id)` = \d+/m,
          "refund sum" => /SUM\(`refunds`\.`amount_cents`\).*`refunds`\.`purchase_id` = \d+/m,
          # Scoped to the flags-filtered original_purchase shape on purpose. The COUNT from
          # remaining_charges_count and the ORDER BY from pending_failure? are known residuals
          # that no preload fixes, and they hit the same table.
          "subscription original purchase" => /SELECT `purchases`\.\* FROM `purchases` WHERE `purchases`\.`subscription_id` = \d+ AND \(\(`purchases`\.`flags`/m,
        }.each do |label, per_row_pattern|
          per_row = queries.grep(per_row_pattern)
          expect(per_row).to be_empty,
                             "Expected no per-row #{label} queries, got #{per_row.size}:\n#{per_row.join("\n")}"
        end
      end
    end
  end

  describe "GET paged with active_customers_only filter" do
    let(:product) { create(:product, user: seller, name: "Product 1", price_cents: 100) }
    let(:customer_ids) { -> (res) { res.parsed_body.deep_symbolize_keys[:customers].map { _1[:id] } } }

    it "excludes customers with deactivated or cancelled subscriptions" do
      active_purchase = create(:membership_purchase, seller:, link: product)
      deactivated_purchase = create(:membership_purchase, seller:, link: product)
      deactivated_purchase.subscription.deactivate!
      cancelled_purchase = create(:membership_purchase, seller:, link: product)
      cancelled_purchase.subscription.update!(cancelled_at: 2.days.ago)
      pending_cancellation_purchase = create(:membership_purchase, seller:, link: product)
      pending_cancellation_purchase.subscription.update!(cancelled_at: 2.days.from_now)
      index_model_records(Purchase)

      get :paged, params: { page: 1, active_customers_only: true }
      expect(response).to be_successful
      expect(customer_ids[response]).to match_array([active_purchase.external_id])
    end

    it "returns all customers when filter is not active" do
      active_purchase = create(:membership_purchase, seller:, link: product)
      cancelled_purchase = create(:membership_purchase, seller:, link: product)
      cancelled_purchase.subscription.update!(cancelled_at: 2.days.ago)
      index_model_records(Purchase)

      get :paged, params: { page: 1, active_customers_only: false }
      expect(response).to be_successful
      expect(customer_ids[response]).to match_array([active_purchase.external_id, cancelled_purchase.external_id])
    end
  end

  describe "GET paged when Elasticsearch times out" do
    it "returns 504" do
      allow(PurchaseSearchService).to receive(:search).and_raise(Faraday::TimeoutError)

      get :paged, params: { page: 1 }

      expect(response).to have_http_status(:gateway_timeout)
      expect(response.parsed_body).to eq("success" => false, "error" => "request timed out")
    end
  end

  describe "GET paged with more than 10k customers" do
    let(:product) { create(:product, user: seller) }

    it "caps the advertised page count and clamps the ES `from` to the last legal window" do
      requested_from = nil
      allow(PurchaseSearchService).to receive(:search) do |options|
        requested_from = options[:from]
        double("sales", results: double("results", total: 30_000), records: Purchase.none)
      end

      get :paged, params: { page: 501 }

      expect(response).to be_successful
      body = response.parsed_body.deep_symbolize_keys
      # 30k sales at 20/page would be 1500 pages, but the ES window is only 10k hits.
      expect(body[:pagination][:pages]).to eq(500)
      expect(body[:pagination][:page]).to eq(500)
      # Page 501 (0-indexed 500) is clamped to the last legal offset, not from+size = 14700.
      expect(requested_from).to eq(9_980)
    end

    it "renders a 400 (not a 500) if ES still rejects an over-window query" do
      allow(PurchaseSearchService).to receive(:search).and_raise(Elasticsearch::Transport::Transport::Errors::BadRequest)
      expect(ErrorNotifier).to receive(:notify).with(instance_of(Elasticsearch::Transport::Transport::Errors::BadRequest))

      get :paged, params: { page: 501 }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq("success" => false, "error" => "search failed")
    end
  end

  describe "GET charges" do
    before do
      @product = create(:product, user: seller)
      @subscription = create(:subscription, link: @product, user: create(:user))
      @original_purchase = create(:purchase, link: @product, price_cents: 100,
                                             is_original_subscription_purchase: true, subscription: @subscription, created_at: 1.day.ago)
      @purchase1 = create(:purchase, link: @product, price_cents: 100,
                                     is_original_subscription_purchase: false, subscription: @subscription, created_at: 1.day.from_now)
      @purchase2 = create(:purchase, link: @product, price_cents: 100,
                                     is_original_subscription_purchase: false, subscription: @subscription, created_at: 2.days.from_now)
      @upgrade_purchase = create(:purchase, link: @product, price_cents: 200,
                                            is_original_subscription_purchase: false, subscription: @subscription, created_at: 3.days.from_now, is_upgrade_purchase: true)
      @new_original_purchase = create(:purchase, link: @product, price_cents: 300,
                                                 is_original_subscription_purchase: true, subscription: @subscription, created_at: 3.days.ago, purchase_state: "not_charged")
    end

    it_behaves_like "authorize called for action", :get, :customer_charges do
      let(:record) { Purchase }
      let(:policy_klass) { Audience::PurchasePolicy }
      let(:policy_method) { :index? }
      let(:request_params) { { purchase_id: @original_purchase.external_id } }
    end

    let!(:chargedback_purchase) do
      create(:purchase, link: @product, price_cents: 100, chargeback_date: DateTime.current,
                        is_original_subscription_purchase: false, subscription: @subscription, created_at: 1.day.from_now)
    end

    before { Feature.activate_user(:react_customers_page, seller) }

    context "when purchase is an original subscription purchase" do
      it "returns all recurring purchases" do
        get :customer_charges, params: { purchase_id: @original_purchase.external_id, purchase_email: @original_purchase.email }
        expect(response).to be_successful
        expect(response.parsed_body.map { _1["id"] }).to match_array([@original_purchase.external_id, @purchase1.external_id, @purchase2.external_id, @upgrade_purchase.external_id, chargedback_purchase.external_id])
      end
    end

    context "when purchase is a commission deposit purchase", :vcr do
      let!(:commission) { create(:commission) }

      before do
        sign_in commission.deposit_purchase.seller
        commission.files.attach(file_fixture("test.pdf"))
        commission.create_completion_purchase!
      end

      it "returns the deposit and completion purchases" do
        get :customer_charges, params: { purchase_id: commission.deposit_purchase.external_id, purchase_email: commission.deposit_purchase.email }
        expect(response).to be_successful
        expect(response.parsed_body.map { _1["id"] }).to eq([commission.deposit_purchase.external_id, commission.completion_purchase.external_id])
      end
    end

    context "when the purchase isn't found" do
      it "returns 404" do
        expect do
          get :customer_charges, params: { purchase_id: "fake" }
        end.to raise_error(ActiveRecord::RecordNotFound)
      end

      it "returns 404 for another seller's purchase" do
        purchase = create(:purchase)
        expect do
          get :customer_charges, params: { purchase_id: purchase.external_id, purchase_email: purchase.email }
        end.to raise_error(ActiveRecord::RecordNotFound)
      end
    end
  end

  describe "GET customer_emails" do
    it_behaves_like "authorize called for action", :get, :customer_emails do
      let(:record) { Purchase }
      let(:policy_klass) { Audience::PurchasePolicy }
      let(:policy_method) { :index? }
      let(:request_params) { { purchase_id: "hello" } }
    end

    context "with classic product" do
      before do
        @product = create(:product, user: seller)
        now = Time.current
        @purchase = create(:purchase, link: @product, created_at: now - 15.seconds)
        @post1 = create(:installment, link: @product, published_at: now - 10.seconds)
        @post2 = create(:installment, link: @product, published_at: now - 5.seconds)
        @post3 = create(:installment, link: @product, published_at: nil)
      end

      it "returns 404 if no purchase" do
        expect do
          get :customer_emails, params: { purchase_id: "hello" }
        end.to raise_error(ActiveRecord::RecordNotFound)
      end

      it "returns success true with only receipt default values" do
        get :customer_emails, params: { purchase_id: @purchase.external_id }
        expect(response).to be_successful
        expect(response.parsed_body.size).to eq 1
        expect(response.parsed_body[0]["type"]).to eq("receipt")
        expect(response.parsed_body[0]["id"]).to be_present
        expect(response.parsed_body[0]["name"]).to eq "Receipt"
        expect(response.parsed_body[0]["state"]).to eq "Delivered"
        expect(response.parsed_body[0]["state_at"]).to be_present
        expect(response.parsed_body[0]["url"]).to eq receipt_purchase_url(@purchase.external_id, email: @purchase.email)
      end

      it "returns success true with only receipt" do
        create(:customer_email_info_opened, purchase: @purchase)
        get :customer_emails, params: { purchase_id: @purchase.external_id }
        expect(response).to be_successful
        expect(response.parsed_body.size).to eq 1
        expect(response.parsed_body[0]["type"]).to eq("receipt")
        expect(response.parsed_body[0]["id"]).to eq(@purchase.external_id)
        expect(response.parsed_body[0]["name"]).to eq "Receipt"
        expect(response.parsed_body[0]["state"]).to eq "Opened"
        expect(response.parsed_body[0]["state_at"]).to be_present
        expect(response.parsed_body[0]["url"]).to eq receipt_purchase_url(@purchase.external_id, email: @purchase.email)
      end

      it "returns success true with receipt and posts" do
        create(:customer_email_info_opened, purchase: @purchase)
        create(:creator_contacting_customers_email_info_delivered, installment: @post1, purchase: @purchase)
        create(:creator_contacting_customers_email_info_opened, installment: @post2, purchase: @purchase)
        create(:creator_contacting_customers_email_info_delivered, installment: @post3, purchase: @purchase)
        post_from_diff_user = create(:installment, link: @product, seller: create(:user), published_at: Time.current)
        create(:creator_contacting_customers_email_info_delivered, installment: post_from_diff_user, purchase: @purchase)
        get :customer_emails, params: { purchase_id: @purchase.external_id }
        expect(response).to be_successful
        expect(response.parsed_body.count).to eq 4

        expect(response.parsed_body[0]["type"]).to eq("receipt")
        expect(response.parsed_body[0]["id"]).to eq @purchase.external_id
        expect(response.parsed_body[0]["state"]).to eq "Opened"
        expect(response.parsed_body[0]["url"]).to eq receipt_purchase_url(@purchase.external_id, email: @purchase.email)

        expect(response.parsed_body[1]["type"]).to eq("post")
        expect(response.parsed_body[1]["id"]).to eq @post2.external_id
        expect(response.parsed_body[1]["state"]).to eq "Opened"

        expect(response.parsed_body[2]["type"]).to eq("post")
        expect(response.parsed_body[2]["id"]).to eq @post1.external_id
        expect(response.parsed_body[2]["state"]).to eq "Delivered"

        expect(response.parsed_body[3]["type"]).to eq("post")
        expect(response.parsed_body[3]["id"]).to eq @post3.external_id
        expect(response.parsed_body[3]["state"]).to eq "Delivered"
      end

      # A bounce that overtook the send leaves the row with no timestamp at all.
      it "returns a post whose email info has no state timestamp" do
        create(:creator_contacting_customers_email_info, installment: @post1, purchase: @purchase)
        get :customer_emails, params: { purchase_id: @purchase.external_id }
        expect(response).to be_successful
        expect(response.parsed_body[1]["type"]).to eq("post")
        expect(response.parsed_body[1]["state"]).to eq "Created"
        expect(response.parsed_body[1]["state_at"]).to be_present
      end

      it "returns a receipt whose email info has no state timestamp" do
        create(:customer_email_info, purchase: @purchase)
        get :customer_emails, params: { purchase_id: @purchase.external_id }
        expect(response).to be_successful
        expect(response.parsed_body[0]["state"]).to eq "Created"
        expect(response.parsed_body[0]["state_at"]).to be_present
      end
    end

    context "with subscription product" do
      it "returns all receipts and posts ordered by date" do
        product = create(:membership_product, subscription_duration: "monthly", user: seller)
        buyer = create(:user, credit_card: create(:credit_card))
        subscription = create(:subscription, link: product, user: buyer)

        travel_to 1.month.ago

        original_purchase = create(:purchase_with_balance,
                                   link: product,
                                   seller: product.user,
                                   subscription:,
                                   purchaser: buyer,
                                   is_original_subscription_purchase: true)
        create(:customer_email_info_opened, purchase: original_purchase)

        travel_back

        first_post = create(:published_installment, link: product, name: "Thanks for buying!")

        travel 1

        recurring_purchase = create(:purchase_with_balance,
                                    link: product,
                                    seller: product.user,
                                    subscription:,
                                    purchaser: buyer)

        travel 1

        second_post = create(:published_installment, link: product, name: "Will you review my course?")
        create(:creator_contacting_customers_email_info_opened, installment: second_post, purchase: original_purchase)

        travel 1

        # Second receipt email opened after the posts were published, should still be ordered by time of purchase
        create(:customer_email_info_opened, purchase: recurring_purchase)
        # First post delivered after second one; should still be ordered by publish time
        create(:creator_contacting_customers_email_info_delivered, installment: first_post, purchase: original_purchase)

        # A post sent to customers of the same product, but with filters that didn't match this purchase
        unrelated_post = create(:published_installment, link: product, name: "Message to other folks!")
        create(:creator_contacting_customers_email_info_delivered, installment: unrelated_post)

        get :customer_emails, params: { purchase_id: original_purchase.external_id }

        expect(response).to be_successful

        expect(response.parsed_body.count).to eq 4

        expect(response.parsed_body[0]["type"]).to eq("receipt")
        expect(response.parsed_body[0]["id"]).to eq original_purchase.external_id
        expect(response.parsed_body[0]["name"]).to eq "Receipt"
        expect(response.parsed_body[0]["state"]).to eq "Opened"
        expect(response.parsed_body[0]["url"]).to eq receipt_purchase_url(original_purchase.external_id, email: original_purchase.email)


        expect(response.parsed_body[1]["type"]).to eq("receipt")
        expect(response.parsed_body[1]["id"]).to eq recurring_purchase.external_id
        expect(response.parsed_body[1]["name"]).to eq "Receipt"
        expect(response.parsed_body[1]["state"]).to eq "Opened"
        expect(response.parsed_body[1]["url"]).to eq receipt_purchase_url(recurring_purchase.external_id, email: recurring_purchase.email)

        expect(response.parsed_body[2]["type"]).to eq("post")
        expect(response.parsed_body[2]["id"]).to eq second_post.external_id
        expect(response.parsed_body[2]["state"]).to eq "Opened"

        expect(response.parsed_body[3]["type"]).to eq("post")
        expect(response.parsed_body[3]["id"]).to eq first_post.external_id
        expect(response.parsed_body[3]["state"]).to eq "Delivered"
      end

      it "includes receipts for free trial original purchases" do
        product = create(:membership_product, :with_free_trial_enabled)
        original_purchase = create(:membership_purchase, link: product, is_free_trial_purchase: true, purchase_state: "not_charged")
        create(:customer_email_info_opened, purchase: original_purchase)

        sign_in product.user
        get :customer_emails, params: { purchase_id: original_purchase.external_id }

        expect(response).to be_successful

        expect(response.parsed_body.count).to eq 1

        email_info  = response.parsed_body[0]
        expect(email_info["type"]).to eq("receipt")
        expect(email_info["id"]).to eq original_purchase.external_id
        expect(email_info["name"]).to eq "Receipt"
        expect(email_info["state"]).to eq "Opened"
        expect(email_info["url"]).to eq receipt_purchase_url(original_purchase.external_id, email: original_purchase.email)
      end
    end

    context "when the purchase uses a charge receipt" do
      let(:product) { create(:product, user: seller) }
      let(:purchase) { create(:purchase, link: product) }
      let(:charge) { create(:charge, purchases: [purchase], seller:) }
      let(:order) { charge.order }
      let!(:email_info) do
        create(
          :customer_email_info,
          purchase_id: nil,
          state: :opened,
          opened_at: Time.current,
          email_name: SendgridEventInfo::RECEIPT_MAILER_METHOD,
          email_info_charge_attributes: { charge_id: charge.id }
        )
      end

      before do
        order.purchases << purchase
      end

      it "returns EmailInfo from charge" do
        get :customer_emails, params: { purchase_id: purchase.external_id }
        expect(response).to be_successful

        expect(response.parsed_body.count).to eq 1
        email_info  = response.parsed_body[0]
        expect(email_info["type"]).to eq("receipt")
        expect(email_info["id"]).to eq purchase.external_id
        expect(email_info["name"]).to eq "Receipt"
        expect(email_info["state"]).to eq "Opened"
        expect(email_info["url"]).to eq receipt_purchase_url(purchase.external_id, email: purchase.email)
      end
    end
  end

  describe "GET missed_posts" do
    before do
      @product = create(:product, user: seller)
      # installments.published_at is a DATETIME with no sub-second precision, so
      # three posts created with Time.current usually share one timestamp and fall
      # back to the id tiebreak, but land out of order whenever creation happens to
      # straddle a second boundary. Pin distinct timestamps (oldest to newest) so the
      # newest-first ordering this endpoint promises is asserted deterministically.
      @post1 = create(:installment, link: @product, published_at: 3.days.ago)
      @post2 = create(:installment, link: @product, published_at: 2.days.ago)
      @post3 = create(:installment, link: @product, published_at: 1.day.ago)
      @unpublished_post = create(:installment, link: @product)
      @purchase = create(:purchase, link: @product)
      create(:creator_contacting_customers_email_info_delivered, installment: @post1, purchase: @purchase)
    end

    it_behaves_like "authorize called for action", :get, :missed_posts do
      let(:record) { Purchase }
      let(:policy_klass) { Audience::PurchasePolicy }
      let(:policy_method) { :index? }
      let(:request_params) { { purchase_id: @purchase.external_id } }
    end

    it "returns success true with missed updates" do
      get :missed_posts, params: { purchase_id: @purchase.external_id, purchase_email: @purchase.email }
      expect(response).to be_successful
      expect(response.parsed_body.count).to eq(2)
      expect(response.parsed_body[0]["name"]).to eq(@post3.name)
      expect(response.parsed_body[0]["published_at"].to_date).to eq(@post3.published_at.to_date)
      expect(response.parsed_body[0]["url"]).to eq(custom_domain_view_post_url(host: seller.subdomain_with_protocol, slug: @post3.slug))
      expect(response.parsed_body[1]["name"]).to eq(@post2.name)
      expect(response.parsed_body[1]["published_at"].to_date).to eq(@post2.published_at.to_date)
      expect(response.parsed_body[1]["url"]).to eq(custom_domain_view_post_url(host: seller.subdomain_with_protocol, slug: @post2.slug))
      expect(response.parsed_body[2]).to eq(nil)
    end

    context "when the purchase is a bundle product purchase" do
      it "excludes receipts" do
        purchase = create(:purchase, is_bundle_product_purchase: true)
        sign_in purchase.seller
        get :missed_posts, params: { purchase_id: purchase.external_id, purchase_email: purchase.email }
        expect(response).to be_successful
        expect(response.parsed_body).to eq([])
      end
    end

    it "returns 404 if no purchase" do
      expect do
        get :missed_posts, params: { purchase_id: "hello" }
      end.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "returns 404 for another seller's purchase" do
      purchase = create(:purchase)
      expect do
        get :missed_posts, params: { purchase_id: purchase.external_id, purchase_email: purchase.email }
      end.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe "GET product_purchases" do
    let(:purchase) { create(:purchase, link: create(:product, :bundle, user: seller), seller:) }

    before { purchase.create_artifacts_and_send_receipt! }

    it_behaves_like "authorize called for action", :get, :missed_posts do
      let(:record) { Purchase }
      let(:policy_klass) { Audience::PurchasePolicy }
      let(:policy_method) { :index? }
      let(:request_params) { { purchase_id: purchase.external_id } }
    end

    it "returns product purchases" do
      get :product_purchases, params: { purchase_id: purchase.external_id }
      expect(response.parsed_body.map(&:deep_symbolize_keys)).to eq(
        purchase.product_purchases.map { CustomerPresenter.new(purchase: _1).customer(pundit_user: SellerContext.new(user: seller, seller:)) }
      )
    end

    context "no product purchases" do
      it "returns an empty array" do
        get :product_purchases, params: { purchase_id: create(:purchase, seller:, link: create(:product, user: seller)).external_id }
        expect(response.parsed_body).to eq([])
      end
    end
  end
end
