# frozen_string_literal: true

require "spec_helper"

describe "Manage page that a seller's own site opens for a signed-in buyer", type: :request do
  let(:seller) { create(:named_seller) }
  let(:membership) { create(:membership_purchase, link: create(:membership_product, user: seller), email: "buyer@example.com").subscription }
  let(:manage_path) { manage_subscription_path(membership.external_id) }
  let(:emailed_link_page) { new_subscription_magic_link_url(membership.external_id, host: DOMAIN) }

  before { Feature.activate_user(:membership_manage_sessions, seller) }

  # A new session for each request: the browser sends back none of the cookies it was given.
  def without_cookies(host: DOMAIN)
    session = open_session { _1.host! host }
    yield session
    session.response
  end

  def ask_for_session(subscription, scopes: "edit_sales")
    access_token = create("doorkeeper/access_token", application: create(:oauth_application, owner: seller), resource_owner_id: seller.id, scopes:).token
    without_cookies(host: URI.parse(UrlService.api_domain_with_protocol).host) do
      _1.post "/v2/subscribers/#{subscription.external_id}/manage_session", params: { access_token: }
    end
  end

  def manage_session = Rack::Utils.parse_query(URI.parse(ask_for_session(membership).parsed_body.dig("manage_session", "url")).query)["manage_session"]

  def manage_page(**params) = without_cookies { _1.get manage_path, params: }

  def page_props(page) = JSON.parse(CGI.unescapeHTML(page.body[/data-page="([^"]+)"/, 1])).fetch("props")

  def update_membership(**params)
    without_cookies { _1.put subscription_path(membership.external_id), params: { use_existing_card: true, perceived_upgrade_price_cents: 0, **params }, as: :json }
  end

  it "gives the seller's server a link that opens the page for an hour, with no login and no emailed link" do
    freeze_time
    answer = ask_for_session(membership).parsed_body

    expect(answer["success"]).to be(true)
    expect(answer["manage_session"]["expires_at"]).to eq(1.hour.from_now.as_json)
    url = answer["manage_session"]["url"]
    expect(url).to start_with("#{UrlService.domain_with_protocol}#{manage_path}?manage_session=")

    page = without_cookies { _1.get url }
    expect(page).to have_http_status(:ok)
    expect(page_props(page)).to include("manage_session" => Rack::Utils.parse_query(URI.parse(url).query)["manage_session"])

    travel 1.hour + 1.second
    expect(without_cookies { _1.get url }.location).to eq(emailed_link_page)
  end

  it "leaves no cookie that would outlive the session, and gives its address to no analytics tag" do
    tags = ->(page) { page.body.scan(/gr:(\w+):enabled" content="(\w+)"/).to_h }
    trackers = %w[google_analytics fb_pixel tiktok_pixel]

    page = manage_page(manage_session:)
    expect(page.cookies).not_to include(membership.cookie_key)
    expect(tags.(page)).to eq(trackers.index_with("false"))

    page = manage_page(token: membership.refresh_token)
    expect(page.cookies).to include(membership.cookie_key)
    expect(tags.(page)).to eq(trackers.index_with("true"))
  end

  it "takes an update, a new card and a cancellation from the page, all without a cookie" do
    allow_any_instance_of(Subscription::UpdaterService).to receive(:perform).and_return({ success: true })
    expect(update_membership).to have_http_status(:not_found)
    expect(update_membership(manage_session:).parsed_body).to eq("success" => true)

    products = ->(**proof) { [{ price: 0, subscription_id: membership.external_id, permalink: membership.link.unique_permalink, **proof }] }
    set_up_card = ->(**proof) { without_cookies { _1.post stripe_setup_intents_path, params: { products: products.(**proof) }, as: :json } }
    allow(CardParamsHelper).to receive_messages(check_for_errors: nil, build_chargeable: nil)
    expect(set_up_card.()).to have_http_status(:not_found)
    expect(set_up_card.(manage_session:)).to have_http_status(:unprocessable_content)

    cancel = ->(**proof) { without_cookies { _1.post unsubscribe_by_user_subscription_path(membership.external_id), params: proof } }
    expect(cancel.().location).to eq(emailed_link_page)
    expect(membership.reload).not_to be_pending_cancellation
    session = manage_session
    expect(cancel.(manage_session: session).location).to eq(manage_subscription_url(membership.external_id, host: DOMAIN, manage_session: session))
    expect(membership.reload).to be_pending_cancellation
  end

  it "asks for the CAPTCHA also when the saved card pays or nothing is due" do
    allow(GlobalConfig).to receive(:get).and_call_original
    allow(GlobalConfig).to receive(:get).with("RECAPTCHA_MONEY_SITE_KEY").and_return("site-key")
    allow_any_instance_of(PurchasesController).to receive(:valid_recaptcha_response_and_hostname?).and_return(false)
    expect_any_instance_of(Subscription::UpdaterService).not_to receive(:perform)

    expect(update_membership(manage_session:).parsed_body).to include("success" => false, "error_message" => ValidateRecaptcha::CAPTCHA_FAILURE_MESSAGE)
  end

  it "opens only the seller's own live memberships, for a token that may edit sales, while the flag is on" do
    %w[view_sales account].each { |scopes| expect(ask_for_session(membership, scopes:)).to have_http_status(:forbidden) }

    other_membership = create(:membership_purchase).subscription
    expect(ask_for_session(other_membership).parsed_body).to eq("success" => false, "message" => "The subscriber was not found.")

    session = manage_session
    Feature.deactivate_user(:membership_manage_sessions, seller)
    expect(ask_for_session(membership)).to have_http_status(:not_found)
    expect(manage_page(manage_session: session).location).to eq(emailed_link_page)

    Feature.activate_user(:membership_manage_sessions, seller)
    membership.end_subscription!
    expect(ask_for_session(membership).parsed_body).to eq("success" => false, "message" => "This membership has ended.")
  end

  it "refuses a session of another membership, a malformed one, and one from before a transfer to another account" do
    other_membership = create(:membership_purchase, link: membership.link).subscription
    [other_membership.manage_session(expires_at: 1.hour.from_now), "nonsense", ["a"], { a: "b" }].each do |session|
      expect(manage_page(manage_session: session).location).to eq(emailed_link_page)
    end

    session = manage_session
    membership.update!(is_transferred: true, user: create(:user))
    expect(manage_page(manage_session: session).location).to eq(emailed_link_page)
  end
end
