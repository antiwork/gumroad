# frozen_string_literal: true

require "spec_helper"

describe "Lemon Squeezy import", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:seller) { create(:named_user) }

  before do
    host! DOMAIN
    stub_vite_layout_helpers
    stub_lemon_squeezy_account(
      products: [{ id: 10, store_id: 1, name: "Icon Pack", status: "published" }, { id: 11, store_id: 1, name: "Membership", status: "published" }],
      variants: [{ id: 100, product_id: 10, name: "Default", status: "pending", price: 1900 }, { id: 110, product_id: 11, name: "Monthly", status: "published", price: 900, is_subscription: true }]
    )
  end

  it "asks a logged-out visitor to log in" do
    get lemon_squeezy_import_path

    expect(response).to redirect_to(login_path(next: lemon_squeezy_import_path))
  end

  it "is not found for a seller without the feature" do
    sign_in seller

    # A valid form token, so the request reaches the feature check.
    Feature.activate_user(:lemon_squeezy_import, seller)
    token = form_token
    Feature.deactivate_user(:lemon_squeezy_import, seller)

    get lemon_squeezy_import_path
    expect(response).to have_http_status(:not_found)

    post lemon_squeezy_import_path, params: { lemon_squeezy_api_key: "ls-key", authenticity_token: token }
    expect(response).to have_http_status(:not_found)
    expect(PartnerMigration.count).to eq(0)
  end

  context "with the feature" do
    before do
      Feature.activate_user(:lemon_squeezy_import, seller)
      sign_in seller
    end

    it "shows the form" do
      get lemon_squeezy_import_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Move your Lemon Squeezy products to Gumroad", "Lemon Squeezy API key")
      expect(response.body).to include("the license keys you already issued are not imported.")
    end

    it "tells the seller about license keys when any version in any part has them" do
      stub_const("PartnerMigration::MAX_PRODUCTS", 1)
      variants = [{ id: 100, product_id: 10, name: "Default", status: "pending", price: 1900 }, { id: 110, product_id: 11, name: "Trial", status: "published", price: 0 }]
      products = [{ id: 10, store_id: 1, name: "Icon Pack", status: "published" }, { id: 11, store_id: 1, name: "Mac App", status: "published" }]
      notice = "Keys you already issued, activation limits and expiry dates are not imported."
      confirmation_page = ->(pro) do
        stub_lemon_squeezy_account(products:, variants: [*variants, pro])
        post lemon_squeezy_import_path, params: { lemon_squeezy_api_key: "ls-key", authenticity_token: form_token }
        follow_redirect!
        response.body
      end
      pro = { id: 111, product_id: 11, name: "Pro", status: "published", price: 2900 }

      expect(confirmation_page.call(pro)).not_to include(notice)
      expect(confirmation_page.call(pro.merge(has_license_keys: true))).to include(notice, help_center_article_path("76-license-keys"))
    end

    it "reads the catalog, shows what will be imported and what will not, and imports after the seller confirms" do
      post lemon_squeezy_import_path, params: { lemon_squeezy_api_key: "ls-key", authenticity_token: form_token }

      expect(response).to redirect_to(partner_migration_path)
      expect(response.location).not_to include("migration_code")
      migration = PartnerMigration.sole
      expect(migration).to have_attributes(status: "pending", user_id: nil, source_api_key: "ls-key")

      follow_redirect!

      expect(response.body).to include("Move 1 product from Lemon Squeezy to Gumroad?", "Icon Pack", "1 product will not be imported:", "Membership: Subscriptions are not imported.")

      post partner_migration_path, params: Nokogiri::HTML(response.body).css("form[action='#{partner_migration_path}'] input").to_h { [_1["name"], _1["value"]] }

      expect(response).to redirect_to(products_path)
      expect(flash[:notice]).to eq("We're importing your product from Lemon Squeezy. It appears here as a draft, and we email you when the import ends.")
      expect(migration.reload).to have_attributes(status: "claimed", user_id: seller.id)
      expect(PartnerMigrationImportJob.jobs.size).to eq(1)
    end

    it "shows the form again when Lemon Squeezy refuses the key" do
      stub_request(:get, "#{LemonSqueezy::Api::BASE_URL}/users/me").to_return(lemon_squeezy_response({}, status: 401))

      post lemon_squeezy_import_path, params: { lemon_squeezy_api_key: "wrong", authenticity_token: form_token }

      expect(response).to have_http_status(:unprocessable_entity)
      alert = Nokogiri::HTML(response.body).at_css('[role="alert"]')
      expect(alert.text.squish).to eq("Lemon Squeezy did not accept this API key. Check that you copied all of it.")
      expect(response.body).to include('aria-invalid="true"')
      expect(response.body).not_to include("wrong")
      expect(PartnerMigration.count).to eq(0)
    end

    it "shows the form again when the pasted key has a line break" do
      post lemon_squeezy_import_path, params: { lemon_squeezy_api_key: "qa\r\nX-QA: 1", authenticity_token: form_token }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(Nokogiri::HTML(response.body).at_css('[role="alert"]').text.squish).to eq("Lemon Squeezy did not accept this API key. Check that you copied all of it.")
      expect(PartnerMigration.count).to eq(0)
    end

    it "asks to try again when Lemon Squeezy is not reachable" do
      stub_request(:get, "#{LemonSqueezy::Api::BASE_URL}/users/me").to_return(lemon_squeezy_response({}, status: 503))

      post lemon_squeezy_import_path, params: { lemon_squeezy_api_key: "ls-key", authenticity_token: form_token }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("We could not read your Lemon Squeezy account. Try again in a few minutes.")
    end

    it "keeps the key out of the request log" do
      expect(ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters).filter(lemon_squeezy_api_key: "ls-key")).to eq(lemon_squeezy_api_key: "[FILTERED]")
    end
  end

  def form_token
    get lemon_squeezy_import_path
    Nokogiri::HTML(response.body).at_css("form[action='#{lemon_squeezy_import_path}'] input[name='authenticity_token']")["value"]
  end

  def stub_vite_layout_helpers
    allow(ViteRuby.instance.manifest).to receive(:resolve_entries).and_return({ stylesheets: ["/vite-test.css"] })
    allow_any_instance_of(ActionView::Base).to receive(:vite_client_tag).and_return("")
    allow_any_instance_of(ActionView::Base).to receive(:vite_react_refresh_tag).and_return("")
    allow_any_instance_of(ActionView::Base).to receive(:vite_typescript_tag).and_return("")
  end
end
