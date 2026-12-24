# frozen_string_literal: true

require "spec_helper"

describe "itch.io import", type: :request do
  include Devise::Test::IntegrationHelpers

  let(:seller) { create(:named_user) }

  before do
    host! DOMAIN
    stub_vite_layout_helpers
    stub_itch_io_account(games: [itch_io_game(1, title: "Forest Pack"), itch_io_game(2, title: "City Pack"), itch_io_game(3, title: "Cheap Pack", min_price: 5)])
    stub_itch_io_pages({})
  end

  def page = Nokogiri::HTML(response.body)
  def token(path) = page.at_css("form[action='#{path}'] input[name='authenticity_token']")["value"]

  def send_key(key = "itch-key")
    get itch_io_import_path
    post itch_io_import_path, params: { itch_io_api_key: key, authenticity_token: token(itch_io_import_path) }
  end

  def pick(*project_ids)
    get itch_io_import_projects_path
    post itch_io_import_projects_path, params: { project_ids:, authenticity_token: token(itch_io_import_projects_path) }
  end

  it "asks a logged-out visitor to log in" do
    get itch_io_import_path

    expect(response).to redirect_to(login_path(next: itch_io_import_path))
  end

  it "is not found for a seller without the feature" do
    [itch_io_import_path, itch_io_import_projects_path].each do |path|
      sign_in seller
      get path
      expect(response).to have_http_status(:not_found)
    end
    expect(PartnerMigration.count).to eq(0)
  end

  context "with the feature" do
    before do
      Feature.activate_user(:itch_io_import, seller)
      sign_in seller
    end

    it "goes from the key to the picked drafts" do
      send_key
      expect(response).to redirect_to(itch_io_import_projects_path)
      get itch_io_import_projects_path
      expect(page.css("input[name='project_ids[]']").map { [_1["value"], _1.key?("checked")] }).to eq([["1", true], ["2", true]])
      expect(response.body).to include(CGI.escapeHTML("Gumroad's minimum price is $0.99. Raise the price on itch.io or make the project free."))
      expect(response.body).not_to include("itch-key")
      expect(response.headers["X-Robots-Tag"]).to eq("noindex")

      pick("2")
      expect(response).to redirect_to(partner_migration_path)
      get itch_io_import_projects_path
      expect(page.css("input[name='project_ids[]']").map { [_1["value"], _1.key?("checked")] }).to eq([["1", false], ["2", true]])

      get partner_migration_path
      expect(response.body).to include("City Pack")
      expect(response.body).not_to include("Forest Pack")
      migration = PartnerMigration.sole
      expect do
        post partner_migration_path, params: { partner_migration_id: migration.public_id, partner_migration_code_digest: migration.code_digest, authenticity_token: token(partner_migration_path) }
      end.to change(PartnerMigrationImportJob.jobs, :size).by(1)
      expect(migration.reload).to have_attributes(status: "claimed", user: seller)

      get itch_io_import_projects_path
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("Enter the key again to start over.")
    end

    it "keeps the picker open when nothing is picked" do
      send_key
      pick

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("Pick at least one project.")
      expect(page.css("input[name='project_ids[]'][checked]")).to be_empty
    end

    it "accepts the largest pick that the import allows" do
      count = ItchIo::Import::MAX_PROJECTS
      stub_itch_io_account(games: (1..count).map { itch_io_game(_1) })

      send_key
      pick(*(1..count).map(&:to_s))

      expect(response).to redirect_to(partner_migration_path)
      expect(PartnerMigration.sum { _1.products.size }).to eq(count)
    end

    it "asks for the key again when there is no list to pick from" do
      get itch_io_import_projects_path

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("Enter the key again to start over.")
    end

    it "shows a rejected key on the form and stores nothing" do
      stub_itch_io("/profile", { errors: ["invalid key"] }, status: 403, api_key: "wrong")

      send_key("wrong")

      expect(response).to have_http_status(:unprocessable_entity)
      expect(page.at_css("[role=alert]").text).to include("That API key did not work.")
      expect(response.body).not_to include("wrong")
      expect(PartnerMigration.count).to eq(0)
    end

    it "asks the seller to try again when itch.io does not answer" do
      stub_itch_io("/profile", "", status: 503)

      send_key

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("We could not reach itch.io. Try again in a few minutes.")
    end
  end

  it "keeps the key out of the logs" do
    expect(ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters).filter(itch_io_api_key: "itch-key")).to eq(itch_io_api_key: "[FILTERED]")
  end

  def stub_vite_layout_helpers
    allow(ViteRuby.instance.manifest).to receive(:resolve_entries).and_return({ stylesheets: ["/vite-test.css"] })
    allow_any_instance_of(ActionView::Base).to receive(:vite_client_tag).and_return("")
    allow_any_instance_of(ActionView::Base).to receive(:vite_react_refresh_tag).and_return("")
    allow_any_instance_of(ActionView::Base).to receive(:vite_typescript_tag).and_return("")
  end
end
