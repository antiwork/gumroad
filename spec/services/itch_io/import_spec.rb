# frozen_string_literal: true

require "spec_helper"

describe ItchIo::Import do
  let(:seller) { create(:user) }
  let(:games) { [itch_io_game(1, min_price: 500), itch_io_game(2), itch_io_game(3, traits: [])] }

  before do
    stub_itch_io_account(games:)
    stub_itch_io_pages({ "https://maker.itch.io/project-1" => itch_io_page(1, currency: "EUR") })
  end

  def store!(project_ids: nil) = described_class.new(" itch-key ").store!(project_ids:)
  def ids(migration) = migration.parts.flat_map { |part| part.products.map { _1["external_product_id"] } }

  def confirm(migration, results: nil, status: PartnerMigration::STATUS_COMPLETED)
    migration.claim!(seller, expected_code_digest: migration.code_digest)
    migration.reload.update!(status:, results:, completed_at: Time.current)
  end

  it "stores every project as a pending migration, with the key encrypted" do
    migration, code = store!

    expect(PartnerMigration.find_by_code(code)).to eq(migration)
    expect(migration).to have_attributes(status: "pending", external_user_id: "55", batch: 1, source_api_key: "itch-key", skipped_products: nil)
    expect(migration.oauth_application).to have_attributes(name: "itch.io", is_partner: false)
    expect(migration).to be_self_serve
    expect(migration).to be_claimable
    expect(migration.products.map { _1.slice("name", "price", "price_currency_type", "customizable_price") }).to eq([
                                                                                                                      { "name" => "Project 1", "price" => 500, "price_currency_type" => "eur", "customizable_price" => true },
                                                                                                                      { "name" => "Project 2", "price" => 0, "price_currency_type" => "eur", "customizable_price" => true },
                                                                                                                      { "name" => "Project 3", "price" => 0, "price_currency_type" => "eur" },
                                                                                                                    ])
    expect(migration.products.first).to include("description" => "Short &amp; sweet", "covers" => [{ "url" => "https://img.itch.zone/cover-1.png" }])
    expect(PartnerMigration.connection.select_value("SELECT source_api_key FROM partner_migrations WHERE id = #{migration.id}")).not_to include("itch-key")
  end

  it "lists the projects with their price and the reason that one cannot be imported" do
    stub_itch_io_account(games: [*games, itch_io_game(4, min_price: 10), itch_io_game(5, published: false)])

    projects = described_class.new("itch-key").projects(selected_ids: Set["1", "4"])

    expect(projects.map(&:price_label)).to eq(["€5+", "€0+", "Free", "€0.10+", "€0+"])
    expect(projects.map(&:selected)).to eq([true, false, false, false, false])
    expect(projects.map(&:published)).to eq([true, true, true, true, false])
    expect(projects.map(&:unavailable_reason)).to eq([nil, nil, nil, "Gumroad's minimum price is €0.79. Raise the price on itch.io or make the project free.", nil])
  end

  it "uses dollars when no page shows the currency" do
    stub_itch_io_pages({})

    expect(store!.first.products.first["price_currency_type"]).to eq("usd")
  end

  it "replaces the unconfirmed list with the picked projects" do
    old, old_code = store!
    migration, _code = store!(project_ids: %w[2 3 999])

    expect(ids(migration)).to eq(%w[2 3])
    expect(migration.batch).to eq(1)
    expect(PartnerMigration.exists?(old.id)).to be(false)
    expect(PartnerMigration.find_by_code(old_code)).to be_nil
  end

  it "refuses an empty pick and keeps the list" do
    migration, = store!

    [[], ["999"]].each { |project_ids| expect { store!(project_ids:) }.to raise_error(described_class::Error, described_class::NOTHING_PICKED_MESSAGE) }
    expect(ids(migration.reload)).to eq(%w[1 2 3])
  end

  it "imports the rest later, and never a project twice" do
    first, = store!(project_ids: %w[1])
    confirm(first, results: { "0" => { "product_id" => "abc" } })

    second, = store!
    expect(second.batch).to eq(2)
    expect(ids(second)).to eq(%w[2 3])
    expect(described_class.new("itch-key").projects.first).to have_attributes(unavailable_reason: "Already imported.", selected: false)

    second.claim!(seller, expected_code_digest: second.code_digest)
    expect { store! }.to raise_error(described_class::Error, described_class::NOTHING_TO_IMPORT_MESSAGE)
  end

  it "offers again the projects that failed or that a stopped import never reached" do
    first, = store!
    confirm(first, results: { "0" => { "product_id" => "abc" }, "1" => { "error" => "Too large" } }, status: PartnerMigration::STATUS_FAILED)

    second, = store!

    expect(ids(second)).to eq(%w[2 3])
    expect(first.reload.results["2"]).to eq("error" => "The import stopped before this product.")
  end

  it "keeps a running import's projects taken" do
    first, = store!(project_ids: %w[1])
    first.claim!(seller, expected_code_digest: first.code_digest)

    expect(ids(store!.first)).to eq(%w[2 3])
  end

  it "does not give one itch.io account to two Gumroad accounts" do
    confirm(store!(project_ids: %w[1]).first)
    second, = store!

    expect { second.claim!(create(:user), expected_code_digest: second.code_digest) }.to raise_error(PartnerMigration::ClaimError, /already linked to a different Gumroad account/)
  end

  it "splits a large account into parts that one code opens" do
    stub_const("PartnerMigration::MAX_PRODUCTS", 2)

    migration, = store!
    expect(migration.parts.map { [_1.part, _1.products.size] }).to eq([[1, 2], [2, 1]])

    migration, = store!(project_ids: %w[3])
    expect(migration.parts.map { [_1.part, _1.products.size] }).to eq([[1, 1]])
  end

  it "refuses an account with no projects, or with more than one form can send" do
    stub_const("#{described_class}::MAX_PROJECTS", 2)
    expect { store! }.to raise_error(described_class::Error, /more than 2 projects/)

    stub_itch_io_account(games: [])
    expect { store! }.to raise_error(described_class::Error, described_class::NO_PROJECTS_MESSAGE)
  end
end
