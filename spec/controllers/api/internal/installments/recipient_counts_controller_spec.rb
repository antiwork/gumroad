# frozen_string_literal: true

require "spec_helper"
require "shared_examples/authorize_called"
require "shared_examples/authentication_required"

describe Api::Internal::Installments::RecipientCountsController do
  let(:seller) { create(:user) }

  include_context "with user signed in as admin for seller"

  describe "GET show" do
    let(:product1) { create(:product, user: seller) }
    let(:product1_variant) { create(:variant, variant_category: create(:variant_category, link: product1)) }
    let(:product2) { create(:product, user: seller) }
    let!(:product1_variant_purchase1) { create(:purchase, seller:, link: product1, email: "john@example.com", country: "United States", variant_attributes: [product1_variant], created_at: Time.current) }
    let!(:product1_purchase2) { create(:purchase, seller:, link: product1, email: "jane@example.com", country: "United States", created_at: 1.week.ago) }
    let!(:product1_purchase3) { create(:purchase, seller:, link: product1, email: "foo@example.com", country: "Canada", created_at: 2.weeks.ago) }
    let!(:product2_purchas1) { create(:purchase, seller:, link: product2, email: "jane@example.com", country: "United States", created_at: Time.current) }
    let!(:product2_purchase2) { create(:purchase, seller:, link: product2, email: "foo@example.com", country: "Canada", created_at: 2.weeks.ago) }
    let!(:active_follower1) { create(:active_follower, user: seller, created_at: Time.current) }
    let!(:active_follower2) { create(:active_follower, user: seller, created_at: 1.week.ago, confirmed_at: 1.week.ago) }

    # Both counts are served from Elasticsearch, and indexing jobs stay enqueued in
    # the fake Sidekiq queue, so index the members synchronously before each example.
    before do
      recreate_model_index(AudienceMember)
      sync_elasticsearch_audience_index
    end

    def sync_elasticsearch_audience_index
      AudienceMember.find_each { ElasticsearchIndexerWorker.new.perform("index", { "record_id" => _1.id, "class_name" => "AudienceMember" }) }
      AudienceMember.__elasticsearch__.refresh_index!
    end

    it_behaves_like "authentication required for action", :get, :show do
      let(:request_params) { { installment_type: "audience" } }
    end

    it_behaves_like "authorize called for action", :get, :show do
      let(:record) { Installment }
      let(:policy_method) { :updated_recipient_count? }
      let(:request_params) { { installment_type: "audience" } }
    end

    it "returns counts for audience installment type" do
      get :show, params: { installment_type: "audience" }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 5, "audience_count" => 5)
    end

    it "counts only followers on the waitlist of the selected product" do
      waitlist_product = create(:product, user: seller)
      create(:waitlist_entry, follower: active_follower1, product: waitlist_product)

      get :show, params: { installment_type: "follower", waitlisted_products: [waitlist_product.unique_permalink] }

      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 1, "audience_count" => 5)
    end

    it "withholds a has-opened count when the customers it leaves out are below the floor" do
      openers = [product1_variant_purchase1, product1_purchase2, product1_purchase3, *create_list(:purchase, 2, seller:, link: product2)]
      create(:purchase, seller:, link: product2)
      sync_elasticsearch_audience_index
      opened_post = create(:seller_post, seller:, published_at: 1.day.ago)
      allow(EmailEngagementDynamoStore).to receive(:opened_recipient_purchase_ids).with(opened_post.id).and_return(openers.map(&:id))

      get :show, params: { installment_type: "seller", opened_post_id: opened_post.external_id }

      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => nil, "audience_count" => 8)
    end

    context "large email limit" do
      after { $redis.del(RedisKey.seller_large_blast_quota(seller.id, Date.current)) }

      it "reports no warning while today's slot is free" do
        get :show, params: { installment_type: "audience" }

        expect(response.parsed_body["large_email_limit"]).to include(
          "threshold" => SellerLargeBlastQuota::DEFAULT_THRESHOLD,
          "reason" => nil,
          "date" => Date.current.iso8601
        )
      end

      it "reports the slot as used, with the overnight window the email would wait for" do
        $redis.set(RedisKey.seller_large_blast_quota(seller.id, Date.current), "post_blast:1", ex: 1.hour.to_i)

        get :show, params: { installment_type: "audience" }

        window_start = Time.zone.tomorrow.beginning_of_day + SellerLargeBlastQuota::DEFERRAL_WINDOW_START
        expect(response.parsed_body["large_email_limit"]).to include(
          "reason" => "used",
          "next_send_window" => {
            "starts_at" => window_start.utc.iso8601,
            "ends_at" => (window_start + SellerLargeBlastQuota::DEFERRAL_WINDOW_LENGTH).utc.iso8601
          }
        )
      end
    end

    it "returns counts for seller installment type" do
      get :show, params: { installment_type: "seller" }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 3, "audience_count" => 5)
    end

    it "returns counts for product installment type" do
      get :show, params: { installment_type: "product", link_id: product1.unique_permalink }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 3, "audience_count" => 5)
    end

    it "serves both counts from Elasticsearch for follower installment type" do
      expect(AudienceMember).to receive(:filter_count).with(seller_id: seller.id).and_call_original
      expect(AudienceMember).to receive(:filter_count).with(seller_id: seller.id, params: hash_including(type: "follower")).and_call_original

      get :show, params: { installment_type: "follower" }

      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 2, "audience_count" => 5)
    end

    it "returns counts for audience installment type with created_after filter" do
      get :show, params: { installment_type: "audience", created_after: 10.days.ago.to_s }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 4, "audience_count" => 5)
    end

    it "returns counts for audience installment type with created_before filter" do
      get :show, params: { installment_type: "audience", created_before: 5.days.ago.to_s }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 3, "audience_count" => 5)
    end

    it "excludes recent buyers and keeps never-buyers with the not_purchased_since filter" do
      get :show, params: { installment_type: "audience", not_purchased_since: 3.days.ago.to_date.to_s }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 3, "audience_count" => 5)
    end

    it "applies not_purchased_since to follower installments" do
      get :show, params: { installment_type: "follower", not_purchased_since: 3.days.ago.to_date.to_s }
      expect(response.parsed_body).to include("recipient_count" => 2, "audience_count" => 5)
    end

    it "ignores an unparseable not_purchased_since" do
      get :show, params: { installment_type: "audience", not_purchased_since: "not-a-date" }
      expect(response.parsed_body).to include("recipient_count" => 5, "audience_count" => 5)
    end

    it "ignores out-of-range year in created_before filter without raising a database error" do
      get :show, params: { installment_type: "audience", created_before: "252026-05-06" }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 5, "audience_count" => 5)
    end

    it "ignores out-of-range year in created_after filter without raising a database error" do
      get :show, params: { installment_type: "audience", created_after: "252026-05-06" }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 5, "audience_count" => 5)
    end

    it "ignores unparseable created_before filter without raising" do
      get :show, params: { installment_type: "audience", created_before: "not-a-date" }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 5, "audience_count" => 5)
    end

    it "returns counts for seller installment type with paid_more_than_cents filter" do
      product1_purchase2.update!(price_cents: 99)
      product1_purchase3.update!(price_cents: 500)
      product2_purchas1.update!(price_cents: 999)
      AudienceMember.refresh_all!(seller:)
      sync_elasticsearch_audience_index
      get :show, params: { installment_type: "seller", paid_more_than_cents: 100 }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 2, "audience_count" => 5)
    end

    it "returns counts for seller installment type with paid_less_than_cents filter" do
      product1_purchase2.update!(price_cents: 999)
      product1_purchase3.update!(price_cents: 1500)
      product2_purchas1.update!(price_cents: 2000)
      AudienceMember.refresh_all!(seller:)
      sync_elasticsearch_audience_index
      get :show, params: { installment_type: "seller", paid_less_than_cents: 1000 }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 3, "audience_count" => 5)
    end

    it "ignores a non-numeric paid_more_than_cents filter instead of failing the count" do
      get :show, params: { installment_type: "seller", paid_more_than_cents: ";sleep 0.8" }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 3, "audience_count" => 5)
    end

    it "returns counts for seller installment type with bought_products filter" do
      get :show, params: { installment_type: "seller", bought_products: [product2.unique_permalink] }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 2, "audience_count" => 5)
    end

    it "returns counts for audience installment type with not_bought_products filter" do
      get :show, params: { installment_type: "audience", not_bought_products: [product2.unique_permalink] }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 3, "audience_count" => 5)
    end

    context "with several not-bought exclusions" do
      # Every product2 buyer above also bought product1, so give each excluded item its own buyer.
      let!(:product2_only_purchase) { create(:purchase, seller:, link: product2, email: "bob@example.com", country: "United States", created_at: Time.current) }

      before { sync_elasticsearch_audience_index }

      def recipient_count(**filters)
        get :show, params: { installment_type: "audience", **filters }
        expect(response).to be_successful
        response.parsed_body["recipient_count"]
      end

      def blast_recipient_emails(**filters)
        installment = Installment.new(installment_type: "audience", **filters)
        installment.seller = seller
        AudienceMember.filter(seller_id: seller.id, params: installment.audience_members_filter_params).pluck(:email)
      end

      it "excludes buyers of any listed product, matching the blast recipients" do
        filters = { not_bought_products: [product1.unique_permalink, product2.unique_permalink] }

        recipients = blast_recipient_emails(**filters)
        expect(recipients).to match_array([active_follower1.email, active_follower2.email])
        expect(recipient_count(**filters)).to eq(recipients.size)
      end

      it "excludes buyers of either a listed product or a listed version, matching the blast recipients" do
        filters = { not_bought_products: [product2.unique_permalink], not_bought_variants: [product1_variant.external_id] }

        recipients = blast_recipient_emails(**filters)
        expect(recipients).to match_array([active_follower1.email, active_follower2.email])
        expect(recipient_count(**filters)).to eq(recipients.size)
      end
    end

    it "returns counts for seller installment type with bought_variants filter" do
      get :show, params: { installment_type: "seller", bought_variants: [product1_variant.external_id] }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 1, "audience_count" => 5)
    end

    it "returns counts for audience installment type with not_bought_variants filter" do
      get :show, params: { installment_type: "audience", not_bought_variants: [product1_variant.external_id] }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 4, "audience_count" => 5)
    end

    it "returns counts for seller installment type with bought_from filter" do
      get :show, params: { installment_type: "seller", bought_from: "Canada" }
      expect(response).to be_successful
      expect(response.parsed_body).to include("recipient_count" => 1, "audience_count" => 5)
    end
  end
end
