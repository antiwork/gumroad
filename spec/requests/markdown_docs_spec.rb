# frozen_string_literal: true

require "spec_helper"

describe "Markdown copies of the developer docs", type: :request do
  let(:agent_accept) { "text/markdown, text/html, */*" }
  let(:browser_accept) { "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8" }

  before { host! ROOT_DOMAIN }

  def fallback
    Nokogiri::HTML5(response.body).at_css("noscript").inner_html
  end

  it "serves the API index with a link for each resource" do
    get "/api.md"

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("text/markdown")
    expect(response.headers["Link"]).to eq(%(<#{api_url}>; rel="canonical"))
    expect(response.body).to start_with("# Gumroad API\n")
    expect(response.body).to include("`POST https://api.gumroad.com/v2/products`", "https://gumroad.com/api/products.md")
  end

  it "serves one page for each API resource" do
    get "/api/products.md"

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("text/markdown")
    expect(response.body).to include("### POST /products\n", "**draft** (optional")
  end

  it "answers 404 for a resource that does not exist" do
    get "/api/unicorns.md"

    expect(response).to have_http_status(:not_found)
  end

  it "serves the Ping docs" do
    get "/ping.md"

    expect(response.media_type).to eq("text/markdown")
    expect(response.body).to start_with("# Gumroad Ping\n")
    expect(response.body).to include("| Parameter | Description |\n| --- | --- |\n| sale_id |")
  end

  it "serves the help center index with every article" do
    get "/help.md"

    expect(response.media_type).to eq("text/markdown")
    expect(response.headers["Link"]).to eq(%(<#{help_center_root_url}>; rel="canonical"))
    expect(response.body).to start_with("# Gumroad Help Center\n\n## ")
    expect(response.body.scan(%r{\]\((\S+)\): }).flatten).to match_array(HelpCenter::Article.all.map { help_center_article_url(_1, format: :md) })
  end

  it "serves each help article, and sends an unknown one to the help center" do
    get "/help/article/66-gumroads-fees.md"

    expect(response.media_type).to eq("text/markdown")
    expect(response.headers["Link"]).to eq(%(<#{help_center_article_url("66-gumroads-fees")}>; rel="canonical"))
    expect(response.body).to include("# Gumroad's fees\n", "we charge a 10% + $0.50 fee per transaction")

    get "/help/article/0-unicorns.md"
    expect(response).to redirect_to(help_center_root_path)
  end

  %w[/help /help/article/66-gumroads-fees].each do |path|
    it "answers #{path} in Markdown when the reader asks for it first, and links the copy from the page" do
      get path, headers: { "Accept" => agent_accept }

      expect(response.media_type).to eq("text/markdown")
      expect(response.headers["Vary"]).to include("Accept")

      get path, headers: { "Accept" => browser_accept }

      expect(response.media_type).to eq("text/html")
      expect(response.headers["Vary"]).to include("Accept")
      expect(Nokogiri::HTML(response.body).at_css("link[type='text/markdown']")["href"]).to end_with("#{path}.md")
    end
  end

  %w[/api /ping].each do |path|
    it "answers #{path} in Markdown when the reader asks for it first" do
      get path, headers: { "Accept" => agent_accept }

      expect(response.media_type).to eq("text/markdown")
      expect(response.headers["Vary"]).to include("Accept")
    end

    it "gives #{path} without JavaScript the same text as HTML" do
      get path, headers: { "Accept" => browser_accept }

      expect(response.media_type).to eq("text/html")
      expect(response.headers["Vary"]).to include("Accept")
      expect(Nokogiri::HTML(response.body).at_css("link[type='text/markdown']")["href"]).to end_with("#{path}.md")
      expect(fallback).to include("<h1>Gumroad #{path == "/api" ? "API" : "Ping"}</h1>")
    end
  end

  it "keeps the endpoint list and the payload table in the HTML" do
    get "/api"
    expect(fallback).to include("<code>POST https://api.gumroad.com/v2/products</code>")
    expect(fallback).to include(%(<a href="https://gumroad.com/api/products.md">Products</a>))

    get "/ping"
    expect(fallback).to include("<td>sale_id</td>")
  end
end
