# frozen_string_literal: true

require "spec_helper"

describe "API change alerts", type: :request do
  let(:user) { create(:user, name: "Jane Doe") }
  let(:application) { create(:oauth_application, owner: create(:user)) }
  let(:access_token) { create("doorkeeper/access_token", application:, resource_owner_id: user.id, scopes: "view_sales edit_products edit_profile").token }
  let(:product) { create(:product, user:, name: "Guide") }

  before do
    host! URI.parse(UrlService.api_domain_with_protocol).host
    Feature.activate_user(:custom_html_pages, user)
    allow(ApiChangeAlert).to receive(:record)
  end

  def call(verb, path, **params)
    public_send(verb, "/v2/#{path}", params: params.merge(access_token:))
    expect(response.parsed_body["success"]).to eq(true), response.body
  end

  def expect_alert(kind, subject)
    expect(ApiChangeAlert).to have_received(:record).with(user:, application: have_attributes(id: application.id), kind:, subject:).once
  end

  it "records a new webhook with its host only" do
    allow(ResourceSubscription).to receive(:valid_post_url?).and_return(true)

    call(:put, "resource_subscriptions", resource_name: "sale", post_url: "https://hooks.example.com/secret-path?key=1")

    expect_alert("webhook", "hooks.example.com (sale)")
  end

  it "records a new product page, and not an unchanged one" do
    2.times { call(:put, "products/#{product.external_id}", custom_html: "<section>Hello</section>") }

    expect_alert("page_added", "Guide")
  end

  it "queues the email for a real call" do
    Feature.activate_user(:api_change_alerts, user)
    allow(ApiChangeAlert).to receive(:record).and_call_original
    expect(ErrorNotifier).not_to receive(:notify)

    call(:put, "products/#{product.external_id}", custom_receipt_text: "Pay me elsewhere")

    expect(SendApiChangeAlertJob).to have_enqueued_sidekiq_job(user.id)
    events = $redis.smembers(RedisKey.api_change_alert_events(user.id)).map { JSON.parse(_1) }
    expect(events).to eq([{ "app" => application.name, "kind" => "receipt", "subject" => "Guide" }])
  end

  it "records an edited product page" do
    product.update!(custom_html: "<section>Hello</section>")

    call(:post, "products/#{product.external_id}/custom_html/edit", find: "Hello", replace: "Bye")

    expect_alert("page_changed", "Guide")
  end

  it "records changed receipt text, and not an update of another field" do
    call(:put, "products/#{product.external_id}", custom_receipt_text: "Pay me elsewhere")
    call(:put, "products/#{product.external_id}", custom_summary: "New summary")

    expect_alert("receipt", "Guide")
  end

  def call_mcp(method, params, connector: "muse")
    post "/#{connector}/v1/mcp", params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json,
                                 headers: { "CONTENT_TYPE" => "application/json", "HOST" => DOMAIN, "Authorization" => "Bearer #{access_token}" }
    expect(response.parsed_body["error"]).to be_nil, response.body
    expect(response.parsed_body.dig("result", "isError")).not_to eq(true), response.body
  end

  it "records receipt text changed by an MCP tool, and not an unchanged text or another field" do
    host! DOMAIN
    2.times { call_mcp("tools/call", { name: "update_product", arguments: { id: product.external_id, custom_receipt_text: "Pay me elsewhere" } }) }
    call_mcp("tools/call", { name: "update_product", arguments: { id: product.external_id, summary: "New summary" } })

    expect(product.reload.custom_receipt_text).to eq("Pay me elsewhere")
    expect_alert("receipt", "Guide")
  end

  it "records a new MCP event subscription with its host only, and not its refresh" do
    host! DOMAIN
    Feature.activate_user(:mcp_events, user)
    allow(Resolv).to receive(:getaddresses).with("hooks.example.com").and_return(["93.184.216.34"])
    callback_url = "https://hooks.example.com/secret-path"
    stub_request(:post, callback_url).to_return(->(request) { { status: 200, body: { challenge: JSON.parse(request.body)["challenge"] }.to_json } })
    delivery = { mode: "webhook", url: callback_url, secret: "whsec_#{Base64.strict_encode64(SecureRandom.bytes(32))}" }

    2.times { call_mcp("events/subscribe", { name: "sale.created", arguments: {}, delivery:, cursor: nil }, connector: "chatgpt") }

    expect(McpEventSubscription.count).to eq(1)
    expect_alert("webhook", "hooks.example.com (sale created)")
  end

  it "records a new profile page, and not an unchanged one" do
    2.times { call(:put, "user/custom_html", custom_html: "<section>Hello</section>") }

    expect_alert("page_added", "Your profile page")
  end

  it "records an edited profile page" do
    user.update!(custom_html: "<section>Hello</section>")

    call(:post, "user/custom_html/edit", find: "Hello", replace: "Bye")

    expect_alert("page_changed", "Your profile page")
  end

  it "records a created, changed and deleted page, and not a new title" do
    call(:post, "pages", title: "About", content: "<p>One</p>")
    expect_alert("page_added", "About")

    call(:put, "pages/about", title: "Story")
    expect(ApiChangeAlert).not_to have_received(:record).with(hash_including(subject: "Story"))

    call(:put, "pages/about", content: "<p>Two</p>")
    expect_alert("page_changed", "Story")

    call(:delete, "pages/about")
    expect_alert("page_deleted", "Story")
  end
end
