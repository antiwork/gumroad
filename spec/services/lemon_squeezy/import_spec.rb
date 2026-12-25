# frozen_string_literal: true

require "spec_helper"

describe LemonSqueezy::Import do
  let(:products) { [{ id: 10, store_id: 1, name: "Icon Pack", status: "published" }, { id: 11, store_id: 1, name: "Membership", status: "published" }, { id: 12, store_id: 1, name: "Rupee Pack", status: "published" }] }
  let(:variants) do
    [
      { id: 100, product_id: 10, name: "Default", status: "pending", price: 1900 },
      { id: 110, product_id: 11, name: "Monthly", status: "published", price: 900, is_subscription: true },
      { id: 120, product_id: 12, name: "Default", status: "pending", price: 1900 },
    ]
  end

  before { stub_lemon_squeezy_account(stores: [{ id: 1, currency: "USD" }], products:, variants:) }

  it "stores the catalog as a pending migration of the Lemon Squeezy application, with the key encrypted" do
    migration, code = described_class.start!(api_key: " ls-key ")

    expect(PartnerMigration.find_by_code(code)).to eq(migration)
    expect(migration).to have_attributes(status: "pending", external_user_id: "77", part: 1, source_api_key: "ls-key")
    expect(migration.oauth_application).to have_attributes(name: "Lemon Squeezy", is_partner: false)
    expect(migration).to be_self_serve
    expect(migration).to be_claimable
    expect(migration.products.map { _1["external_product_id"] }).to eq(%w[10 12])
    expect(migration.skipped_products).to eq([{ "name" => "Membership", "reason" => "Subscriptions are not imported." }])
    expect(PartnerMigration.connection.select_value("SELECT source_api_key FROM partner_migrations WHERE id = #{migration.id}")).not_to include("ls-key")
  end

  it "skips a product that the importer would reject, with the reason" do
    stub_lemon_squeezy_account(products: [products.first, products.last.merge(name: "")], variants:)

    migration, _code = described_class.start!(api_key: "ls-key")

    expect(migration.products.map { _1["external_product_id"] }).to eq(%w[10])
    expect(migration.skipped_products).to eq([{ "name" => "", "reason" => "Name must be a string with 1 to 255 characters." }])
  end

  it "refuses an account with nothing to import" do
    stub_lemon_squeezy_account(products: products[1, 1], variants:)

    expect { described_class.start!(api_key: "ls-key") }.to raise_error(described_class::Error, described_class::NOTHING_TO_IMPORT_MESSAGE)
  end

  it "asks for a live mode key when every product is a test mode product" do
    stub_lemon_squeezy_account(products: [products.first.merge(test_mode: true)], variants:)

    expect { described_class.start!(api_key: "ls-key") }.to raise_error(described_class::Error, "This is a test mode key. Create a live mode API key in Lemon Squeezy.")
  end

  it "splits a large catalog into parts that one code opens" do
    stub_const("PartnerMigration::MAX_PRODUCTS", 1)

    migration, code = described_class.start!(api_key: "ls-key")

    expect(migration.parts.map { [_1.part, _1.products.size] }).to eq([[1, 1], [2, 1]])
    expect(PartnerMigration.find_by_code(code)).to eq(migration)
    expect(migration.catalog_size).to eq(2)
  end

  it "gives a new link to the same pending import when the seller starts again" do
    first, first_code = described_class.start!(api_key: "ls-key")
    second, second_code = described_class.start!(api_key: "ls-key")

    expect(second).to eq(first)
    expect(PartnerMigration.find_by_code(second_code)).to eq(first)
    expect(PartnerMigration.find_by_code(first_code)).to be_nil
  end

  it "retries a product that failed before the catalog recorded its license keys" do
    migration, _code = described_class.start!(api_key: "ls-key")
    migration.claim!(create(:user), expected_code_digest: migration.code_digest)
    migration.update!(status: "failed", results: { "0" => { "error" => "Download failed." }, "1" => { "product_id" => "imported" } })
    stub_lemon_squeezy_account(products:, variants: [variants.first.merge(has_license_keys: true), *variants.drop(1)])

    described_class.start!(api_key: "ls-key")

    expect(migration.reload).to have_attributes(status: "claimed", results: { "1" => { "product_id" => "imported" } })
    expect(migration.products.first["license_keys"]).to be(true)
  end

  it "refuses a catalog that changed after it was imported" do
    migration, _code = described_class.start!(api_key: "ls-key")
    migration.claim!(create(:user), expected_code_digest: migration.code_digest)
    stub_lemon_squeezy_account(products: products.first(1), variants:)

    expect { described_class.start!(api_key: "ls-key") }.to raise_error(described_class::Error, /products have changed/)
  end
end
