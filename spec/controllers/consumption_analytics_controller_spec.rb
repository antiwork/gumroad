# frozen_string_literal: true

require "spec_helper"

describe ConsumptionAnalyticsController do
  describe "POST create" do
    before do
      @purchased_link = create(:product)
      @product_file = create(:product_file, link: @purchased_link)
      @purchase = create(:purchase, link: @purchased_link, purchase_state: :successful)
      @url_redirect = create(:url_redirect, purchase: @purchase)
      @purchaseless_url_redirect = create(:url_redirect, purchase: nil)
    end

    it "successfully creates consumption event" do
      params = {
        event_type: "read",
        product_file_id: @product_file.external_id,
        url_redirect_id: @url_redirect.external_id,
        purchase_id: @purchase.external_id,
        platform: "android",
        consumed_at: "2015-09-09T17:26:50PDT"
      }

      post(:create, params:)

      expect(response.parsed_body["success"]).to be(true)
      event = ConsumptionEvent.last
      expect(event.event_type).to eq(params[:event_type])
      expect(event.product_file_id).to be(@product_file.id)
      expect(event.url_redirect_id).to be(@url_redirect.id)
      expect(event.purchase_id).to be(@purchase.id)
      expect(event.link_id).to be(@purchased_link.id)
      expect(event.platform).to eq(params[:platform])
      expect(event.consumed_at).to eq(params[:consumed_at])
    end

    it "uses the url_redirect's purchase id if one is not provided" do
      params = {
        event_type: "read",
        product_file_id: @product_file.external_id,
        url_redirect_id: @url_redirect.external_id,
        platform: "android"
      }

      post(:create, params:)

      expect(response.parsed_body["success"]).to be(true)
      event = ConsumptionEvent.last
      expect(event.purchase_id).to be(@purchase.id)
    end

    it "successfully creates a consumption event with a url_redirect that does not have a purchase" do
      params = {
        event_type: "read",
        product_file_id: @product_file.external_id,
        url_redirect_id: @purchaseless_url_redirect.external_id,
        platform: "android"
      }

      post(:create, params:)

      expect(response.parsed_body["success"]).to be(true)
      event = ConsumptionEvent.last
      expect(event.purchase_id).to be(nil)
    end

    it "creates a consumption event with consumed_at set to the current_time now if one is not provided" do
      params = {
        event_type: "read",
        product_file_id: @product_file.external_id,
        url_redirect_id: @url_redirect.external_id,
        purchase_id: @purchase.external_id,
        platform: "android"
      }
      travel_to Time.current

      post(:create, params:)

      expect(response.parsed_body["success"]).to be(true)
      event = ConsumptionEvent.last
      expect(event.consumed_at).to eq(Time.current.to_json) # to_json so it only has second precision
    end

    it "rejects an unparseable or out-of-range consumed_at without raising" do
      base_params = {
        event_type: "read",
        product_file_id: @product_file.external_id,
        url_redirect_id: @url_redirect.external_id,
        purchase_id: @purchase.external_id,
        platform: "web"
      }

      ["not-a-time-zzz", "2026-13-45", ["a"], { "a" => "b" }].each do |consumed_at|
        post(:create, params: base_params.merge(consumed_at:))

        expect(response).to be_successful
        expect(response.parsed_body["success"]).to be(false)
      end

      expect(ConsumptionEvent.count).to eq(0)
    end

    it "returns failed response if event_type is invalid" do
      params = {
        event_type: "location_watch",
        product_file_id: @product_file.external_id,
        url_redirect_id: @url_redirect.external_id,
        purchase_id: @purchase.external_id,
        platform: "web"
      }

      post(:create, params:)

      expect(response.parsed_body["success"]).to be(false)
    end

    it "rejects the event types the server records itself" do
      %w[download download_all folder_download view].each do |event_type|
        params = {
          event_type:,
          product_file_id: @product_file.external_id,
          url_redirect_id: @url_redirect.external_id,
          purchase_id: @purchase.external_id,
          platform: "web"
        }

        post(:create, params:)

        expect(response.parsed_body["success"]).to be(false), "expected #{event_type} to be rejected"
      end
      expect(ConsumptionEvent.count).to eq(0)
    end

    it "rejects a purchase_id that does not belong to the url_redirect" do
      other_purchase = create(:purchase, link: @purchased_link, purchase_state: :successful)

      post(:create, params: {
             event_type: "watch",
             url_redirect_id: @url_redirect.external_id,
             purchase_id: other_purchase.external_id,
             platform: "web"
           })

      expect(response.parsed_body["success"]).to be(false)
      expect(ConsumptionEvent.count).to eq(0)
    end

    it "rejects a purchase_id posted with a url_redirect that has no purchase" do
      post(:create, params: {
             event_type: "watch",
             url_redirect_id: @purchaseless_url_redirect.external_id,
             purchase_id: @purchase.external_id,
             platform: "web"
           })

      expect(response.parsed_body["success"]).to be(false)
      expect(ConsumptionEvent.count).to eq(0)
    end

    it "rejects a url_redirect_id that does not exist" do
      post(:create, params: {
             event_type: "watch",
             url_redirect_id: ObfuscateIds.encrypt(UrlRedirect.maximum(:id) + 1000),
             purchase_id: @purchase.external_id,
             platform: "web"
           })

      expect(response.parsed_body["success"]).to be(false)
      expect(ConsumptionEvent.count).to eq(0)
    end

    it "rejects an undecryptable url_redirect_id without raising" do
      params = {
        event_type: "read",
        url_redirect_id: "AAAA-not-a-valid-ciphertext",
        purchase_id: @purchase.external_id,
        platform: "web"
      }

      post(:create, params:)

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to be(false)
      expect(ConsumptionEvent.count).to eq(0)
    end

    it "rejects a platform outside the known list without raising" do
      params = {
        event_type: "read",
        product_file_id: @product_file.external_id,
        url_redirect_id: @url_redirect.external_id,
        purchase_id: @purchase.external_id,
        platform: "i22989_regress"
      }

      post(:create, params:)

      expect(response).to be_successful
      expect(response.parsed_body["success"]).to be(false)
      expect(ConsumptionEvent.count).to eq(0)
    end
  end
end
