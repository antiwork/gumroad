# frozen_string_literal: true

require "spec_helper"

describe EmailAudienceFilterParams do
  let(:seller) { create(:user) }

  def build(params, installment_type: Installment::SELLER_TYPE)
    described_class.new(seller:, installment_type:, params: ActionController::Parameters.new(params))
  end

  def error_for(params, **)
    filter_params = build(params, **)
    expect(filter_params.attributes).to be_nil
    filter_params.error
  end

  it "treats blank values and active_customers_only=false as no filter" do
    filter_params = build({ bought_from: "", not_bought_products: [""], active_customers_only: "false" }, installment_type: Installment::AUDIENCE_TYPE)

    expect(filter_params).not_to be_any
    expect(filter_params.attributes).to eq({})
  end

  it "resolves products by external id or permalink, without duplicates" do
    product = create(:product, user: seller)

    expect(build({ not_bought_products: [product.external_id, product.unique_permalink] }).attributes)
      .to eq(not_bought_products: [product.unique_permalink])
  end

  it "rejects unknown, deleted and malformed products" do
    deleted = create(:product, user: seller, deleted_at: Time.current)

    expect(error_for({ not_bought_products: ["nope"] })).to eq("not_bought_products: product nope was not found.")
    expect(error_for({ bought_products: [deleted.external_id] })).to include("was not found")
    expect(error_for({ not_bought_products: { a: "b" } })).to eq("not_bought_products must be an ID or a list of IDs.")
    expect(error_for({ not_bought_products: [["a"]] })).to eq("not_bought_products must be an ID or a list of IDs.")
    expect(error_for({ created_after: ["2026-01-01"] })).to eq("created_after must be a single value, not a list or an object.")
  end

  it "accepts the seller's variants and SKUs and rejects others" do
    product = create(:product, user: seller)
    variant = create(:variant, variant_category: create(:variant_category, link: product))
    sku = create(:sku, link: product)
    foreign_variant = create(:variant)
    deleted_variant = create(:variant, variant_category: variant.variant_category, deleted_at: Time.current)

    expect(build({ not_bought_variants: [variant.external_id, sku.external_id] }).attributes)
      .to eq(not_bought_variants: [variant.external_id, sku.external_id])
    [foreign_variant, deleted_variant].each do |other|
      expect(error_for({ not_bought_variants: [variant.external_id, other.external_id] }))
        .to eq("not_bought_variants: variant #{other.external_id} was not found.")
    end
  end

  it "accepts only the seller's sent emails for the opened and not clicked filters" do
    sent = create(:seller_post, seller:, published_at: 1.day.ago)
    draft = create(:seller_installment, seller:)
    foreign = create(:seller_post, published_at: 1.day.ago)

    expect(build({ opened_post_id: sent.external_id, not_clicked_post_id: sent.external_id }).attributes)
      .to eq(opened_post_id: sent.external_id, not_clicked_post_id: sent.external_id)
    [draft, foreign].each do |post|
      expect(error_for({ opened_post_id: post.external_id })).to eq("opened_post_id: sent email #{post.external_id} was not found.")
    end
  end

  it "rejects dates that are not YYYY-MM-DD" do
    expect(build({ created_after: "2026-01-31" }).attributes).to eq(created_after: "2026-01-31")
    ["yesterday", "2026-02-31", "31/01/2026", "20260-01-01", "0001-01-01"].each do |date|
      expect(error_for({ created_before: date })).to eq("created_before must be a valid date in the format YYYY-MM-DD.")
    end
  end

  it "rejects numbers, booleans and countries it cannot use" do
    expect(error_for({ paid_more_than_cents: "5.50" })).to eq("paid_more_than_cents must be a whole number of at least 0.")
    expect(error_for({ paid_less_than_cents: "-1" })).to eq("paid_less_than_cents must be a whole number of at least 0.")
    expect(error_for({ minimum_license_uses: "0" })).to eq("minimum_license_uses must be a whole number of at least 1.")
    expect(error_for({ active_customers_only: "maybe" })).to eq("active_customers_only must be true or false.")
    expect(error_for({ bought_from: "CA" })).to include("CA is not a country we know")
    expect(build({ bought_from: "United States" }).attributes).to eq(bought_from: "United States")
  end

  it "rejects a filter the audience does not support" do
    expect(error_for({ bought_products: ["a"] }, installment_type: Installment::AUDIENCE_TYPE))
      .to eq("bought_products is not available for this audience. It works with audience: customers, followers.")
    expect(error_for({ not_purchased_since: "2026-01-01" })).to include("It works with audience: all, followers.")
    expect(error_for({ waitlisted_products: ["a"] })).to include("It works with audience: followers.")
    expect(error_for({ bought_from: "Canada" }, installment_type: Installment::FOLLOWER_TYPE)).to include("It works with audience: customers, product.")
    expect(error_for({ affiliate_products: ["a"] })).to eq("affiliate_products is not supported by this endpoint.")
  end
end
