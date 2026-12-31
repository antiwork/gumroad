# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"

describe AnalyticsController do
  render_views

  let(:seller) { create(:named_seller) }

  include_context "with user signed in as admin for seller"

  describe "GET data_by_checkout" do
    it_behaves_like "authorize called for action", :get, :data_by_checkout do
      let(:record) { :analytics }
      let(:policy_method) { :index? }
    end

    it "returns the seller's funnel rows as JSON and as CSV" do
      product = create(:product, user: seller)
      CheckoutFunnelDaily.create!(seller_id: seller.id, product_id: product.id, date: Date.current - 3, visitors: 5, abandoned: 2, computed_at: Time.current)
      params = { start_time: 1.week.ago.to_date.to_s, end_time: Date.current.to_s }

      get :data_by_checkout, params: params, format: :json
      expect(response.parsed_body["rows"].map { _1.slice("visitors", "abandoned") }).to eq([{ "visitors" => 5, "abandoned" => 2 }])

      get :data_by_checkout, params: params, format: :csv
      expect(response.media_type).to eq("text/csv")
      expect(response.body).to include("Checkout visitors")
    end
  end

  describe "POST data_by_checkout" do
    it "exports daily rows for the selected products in the selected range" do
      product = create(:product, user: seller)
      excluded = create(:product, user: seller)
      other = create(:product)
      date = Date.current - 3
      [product, excluded, other].each do |item|
        CheckoutFunnelDaily.create!(seller_id: item.user_id, product_id: item.id, date:, visitors: 5, abandoned: 2, computed_at: Time.current)
      end
      CheckoutFunnelDaily.create!(seller_id: seller.id, product_id: product.id, date: date - 1, visitors: 7, abandoned: 4, computed_at: Time.current)

      post :data_by_checkout, format: :csv, params: { start_time: date.to_s, end_time: date.to_s, product_permalinks: [product.unique_permalink, other.unique_permalink] }

      expect(CSV.parse(response.body, headers: true).map { [_1["Date (UTC)"], _1["Product"], _1["Checkout visitors"]] }).to eq([[date.iso8601, product.name, "5"]])
    end
  end

  describe "GET index" do
    it_behaves_like "authorize called for action", :get, :index do
      let(:record) { :analytics }
    end

    context "stripe connect requirements" do
      before do
        create(:merchant_account, user: seller)
        $redis.sadd(RedisKey.user_ids_with_payment_requirements_key, seller.id)
        @stripe_account = double
        allow(Stripe::Account).to receive(:retrieve).and_return(@stripe_account)
      end

      it "does not redirect to payout settings page if user not part of user_ids_with_payment_requirements_key" do
        $redis.srem(RedisKey.user_ids_with_payment_requirements_key, seller.id)

        get :index

        expect(response).to_not redirect_to(settings_payments_path)
      end

      it "redirects to payout settings page if compliance requests exist" do
        create(:user_compliance_info_request, user: seller, state: :requested)

        get :index

        expect(response).to redirect_to(settings_payments_path)
        expect(flash[:notice]).to eq("Urgent: We are required to collect more information from you to continue processing payments.")
      end

      it "redirects to payout settings page if capabilities missing" do
        allow(@stripe_account).to receive(:capabilities).and_return({})
        get :index

        expect(response).to redirect_to(settings_payments_path)
        expect(flash[:notice]).to eq("Urgent: We are required to collect more information from you to continue processing payments.")
      end

      it "removes from users that need requirements if capabilities are satisfied" do
        allow(@stripe_account).to receive(:capabilities).and_return({ card_payments: "active",
                                                                      legacy_payments: "active",
                                                                      transfers: "active" })

        get :index

        expect(response).to_not redirect_to(settings_payments_path)
        expect($redis.sismember(RedisKey.user_ids_with_payment_requirements_key, seller.id)).to eq(false)
      end
    end

    describe "when user is not qualified for analytics" do
      before :each do
        allow(controller.logged_in_user).to receive(:visible).and_return([])
        allow(controller.logged_in_user).to receive(:successful_or_preorder_authorization_successful).and_return([])
      end

      it "assigns props" do
        get :index
        expect(assigns(:analytics_props)).to_not be(nil)
      end
    end

    describe "when user is qualified for analytics" do
      before :each do
        allow(controller.logged_in_user).to receive(:visible).and_return([Link.new])
        allow(controller.logged_in_user).to receive(:successful_or_preorder_authorization_successful).and_return([Purchase.new])
        product = create(:product, user: seller)
        create(:purchase, link: product, price_cents: 100, purchase_state: "successful")
      end

      it "sets the last viewed dashboard cookie" do
        get :index

        expect(response.cookies["last_viewed_dashboard"]).to eq "sales"
      end

      it "assigns props" do
        get :index
        expect(assigns(:analytics_props)).to_not be(nil)
      end

      it "does not call prepare_demo" do
        expect(controller).to_not receive(:prepare_demo)
        get :index
      end

      it "attemps to create related LargeSeller record" do
        expect(LargeSeller).to receive(:create_if_warranted).with(controller.current_seller)
        get :index
      end
    end
  end

  shared_examples "supports start and end times" do |action_name|
    it "assigns the correct @start_date and @end_date" do
      get(action_name, params: {
            start_time: "Tue May 25 2021 14:32:31 GMT 0700 (Novosibirsk Standard Time)",
            end_time: "Wed Jun 23 2021 14:32:31 GMT 0700 (Novosibirsk Standard Time)",
          })
      expect(assigns(:start_date)).to eq(Date.new(2021, 5, 25))
      expect(assigns(:end_date)).to eq(Date.new(2021, 6, 23))
    end
  end

  describe "GET data_by_state" do
    it_behaves_like "supports start and end times", :data_by_state

    it_behaves_like "authorize called for action", :get, :data_by_state do
      let(:record) { :analytics }
      let(:policy_method) { :index? }
    end

    it "passes ranges wider than 366 days through unclamped" do
      start_time = "Mon Jan 01 2024 00:00:00 GMT-0000"
      end_time = "Tue Dec 31 2025 00:00:00 GMT-0000"
      expect_any_instance_of(CreatorAnalytics::CachingProxy).to receive(:data_for_dates).with(
        Date.new(2024, 1, 1),
        Date.new(2025, 12, 31),
        by: :state
      ).and_return({})
      get :data_by_state, params: { start_time:, end_time: }
    end

    it "does not clamp the date range when within the limit" do
      start_time = "Mon Jun 01 2025 00:00:00 GMT-0000"
      end_time = "Wed Jul 30 2025 00:00:00 GMT-0000"
      expect_any_instance_of(CreatorAnalytics::CachingProxy).to receive(:data_for_dates).with(
        Date.new(2025, 6, 1),
        Date.new(2025, 7, 30),
        by: :state
      ).and_return({})
      get :data_by_state, params: { start_time:, end_time: }
    end
  end

  describe "GET data_by_file" do
    let(:start_time) { "Mon Jun 01 2025 00:00:00 GMT-0000" }
    let(:end_time) { "Wed Jul 30 2025 00:00:00 GMT-0000" }

    it_behaves_like "supports start and end times", :data_by_file

    it_behaves_like "authorize called for action", :get, :data_by_file do
      let(:record) { :analytics }
      let(:policy_method) { :index? }
    end

    it "returns 404 while the feature is off for the seller" do
      expect(CreatorAnalytics::FileDownloads).not_to receive(:new)

      get :data_by_file, params: { start_time:, end_time: }

      expect(response).to have_http_status(:not_found)
    end

    context "when the feature is on for the seller" do
      before { Feature.activate_user(CreatorAnalytics::FileDownloads::FEATURE_FLAG, seller) }

      it "returns the per-file counts for the requested dates" do
        files = [{ id: "file-1", product_permalink: "abc", product_name: "Guide", name: "Chapter 1", deleted: false, downloads: 3, unique_buyers: 2 }]
        expect(CreatorAnalytics::FileDownloads).to receive(:new)
          .with(seller:, start_date: Date.new(2025, 6, 1), end_date: Date.new(2025, 7, 30))
          .and_return(instance_double(CreatorAnalytics::FileDownloads, by_file: files))

        get :data_by_file, params: { start_time:, end_time: }

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq("files" => files.map(&:stringify_keys))
      end

      it "returns 504 when the counts time out" do
        allow_any_instance_of(CreatorAnalytics::FileDownloads).to receive(:by_file).and_raise(WithMaxExecutionTime::QueryTimeoutError)

        get :data_by_file, params: { start_time:, end_time: }

        expect(response).to have_http_status(:gateway_timeout)
      end
    end
  end

  describe "GET data_by_customer" do
    let(:start_time) { "Mon Jun 01 2025 00:00:00 GMT-0000" }
    let(:end_time) { "Wed Jul 30 2025 00:00:00 GMT-0000" }

    it_behaves_like "authorize called for action", :get, :data_by_customer do
      let(:record) { :analytics }
      let(:policy_method) { :index? }
    end

    it "returns 404 while the feature is off for the seller" do
      get :data_by_customer, params: { start_time:, end_time: }

      expect(response).to have_http_status(:not_found)
    end

    context "when the feature is on for the seller" do
      before { Feature.activate_user(CreatorAnalytics::ReturningCustomers::FEATURE_FLAG, seller) }

      it "returns the report for the requested dates" do
        expect(CreatorAnalytics::ReturningCustomers).to receive(:new)
          .with(seller:, start_date: Date.new(2025, 6, 1), end_date: Date.new(2025, 7, 30))
          .and_call_original

        get :data_by_customer, params: { start_time:, end_time: }

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["summary"]).to include("customers" => 0, "returning_customers" => 0)
        expect(response.parsed_body["products"]).to eq([])
        expect(response.parsed_body["referrers"]).to eq([])
      end

      it "returns 504 when the range holds too many orders" do
        allow_any_instance_of(CreatorAnalytics::ReturningCustomers).to receive(:as_json).and_raise(CreatorAnalytics::Pagination::BudgetExceeded)

        get :data_by_customer, params: { start_time:, end_time: }

        expect(response).to have_http_status(:gateway_timeout)
      end
    end
  end

  describe "GET data_by_referral" do
    it_behaves_like "supports start and end times", :data_by_referral

    it_behaves_like "authorize called for action", :get, :data_by_referral do
      let(:record) { :analytics }
      let(:policy_method) { :index? }
    end

    it "passes ranges wider than 366 days through unclamped" do
      start_time = "Mon Jan 01 2024 00:00:00 GMT-0000"
      end_time = "Tue Dec 31 2025 00:00:00 GMT-0000"
      expect_any_instance_of(CreatorAnalytics::CachingProxy).to receive(:data_for_dates).with(
        Date.new(2024, 1, 1),
        Date.new(2025, 12, 31),
        by: :referral
      ).and_return({})
      get :data_by_referral, params: { start_time:, end_time: }
    end

    it "does not clamp the date range when within the limit" do
      start_time = "Mon Jun 01 2025 00:00:00 GMT-0000"
      end_time = "Wed Jul 30 2025 00:00:00 GMT-0000"
      expect_any_instance_of(CreatorAnalytics::CachingProxy).to receive(:data_for_dates).with(
        Date.new(2025, 6, 1),
        Date.new(2025, 7, 30),
        by: :referral
      ).and_return({})
      get :data_by_referral, params: { start_time:, end_time: }
    end

    it "serves hourly data via CreatorAnalytics::Web, bypassing the day-keyed cache" do
      start_time = "Sun Jun 01 2025 00:00:00 GMT-0000"
      end_time = "Tue Jun 03 2025 00:00:00 GMT-0000"
      web = instance_double(CreatorAnalytics::Web)
      expect(CreatorAnalytics::Web).to receive(:new).with(
        user: seller,
        dates: (Date.new(2025, 6, 1) .. Date.new(2025, 6, 3)).to_a,
        interval: "hour"
      ).and_return(web)
      expect(web).to receive(:by_referral).and_return({ "some" => "data" })

      get :data_by_referral, params: { start_time:, end_time:, interval: "hour" }

      expect(response).to be_successful
      expect(response.parsed_body).to eq("some" => "data")
    end

    it "rejects hourly requests with a reversed date range" do
      start_time = "Mon Jun 09 2025 00:00:00 GMT-0000"
      end_time = "Sun Jun 01 2025 00:00:00 GMT-0000"
      expect(CreatorAnalytics::Web).not_to receive(:new)

      get :data_by_referral, params: { start_time:, end_time:, interval: "hour" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq("error" => "Invalid date range.")
    end

    it "rejects hourly requests spanning more than 7 days" do
      start_time = "Sun Jun 01 2025 00:00:00 GMT-0000"
      end_time = "Mon Jun 09 2025 00:00:00 GMT-0000"
      expect(CreatorAnalytics::Web).not_to receive(:new)

      get :data_by_referral, params: { start_time:, end_time:, interval: "hour" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq("error" => "Date range cannot exceed 7 days for the hourly interval.")
    end

    it "returns 504 when the referral walk runs out of pagination budget" do
      allow_any_instance_of(CreatorAnalytics::CachingProxy).to receive(:data_for_dates)
        .and_raise(CreatorAnalytics::Pagination::BudgetExceeded)

      get :data_by_referral, params: { start_time: "Mon Jun 01 2025 00:00:00 GMT-0000", end_time: "Wed Jul 30 2025 00:00:00 GMT-0000" }

      expect(response).to have_http_status(:gateway_timeout)
      expect(response.parsed_body).to eq("error" => "Request timed out")
    end
  end

  describe "GET data_by_date" do
    before do
      @stats = { data: "data" }
    end

    it_behaves_like "supports start and end times", :data_by_date

    it_behaves_like "authorize called for action", :get, :data_by_date do
      let(:record) { :analytics }
      let(:policy_method) { :index? }
    end

    describe "when start_time and end_time are valid" do
      it "gets analytics stats range from start_time to end_time" do
        start_time = "Mon Apr 8 2013 22:40:18 GMT-0700 (PDT)"
        end_time = "Wed Apr 10 2013 22:40:18 GMT-0700 (PDT)"
        expected_start_time = Date.parse(start_time)
        expected_end_time = Date.parse(end_time)
        expect_any_instance_of(CreatorAnalytics::CachingProxy).to receive(:data_for_dates).with(expected_start_time, expected_end_time, by: :date).and_return(@stats)
        get :data_by_date, params: { start_time:, end_time: }
        expect(response.body).to eq(@stats.to_json)
      end

      it "renders stats in json format" do
        get :data_by_date
      end
    end

    describe "when start_time or end_time is invalid" do
      it "gets analytics stats range from 29 days ago to today" do
        now = DateTime.current
        allow(Date).to receive(:now).and_return(now)
        expected_start_time = now.to_date.ago(29.days)
        expected_end_time = now.to_date
        expect_any_instance_of(CreatorAnalytics::CachingProxy).to receive(:data_for_dates).with(expected_start_time, expected_end_time, by: :date).and_return(@stats)
        get :data_by_date
        expect(response.body).to eq(@stats.to_json)
      end
    end
  end
end
