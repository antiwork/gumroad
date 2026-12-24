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

    expect_alert("webhook", "Sends sale details to hooks.example.com")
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
