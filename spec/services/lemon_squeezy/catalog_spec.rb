# frozen_string_literal: true

require "spec_helper"

describe LemonSqueezy::Catalog do
  subject(:result) { described_class.new(LemonSqueezy::Api.new("ls-key")).fetch }

  it "maps a product with one variant to a product with that price and those files" do
    stub_lemon_squeezy_account(
      stores: [{ id: 1, currency: "EUR" }],
      products: [{ id: 10, store_id: 1, name: "Icon Pack", description: "<p>Icons</p>", status: "published", large_thumb_url: "https://img.example.com/icons.png", test_mode: false }],
      variants: [{ id: 100, product_id: 10, name: "Default", status: "pending", sort: 1, price: 1900, is_subscription: false, pay_what_you_want: false }],
      files: [
        { id: 1002, variant_id: 100, name: "extras.zip", status: "published", sort: 2 },
        { id: 1001, variant_id: 100, name: "icons.zip", status: "published", sort: 1 },
        { id: 1003, variant_id: 100, name: "old.zip", status: "draft", sort: 3 },
      ]
    )

    expect(result.external_user_id).to eq("77")
    expect(result.skipped).to eq([])
    expect(result.products).to eq([{
                                    external_product_id: "10", name: "Icon Pack", description: "<p>Icons</p>", price: 1900, price_currency_type: "eur", customizable_price: false,
                                    files: [{ url: "#{LemonSqueezy::Api::BASE_URL}/files/1001", display_name: "icons" }, { url: "#{LemonSqueezy::Api::BASE_URL}/files/1002", display_name: "extras" }],
                                    license_keys: false,
                                    covers: [{ url: "https://img.example.com/icons.png" }], thumbnail_url: "https://img.example.com/icons.png", variant_categories: [],
                                  }])
    expect(PartnerMigration.normalize_products(result.products).last).to be_nil
  end

  it "maps several variants to one Version category, priced from the cheapest" do
    stub_lemon_squeezy_account(
      products: [{ id: 10, store_id: 1, name: "Course", status: "published" }],
      variants: [
        { id: 100, product_id: 10, name: "Default", status: "pending", sort: 0, price: 0 },
        { id: 102, product_id: 10, name: "Team", description: "<p>Up to <b>5</b> seats</p>", status: "published", sort: 2, price: 9900 },
        { id: 101, product_id: 10, name: "Solo", status: "published", sort: 1, price: 2900 },
        { id: 103, product_id: 10, name: "Hidden", status: "draft", sort: 3, price: 100 },
      ],
      files: [{ id: 1001, variant_id: 102, name: "team.pdf", status: "published", sort: 1 }]
    )

    product = result.products.sole
    expect(product).to include(price: 2900, files: [], covers: [], thumbnail_url: nil)
    expect(product[:variant_categories]).to eq([{ title: "Version", variants: [
                                                 { name: "Solo", description: nil, price_difference_cents: 0, files: [], license_keys: false },
                                                 { name: "Team", description: "Up to 5 seats", price_difference_cents: 7000, files: [{ url: "#{LemonSqueezy::Api::BASE_URL}/files/1001", display_name: "team" }], license_keys: false },
                                               ] }])
    expect(PartnerMigration.normalize_products(result.products).last).to be_nil
  end

  it "marks a product with one variant that gives buyers a license key" do
    stub_lemon_squeezy_account(
      products: [{ id: 10, store_id: 1, name: "Mac App", status: "published" }],
      variants: [{ id: 100, product_id: 10, name: "Default", status: "pending", price: 2900, has_license_keys: true, license_activation_limit: 5 }]
    )

    expect(result.products.sole).to include(license_keys: true, variant_categories: [])
    expect(PartnerMigration.normalize_products(result.products).first.sole).to include("license_keys" => true)
  end

  it "marks only the variants that give buyers a license key" do
    stub_lemon_squeezy_account(
      products: [{ id: 10, store_id: 1, name: "Mac App", status: "published" }],
      variants: [
        { id: 100, product_id: 10, name: "Trial", status: "published", sort: 1, price: 0, has_license_keys: false },
        { id: 101, product_id: 10, name: "Pro", status: "published", sort: 2, price: 2900, has_license_keys: true },
      ]
    )

    normalized = PartnerMigration.normalize_products(result.products).first.sole
    expect(normalized).not_to have_key("license_keys")
    expect(normalized["variant_categories"].sole["variants"]).to match([hash_excluding("license_keys"), hash_including("name" => "Pro", "license_keys" => true)])
  end

  it "sells a pay-what-you-want variant from its minimum price" do
    stub_lemon_squeezy_account(
      products: [{ id: 10, store_id: 1, name: "Zine", status: "published" }],
      variants: [{ id: 100, product_id: 10, name: "Default", status: "pending", price: 1000, pay_what_you_want: true, min_price: 300 }]
    )

    expect(result.products.sole).to include(price: 300, customizable_price: true)
  end

  it "skips subscriptions, test mode products and products without a variant, each with its reason" do
    stub_lemon_squeezy_account(
      products: [
        { id: 10, store_id: 1, name: "Membership", status: "published" },
        { id: 11, store_id: 1, name: "Sandbox", status: "published", test_mode: true },
        { id: 12, store_id: 1, name: "Empty", status: "published" },
      ],
      variants: [
        { id: 100, product_id: 10, name: "Monthly", status: "published", price: 900, is_subscription: true },
        { id: 110, product_id: 11, name: "Default", status: "pending", price: 900 },
      ]
    )

    expect(result.products).to eq([])
    expect(result.skipped).to eq([
                                   { "name" => "Membership", "reason" => "Subscriptions are not imported." },
                                   { "name" => "Sandbox", "reason" => "It is a test mode product." },
                                   { "name" => "Empty", "reason" => "It has no price." },
                                 ])
  end
end
