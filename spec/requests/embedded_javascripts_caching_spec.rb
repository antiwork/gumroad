# frozen_string_literal: true

require "spec_helper"

describe "Widget loader edge caching", type: :request do
  before do
    host! ROOT_DOMAIN
  end

  %w[/js/gumroad.js /js/gumroad-overlay.js /js/gumroad-multioverlay.js /js/gumroad-embed.js].each do |path|
    it "serves #{path} with no cookies and a public Cache-Control" do
      get path

      expect(response).to have_http_status(:ok)
      expect(response.headers["Set-Cookie"]).to be_blank
      expect(response.headers["Cache-Control"]).to eq("max-age=#{EmbeddedJavascriptsController::LOADER_CACHE_TTL.to_i}, public")
    end
  end

  it "keeps the analytics script uncacheable" do
    get "/js/gumroad-analytics.js"

    expect(response.headers["Cache-Control"]).not_to include("public")
  end
end
