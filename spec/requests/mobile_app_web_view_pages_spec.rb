# frozen_string_literal: true

require "spec_helper"
require "inertia_rails/rspec"

describe "Web pages opened by the mobile app", type: :request, inertia: true do
  include Devise::Test::IntegrationHelpers

  let(:user) { create(:named_seller) }
  let(:oauth_app) { create(:oauth_application, owner: user) }
  let(:access_token) { create("doorkeeper/access_token", application: oauth_app, resource_owner_id: user.id, scopes: "mobile_api") }
  let(:mobile_token) { Api::Mobile::BaseController::MOBILE_TOKEN }
  let(:app_params) { { display: "mobile_app", access_token: access_token.token, mobile_token: } }
  let(:headers) { { "X-Inertia" => "true" } }
  let(:product) { create(:product, user:) }
  let(:bundle) { create(:product, :bundle, user:, draft: false) }

  before do
    create(:user_compliance_info, country: "United States", user:)
    allow_any_instance_of(User).to receive(:tax_center_enabled?).and_return(true)
    allow(Marketing::FlashSale).to receive(:enabled_for?).and_return(true)
    allow_any_instance_of(PiracyReportPolicy).to receive(:create?).and_return(true)
    host! DOMAIN
  end

  def dispute_evidence_token
    evidence = create(:dispute_evidence, dispute: create(:dispute_formalized, purchase: create(:purchase, link: product)))
    evidence.disputable.purchase_for_dispute_evidence.secure_external_id(scope: Purchases::DisputeEvidenceController::SECURE_ID_SCOPE, expires_at: evidence.evidence_link_expires_at)
  end

  def page_response = JSON.parse(response.body)

  # The Inertia page each path must render, with the app's sign-in as the only credential.
  # A note in brackets tells apart two paths that render the same page.
  {
    "Payouts/Index" => -> { balance_path },
    "TaxCenter/Index" => -> { tax_center_path },
    "Affiliates/Index" => -> { create(:direct_affiliate, seller: user, products: [product]); affiliates_path },
    "Affiliates/Onboarding" => -> { onboarding_affiliates_path },
    "Affiliates/New" => -> { new_affiliate_path },
    "Affiliates/Edit" => -> { edit_affiliate_path(create(:direct_affiliate, seller: user, products: [product]).external_id) },
    "Audience/Index" => -> { audience_dashboard_path },
    "UtmLinks/Index" => -> { dashboard_utm_links_path },
    "UtmLinks/New" => -> { new_dashboard_utm_link_path },
    "UtmLinks/Edit" => -> { edit_dashboard_utm_link_path(create(:utm_link, seller: user).external_id) },
    "Churn/Show" => -> { churn_dashboard_path },
    "Checkout/Discounts/Index" => -> { checkout_discounts_path },
    "Checkout/Upsells/Index" => -> { checkout_upsells_path },
    "Checkout/Form/Show" => -> { checkout_form_path },
    "Checkout/FlashSales/New" => -> { new_checkout_flash_sale_path },
    "Collaborators/Index" => -> { collaborators_path },
    "Collaborators/New" => -> { new_collaborator_path },
    "Collaborators/Edit" => -> { edit_collaborator_path(create(:collaborator, seller: user).external_id) },
    "Collaborators/Incomings/Index" => -> { collaborators_incomings_path },
    "Products/Archived/Index" => -> { create(:product, user:, archived: true); products_archived_index_path },
    "Products/Affiliated/Index" => -> { products_affiliated_index_path },
    "Products/Collabs/Index" => -> { products_collabs_path },
    "Workflows/Index" => -> { workflows_path },
    "Workflows/New" => -> { new_workflow_path },
    "Workflows/Edit" => -> { edit_workflow_path(create(:workflow, seller: user, link: product).external_id) },
    "Workflows/Emails/Index" => -> { workflow_emails_path(create(:workflow, seller: user, link: product).external_id) },
    "Emails/Published" => -> { published_emails_path },
    "Emails/Scheduled" => -> { scheduled_emails_path },
    "Emails/Drafts" => -> { drafts_emails_path },
    "Emails/New" => -> { new_email_path },
    "Emails/Edit" => -> { edit_email_path(create(:audience_installment, seller: user).external_id) },
    "Bundles/Product/Edit" => -> { edit_bundle_product_path(bundle.external_id) },
    "Bundles/Content/Edit" => -> { edit_bundle_content_path(bundle.external_id) },
    "Bundles/Receipt/Edit" => -> { Feature.activate_user(:bundle_combined_receipt, user); edit_bundle_receipt_path(bundle.external_id) },
    "Bundles/Share/Edit" => -> { edit_bundle_share_path(bundle.external_id) },
    "Pages/Index" => -> { pages_path },
    "Pages/Edit (new)" => -> { new_page_path },
    "Pages/Edit" => -> { edit_page_path(create(:user_page, pageable: user).slug) },
    "PiracyReports/Index" => -> { piracy_reports_path },
    "PiracyReports/New" => -> { new_piracy_report_path(product_id: product.unique_permalink) },
    "PiracyReports/Show" => -> { piracy_report_path(create(:piracy_report, :awaiting_signature, seller: user, product:).external_id) },
    "Followers/Index" => -> { followers_path },
    "Wishlists/Index" => -> { wishlists_path },
    "Wishlists/Following/Index" => -> { wishlists_following_index_path },
    "Reviews/Index" => -> { reviews_path },
    "Oauth/Applications/Edit" => -> { edit_oauth_application_path(oauth_app.external_id) },
    "Communities/Index" => -> {
      community = create(:community, seller: user, resource: create(:product, user:, community_chat_enabled: true))
      community_path(user.external_id, community.external_id)
    },
    "Subscriptions/Manage" => -> {
      subscription = create(:membership_purchase, purchaser: user, email: user.email).subscription
      subscription.update!(user:)
      manage_subscription_path(subscription.external_id)
    },
    "Purchases/DisputeEvidence/Show" => -> { purchase_dispute_evidence_path(dispute_evidence_token) },
    "Purchases/DisputeEvidence/Success" => -> { success_purchase_dispute_evidence_path(dispute_evidence_token) },
  }.each do |label, path|
    it "signs in and hides the web menu on #{label}" do
      component = label.split.first
      url = instance_exec(&path)

      get url, params: app_params, headers: headers

      expect(response).to be_successful, "#{response.status} #{response.location} #{flash.to_h}"
      expect(page_response["component"]).to eq(component)
      expect(page_response["props"]["is_mobile_app_web_view"]).to eq(true)

      get url, headers: headers

      expect(response).to be_successful
      expect(page_response["props"]["is_mobile_app_web_view"]).to eq(true)
    end
  end

  it "stays signed in when a section address redirects to its first page" do
    get emails_path, params: app_params, headers: headers
    expect(response).to have_http_status(:redirect)

    get response.location, headers: headers
    expect(response).to be_successful
    expect(page_response["props"]["is_mobile_app_web_view"]).to eq(true)
  end

  it "keeps the web menu hidden when a page sends the app to the dashboard" do
    allow_any_instance_of(User).to receive(:tax_center_enabled?).and_return(false)

    get tax_center_path, params: app_params, headers: headers
    expect(response).to redirect_to(dashboard_path)

    get dashboard_path, headers: headers
    expect(response).to be_successful
    expect(page_response["props"]["is_mobile_app_web_view"]).to eq(true)
  end

  it "keeps the web menu in a browser session" do
    sign_in user

    [balance_path, dashboard_path, followers_path].each do |path|
      get path, headers: headers
      expect(response).to be_successful
      expect(page_response["props"]["is_mobile_app_web_view"]).to eq(false)
    end
  end

  [-> { balance_path }, -> { collaborators_path }, -> { followers_path }].each_with_index do |path, index|
    it "sends a request with the wrong mobile_token to login (page #{index + 1})" do
      url = instance_exec(&path)

      get url, params: app_params.merge(mobile_token: "wrong")
      expect(response.location).to include(login_path)

      get url
      expect(response.location).to include(login_path)
    end
  end

  it "does not take the token on an action that is not a page" do
    get export_affiliates_path, params: app_params

    expect(response.location).to include(login_path)
  end

  it "loads a record by ID only after the sign-in" do
    collaborator = create(:collaborator, seller: create(:user))

    get edit_collaborator_path(collaborator.external_id), params: app_params, headers: headers

    expect(response).to redirect_to(dashboard_url)
  end
end
