# frozen_string_literal: true

require "spec_helper"

describe CreatorAnalytics::ProductPageViews do
  let(:user_timezone) { "UTC" }

  before do
    @user = create(:user, timezone: user_timezone)
    @products = create_list(:product, 2, user: @user)
    @service = described_class.new(
      user: @user,
      products: @products,
      dates: (Date.new(2021, 1, 1) .. Date.new(2021, 1, 3)).to_a
    )
  end

  describe "#by_product_and_date" do
    before do
      add_page_view(@products[0], Time.utc(2021, 1, 1))
      add_page_view(@products[0], Time.utc(2021, 1, 1, 1))
      add_page_view(@products[0], Time.utc(2021, 1, 1, 1), browser_fingerprint: ProductPageView::BYTESPIDER_FINGERPRINT)
      add_page_view(@products[1], Time.utc(2021, 1, 1, 2))
      add_page_view(@products[0], Time.utc(2021, 1, 3, 23, 30))
      add_page_view(@products[0], Time.utc(2021, 1, 4))
      ProductPageView.__elasticsearch__.refresh_index!
    end

    it "returns expected data" do
      result = @service.by_product_and_date
      expected_result = {
        [@products[0].id, "2021-01-01"] => 2,
        [@products[0].id, "2021-01-03"] => 1,
        [@products[1].id, "2021-01-01"] => 1,
      }
      expect(result).to eq(expected_result)
    end

    context "when user time zone is Pacific Time" do
      let(:user_timezone) { "Pacific Time (US & Canada)" }

      it "returns expected data" do
        result = @service.by_product_and_date
        expected_result = {
          [@products[0].id, "2021-01-03"] => 2,
        }
        expect(result).to eq(expected_result)
      end
    end

    context "when user time zone is Central European Time" do
      let(:user_timezone) { "Paris" }

      it "returns expected data" do
        result = @service.by_product_and_date
        expected_result = {
          [@products[0].id, "2021-01-01"] => 2,
          [@products[1].id, "2021-01-01"] => 1,
        }
        expect(result).to eq(expected_result)
      end
    end
  end

  describe "hourly interval" do
    before do
      add_page_view(@products[0], Time.utc(2021, 1, 1))
      add_page_view(@products[0], Time.utc(2021, 1, 1, 1))
      add_page_view(@products[1], Time.utc(2021, 1, 1, 2))
      ProductPageView.__elasticsearch__.refresh_index!
    end

    let(:hourly_service) do
      described_class.new(
        user: @user,
        products: @products,
        dates: [Date.new(2021, 1, 1)],
        interval: "hour"
      )
    end

    it "buckets page views by hour in #by_product_and_date" do
      expect(hourly_service.by_product_and_date).to eq(
        [@products[0].id, "2021-01-01T00:00"] => 1,
        [@products[0].id, "2021-01-01T01:00"] => 1,
        [@products[1].id, "2021-01-01T02:00"] => 1,
      )
    end

    it "merges the repeated local hour at a DST fall-back" do
      user = create(:user, timezone: "Pacific Time (US & Canada)")
      product = create(:product, user: user)
      # On Nov 1, 2026 Pacific clocks fall back at 2:00 AM, so 08:30 UTC (01:30 PDT)
      # and 09:30 UTC (01:30 PST) are distinct Elasticsearch buckets that map onto
      # the same "2026-11-01T01:00" wall-clock key.
      add_page_view(product, Time.utc(2026, 11, 1, 8, 30))
      add_page_view(product, Time.utc(2026, 11, 1, 9, 30))
      ProductPageView.__elasticsearch__.refresh_index!

      service = described_class.new(user:, products: [product], dates: [Date.new(2026, 11, 1)], interval: "hour")

      expect(service.by_product_and_date).to eq({ [product.id, "2026-11-01T01:00"] => 2 })
    end

    it "raises an error for an unsupported interval" do
      expect do
        described_class.new(user: @user, products: @products, dates: [Date.new(2021, 1, 1)], interval: "minute")
      end.to raise_error(ArgumentError, "interval must be one of: day, hour")
    end

    it "raises an error when the hourly date range is longer than the allowed maximum" do
      dates = (Date.new(2021, 1, 1) .. Date.new(2021, 1, 9)).to_a

      expect do
        described_class.new(user: @user, products: @products, dates:, interval: "hour")
      end.to raise_error(ArgumentError, "date range cannot exceed 7 days for the hour interval")
    end
  end

  describe "#by_product_and_country_and_state" do
    before do
      add_page_view(@products[0], Time.utc(2021, 1, 1), country: "United States", state: "CA")
      add_page_view(@products[0], Time.utc(2021, 1, 1, 1), country: "Japan", state: nil)
      add_page_view(@products[1], Time.utc(2021, 1, 1, 2), country: "United States", state: "NY")
      add_page_view(@products[0], Time.utc(2021, 1, 3), country: "United States", state: "CA")
      add_page_view(@products[0], Time.utc(2021, 1, 4), country: "United States", state: "WA")
      ProductPageView.__elasticsearch__.refresh_index!
    end

    let(:expected_result) do
      {
        [@products[0].id, "United States", "CA"] => 2,
        [@products[0].id, "Japan", nil] => 1,
        [@products[1].id, "United States", "NY"] => 1
      }
    end

    it "returns expected data with one query" do
      expect(ProductPageView).to receive(:search).once.and_call_original
      result = @service.by_product_and_country_and_state
      expect(result).to eq(expected_result)
    end

    it "returns expected data when paginating" do
      stub_const("#{described_class}::ES_MAX_BUCKET_SIZE", 2)
      expect(ProductPageView).to receive(:search).exactly(2).times.and_call_original
      result = @service.by_product_and_country_and_state
      expect(result).to eq(expected_result)
    end
  end

  describe "#by_product_and_referrer_and_date" do
    before do
      add_page_view(@products[0], Time.utc(2021, 1, 1), referrer_domain: "google.com")
      add_page_view(@products[0], Time.utc(2021, 1, 1), referrer_domain: "direct")
      add_page_view(@products[1], Time.utc(2021, 1, 3), referrer_domain: "google.com")
      add_page_view(@products[0], Time.utc(2021, 1, 3), referrer_domain: "direct")
      add_page_view(@products[0], Time.utc(2021, 1, 3), referrer_domain: "direct")
      add_page_view(@products[0], Time.utc(2021, 1, 3, 23, 30), referrer_domain: "t.co")
      add_page_view(@products[0], Time.utc(2021, 1, 4), referrer_domain: "medium.com")
      ProductPageView.__elasticsearch__.refresh_index!
    end

    let(:expected_result) do
      {
        [@products[0].id, "google.com", "2021-01-01"] => 1,
        [@products[0].id, "direct", "2021-01-01"] => 1,
        [@products[1].id, "google.com", "2021-01-03"] => 1,
        [@products[0].id, "direct", "2021-01-03"] => 2,
        [@products[0].id, "t.co", "2021-01-03"] => 1,
      }
    end

    it "returns expected data with one query" do
      expect(ProductPageView).to receive(:search).once.and_call_original
      result = @service.by_product_and_referrer_and_date
      expect(result).to eq(expected_result)
    end

    it "returns expected data when paginating" do
      stub_const("#{described_class}::ES_MAX_BUCKET_SIZE", 4)
      expect(ProductPageView).to receive(:search).exactly(2).times.and_call_original
      result = @service.by_product_and_referrer_and_date
      expect(result).to eq(expected_result)
    end

    it "raises instead of walking once the request budget is spent" do
      expect(ProductPageView).not_to receive(:search)

      CreatorAnalytics::Pagination.within_budget do
        Current.analytics_pagination_deadline = CreatorAnalytics::Pagination.monotonic_now - 1
        expect { @service.by_product_and_referrer_and_date }
          .to raise_error(CreatorAnalytics::Pagination::BudgetExceeded)
      end
    end

    it "raises rather than returning a truncated walk at the page cap" do
      stub_const("#{described_class}::ES_MAX_BUCKET_SIZE", 4)
      stub_const("CreatorAnalytics::Pagination::MAX_PAGES", 1)
      expect(ProductPageView).to receive(:search).once.and_call_original

      CreatorAnalytics::Pagination.within_budget do
        expect { @service.by_product_and_referrer_and_date }
          .to raise_error(CreatorAnalytics::Pagination::BudgetExceeded)
      end
    end

    it "walks past the page cap when no request budget is open" do
      stub_const("#{described_class}::ES_MAX_BUCKET_SIZE", 4)
      stub_const("CreatorAnalytics::Pagination::MAX_PAGES", 1)
      expect(ProductPageView).to receive(:search).at_least(:twice).and_call_original

      expect { @service.by_product_and_referrer_and_date }.not_to raise_error
    end

    context "when user time zone is Pacific Time" do
      let(:user_timezone) { "Pacific Time (US & Canada)" }

      it "returns expected data" do
        result = @service.by_product_and_referrer_and_date
        expected_result = {
          [@products[0].id, "direct", "2021-01-02"] => 2,
          [@products[0].id, "medium.com", "2021-01-03"] => 1,
          [@products[0].id, "t.co", "2021-01-03"] => 1,
          [@products[1].id, "google.com", "2021-01-02"] => 1,
        }
        expect(result).to eq(expected_result)
      end
    end

    context "when user time zone is Central European Time" do
      let(:user_timezone) { "Paris" }

      it "returns expected data" do
        result = @service.by_product_and_referrer_and_date
        expected_result = {
          [@products[0].id, "google.com", "2021-01-01"] => 1,
          [@products[0].id, "direct", "2021-01-01"] => 1,
          [@products[1].id, "google.com", "2021-01-03"] => 1,
          [@products[0].id, "direct", "2021-01-03"] => 2,
        }
        expect(result).to eq(expected_result)
      end
    end
  end

  context "when page views are stored in one index for each month" do
    let(:alias_name) { "#{ProductPageView.index_name}-by-month" }
    let(:service) { service_for(Date.new(2019, 6, 1)..Date.new(2021, 1, 31)) }

    before do
      stub_const("USE_ES_ALIASES", true)
      allow(ProductPageView).to receive(:index_name).and_return(alias_name)

      add_monthly_page_view(@products[0], "2019-05-31T23:30:00Z")
      add_monthly_page_view(@products[0], "2019-06-01T00:00:00Z", country: "Japan")
      add_monthly_page_view(@products[0], "2020-06-15T12:00:00Z", country: "United States", state: "CA")
      add_monthly_page_view(@products[1], "2021-01-31T23:30:00Z", referrer_domain: "t.co")
      add_monthly_page_view(@products[0], "2021-01-02T12:00:00Z", country: "United States", state: "CA")
      EsClient.indices.refresh(index: "#{alias_name}-*")
    end

    after { EsClient.indices.delete(index: "#{alias_name}-*") }

    def service_for(dates)
      described_class.new(user: @user, products: @products, dates: dates.to_a)
    end

    def add_monthly_page_view(product, timestamp, **extra_body)
      EsClient.indices.create(
        index: "#{alias_name}-#{timestamp.first(7)}",
        body: { settings: ProductPageView.settings.to_hash, mappings: ProductPageView.mappings.to_hash },
        ignore: 400
      )
      EsClient.index(
        index: ProductPageView.index_name_from_body({ "timestamp" => timestamp }),
        body: { product_id: product.id, seller_id: product.user_id, timestamp:, referrer_domain: "direct" }.merge(extra_body)
      )
    end

    it "searches at most a year of months at a time and adds the counts together" do
      searched = []
      allow(ProductPageView).to receive(:search).and_wrap_original do |search, body, **options|
        searched << options
        search.call(body, **options)
      end

      expect(service.by_product_and_country_and_state).to eq(
        [@products[0].id, "Japan", nil] => 1,
        [@products[0].id, "United States", "CA"] => 2,
        [@products[1].id, nil, nil] => 1,
      )
      expect(searched.map { _1[:index].split(",").size }).to eq([12, 10])
      expect(searched.first[:index]).to start_with("#{alias_name}-2019-05,")
      expect(searched.last[:index]).to end_with(",#{alias_name}-2021-02")
      expect(searched.map { _1[:max_concurrent_shard_requests] }.uniq).to eq([3])
    end

    it "returns every day and referrer of the range" do
      expect(service.by_product_and_date).to eq(
        [@products[0].id, "2019-06-01"] => 1,
        [@products[0].id, "2020-06-15"] => 1,
        [@products[0].id, "2021-01-02"] => 1,
        [@products[1].id, "2021-01-31"] => 1,
      )
      expect(service.by_product_and_referrer_and_date).to include([@products[1].id, "t.co", "2021-01-31"] => 1)
    end

    it "finds a view whose index is named for the neighbouring month" do
      # 2020-07-01 00:30 in Tokyo is still June 30 in UTC.
      add_monthly_page_view(@products[0], "2020-07-01T00:30:00+09:00")
      EsClient.indices.refresh(index: "#{alias_name}-*")

      expect(service_for(Date.new(2020, 6, 30)..Date.new(2020, 6, 30)).by_product_and_date)
        .to eq([@products[0].id, "2020-06-30"] => 1)
    end

    it "returns an empty hash when none of the months has an index" do
      expect(service_for(Date.new(2018, 1, 1)..Date.new(2018, 1, 3)).by_product_and_date).to eq({})
    end

    it "does not count a finished group of months against the page cap" do
      stub_const("CreatorAnalytics::Pagination::MAX_PAGES", 1)

      CreatorAnalytics::Pagination.within_budget do
        expect(service.by_product_and_date.values.sum).to eq(4)
      end
    end
  end

  context "when the product_page_views Elasticsearch index does not exist" do
    before do
      allow(ProductPageView).to receive(:search).and_raise(Elasticsearch::Transport::Transport::Errors::NotFound)
    end

    it "by_product_and_date returns an empty hash" do
      expect(@service.by_product_and_date).to eq({})
    end

    it "by_product_and_country_and_state returns an empty hash" do
      expect(@service.by_product_and_country_and_state).to eq({})
    end

    it "by_product_and_referrer_and_date returns an empty hash" do
      expect(@service.by_product_and_referrer_and_date).to eq({})
    end
  end

  describe "DST handling" do
    context "when page view occurs near midnight during DST" do
      let(:user_timezone) { "Pacific Time (US & Canada)" }

      it "correctly attributes page view to the right day" do
        user = create(:user, timezone: user_timezone)
        product = create(:product, user: user)

        # Page view at July 15, 00:30 PDT = July 15, 07:30 UTC
        add_page_view(product, Time.utc(2025, 7, 15, 7, 30))
        ProductPageView.__elasticsearch__.refresh_index!

        service = described_class.new(
          user: user,
          products: [product],
          dates: [Date.new(2025, 7, 14), Date.new(2025, 7, 15)]
        )

        result = service.by_product_and_date

        expect(result[[product.id, "2025-07-15"]]).to eq(1)
        expect(result[[product.id, "2025-07-14"]]).to be_nil
      end
    end

    context "when query spans DST transition" do
      let(:user_timezone) { "Pacific Time (US & Canada)" }

      it "correctly buckets page views across DST boundary" do
        user = create(:user, timezone: user_timezone)
        product = create(:product, user: user)

        # Page view on March 8 at 11:00 PM PST = March 9, 07:00 UTC (before DST starts)
        add_page_view(product, Time.utc(2025, 3, 9, 7, 0))
        # Page view on March 10 at 01:00 AM PDT = March 10, 08:00 UTC (after DST starts)
        add_page_view(product, Time.utc(2025, 3, 10, 8, 0))
        ProductPageView.__elasticsearch__.refresh_index!

        service = described_class.new(
          user: user,
          products: [product],
          dates: (Date.new(2025, 3, 8)..Date.new(2025, 3, 10)).to_a
        )

        result = service.by_product_and_date

        expect(result[[product.id, "2025-03-08"]]).to eq(1)
        expect(result[[product.id, "2025-03-10"]]).to eq(1)
      end
    end

    context "when the boundary date skips midnight" do
      let(:user_timezone) { "Tehran" }

      it "filters and buckets page views consistently on March 22, 2026" do
        user = create(:user, timezone: user_timezone)
        product = create(:product, user: user)

        Time.use_zone(user_timezone) do
          add_page_view(product, Time.zone.parse("2026-03-21 23:30:00").utc, referrer_domain: "google.com")
          add_page_view(product, Time.zone.parse("2026-03-22 01:15:00").utc, referrer_domain: "google.com")
          add_page_view(product, Time.zone.parse("2026-03-23 00:15:00").utc, referrer_domain: "t.co")
        end
        ProductPageView.__elasticsearch__.refresh_index!

        service = described_class.new(
          user: user,
          products: [product],
          dates: [Date.new(2026, 3, 22)]
        )

        expect(service.by_product_and_date).to eq({ [product.id, "2026-03-22"] => 1 })
        expect(service.by_product_and_referrer_and_date).to eq({ [product.id, "google.com", "2026-03-22"] => 1 })
      end
    end
  end
end
