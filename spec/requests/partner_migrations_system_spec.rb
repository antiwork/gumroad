# frozen_string_literal: true

require "spec_helper"

describe "Partner migration seller flow", type: :system, js: true, skip_ssrf_stub: true, enforce_product_creation_limit: true do
  include ProductEditPageHelpers

  let(:partner_application) { create(:oauth_application, owner: create(:user), name: "Example App", is_partner: true, confidential: true, scopes: "partner_api") }
  let(:seller) { create(:user, email: "seller@example.com") }
  let(:file_bytes) { File.binread(Rails.root.join("spec/support/fixtures/smilie.png")) }
  let(:file_url) { "https://files.example.com/texture.png" }
  let(:product_attributes) do
    {
      external_product_id: "Texture Pack", name: "Texture Pack", price: 1500,
      files: [{ url: file_url, display_name: "Texture" }],
      variant_categories: [{ title: "License", variants: [{ name: "Standard" }, { name: "Commercial", price_difference_cents: 3000 }] }],
    }
  end

  before do
    ignore_js_error(/Error retrieving login status, fetch cancelled./)
    WebMock.allow_net_connect!(net_http_connect_on_start: false)
    allow(Resolv).to receive(:getaddresses).and_call_original
    allow(Resolv).to receive(:getaddresses).with("files.example.com").and_return(["93.184.215.14"])
    stub_request(:get, file_url).to_return(status: 200, body: file_bytes, headers: { "Content-Type" => "image/png" })
  end

  def export_catalog(products)
    partner = ActionDispatch::Integration::Session.new(Rails.application)
    partner.host! URI(UrlService.domain_with_protocol).host
    partner.post oauth_token_path, params: {
      grant_type: "client_credentials", client_id: partner_application.uid,
      client_secret: partner_application.secret, scope: "partner_api",
    }
    expect(partner.response).to have_http_status(:ok)
    token = partner.response.parsed_body.fetch("access_token")
    partner.post "/api/v2/partner/migrations", params: { external_user_id: "seller-1", products: }.to_json,
                                               headers: { "CONTENT_TYPE" => "application/json", "AUTHORIZATION" => "Bearer #{token}" }
    expect(partner.response).to have_http_status(:created).or have_http_status(:ok)
    # A request that changes only download URLs keeps the earlier link, so it returns none.
    partner.response.parsed_body["onboarding_url"]
  end

  def log_in
    fill_in "Email", with: seller.email
    fill_in "Password", with: seller.password
    click_on "Login"
    expect(page).to have_css("button", text: /\AImport \d+ products?\z/)
  end

  it "keeps the export through a failed login and imports more than the editor's daily quota" do
    catalog = [product_attributes] + Array.new(10) { |index| { external_product_id: "Asset #{index + 2}", name: "Asset #{index + 2}", price: 500 } }
    visit export_catalog(catalog)
    expect(page).to have_content("Log in to import your products")
    expect(page).to have_content("Your 11 products from Example App arrive on Gumroad as drafts. Next, you confirm the import.")

    fill_in "Email", with: seller.email
    fill_in "Password", with: "wrong-password"
    click_on "Login"
    expect(page).to have_alert("Please try another password. The one you entered was incorrect.")
    expect(page).to have_content("Your 11 products from Example App arrive on Gumroad as drafts.")
    log_in

    expect(page).to have_content(seller.email)
    expect(page).to have_content("Texture Pack")
    expect(page).to have_content("and 6 more")
    click_on "Import 11 products"
    expect(page).to have_current_path(products_path)
    migration = PartnerMigration.sole
    expect(PartnerMigrationImportJob).to have_enqueued_sidekiq_job(migration.id)
    toggle_disclosure seller.display_name
    click_on "Logout"
    expect(page).to have_content("Log in")
    PartnerMigrationImportJob.new.perform(migration.id)
    PartnerMigrationNotificationJob.new.perform(migration.id)
    mail = ActionMailer::Base.deliveries.find { _1.subject == "Your products are ready to review" }
    review_link = Nokogiri::HTML(mail.html_part.body.decoded).css("a").find { _1.text == "Review drafts" }
    expect(review_link["href"]).to end_with(products_path)
    visit review_link["href"]
    fill_in "Email", with: seller.email
    fill_in "Password", with: seller.password
    click_on "Login"

    expect(page).to have_current_path(products_path)
    expect(seller.links.count).to eq(11)
    product = seller.links.find_by!(name: "Texture Pack")
    expect(product).to be_draft
    expect(product.alive_product_files.sole.s3_object.get.body.read.b).to eq(file_bytes)
    expect(product.variants.alive.pluck(:name)).to eq(["Standard", "Commercial"])
    expect(migration.reload.results.values).to all(include("product_id"))
    click_on "Texture Pack"
    expect(page).to have_field("Name", with: "Texture Pack")
    select_tab "Content"
    click_on "Publish and continue"
    click_on "More product actions"
    expect(page).to have_button("Unpublish")
    expect(product.reload).to be_published
    expect(partner_application.partner_sellers.sole.migrated_at).to eq(product.first_published_at)
  end

  it "returns an account created at signup to the export and lands it on its drafts" do
    visit export_catalog([product_attributes])
    click_on "Sign up"
    expect(page).to have_content("Sign up to import your product")
    expect(page).not_to have_content("Sign up to import your products")
    expect(page).to have_content("Your product from Example App arrives on Gumroad as a draft.")
    fill_in "Email", with: "new-seller@example.com"
    fill_in "Password", with: SecureRandom.hex(16)
    click_on "Create account"
    expect(page).to have_button("Import 1 product")
    expect(page).to have_content("new-seller@example.com")
    click_on "Import 1 product"
    expect(page).to have_current_path(products_path)
    migration = PartnerMigration.last
    PartnerMigrationImportJob.new.perform(migration.id)
    visit products_path

    expect(page).to have_content("Texture Pack")
    expect(migration.reload.user.email).to eq("new-seller@example.com")
    expect(migration.user.links.sole).to be_draft
    expect(partner_application.partner_sellers.sole.migrated_at).to be_nil
  end

  it "retries a failed file by itself when the partner refreshes its URL, without duplicating successful products" do
    stub_request(:get, file_url).to_return(status: 403)
    catalog = [product_attributes, { external_product_id: "Brush Set", name: "Brush Set", price: 500 }]
    visit export_catalog(catalog)
    log_in
    click_on "Import 2 products"
    expect(page).to have_current_path(products_path)
    migration = PartnerMigration.last
    PartnerMigrationImportJob.new.perform(migration.id)
    expect(migration.reload.status).to eq(PartnerMigration::STATUS_FAILED)
    expect(seller.links.pluck(:name)).to eq(["Brush Set"])

    refreshed_url = "#{file_url}?signature=refreshed"
    stub_request(:get, refreshed_url).to_return(status: 200, body: file_bytes)
    export_catalog([product_attributes.merge(files: [{ url: refreshed_url, display_name: "Texture" }]), catalog.last])
    expect(migration.reload.status).to eq(PartnerMigration::STATUS_CLAIMED)
    PartnerMigrationImportJob.new.perform(migration.id)

    expect(migration.reload.status).to eq(PartnerMigration::STATUS_COMPLETED)
    expect(seller.links.pluck(:name)).to contain_exactly("Texture Pack", "Brush Set")
    expect(PartnerMigration.count).to eq(1)
  end
end
