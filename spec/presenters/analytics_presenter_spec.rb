# frozen_string_literal: true

describe AnalyticsPresenter do
  let(:seller) { create(:user) }
  let(:presenter) { described_class.new(seller:) }

  let!(:alive_product) { create(:product, user: seller) }
  let!(:deleted_with_sales) { create(:product, user: seller, deleted_at: Time.current) }
  let!(:deleted_without_sales) { create(:product, user: seller, deleted_at: Time.current) }

  # The purchase only needs to exist so deleted_with_sales counts as "has sales" —
  # save without validations so the spec doesn't require Stripe (the purchase factory's
  # financial_transaction_validation otherwise needs a real/stubbed charge).
  before { build(:purchase, link: deleted_with_sales).save!(validate: false) }

  describe "#page_props" do
    it "shows file downloads only when the feature is on for the seller" do
      expect(presenter.page_props[:show_file_downloads]).to be(false)

      Feature.activate_user(CreatorAnalytics::FileDownloads::FEATURE_FLAG, seller)

      expect(described_class.new(seller:).page_props[:show_file_downloads]).to be(true)
    end

    it "shows returning customers only when the feature is on for the seller" do
      expect(presenter.page_props[:show_returning_customers]).to be(false)

      Feature.activate_user(CreatorAnalytics::ReturningCustomers::FEATURE_FLAG, seller)

      expect(described_class.new(seller:).page_props[:show_returning_customers]).to be(true)
    end

    it "returns the correct props" do
      expect(presenter.page_props[:products]).to contain_exactly(
        {
          id: alive_product.external_id,
          alive: true,
          unique_permalink: alive_product.unique_permalink,
          name: alive_product.name
        }, {
          id: deleted_with_sales.external_id,
          alive: false,
          unique_permalink: deleted_with_sales.unique_permalink,
          name: deleted_with_sales.name
        }
      )
      expect(presenter.page_props[:country_codes]).to include(
        "united states" => "US",
        "the netherlands" => "NL",
        "russia" => "RU",
        "congo republic" => "CG",
        "macedonia" => "MK",
        "ivory coast" => "CI",
      )
      expect(presenter.page_props[:state_names].first).to eq("Alabama")
      expect(presenter.page_props[:state_names].last).to eq("Other")
      expect(presenter.page_props[:seller_time_zone]).to eq("America/Los_Angeles")
      # No sales history → no stable hourly curve; the frontend falls back to the
      # uniform run-rate projection.
      expect(presenter.page_props[:expected_sales_fraction_of_day]).to be_nil
    end

    it "includes the seller's expected sales fraction when history is deep enough" do
      allow_any_instance_of(CreatorAnalytics::HourlySalesCurve).to receive(:expected_fraction_of_day).and_return(0.42)
      expect(presenter.page_props[:expected_sales_fraction_of_day]).to eq(0.42)
    end

    it "returns the seller's own time zone as an IANA identifier" do
      seller.update!(timezone: "Eastern Time (US & Canada)")
      expect(presenter.page_props[:seller_time_zone]).to eq("America/New_York")
    end

    # CreatorAnalytics::CachingProxy#requested_dates clamps to this same date, so the picker and
    # the chart have to agree on it.
    it "returns the seller's creation date in the seller's time zone as the earliest date" do
      seller.update!(timezone: "Tokyo", created_at: Time.utc(2019, 3, 4, 20, 0, 0))
      expect(presenter.page_props[:earliest_date]).to eq("2019-03-05")
    end

    it "returns the date tracking began for sellers who predate it" do
      seller.update!(created_at: Time.utc(2011, 6, 1))
      expect(presenter.page_props[:earliest_date]).to eq(PRODUCT_EVENT_TRACKING_STARTED_DATE.to_s)
    end
  end
end
