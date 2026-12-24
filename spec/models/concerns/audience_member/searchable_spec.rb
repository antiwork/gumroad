# frozen_string_literal: true

require "spec_helper"

describe AudienceMember::Searchable, :freeze_time do
  describe "#as_indexed_json" do
    it "includes all mapped fields" do
      member = create(
        :audience_member,
        purchases: [
          {
            id: 1,
            product_id: 2,
            variant_ids: [3, 4],
            price_cents: 500,
            created_at: 3.days.ago.iso8601,
            country: "United States",
            subscription_cancelled: true,
            license_uses: 4,
          }
        ],
        follower: { id: 5, created_at: 7.days.ago.iso8601 },
        affiliates: [{ id: 6, product_id: 7, created_at: 1.day.ago.iso8601 }],
      ).reload

      expect(member.as_indexed_json).to eq(
        "seller_id" => member.seller_id,
        "email" => member.email,
        "customer" => true,
        "follower" => true,
        "affiliate" => true,
        "min_paid_cents" => 500,
        "max_paid_cents" => 500,
        "min_created_at" => 7.days.ago.as_json,
        "max_created_at" => 1.day.ago.as_json,
        "min_purchase_created_at" => 3.days.ago.as_json,
        "max_purchase_created_at" => 3.days.ago.as_json,
        "follower_id" => 5,
        "follower_created_at" => 7.days.ago.as_json,
        "min_affiliate_created_at" => 1.day.ago.as_json,
        "max_affiliate_created_at" => 1.day.ago.as_json,
        "purchases" => [
          {
            "id" => 1,
            "product_id" => 2,
            "variant_ids" => [3, 4],
            "price_cents" => 500,
            "created_at" => 3.days.ago.iso8601,
            "country" => "United States",
            "subscription_cancelled" => true,
            "license_uses" => 4,
          }
        ],
        "affiliates" => [{ "id" => 6, "product_id" => 7, "created_at" => 1.day.ago.iso8601 }],
      )
    end

    it "allows only a selection of fields to be used" do
      member = create(:audience_member, follower: { id: 1, created_at: 7.days.ago.iso8601 }).reload

      expect(member.as_indexed_json(only: ["seller_id", "follower_id"])).to eq(
        "seller_id" => member.seller_id,
        "follower_id" => 1,
      )
    end

    it "handles rows with nil details" do
      member = create(:audience_member, follower: { id: 1, created_at: 7.days.ago.iso8601 })
      member.update_column(:details, nil)
      member.reload

      json = member.as_indexed_json
      expect(json["purchases"]).to eq([])
      expect(json["affiliates"]).to eq([])
      expect(json["follower_id"]).to be_nil
    end
  end

  describe "indexing callbacks" do
    it "enqueues indexing jobs on create, update, and destroy" do
      member = nil
      expect do
        member = create(:audience_member, purchases: [{ "id" => 1 }])
      end.to change { ElasticsearchIndexerWorker.jobs.size }.by(1)
      expect(ElasticsearchIndexerWorker.jobs.last["args"]).to eq(["index", { "record_id" => member.id, "class_name" => "AudienceMember" }])

      expect do
        member.details["purchases"] << { "id" => 2, "product_id" => 2, "price_cents" => 200, "created_at" => 1.day.ago.iso8601 }
        member.save!
      end.to change { ElasticsearchIndexerWorker.jobs.size }.by(1)
      operation, options = ElasticsearchIndexerWorker.jobs.last["args"]
      expect(operation).to eq("update")
      expect(options["record_id"]).to eq(member.id)
      expect(options["fields"]).to include("purchases", "max_paid_cents", "max_purchase_created_at")

      expect do
        member.destroy!
      end.to change { ElasticsearchIndexerWorker.jobs.size }.by(1)
      expect(ElasticsearchIndexerWorker.jobs.last["args"]).to eq(["delete", { "record_id" => member.id, "class_name" => "AudienceMember" }])
    end
  end

  describe ".count_for_seller", :sidekiq_inline, :elasticsearch_wait_for_refresh do
    let(:seller) { create(:user) }

    before do
      recreate_model_index(AudienceMember)
    end

    it "counts the seller's members from Elasticsearch" do
      create_list(:audience_member, 2, seller:)
      create(:audience_member)

      expect(AudienceMember).to receive(:filter_count).with(seller_id: seller.id).and_call_original
      expect(AudienceMember.count_for_seller(seller)).to eq(2)
    end
  end

  describe ".filter_count", :sidekiq_inline, :elasticsearch_wait_for_refresh do
    let(:seller) { create(:user) }
    let(:seller_id) { seller.id }

    before do
      recreate_model_index(AudienceMember)
    end

    it "counts all members of the seller with no params" do
      create_member(follower: {})
      create_member(purchases: [{}])
      create(:audience_member)

      expect_filter_count(2)
    end

    it "counts by type" do
      create_member(purchases: [{}])
      create_member(follower: {})
      create_member(affiliates: [{}])
      create_member(purchases: [{}], follower: {}, affiliates: [{}])

      expect_filter_count(2, type: "customer")
      expect_filter_count(2, type: "follower")
      expect_filter_count(2, type: "affiliate")
    end

    it "raises error for invalid type" do
      expect { AudienceMember.filter_count(seller_id:, params: { type: "invalid_type" }) }.to raise_error(ArgumentError, /Invalid type: invalid_type/)
    end

    it "excludes the given emails from both engines" do
      create(:audience_member, seller:, email: "clicker@example.com")
      create_list(:audience_member, 2, seller:)

      expect_filter_count(2, exclude_emails: ["clicker@example.com"])
    end

    it "excludes them alongside another filter" do
      create(:audience_member, seller:, email: "clicker@example.com", purchases: [{ product_id: 5 }])
      create(:audience_member, seller:, email: "stayer@example.com", purchases: [{ product_id: 5 }])
      create(:audience_member, seller:, email: "elsewhere@example.com", purchases: [{ product_id: 6 }])

      expect_filter_count(1, bought_product_ids: [5], exclude_emails: ["clicker@example.com"])
      expect_filter_count(2, exclude_emails: ["clicker@example.com"])
    end

    it "limits to the given emails in both engines, alone and with another filter" do
      create(:audience_member, seller:, email: "opener@example.com", purchases: [{ product_id: 5 }])
      create(:audience_member, seller:, email: "opener2@example.com", purchases: [{ product_id: 6 }])
      create(:audience_member, seller:, email: "other@example.com", purchases: [{ product_id: 5 }])

      expect_filter_count(2, include_emails: ["opener@example.com", "opener2@example.com"])
      expect_filter_count(1, bought_product_ids: [5], include_emails: ["opener@example.com", "opener2@example.com"])
    end

    it "counts an email list longer than one search clause through SQL" do
      create(:audience_member, seller:, email: "opener@example.com")
      emails = Array.new(AudienceMember::Searchable::EMAIL_FILTER_SQL_FALLBACK_SIZE + 1) { |index| "post#{index}@example.com" }
      emails << "opener@example.com"

      expect(EsClient).not_to receive(:count)
      expect(AudienceMember.filter_count(seller_id:, params: { include_emails: emails })).to eq(1)
      expect(AudienceMember.filter_count(seller_id:, params: { exclude_emails: emails })).to eq(0)
    end

    it "counts by purchased and not-purchased products and variants" do
      create_member(purchases: [{ "product_id" => 1 }])
      create_member(purchases: [{ "product_id" => 2 }])
      create_member(purchases: [{ "product_id" => 2, "variant_ids" => [1] }])
      create_member(purchases: [{ "product_id" => 2, "variant_ids" => [2] }])
      create_member(purchases: [{ "product_id" => 1 }, { "product_id" => 2, "variant_ids" => [1] }])
      create_member(purchases: [{ "product_id" => 1 }, { "product_id" => 2, "variant_ids" => [1, 2] }])
      create_member(follower: {})

      expect_filter_count(3, bought_product_ids: [1])
      expect_filter_count(5, bought_product_ids: [2])
      expect_filter_count(6, bought_product_ids: [1, 2])
      expect_filter_count(3, bought_variant_ids: [1])
      expect_filter_count(2, bought_variant_ids: [2])
      expect_filter_count(4, bought_product_ids: [1], bought_variant_ids: [1])
      expect_filter_count(5, bought_product_ids: [2], bought_variant_ids: [2])

      expect_filter_count(4, not_bought_product_ids: [1])
      expect_filter_count(1, not_bought_product_ids: [1, 2])
      expect_filter_count(4, not_bought_variant_ids: [1])
      expect_filter_count(3, not_bought_variant_ids: [1, 2])
      expect_filter_count(3, not_bought_product_ids: [1], not_bought_variant_ids: [1])

      expect_filter_count(2, bought_product_ids: [2], not_bought_variant_ids: [1])
    end

    it "counts by prices, matching combined filters within a single purchase" do
      create_member(purchases: [{ "price_cents" => 0 }])
      create_member(purchases: [{ "price_cents" => 100 }])
      create_member(purchases: [{ "price_cents" => 200 }])
      create_member(purchases: [
                      { "product_id" => 7, "variant_ids" => [1], "price_cents" => 0 },
                      { "product_id" => 8, "variant_ids" => [2], "price_cents" => 200 },
                      { "product_id" => 9, "variant_ids" => [3], "price_cents" => 200 },
                    ])
      create_member(follower: {})

      expect_filter_count(3, paid_more_than_cents: 0)
      expect_filter_count(3, paid_more_than_cents: 50)
      expect_filter_count(2, paid_more_than_cents: 100)
      expect_filter_count(0, paid_more_than_cents: 250)

      expect_filter_count(4, paid_less_than_cents: 250)
      expect_filter_count(3, paid_less_than_cents: 200)
      expect_filter_count(2, paid_less_than_cents: 100)
      expect_filter_count(0, paid_less_than_cents: 0)

      expect_filter_count(1, paid_more_than_cents: 50, paid_less_than_cents: 150)

      expect_filter_count(0, paid_more_than_cents: 0, bought_product_ids: [7])
      expect_filter_count(0, paid_more_than_cents: 0, bought_variant_ids: [1])
      expect_filter_count(1, paid_more_than_cents: 0, bought_product_ids: [7, 8])
      expect_filter_count(1, paid_more_than_cents: 0, bought_variant_ids: [1, 2])
      expect_filter_count(1, paid_more_than_cents: 100, bought_product_ids: [9], bought_variant_ids: [2])
    end

    it "drops a non-numeric price bound instead of sending it to the long field" do
      create_member(purchases: [{ "price_cents" => 100 }])
      create_member(purchases: [{ "price_cents" => 200 }])

      expect_filter_count(2, paid_more_than_cents: ";sleep 0.8")
      expect_filter_count(2, paid_less_than_cents: "abc")
    end

    it "counts members with multiple matching purchases once" do
      create_member(purchases: [
                      { "price_cents" => 100 },
                      { "price_cents" => 200 },
                    ])

      expect_filter_count(1, paid_more_than_cents: 0, paid_less_than_cents: 300)
    end

    it "counts by creation dates" do
      create_member(follower: { "created_at" => 5.days.ago.iso8601 })
      create_member(follower: { "created_at" => 4.days.ago.iso8601 })
      create_member(
        follower: { "created_at" => 3.days.ago.iso8601 },
        purchases: [{ "product_id" => 6, "created_at" => 2.days.ago.iso8601 }]
      )
      create_member(purchases: [
                      { "product_id" => 7, "variant_ids" => [1], "created_at" => 5.days.ago.iso8601 },
                      { "product_id" => 8, "variant_ids" => [2], "created_at" => 1.day.ago.iso8601 }
                    ])

      expect_filter_count(2, created_after: 4.days.ago.iso8601)
      expect_filter_count(4, created_before: 2.days.ago.iso8601)
      expect_filter_count(1, created_after: 4.days.ago.iso8601, created_before: 2.days.ago.iso8601)
      expect_filter_count(0, created_after: 4.days.ago.iso8601, created_before: 2.days.ago.iso8601, bought_product_ids: [6])
      expect_filter_count(1, created_after: 4.days.ago.iso8601, created_before: 1.day.ago.iso8601, bought_product_ids: [6])
    end

    it "counts by not_purchased_since like the recipients, keeping never-buyers" do
      create_member(follower: { "created_at" => 1.hour.ago.iso8601 })
      create_member(purchases: [{ "product_id" => 1, "created_at" => 3.days.ago.iso8601 }])
      create_member(purchases: [{ "product_id" => 1, "created_at" => 2.days.ago.iso8601 }])
      create_member(purchases: [{ "product_id" => 1, "created_at" => 1.day.ago.iso8601 }])
      create_member(
        follower: { "created_at" => 9.days.ago.iso8601 },
        purchases: [
          { "product_id" => 1, "created_at" => 5.days.ago.iso8601 },
          { "product_id" => 2, "created_at" => 1.hour.ago.iso8601 },
        ]
      )
      create(:audience_member, seller: create(:user), purchases: [{ "product_id" => 1, "created_at" => 5.days.ago.iso8601 }])

      since = 2.days.ago.iso8601
      expect_filter_count(2, not_purchased_since: since)
      expect_filter_count(1, type: "follower", not_purchased_since: since)
      expect_filter_count(1, type: "customer", not_purchased_since: since)
      expect_filter_count(1, not_purchased_since: since, bought_product_ids: [1])
      expect_filter_count(0, not_purchased_since: since, created_before: 4.days.ago.iso8601)
      expect_filter_count(5, not_purchased_since: 1.minute.from_now.iso8601)
    end

    it "applies not_purchased_since at the seller's midnight when the cutoff carries an offset" do
      create_member(purchases: [{ "product_id" => 1, "created_at" => "2026-11-20T07:59:59Z" }])
      create_member(purchases: [{ "product_id" => 1, "created_at" => "2026-11-20T08:00:00Z" }])

      expect_filter_count(1, not_purchased_since: "2026-11-20T00:00:00-08:00")
    end

    it "counts by type-specific creation dates" do
      create_member(follower: { "created_at" => 10.days.ago.iso8601 }, purchases: [{ "product_id" => 1, "created_at" => 3.days.ago.iso8601 }])
      create_member(follower: { "created_at" => 3.days.ago.iso8601 }, purchases: [{ "product_id" => 1, "created_at" => 10.days.ago.iso8601 }])
      create_member(follower: { "created_at" => 3.days.ago.iso8601 }, purchases: [{ "product_id" => 1, "created_at" => 2.days.ago.iso8601 }])
      create_member(follower: { "created_at" => 3.days.ago.iso8601 }, purchases: [
                      { "id" => 1, "product_id" => 1, "created_at" => 10.days.ago.iso8601 },
                      { "id" => 2, "product_id" => 1, "created_at" => 1.hour.ago.iso8601 },
                    ])

      expect_filter_count(3, type: "customer", created_after: 5.days.ago.iso8601)
      expect_filter_count(3, type: "follower", created_after: 5.days.ago.iso8601)
      expect_filter_count(1, type: "follower", created_after: 5.days.ago.iso8601, created_before: 1.day.ago.iso8601, bought_product_ids: [1])
      expect_filter_count(2, type: "customer", created_before: 5.days.ago.iso8601)

      expect_filter_count(2, type: "customer", created_after: 5.days.ago.iso8601, created_before: 1.day.ago.iso8601)
      expect_filter_count(3, type: "follower", created_after: 5.days.ago.iso8601, created_before: 1.day.ago.iso8601)
    end

    it "counts by affiliate creation dates" do
      create_member(follower: { "created_at" => 1.day.ago.iso8601 }, affiliates: [{ "product_id" => 1, "created_at" => 10.days.ago.iso8601 }])
      create_member(purchases: [{ "created_at" => 10.days.ago.iso8601 }], affiliates: [{ "product_id" => 1, "created_at" => 1.day.ago.iso8601 }])
      create_member(affiliates: [{ "product_id" => 2, "created_at" => 3.days.ago.iso8601 }])

      expect_filter_count(2, type: "affiliate", created_after: 5.days.ago.iso8601)
      expect_filter_count(1, type: "affiliate", created_before: 5.days.ago.iso8601)
      expect_filter_count(1, type: "affiliate", created_after: 5.days.ago.iso8601, created_before: 2.days.ago.iso8601)
      expect_filter_count(1, type: "affiliate", affiliate_product_ids: [1], created_after: 2.days.ago.iso8601)
    end

    it "counts by country" do
      create_member(purchases: [{ "product_id" => 1, "country" => "United States" }])
      create_member(purchases: [{ "product_id" => 1, "country" => "Canada" }])
      create_member(purchases: [
                      { "product_id" => 1, "country" => "United States" },
                      { "product_id" => 2, "country" => "Canada" }
                    ])
      create_member(follower: {})

      expect_filter_count(2, bought_from: "United States")
      expect_filter_count(2, bought_from: "Canada")
      expect_filter_count(1, bought_from: "Canada", bought_product_ids: [1, 3])
      expect_filter_count(0, bought_from: "Mexico")
    end

    it "counts by active customers, matching combined filters within a single purchase" do
      create_member(purchases: [{ "product_id" => 1 }])
      create_member(purchases: [{ "product_id" => 1, "subscription_cancelled" => true }])
      create_member(purchases: [
                      { "product_id" => 1, "subscription_cancelled" => true },
                      { "product_id" => 2 }
                    ])
      create_member(follower: {})

      expect_filter_count(2, active_customers_only: true)
      expect_filter_count(1, active_customers_only: true, bought_product_ids: [1])
      expect_filter_count(1, active_customers_only: true, bought_product_ids: [2])
    end

    it "counts by minimum license uses, matching combined filters within a single purchase" do
      # The use count is read from the licenses table now, not from a copy inside the
      # member's details JSON, so these members need real purchases with real licenses.
      # filter_count routes this filter through the SQL twin for the same reason:
      # Elasticsearch cannot join, so an indexed copy would drift the moment a buyer
      # activated a license and the count would stop matching the recipients.
      create_member_with_licenses([{ uses: 0 }])
      create_member_with_licenses([{ uses: 3 }])
      two_products = create_member_with_licenses([{ uses: 1 }, { uses: 5 }])
      create_member_with_licenses([{ uses: nil }])
      create_member(follower: {})

      second_product_id = two_products.details["purchases"].last["product_id"]

      expect_filter_count(2, minimum_license_uses: 1)
      expect_filter_count(2, minimum_license_uses: 3)
      expect_filter_count(1, minimum_license_uses: 5)
      expect_filter_count(1, minimum_license_uses: 5, bought_product_ids: [second_product_id])
    end

    it "matches countries exactly, not case-insensitively" do
      create_member(purchases: [
                      { "id" => 1, "product_id" => 4, "country" => "UNITED STATES" },
                      { "id" => 2, "product_id" => 5, "country" => "United States" },
                    ])

      expect_filter_count(1, bought_from: "United States")
      expect_filter_count(1, bought_from: "UNITED STATES")
      expect_filter_count(0, bought_from: "United States", bought_product_ids: [4])
      expect_filter_count(1, bought_from: "United States", bought_product_ids: [5])
    end

    it "counts consistently when cutoff dates carry timezone offsets" do
      create_member(purchases: [{ "id" => 1, "product_id" => 1, "created_at" => "2026-06-01T07:30:00Z" }])
      create_member(purchases: [{ "id" => 2, "product_id" => 1, "created_at" => "2026-06-01T08:30:00Z" }])

      expect_filter_count(1, created_before: "2026-05-31T23:59:59-08:00")
      expect_filter_count(1, created_after: "2026-05-31T23:59:59-08:00")
      expect_filter_count(1, bought_product_ids: [1], created_after: "2026-05-31T23:59:59-08:00", created_before: "2026-06-01T02:00:00-07:00")
    end

    it "counts by affiliate products" do
      create_member(affiliates: [{ "product_id" => 1 }])
      create_member(affiliates: [{ "product_id" => 2 }])
      create_member(affiliates: [
                      { "product_id" => 1, "created_at" => 3.days.ago.iso8601 },
                      { "product_id" => 2, "created_at" => 2.days.ago.iso8601 },
                      { "product_id" => 3, "created_at" => 1.day.ago.iso8601 },
                    ])

      expect_filter_count(2, affiliate_product_ids: [1])
      expect_filter_count(2, affiliate_product_ids: [2])
      expect_filter_count(3, affiliate_product_ids: [1, 2])
      expect_filter_count(0, affiliate_product_ids: [1, 2], created_after: 2.days.ago.iso8601)
      expect_filter_count(1, affiliate_product_ids: [1, 2], created_after: 3.days.ago.iso8601)
    end

    it "counts nothing when purchase and affiliate filters must match a single record" do
      create_member(
        purchases: [{ "product_id" => 1, "price_cents" => 200 }],
        affiliates: [{ "product_id" => 2 }],
      )

      expect_filter_count(1, bought_product_ids: [1], affiliate_product_ids: [2])
      expect_filter_count(0, bought_product_ids: [1], affiliate_product_ids: [2], paid_more_than_cents: 100)
    end

    it "caps the count at the limit" do
      create_member(purchases: [{ "product_id" => 1 }])
      create_member(purchases: [{ "product_id" => 1 }])
      create_member(purchases: [{ "product_id" => 1 }])

      expect(AudienceMember.filter_count(seller_id:, params: { bought_product_ids: [1] }, limit: 2)).to eq(2)
      expect(AudienceMember.filter_count(seller_id:, params: { bought_product_ids: [1] }, limit: 5)).to eq(3)
    end

    it "keeps counts in sync when a member's details change or the member is destroyed" do
      member = create(:audience_member, seller:, follower: { "id" => 1, "created_at" => 7.days.ago.iso8601 })

      expect_filter_count(0, type: "customer")
      expect_filter_count(1, type: "follower")

      member.details["purchases"] = [{ "id" => 1, "product_id" => 1, "price_cents" => 200, "created_at" => 1.day.ago.iso8601 }]
      member.save!

      expect_filter_count(1, type: "customer")
      expect_filter_count(1, paid_more_than_cents: 150)
      expect(EsClient.get(index: AudienceMember.index_name, id: member.id)["_source"]).to eq(member.reload.as_indexed_json)

      member.destroy!

      expect_filter_count(0)
    end

    it "excludes members whose details were cleared outside callbacks from single-record filters" do
      member = create_member(follower: { "created_at" => 5.days.ago.iso8601 })
      member.update_columns(details: nil)
      ElasticsearchIndexerWorker.new.perform("index", { "record_id" => member.id, "class_name" => "AudienceMember" })

      expect_filter_count(1, type: "follower", created_after: 10.days.ago.iso8601)
      expect_filter_count(0, type: "follower", created_after: 10.days.ago.iso8601, created_before: 1.day.ago.iso8601)
    end

    def expect_filter_count(expected, params = {})
      expect(AudienceMember.filter_count(seller_id:, params:)).to eq(expected)
      expect(AudienceMember.filter(seller_id:, params:).count).to eq(expected)
    end

    def create_member(details = {})
      create(:audience_member, seller:, **details.with_indifferent_access.slice(:purchases, :follower, :affiliates))
    end

    # Builds a real buyer: one product per spec, a successful purchase, and (when uses is
    # given) a license carrying that count. The license filter joins the licenses table, so
    # a details-JSON-only member can never match it.
    def create_member_with_licenses(specs)
      email = generate(:email)
      purchases = specs.map do |spec|
        product = create(:product, user: seller, is_licensed: true)
        purchase = create(:purchase, :from_seller, link: product, seller:, email:)
        create(:license, purchase:, link: product, uses: spec[:uses]) unless spec[:uses].nil?
        purchase
      end
      AudienceMember.find_by!(email:, seller:).tap do |member|
        member.details["purchases"] = purchases.map do |purchase|
          {
            "id" => purchase.id,
            "product_id" => purchase.link_id,
            "price_cents" => purchase.price_cents,
            "created_at" => purchase.created_at.iso8601
          }
        end
        member.save!
      end
    end
  end
end
