# frozen_string_literal: true

require "spec_helper"

describe "Partner API migrations", type: :request do
  let(:partner_application) { create(:oauth_application, owner: create(:user), is_partner: true, confidential: true, scopes: "partner_api") }
  let(:token) { create("doorkeeper/access_token", application: partner_application, resource_owner_id: nil, scopes: "partner_api") }
  let(:products) { [{ external_product_id: "Texture Pack", name: "Texture Pack", price: 1500, files: [{ url: "https://files.example.com/pack.zip", display_name: "Pack" }] }] }

  before do
    host! "test.gumroad.com"
  end

  def post_migration(body)
    post "/api/v2/partner/migrations", params: body.to_json, headers: { "CONTENT_TYPE" => "application/json", "AUTHORIZATION" => "Bearer #{token.token}" }
  end

  it "stores the products and returns a one-time onboarding link" do
    expect do
      post_migration(external_user_id: "ext-1", products:)
    end.to change { PartnerMigration.count }.by(1)

    expect(response).to have_http_status(:created)
    migration = PartnerMigration.last
    onboarding_url = response.parsed_body["onboarding_url"]
    code = Rack::Utils.parse_query(URI(onboarding_url).query)["migration_code"]
    expect(onboarding_url).to eq(partner_migration_url(migration_code: code, host: DOMAIN, protocol: PROTOCOL))
    expect(PartnerMigration.find_by_code(code)).to eq(migration)
    expect(response.parsed_body["expires_at"]).to eq(migration.expires_at.iso8601)
    expect(migration).to have_attributes(oauth_application: partner_application, external_user_id: "ext-1", status: PartnerMigration::STATUS_PENDING)
    expect(migration.products.first).to include("name" => "Texture Pack", "files" => [{ "url" => "https://files.example.com/pack.zip", "display_name" => "Pack" }])
  end

  it "identifies the migration by its Nano ID, not by a value that carries the row ID" do
    post_migration(external_user_id: "ext-1", products:)

    migration_id = response.parsed_body.fetch("migration_id")
    expect(migration_id).to eq(PartnerMigration.last.public_id)
    expect(migration_id).to match(/\A[A-Za-z0-9_-]{21}\z/)
  end

  it "stores the seller's email and profile without saying whether the email has an account" do
    create(:user, email: "taken@example.com")

    post_migration(external_user_id: "ext-1", products:, email: "Taken@Example.com", profile: { name: "Ada", bio: "3D artist" })
    existing_keys = response.parsed_body.keys
    post_migration(external_user_id: "ext-2", products:, email: "new-seller@example.com")

    expect(response.parsed_body.keys).to eq(existing_keys)
    expect(PartnerMigration.find_by!(external_user_id: "ext-1")).to have_attributes(email: "taken@example.com", profile: { "name" => "Ada", "bio" => "3D artist" })
  end

  it "rejects an email that is not valid" do
    post_migration(external_user_id: "ext-1", products:, email: "not-an-email")

    expect(response).to have_http_status(:bad_request)
    expect(response.parsed_body["message"]).to eq("email must be a valid email address with at most 255 characters.")
  end

  it "rejects a missing external user ID" do
    post_migration(products:)

    expect(response).to have_http_status(:bad_request)
    expect(response.parsed_body["message"]).to eq("external_user_id must be a string with 1 to 255 characters, not only spaces.")
  end

  it "rejects an external user ID with only spaces" do
    expect do
      post_migration(external_user_id: "   ", products:)
    end.not_to change { PartnerMigration.count }

    expect(response).to have_http_status(:bad_request)
  end

  it "keeps the partner user ID exactly as sent" do
    ["ext-1", "EXT-1", "ext-1 "].each { post_migration(external_user_id: _1, products:) }

    expect(PartnerMigration.where(oauth_application: partner_application).pluck(:external_user_id)).to contain_exactly("ext-1", "EXT-1", "ext-1 ")
    expect(PartnerMigration.where(external_user_id: "ext-1").count).to eq(1)
  end

  it "rejects products that are not valid" do
    expect do
      post_migration(external_user_id: "ext-1", products: [{ external_product_id: "No price", name: "No price" }])
    end.not_to change { PartnerMigration.count }

    expect(response).to have_http_status(:bad_request)
    expect(response.parsed_body["message"]).to eq("products[0]: price must be a whole number of cents, 0 or more.")
  end

  it "rejects an application that is not a partner" do
    partner_application.update!(is_partner: false)

    post_migration(external_user_id: "ext-1", products:)

    expect(response).to have_http_status(:forbidden)
  end

  it "returns the same migration when the partner sends an export again" do
    post_migration(external_user_id: "ext-1", products:)
    first_id = response.parsed_body.fetch("migration_id")

    expect { post_migration(external_user_id: "ext-1", products:) }.not_to change { PartnerMigration.count }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch("migration_id")).to eq(first_id)
  end

  it "keeps the onboarding link when the partner sends only new download URLs" do
    post_migration(external_user_id: "ext-1", products:)
    onboarding_url = response.parsed_body.fetch("onboarding_url")

    post_migration(external_user_id: "ext-1", products: [products.first.merge(files: [{ url: "https://files.example.com/pack.zip?signature=new", display_name: "Pack" }])])

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).not_to have_key("onboarding_url")
    code = Rack::Utils.parse_query(URI(onboarding_url).query)["migration_code"]
    expect(PartnerMigration.find_by_code(code)).to eq(PartnerMigration.last)
  end

  it "returns a new onboarding link on request, for a partner that lost the earlier response" do
    post_migration(external_user_id: "ext-1", products:)
    first_url = response.parsed_body.fetch("onboarding_url")

    post_migration(external_user_id: "ext-1", products:, new_onboarding_url: true)

    expect(response.parsed_body.fetch("onboarding_url")).not_to eq(first_url)
    post_migration(external_user_id: "ext-1", products:, new_onboarding_url: "yes")
    expect(response).to have_http_status(:bad_request)
  end

  it "takes a catalog in parts and returns the link of the whole catalog" do
    post_migration(external_user_id: "ext-1", products:)
    expect(response.parsed_body).to include("part" => 1)

    post_migration(external_user_id: "ext-1", part: 2, products: [{ external_product_id: "brush-set", name: "Brush Set", price: 500 }])

    expect(response).to have_http_status(:created)
    expect(response.parsed_body).to include("part" => 2, "status" => "pending")
    code = Rack::Utils.parse_query(URI(response.parsed_body.fetch("onboarding_url")).query)["migration_code"]
    expect(PartnerMigration.find_by_code(code)).to have_attributes(part: 1, catalog_size: 2)
  end

  it "rejects a part that is not valid" do
    post_migration(external_user_id: "ext-1", part: 2, products:)
    expect(response.parsed_body["message"]).to eq("Send part 1 before part 2.")

    post_migration(external_user_id: "ext-1", part: PartnerMigration::MAX_PARTS + 1, products:)
    expect(response.parsed_body["message"]).to start_with("part must be a whole number")

    post_migration(external_user_id: "ext-1", products:)
    post_migration(external_user_id: "ext-1", part: 2, products:, email: "seller@example.com")
    expect(response).to have_http_status(:bad_request)
    expect(response.parsed_body["message"]).to eq("Send email and profile with part 1.")
  end

  describe "a later batch" do
    let(:draft) { products.first.merge(external_product_id: "draft-1", name: "Unpublished Pack") }

    before do
      post_migration(external_user_id: "ext-1", products:)
      migration = PartnerMigration.last
      migration.claim!(create(:user), expected_code_digest: migration.code_digest)
    end

    it "is refused while the feature is off" do
      post_migration(external_user_id: "ext-1", products: [draft], batch: 2)

      expect(response).to have_http_status(:bad_request)
      expect(PartnerMigration.count).to eq(1)
    end

    it "returns its own link and the products that it skipped" do
      Feature.activate(:partner_migration_batches)

      post_migration(external_user_id: "ext-1", products: [*products, draft], batch: 2)

      expect(response).to have_http_status(:created)
      expect(response.parsed_body).to include("batch" => 2, "part" => 1, "status" => "pending", "onboarding_url" => be_present)
      expect(response.parsed_body["skipped_external_product_ids"]).to eq(products.map { _1[:external_product_id] })
    end

    it "rejects a batch that is not valid, and an email or profile" do
      Feature.activate(:partner_migration_batches)

      [0, "2", PartnerMigration::MAX_BATCHES + 1].each do |batch|
        post_migration(external_user_id: "ext-1", products: [draft], batch:)
        expect(response).to have_http_status(:bad_request)
      end
      post_migration(external_user_id: "ext-1", products: [draft], batch: 2, email: "seller@example.com")
      expect(response).to have_http_status(:bad_request)
    end
  end

  it "keeps the accepted catalog when a changed export conflicts with it" do
    post_migration(external_user_id: "ext-1", products:)
    migration = PartnerMigration.last
    migration.claim!(create(:user), expected_code_digest: migration.code_digest)

    post_migration(external_user_id: "ext-1", products: [{ external_product_id: "Another product", name: "Another product", price: 1500 }])

    expect(response).to have_http_status(:conflict)
    expect(migration.reload.products.first["name"]).to eq("Texture Pack")
  end

  it "rejects an option name that does not fit the product model" do
    categories = [{ title: "License", variants: [{ name: "x" * (PartnerMigration::MAX_NAME_LENGTH + 1) }] }]

    post_migration(external_user_id: "ext-1", products: [{ external_product_id: "Asset", name: "Asset", price: 1500, variant_categories: categories }])

    expect(response).to have_http_status(:bad_request)
    expect(response.parsed_body["message"]).to include("products[0]", "variant name")
  end

  it "returns import progress only to the partner that created it" do
    post_migration(external_user_id: "ext-1", products:)
    migration_id = response.parsed_body.fetch("migration_id")

    get "/api/v2/partner/migrations/#{migration_id}", params: { access_token: token.token }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include("status" => "pending", "total" => 1, "imported" => 0, "remaining" => 1)
    another_application = create(:oauth_application, owner: create(:user), is_partner: true, confidential: true, scopes: "partner_api")
    another_token = create("doorkeeper/access_token", application: another_application, resource_owner_id: nil, scopes: "partner_api")

    get "/api/v2/partner/migrations/#{migration_id}", params: { access_token: another_token.token }

    expect(response).to have_http_status(:not_found)
  end

  it "returns each product's result under the partner's product ID" do
    post_migration(external_user_id: "ext-1", products: products + [{ external_product_id: "brush-set", name: "Brush Set", price: 500 }])
    migration = PartnerMigration.last
    migration.update!(results: { "0" => { "product_id" => "saved" }, "1" => { "error" => "Missing file" } })

    get "/api/v2/partner/migrations/#{migration.public_id}", params: { access_token: token.token }

    expect(response.parsed_body["results"]).to eq("Texture Pack" => { "product_id" => "saved" }, "brush-set" => { "error" => "Missing file" })
  end

  it "does not return import progress for a row ID, another case, or extra characters" do
    post_migration(external_user_id: "ext-1", products:)
    migration_id = response.parsed_body.fetch("migration_id")
    migration = PartnerMigration.last

    [migration.id.to_s, migration_id.swapcase, "#{migration_id} ", "#{migration_id}x", migration_id.chop].each do |value|
      next if value == migration_id

      get "/api/v2/partner/migrations/#{ERB::Util.url_encode(value)}", params: { access_token: token.token }

      expect(response).to have_http_status(:not_found), "returned #{response.status} for #{value.inspect}"
    end
  end
end
