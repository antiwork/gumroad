# frozen_string_literal: true

require "spec_helper"

describe LimitsSearchTime, type: :request do
  let(:anonymous_controller) do
    Class.new(ApplicationController) do
      skip_forgery_protection

      def limit
        render json: { seconds_left: Current.web_search_seconds_left }
      end

      def slow
        raise WebSearchLimits::BudgetExceeded
      end
    end
  end

  before do
    Rails.application.routes.draw do
      match "limit", to: "anonymous#limit", via: [:get, :post]
      get "slow", to: "anonymous#slow"
    end
    stub_const("AnonymousController", anonymous_controller)
  end

  after { Rails.application.reload_routes! }

  it "limits GET requests" do
    get "/limit"

    expect(response.parsed_body["seconds_left"]).to eq(WebSearchLimits::BUDGET_SECONDS)
  end

  it "does not limit requests that can save data" do
    post "/limit"

    expect(response.parsed_body["seconds_left"]).to be_nil
  end

  it "does not limit the pages that finalize a payment on GET" do
    callbacks = ->(controller) { controller._process_action_callbacks.map(&:filter) }

    expect(callbacks.call(CheckoutController)).to include(:limit_search_time)
    expect(callbacks.call(Checkout::ReturnsController)).not_to include(:limit_search_time)
  end

  it "asks the visitor to try again when the limit is spent" do
    get "/slow"

    expect(response).to have_http_status(:service_unavailable)
    expect(response.headers["Retry-After"]).to eq("30")
    expect(response.media_type).to eq("text/html")
    expect(response.body).to include("Please try again in a minute")
  end

  it "answers JSON requests with JSON" do
    get "/slow", headers: { "Accept" => "application/json" }

    expect(response).to have_http_status(:service_unavailable)
    expect(response.parsed_body["success"]).to eq(false)
  end
end
