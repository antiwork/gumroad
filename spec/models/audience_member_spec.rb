# frozen_string_literal: true

require "spec_helper"

RSpec.describe AudienceMember, :freeze_time do
  describe "validations" do
    it "validates json schema" do
      member = build(:audience_member, details: { "foo" => "bar" })
      expect(member).to be_invalid
      expect(member.errors[:details]).to be_present

      member = build(:audience_member, details: { "follower" => { "id" => 1 } })
      expect(member).to be_invalid
      expect(member.errors[:details]).to include(/The property '#\/follower' did not contain a required property of 'created_at'/)
    end

    it "validates email" do
      member = build(:audience_member, email: "invalid-email")
      expect(member).to be_invalid
      expect(member.errors[:email]).to be_present

      member = build(:audience_member, email: nil)
      expect(member).to be_invalid
      expect(member.errors[:email]).to be_present
    end
  end

  describe "a persisted row whose details were cleared by GDPR erasure" do
    it "is invalid instead of raising when validated" do
      member = create(:audience_member, follower: { id: 1, created_at: 7.days.ago.iso8601 })
      member.update_columns(details: nil)

      reloaded = AudienceMember.find(member.id)
      expect(reloaded).not_to be_valid
      expect(reloaded.errors[:details]).to be_present
    end
  end

  describe "callbacks" do
    it "saving assigns derived columns" do
      member = create(:audience_member, details: { "follower" => { "id" => 1, "created_at" => 7.days.ago.iso8601 } })
      expect(member.attributes).to include(
        "customer" => false,
        "follower" => true,
        "affiliate" => false,
        "min_paid_cents" => nil,
        "max_paid_cents" => nil,
        "min_purchase_created_at" => nil,
        "max_purchase_created_at" => nil,
        "min_created_at" => 7.days.ago,
        "max_created_at" => 7.days.ago,
        "follower_created_at" => 7.days.ago,
        "min_affiliate_created_at" => nil,
        "max_affiliate_created_at" => nil,
      )

      member.details["purchases"] = [
        { "id" => 1, "product_id" => 1, "price_cents" => 100, "created_at" => 3.days.ago.iso8601 },
        { "id" => 2, "product_id" => 1, "variant_ids" => [1, 2], "price_cents" => 200, "created_at" => 2.day.ago.iso8601 },
        { "id" => 3, "product_id" => 1, "variant_ids" => [1, 3], "price_cents" => 300, "created_at" => 1.day.ago.iso8601 },
      ]
      member.save!
      expect(member.attributes).to include(
        "customer" => true,
        "follower" => true,
        "affiliate" => false,
        "min_paid_cents" => 100,
        "max_paid_cents" => 300,
        "min_purchase_created_at" => 3.days.ago,
        "max_purchase_created_at" => 1.day.ago,
        "min_created_at" => 7.days.ago,
        "max_created_at" => 1.day.ago,
        "follower_created_at" => 7.days.ago,
        "min_affiliate_created_at" => nil,
        "max_affiliate_created_at" => nil,
      )

      member.details["affiliates"] = [
        { "id" => 1, "product_id" => 1, "created_at" => 30.minutes.ago.iso8601 },
        { "id" => 2, "product_id" => 1, "created_at" => 20.minutes.ago.iso8601 },
      ]
      member.save!
      expect(member.attributes).to include(
        "customer" => true,
        "follower" => true,
        "affiliate" => true,
        "min_paid_cents" => 100,
        "max_paid_cents" => 300,
        "min_purchase_created_at" => 3.days.ago,
        "max_purchase_created_at" => 1.day.ago,
        "min_created_at" => 7.days.ago,
        "max_created_at" => 20.minutes.ago,
        "follower_created_at" => 7.days.ago,
        "min_affiliate_created_at" => 30.minutes.ago,
        "max_affiliate_created_at" => 20.minutes.ago,
      )
    end
  end

  describe ".filter" do
    let(:seller) { create(:user) }
    let(:seller_id) { seller.id }

    it "works with no params" do
      member = create_member(follower: {})
      expect(filtered).to eq([member])
    end

    it "drops rows created after as_of, with and without ids" do
      original = create_member(follower: {})
      original.update_column(:created_at, 2.days.ago)
      later_joiner = create_member(follower: {})

      expect(described_class.filter(seller_id:, as_of: 1.day.ago).order(:id).to_a).to eq([original])
      expect(described_class.filter(seller_id:, with_ids: true, as_of: 1.day.ago).order(:id).to_a).to eq([original])
      expect(described_class.filter(seller_id:, as_of: Time.current).order(:id).to_a).to eq([original, later_joiner])
    end

    it "requires the qualifying purchase to predate as_of, not only the row" do
      early_buyer = create_member(purchases: [{ "product_id" => 1, "created_at" => 3.days.ago.iso8601 }])
      # An old follower row that picked up its first purchase after as_of: the row predates
      # the bound, the purchase that would qualify it does not.
      late_buyer = create_member(follower: { "created_at" => 3.days.ago.iso8601 }, purchases: [{ "product_id" => 1, "created_at" => 1.hour.ago.iso8601 }])
      create(:active_follower, user: seller, email: late_buyer.email, confirmed_at: 3.days.ago)
      [early_buyer, late_buyer].each { _1.update_column(:created_at, 4.days.ago) }

      expect(described_class.filter(seller_id:, params: { bought_product_ids: [1] }, with_ids: true, as_of: 1.day.ago).order(:id).to_a).to eq([early_buyer])
      expect(described_class.filter(seller_id:, params: { type: "customer" }, with_ids: true, as_of: 1.day.ago).order(:id).to_a).to eq([early_buyer])
      expect(described_class.filter(seller_id:, params: { type: "follower" }, with_ids: true, as_of: 1.day.ago).order(:id).to_a).to eq([late_buyer])
    end

    it "bounds the follow and the qualifying purchase separately for follower blasts" do
      # Purchase predicates keep only purchase rows, on which the follower timestamp is NULL.
      old_follower_old_buyer = create_member(follower: {}, purchases: [{ "product_id" => 1, "price_cents" => 200, "created_at" => 3.days.ago.iso8601 }])
      new_follower_old_buyer = create_member(follower: {}, purchases: [{ "product_id" => 1, "price_cents" => 200, "created_at" => 3.days.ago.iso8601 }])
      old_follower_new_buyer = create_member(follower: {}, purchases: [{ "product_id" => 1, "price_cents" => 200, "created_at" => 1.hour.ago.iso8601 }])
      create(:active_follower, user: seller, email: old_follower_old_buyer.email, confirmed_at: 3.days.ago)
      create(:active_follower, user: seller, email: new_follower_old_buyer.email, confirmed_at: 1.hour.ago)
      create(:active_follower, user: seller, email: old_follower_new_buyer.email, confirmed_at: 3.days.ago)
      described_class.where(seller_id:).update_all(created_at: 4.days.ago)

      expect(described_class.filter(seller_id:, params: { type: "follower", paid_more_than_cents: 100 }, with_ids: true, as_of: 1.day.ago).order(:id).to_a).to eq([old_follower_old_buyer])
      expect(described_class.filter(seller_id:, params: { type: "follower", bought_product_ids: [1] }, with_ids: true, as_of: 1.day.ago).order(:id).to_a).to eq([old_follower_old_buyer])
      expect(described_class.filter(seller_id:, params: { type: "follower" }, with_ids: true, as_of: 1.day.ago).order(:id).to_a).to eq([old_follower_old_buyer, old_follower_new_buyer])
    end

    it "bounds follower eligibility by confirmation, not by the follow date" do
      confirmed_late = create_member(follower: { "created_at" => 3.days.ago.iso8601 })
      confirmed_early = create_member(follower: { "created_at" => 3.days.ago.iso8601 })
      create(:active_follower, user: seller, email: confirmed_late.email, created_at: 3.days.ago, confirmed_at: 1.hour.ago)
      create(:active_follower, user: seller, email: confirmed_early.email, created_at: 3.days.ago, confirmed_at: 2.days.ago)
      described_class.where(seller_id:).update_all(created_at: 4.days.ago)

      expect(described_class.filter(seller_id:, params: { type: "follower" }, with_ids: true, as_of: 1.day.ago).order(:id).to_a).to eq([confirmed_early])
    end

    it "bounds the qualifying purchase for affiliate blasts with a purchase filter" do
      old_affiliate_old_buyer = create_member(affiliates: [{ "product_id" => 1, "created_at" => 3.days.ago.iso8601 }], purchases: [{ "product_id" => 2, "country" => "France", "created_at" => 3.days.ago.iso8601 }])
      old_affiliate_new_buyer = create_member(affiliates: [{ "product_id" => 1, "created_at" => 3.days.ago.iso8601 }], purchases: [{ "product_id" => 2, "country" => "France", "created_at" => 1.hour.ago.iso8601 }])
      described_class.where(seller_id:).update_all(created_at: 4.days.ago)

      expect(described_class.filter(seller_id:, params: { type: "affiliate", affiliate_product_ids: [1], bought_from: "France" }, with_ids: true, as_of: 1.day.ago).order(:id).to_a).to eq([old_affiliate_old_buyer])
      expect(described_class.filter(seller_id:, params: { type: "affiliate", affiliate_product_ids: [1] }, with_ids: true, as_of: 1.day.ago).order(:id).to_a).to eq([old_affiliate_old_buyer, old_affiliate_new_buyer])
    end

    it "filters by type" do
      customer = create_member(purchases: [{}])
      follower = create_member(follower: {})
      affiliate = create_member(affiliates: [{}])
      all_types = create_member(purchases: [{}], follower: {}, affiliates: [{}])

      expect(filtered(type: "customer")).to eq([customer, all_types])
      expect(filtered(type: "follower")).to eq([follower, all_types])
      expect(filtered(type: "affiliate")).to eq([affiliate, all_types])
    end

    it "raises error for invalid type" do
      expect { filtered(type: "invalid_type") }.to raise_error(ArgumentError, /Invalid type: invalid_type/)
      expect { filtered(type: "'; DROP TABLE audience_members; --") }.to raise_error(ArgumentError, /Invalid type/)
    end

    it "filters by purchased and not-purchased products and variants" do
      member1 = create_member(purchases: [{ "product_id" => 1 }])
      member2 = create_member(purchases: [{ "product_id" => 2 }])
      member3 = create_member(purchases: [{ "product_id" => 2, "variant_ids" => [1] }])
      member4 = create_member(purchases: [{ "product_id" => 2, "variant_ids" => [2] }])
      member5 = create_member(purchases: [{ "product_id" => 1 }, { "product_id" => 2, "variant_ids" => [1] }])
      member6 = create_member(purchases: [{ "product_id" => 1 }, { "product_id" => 2, "variant_ids" => [1, 2] }])

      expect(filtered(bought_product_ids: [1])).to eq([member1, member5, member6])
      expect(filtered(bought_product_ids: [2])).to eq([member2, member3, member4, member5, member6])
      expect(filtered(bought_product_ids: [1, 2])).to eq([member1, member2, member3, member4, member5, member6])
      expect(filtered(bought_variant_ids: [1])).to eq([member3, member5, member6])
      expect(filtered(bought_variant_ids: [2])).to eq([member4, member6])
      expect(filtered(bought_product_ids: [1], bought_variant_ids: [1])).to eq([member1, member3, member5, member6])
      expect(filtered(bought_product_ids: [2], bought_variant_ids: [2])).to eq([member2, member3, member4, member5, member6])

      expect(filtered(not_bought_product_ids: [1])).to eq([member2, member3, member4])
      expect(filtered(not_bought_product_ids: [1, 2])).to eq([])
      expect(filtered(not_bought_variant_ids: [1])).to eq([member1, member2, member4])
      expect(filtered(not_bought_variant_ids: [1, 2])).to eq([member1, member2])
      expect(filtered(not_bought_product_ids: [1], not_bought_variant_ids: [1])).to eq([member2, member4])

      expect(filtered(bought_product_ids: [2], not_bought_variant_ids: [1])).to eq([member2, member4])
    end

    it "filters by prices" do
      member1 = create_member(purchases: [{ "price_cents" => 0 }])
      member2 = create_member(purchases: [{ "price_cents" => 100 }])
      member3 = create_member(purchases: [{ "price_cents" => 200 }])
      member4 = create_member(purchases: [
                                { "product_id" => 7, "variant_ids" => [1], "price_cents" => 0 },
                                { "product_id" => 8, "variant_ids" => [2], "price_cents" => 200 },
                                { "product_id" => 9, "variant_ids" => [3], "price_cents" => 200 },
                              ])

      expect(filtered(paid_more_than_cents: 0)).to eq([member2, member3, member4])
      expect(filtered(paid_more_than_cents: 50)).to eq([member2, member3, member4])
      expect(filtered(paid_more_than_cents: 100)).to eq([member3, member4])
      expect(filtered(paid_more_than_cents: 250)).to eq([])

      expect(filtered(paid_less_than_cents: 250)).to eq([member1, member2, member3, member4])
      expect(filtered(paid_less_than_cents: 200)).to eq([member1, member2, member4])
      expect(filtered(paid_less_than_cents: 100)).to eq([member1, member4])
      expect(filtered(paid_less_than_cents: 0)).to eq([])

      expect(filtered(paid_more_than_cents: 50, paid_less_than_cents: 150)).to eq([member2])

      expect(filtered(paid_more_than_cents: 0, bought_product_ids: [7])).to eq([])
      expect(filtered(paid_more_than_cents: 0, bought_variant_ids: [1])).to eq([])
      expect(filtered(paid_more_than_cents: 0, bought_product_ids: [7, 8])).to eq([member4])
      expect(filtered(paid_more_than_cents: 0, bought_variant_ids: [1, 2])).to eq([member4])
    end

    it "deduplicates rows joined by json_table" do
      member = create_member(purchases: [
                               { "price_cents" => 100 },
                               { "price_cents" => 200 },
                             ])

      expect(filtered(paid_more_than_cents: 0, paid_less_than_cents: 300)).to eq([member])
      expect(filtered_with_ids(paid_more_than_cents: 0, paid_less_than_cents: 300)).to eq([member])
    end

    it "filters by creation dates" do
      member1 = create_member(follower: { "created_at" => 5.days.ago.iso8601 })
      member2 = create_member(follower: { "created_at" => 4.days.ago.iso8601 })
      member3 = create_member(
        follower: { "created_at" => 3.days.ago.iso8601 },
        purchases: [{ "product_id" => 6, "created_at" => 2.days.ago.iso8601 }]
      )
      member4 = create_member(purchases: [
                                { "product_id" => 7, "variant_ids" => [1], "created_at" => 5.days.ago.iso8601 },
                                { "product_id" => 8, "variant_ids" => [2], "created_at" => 1.day.ago.iso8601 }
                              ])

      expect(filtered(created_after: 4.days.ago.iso8601)).to eq([member3, member4])
      expect(filtered(created_before: 2.days.ago.iso8601)).to eq([member1, member2, member3, member4])
      expect(filtered(created_after: 4.days.ago.iso8601, created_before: 2.days.ago.iso8601)).to eq([member3])
      expect(filtered(created_after: 4.days.ago.iso8601, created_before: 2.days.ago.iso8601, bought_product_ids: [6])).to eq([])
      expect(filtered(created_after: 4.days.ago.iso8601, created_before: 1.days.ago.iso8601, bought_product_ids: [6])).to eq([member3])
    end

    it "excludes members who purchased at or after not_purchased_since and keeps never-buyers" do
      follower_only = create_member(follower: { "created_at" => 1.hour.ago.iso8601 })
      old_buyer = create_member(purchases: [{ "product_id" => 1, "created_at" => 3.days.ago.iso8601 }])
      boundary_buyer = create_member(purchases: [{ "product_id" => 1, "created_at" => 2.days.ago.iso8601 }])
      recent_buyer = create_member(purchases: [{ "product_id" => 1, "created_at" => 1.day.ago.iso8601 }])
      mixed_buyer = create_member(
        follower: { "created_at" => 9.days.ago.iso8601 },
        purchases: [
          { "product_id" => 1, "created_at" => 5.days.ago.iso8601 },
          { "product_id" => 2, "created_at" => 1.hour.ago.iso8601 },
        ]
      )
      since = 2.days.ago.iso8601

      expect(filtered(not_purchased_since: since)).to eq([follower_only, old_buyer])
      expect(filtered(type: "follower", not_purchased_since: since)).to eq([follower_only])
      expect(filtered(not_purchased_since: since, created_before: 4.days.ago.iso8601)).to eq([])
      expect(filtered_with_ids(not_purchased_since: since)).to eq([follower_only, old_buyer])
      expect([boundary_buyer, recent_buyer, mixed_buyer]).to all(satisfy { !filtered(not_purchased_since: since).include?(_1) })
    end

    it "does not apply not_purchased_since to another seller's members" do
      create(:audience_member, seller: create(:user), purchases: [{ "product_id" => 1, "created_at" => 1.day.ago.iso8601 }])
      mine = create_member(purchases: [{ "product_id" => 1, "created_at" => 5.days.ago.iso8601 }])

      expect(filtered(not_purchased_since: 2.days.ago.iso8601)).to eq([mine])
    end

    it "filters by country" do
      member1 = create_member(purchases: [{ "product_id" => 1, "country" => "United States" }])
      member2 = create_member(purchases: [{ "product_id" => 1, "country" => "Canada" }])
      member3 = create_member(purchases: [
                                { "product_id" => 1, "country" => "United States" },
                                { "product_id" => 2, "country" => "Canada" }
                              ])

      expect(filtered(bought_from: "United States")).to eq([member1, member3])
      expect(filtered(bought_from: "Canada")).to eq([member2, member3])
      expect(filtered(bought_from: "Canada", bought_product_ids: [1, 3])).to eq([member2])
      expect(filtered(bought_from: "Mexico")).to eq([])
    end

    it "filters by active customers, matching combined filters within a single purchase" do
      member1 = create_member(purchases: [{ "product_id" => 1 }])
      create_member(purchases: [{ "product_id" => 1, "subscription_cancelled" => true }])
      member3 = create_member(purchases: [
                                { "product_id" => 1, "subscription_cancelled" => true },
                                { "product_id" => 2 }
                              ])

      expect(filtered(active_customers_only: true)).to eq([member1, member3])
      expect(filtered(active_customers_only: true, bought_product_ids: [1])).to eq([member1])
      expect(filtered(active_customers_only: true, bought_product_ids: [2])).to eq([member3])
    end

    it "filters by minimum license uses, matching combined filters within a single purchase" do
      # The use count is read from the licenses table, not from a copy inside the member's
      # details JSON, so these members need real purchases with real licenses attached.
      member_without_uses = create_member_with_licenses([{ product_id: 1, uses: 0 }])
      member_with_three = create_member_with_licenses([{ product_id: 1, uses: 3 }])
      member_with_two_products = create_member_with_licenses([
                                                               { product_id: 1, uses: 1 },
                                                               { product_id: 2, uses: 5 }
                                                             ])
      member_without_license = create_member_with_licenses([{ product_id: 1, uses: nil }])

      product_ids = { 1 => member_with_three.details["purchases"].first["product_id"] }

      expect(filtered(minimum_license_uses: 1)).to eq([member_with_three, member_with_two_products])
      expect(filtered(minimum_license_uses: 3)).to eq([member_with_three, member_with_two_products])
      expect(filtered(minimum_license_uses: 5)).to eq([member_with_two_products])
      expect(filtered(minimum_license_uses: 1)).not_to include(member_without_uses, member_without_license)
      expect(filtered(minimum_license_uses: 3, bought_product_ids: [product_ids[1]])).to eq([member_with_three])
    end

    it "reads the CURRENT license use count, not a value copied into the member row" do
      # Regression guard for the row-lock removal: activations no longer rewrite the
      # buyer's audience_members row, so a filter that trusted a copy stored in that row
      # would go stale the moment a buyer activated a license.
      member = create_member_with_licenses([{ product_id: 1, uses: 1 }])
      license = Purchase.find(member.details["purchases"].first["id"]).license

      expect(filtered(minimum_license_uses: 5)).to eq([])

      license.update!(uses: 5)

      expect(filtered(minimum_license_uses: 5)).to eq([member])
    end

    it "filters by affiliate products" do
      member1 = create_member(affiliates: [{ "product_id" => 1 }])
      member2 = create_member(affiliates: [{ "product_id" => 2 }])
      member3 = create_member(affiliates: [
                                { "product_id" => 1, "created_at" => 3.day.ago.iso8601 },
                                { "product_id" => 2, "created_at" => 2.day.ago.iso8601 },
                                { "product_id" => 3, "created_at" => 1.day.ago.iso8601 },
                              ])

      expect(filtered(affiliate_product_ids: [1])).to eq([member1, member3])
      expect(filtered(affiliate_product_ids: [2])).to eq([member2, member3])
      expect(filtered(affiliate_product_ids: [1, 2])).to eq([member1, member2, member3])
      expect(filtered(affiliate_product_ids: [1, 2], created_after: 2.day.ago)).to eq([])
      expect(filtered(affiliate_product_ids: [1, 2], created_after: 3.day.ago)).to eq([member3])
    end

    context "with purchase_ids" do
      it "applies price, country, date and subscription constraints before selecting the highest allowed id" do
        matching = { product_id: 42, price_cents: 100, country: "United States", created_at: 3.days.ago.iso8601 }
        purchases = [
          matching.merge(id: 1),
          matching.merge(id: 2),
          matching.merge(id: 3, price_cents: 25),
          matching.merge(id: 4, price_cents: 200),
          matching.merge(id: 5, country: "Canada"),
          matching.merge(id: 6, created_at: 7.days.ago.iso8601),
          matching.merge(id: 7, created_at: 1.hour.ago.iso8601),
          matching.merge(id: 8, subscription_cancelled: true),
          matching.merge(id: 9),
        ]
        member = create(:audience_member, seller:, email: "buyer@example.com", purchases:)
        params = { type: "customer", bought_product_ids: [42], paid_more_than_cents: 50, paid_less_than_cents: 150,
                   bought_from: "United States", created_after: 5.days.ago, created_before: 1.day.ago, active_customers_only: true }

        result = described_class.filter(seller_id:, params:, with_ids: true, ids: [member.id], purchase_ids: (1..8).to_a).sole

        expect(result.id).to eq(member.id)
        expect(result.purchase_id).to eq(2)
      end

      it "retains product-or-variant matching within the allowed purchases" do
        member = create(:audience_member, seller:, email: "buyer@example.com", purchases: [
                          { id: 1, product_id: 42 },
                          { id: 2, product_id: 43, variant_ids: [7] },
                          { id: 3, product_id: 44 },
                        ])
        params = { bought_product_ids: [42], bought_variant_ids: [7] }

        result = described_class.filter(seller_id:, params:, with_ids: true, purchase_ids: [1, 2, 3]).sole

        expect(result.id).to eq(member.id)
        expect(result.purchase_id).to eq(2)
      end

      it "retains negative-only targeting across the member's entire purchase history" do
        member = create(:audience_member, seller:, email: "buyer@example.com", purchases: [{ id: 1, product_id: 42 }, { id: 2, product_id: 43 }])

        expect(described_class.filter(seller_id:, params: { not_bought_product_ids: [44] }, with_ids: true, purchase_ids: [1]).sole.purchase_id).to eq(1)
        expect(described_class.filter(seller_id:, params: { not_bought_product_ids: [43] }, with_ids: true, ids: [member.id], purchase_ids: [1])).to be_empty
      end

      it "requires an allowed qualifying purchase with and without identity columns" do
        member = create(:audience_member, seller:, email: "buyer@example.com", purchases: [{ id: 1 }], follower: {})

        [false, true].each do |with_ids|
          expect(described_class.filter(seller_id:, with_ids:, purchase_ids: [1]).to_a).to eq([member])
          expect(described_class.filter(seller_id:, with_ids:, purchase_ids: [])).to be_empty
          expect(described_class.filter(seller_id:, with_ids:, purchase_ids: [2])).to be_empty
        end
      end

      it "keeps the as_of cutoff when selecting an allowed purchase" do
        member = create(:audience_member, seller:, email: "buyer@example.com", created_at: 3.days.ago, purchases: [
                          { id: 1, created_at: 2.days.ago.iso8601 },
                          { id: 2, created_at: 1.hour.ago.iso8601 },
                        ])

        result = described_class.filter(seller_id:, with_ids: true, ids: [member.id], purchase_ids: [1, 2], as_of: 1.day.ago).sole

        expect(result.purchase_id).to eq(1)
      end

      it "applies current license uses to the allowed purchases" do
        product = create(:product, user: seller, is_licensed: true)
        purchases = [0, 3, 5].map do |uses|
          create(:purchase, link: product, email: "buyer@example.com").tap do |purchase|
            create(:license, purchase:, link: product, uses:)
          end
        end
        params = { bought_product_ids: [product.id], minimum_license_uses: 2 }
        purchase_ids = purchases.first(2).map(&:id)

        expect(described_class.filter(seller_id:, params:, with_ids: true, purchase_ids:).sole.purchase_id).to eq(purchases.second.id)

        purchases.second.license.update!(uses: 0)

        expect(described_class.filter(seller_id:, params:, with_ids: true, purchase_ids:)).to be_empty
      end
    end

    context "with_ids" do
      it "returns the members, including the last record id matching the filters" do
        member_1 = create_member(
          purchases: [
            { "id" => 1, "price_cents" => 100 },
            { "id" => 2, "price_cents" => 90 },
            { "id" => 3, "price_cents" => 120 },
            { "id" => 4, "price_cents" => 70 },
          ],
          affiliates: [
            { "id" => 1, "created_at" => 7.days.ago.iso8601 },
            { "id" => 2, "created_at" => 4.days.ago.iso8601 },
          ]
        )

        member_2 = create_member(
          purchases: [
            { "id" => 5, "price_cents" => 100 },
            { "id" => 6, "price_cents" => 90 },
            { "id" => 7, "price_cents" => 120 },
            { "id" => 8, "price_cents" => 70 },
          ],
          follower: { "id" => 1, "created_at" => 5.days.ago.iso8601 }
        )

        member_3 = create_member(
          purchases: [
            { "id" => 9, "price_cents" => 200 },
          ]
        )

        results = filtered_with_ids
        expect(results.size).to eq(3)
        expect(results[0]).to eq(member_1)
        expect(results[0].purchase_id).to eq(4)
        expect(results[0].follower_id).to eq(nil)
        expect(results[0].affiliate_id).to eq(2)
        expect(results[1]).to eq(member_2)
        expect(results[1].purchase_id).to eq(8)
        expect(results[1].follower_id).to eq(1)
        expect(results[1].affiliate_id).to eq(nil)
        expect(results[2]).to eq(member_3)
        expect(results[2].purchase_id).to eq(9)
        expect(results[2].follower_id).to eq(nil)
        expect(results[2].affiliate_id).to eq(nil)

        results = filtered_with_ids(paid_more_than_cents: 75, paid_less_than_cents: 110)
        expect(results.size).to eq(2)
        expect(results[0]).to eq(member_1)
        expect(results[0].purchase_id).to eq(2)
        expect(results[0].follower_id).to eq(nil)
        expect(results[0].affiliate_id).to eq(nil)
        expect(results[1]).to eq(member_2)
        expect(results[1].purchase_id).to eq(6)
        expect(results[1].follower_id).to eq(nil)
        expect(results[1].affiliate_id).to eq(nil)

        results = filtered_with_ids(type: "follower", created_after: 6.days.ago.iso8601)
        expect(results.size).to eq(1)
        expect(results[0]).to eq(member_2)
        expect(results[0].purchase_id).to eq(nil)
        expect(results[0].follower_id).to eq(1)
        expect(results[0].affiliate_id).to eq(nil)
      end

      it "still returns the follower id when a bought-product filter is applied" do
        member = create_member(
          purchases: [{ "id" => 10, "product_id" => 42, "created_at" => 3.days.ago.iso8601 }],
          follower: { "id" => 7, "created_at" => 5.days.ago.iso8601 }
        )

        results = filtered_with_ids(type: "follower", bought_product_ids: [42])
        expect(results.size).to eq(1)
        expect(results[0]).to eq(member)
        expect(results[0].follower_id).to eq(7)
        expect(results[0].purchase_id).to eq(10)
      end
    end
  end

  describe ".filter by waitlisted products" do
    let(:seller) { create(:user) }
    let(:seller_id) { seller.id }
    let(:product) { create(:product, user: seller) }
    let(:other_product) { create(:product, user: seller) }

    def join_waitlist(follower, waitlist_product = product)
      create(:waitlist_entry, follower:, product: waitlist_product)
      follower.user.audience_members.find_by!(email: follower.email)
    end

    it "matches confirmed followers on the waitlist of any listed product" do
      on_list = join_waitlist(create(:active_follower, user: seller))
      on_other_list = join_waitlist(create(:active_follower, user: seller), other_product)
      create(:active_follower, user: seller)
      join_waitlist(create(:active_follower, user: create(:user)), create(:product))

      expect(filtered(type: "follower", waitlisted_product_ids: [product.id])).to eq([on_list])
      expect(filtered(type: "follower", waitlisted_product_ids: [product.id, other_product.id])).to eq([on_list, on_other_list])
      expect(filtered_with_ids(type: "follower", waitlisted_product_ids: [product.id]).map(&:follower_id)).to eq([on_list.details["follower"]["id"]])
      expect(described_class.filter_count(seller_id:, params: { type: "follower", waitlisted_product_ids: [product.id] })).to eq(1)
    end

    it "skips a follower who unsubscribed but is still a buyer" do
      follower = create(:active_follower, user: seller)
      create(:purchase, :from_seller, seller:, link: create(:product, user: seller), email: follower.email)
      join_waitlist(follower)
      follower.mark_deleted!

      expect(seller.audience_members.find_by(email: follower.email)).to be_present
      expect(filtered(waitlisted_product_ids: [product.id])).to eq([])
    end

    it "keeps only signups that existed as of the given time" do
      early = join_waitlist(create(:active_follower, user: seller))
      late = join_waitlist(create(:active_follower, user: seller))
      [early, late].each do |member|
        member.update_column(:created_at, 2.days.ago)
        Follower.find_by!(email: member.email).update_column(:confirmed_at, 2.days.ago)
      end
      WaitlistEntry.joins(:follower).find_by!(followers: { email: early.email }).update_column(:created_at, 2.days.ago)

      as_of_yesterday = described_class.filter(seller_id:, params: { type: "follower", waitlisted_product_ids: [product.id] }, with_ids: true, as_of: 1.day.ago).to_a
      expect(as_of_yesterday).to eq([early])
    end
  end

  describe ".refresh_all! and #refresh!" do
    let(:seller) { create(:user) }

    it "creates / updates / deletes members" do
      outdated_follower = create(:active_follower, user: seller)
      outdated_follower.update_column(:confirmed_at, nil) # simulate deleted follower outside of callbacks

      missing_purchase = create(:purchase, :from_seller, seller:)
      seller.audience_members.find_by(email: missing_purchase.email).delete # simulate missing purchase outside of callbacks

      normal_purchase = create(:purchase, :from_seller, seller:)
      refunded_purchase = create(:purchase, :from_seller, seller:, email: normal_purchase.email)
      refunded_purchase.update_column(:stripe_refunded, true) # simulate refunded purchase outside of callbacks

      affiliate = create(:direct_affiliate, seller:)
      affiliate.products << create(:product, user: seller)
      affiliate.products << create(:product, user: seller)
      affiliate.products << create(:product, user: seller)
      ProductAffiliate.find_by(affiliate:, product: affiliate.products[1]).delete # simulate product affiliation removed outside of callbacks

      # check that the outdated data, generated by callbacks, looks like what we expect
      expect(seller.audience_members.count).to eq(3)
      expect(seller.audience_members.where(email: outdated_follower.email, follower: true)).to be_present
      expect(seller.audience_members.where(email: missing_purchase.email, customer: true)).to be_blank
      member_with_several_purchases = seller.audience_members.find_by(email: normal_purchase.email, customer: true)
      expect(member_with_several_purchases).to be_present
      expect(member_with_several_purchases.details["purchases"].size).to eq(2)
      member_with_several_affiliate_products = seller.audience_members.find_by(email: affiliate.affiliate_user.email, affiliate: true)
      expect(member_with_several_affiliate_products).to be_present
      expect(member_with_several_affiliate_products.details["affiliates"].size).to eq(3)

      described_class.refresh_all!(seller:)

      expect(seller.audience_members.count).to eq(3)
      expect(seller.audience_members.where(email: outdated_follower.email, follower: true)).to be_blank
      expect(seller.audience_members.where(email: missing_purchase.email, customer: true)).to be_present
      member_with_several_purchases = seller.audience_members.find_by(email: normal_purchase.email, customer: true)
      expect(member_with_several_purchases).to be_present
      expect(member_with_several_purchases.details["purchases"].size).to eq(1)
      expect(member_with_several_purchases.details["purchases"].first["id"]).to eq(normal_purchase.id)
      member_with_several_affiliate_products = seller.audience_members.find_by(email: affiliate.affiliate_user.email, affiliate: true)
      expect(member_with_several_affiliate_products).to be_present
      expect(member_with_several_affiliate_products.details["affiliates"].size).to eq(2)
      expect(member_with_several_affiliate_products.details["affiliates"].select { _1["product_id"] == affiliate.products[1].id }).to be_blank
    end
  end

  def filtered(params = {})
    described_class.filter(seller_id:, params:).order(:id).to_a
  end

  def filtered_with_ids(params = {})
    described_class.filter(seller_id:, params:, with_ids: true).order(:id).to_a
  end

  def create_member(details = {})
    create(:audience_member, seller:, **details.with_indifferent_access.slice(:purchases, :follower, :affiliates))
  end

  # Builds a real buyer: one product per spec, a successful purchase, and (when uses is
  # given) a license carrying that use count. The license filter joins the licenses table,
  # so a details-JSON-only member can never match it.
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
