# frozen_string_literal: true

require "spec_helper"

describe "MCP server publish card" do
  let(:seller) { create(:user) }
  let(:application) { create(:oauth_application) }
  let(:scopes) { "edit_products" }
  let(:token) { create("doorkeeper/access_token", application:, resource_owner_id: seller.id, scopes:) }
  let(:product) { create(:product, :unpublished, user: seller, name: "Night bus", price_cents: 1900) }
  let(:card_uri) { Mcp::PublishCard::URI }

  before { Feature.activate_user(:mcp_publish_card, seller) }

  def rpc(method, params = {}, client: "claude", modern: false, name: nil)
    headers = { "CONTENT_TYPE" => "application/json", "HOST" => DOMAIN, "Authorization" => "Bearer #{token.token}" }
    if modern
      Feature.activate(:mcp_protocol_2026_07_28)
      params = params.merge(_meta: { Mcp::Server::VERSION_META_KEY => Mcp::Server::MODERN_PROTOCOL_VERSION })
      headers.merge!({
        Mcp::Server::VERSION_HEADER => Mcp::Server::MODERN_PROTOCOL_VERSION,
        Mcp::Server::METHOD_HEADER => method,
        Mcp::Server::NAME_HEADER => name
      }.compact)
    end
    post "/#{client}/v1/mcp", params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers: headers
    response.parsed_body
  end

  def preview(id = product.external_id)
    rpc("tools/call", { name: "preview_product", arguments: { id: } })["result"]
  end

  def tool_names(**) = rpc("tools/list", **).dig("result", "tools").map { _1["name"] }

  describe "where the card is offered" do
    it "ties the card to preview_product alone" do
      tools = rpc("tools/list").dig("result", "tools")

      expect(tools.select { _1.key?("_meta") }.to_h { [_1["name"], _1["_meta"]] }).to eq("preview_product" => { "ui" => { "resourceUri" => card_uri } })
      expect(tools.find { _1["name"] == "preview_product" }.dig("annotations", "readOnlyHint")).to be(true)
    end

    it "declares resources, and the extension on the revision that has a field for it" do
      expect(rpc("initialize").dig("result", "capabilities")).to eq("tools" => { "listChanged" => false }, "resources" => {})
      expect(rpc("server/discover", modern: true).dig("result", "capabilities")).to eq(
        "tools" => { "listChanged" => false }, "resources" => {}, "extensions" => { "io.modelcontextprotocol/ui" => {} }
      )
    end

    it "offers nothing to a seller without the flag" do
      Feature.deactivate_user(:mcp_publish_card, seller)

      expect(tool_names).not_to include("preview_product")
      expect(rpc("initialize").dig("result", "capabilities")).to eq("tools" => { "listChanged" => false })
      expect(rpc("resources/read", { uri: card_uri })["error"]).to include("code" => -32601)
      expect(rpc("resources/read", { uri: card_uri }, modern: true)["error"]).to include("code" => -32601)
    end

    it "offers nothing on a connector that draws no card" do
      expect(tool_names(client: "cursor")).not_to include("preview_product")
      expect(rpc("resources/list", client: "cursor")["error"]).to include("code" => -32601)
    end
  end

  describe "the card resource" do
    it "is listed and read as an MCP Apps view that may load covers" do
      expect(rpc("resources/list").dig("result", "resources")).to contain_exactly(include("uri" => card_uri, "mimeType" => "text/html;profile=mcp-app"))

      contents = rpc("resources/read", { uri: card_uri }).dig("result", "contents")
      expect(contents).to contain_exactly(include("uri" => card_uri, "mimeType" => "text/html;profile=mcp-app", "text" => a_string_starting_with("<!doctype html>")))
      expect(contents.first.dig("_meta", "ui")).to eq(
        "csp" => { "resourceDomains" => [PUBLIC_STORAGE_CDN_S3_PROXY_HOST, CDN_S3_PROXY_HOST] },
        "permissions" => { "clipboardWrite" => {} },
        "prefersBorder" => false
      )
    end

    it "names the app's origin to ChatGPT only" do
      ui = ->(client) { rpc("resources/read", { uri: card_uri }, client:).dig("result", "contents", 0, "_meta", "ui") }

      expect(ui["chatgpt"]).to eq(ui["claude"].merge("domain" => "#{PROTOCOL}://#{DOMAIN}"))
    end

    it "is cacheable on the modern revision, which wants the uri in the name header" do
      result = rpc("resources/read", { uri: card_uri }, modern: true, name: card_uri)["result"]
      expect(result).to include("ttlMs" => 5.minutes.in_milliseconds, "cacheScope" => "private", "resultType" => "complete")

      rpc("resources/read", { uri: card_uri }, modern: true, name: "ui://gumroad/other.html")
      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["error"]).to include("code" => Mcp::Server::HEADER_MISMATCH)
    end

    it "refuses any other uri" do
      expect(rpc("resources/read", { uri: "file:///etc/passwd" })["error"]).to include("code" => -32602, "message" => "Resource not found")
    end
  end

  describe "preview_product" do
    it "says what an empty draft is missing and publishes nothing" do
      result = preview["structuredContent"]

      expect(result).to include(
        "missing" => %w[cover content category tags], "cover_id" => nil, "cover_url" => nil, "buyers_receive" => [],
        "publish_blocked_reason" => nil, "payments_url" => a_string_ending_with("/settings/payments")
      )
      expect(result["product"]).to include("id" => product.external_id, "name" => "Night bus", "price" => "$19", "currency" => "usd", "published" => false)
      expect(product.reload).not_to be_published
    end

    it "shows a complete draft as buyers see it" do
      create(:asset_preview_jpg, link: product)
      create(:product_file, link: product, url: "#{S3_BASE_URL}specs/sounds.zip", display_name: "Sounds", size: 2.megabytes)
      3.times { create(:product_file, link: product, url: "#{S3_BASE_URL}specs/extra-#{_1}.pdf") }
      product.update!(taxonomy: Taxonomy.find_or_create_by!(slug: "design"), customizable_price: true)
      product.save_custom_summary("Late buses.")
      product.save_tags!(["fonts"])

      result = preview["structuredContent"]

      expect(result).to include("missing" => [], "cover_id" => product.reload.display_asset_previews.first.guid, "cover_url" => product.display_asset_previews.first.url)
      expect(result["product"]).to include("price" => "$19+", "summary" => "Late buses.")
      expect(result["buyers_receive"].size).to eq(4)
      expect(result["buyers_receive"].first).to eq("label" => "Sounds", "detail" => "ZIP, 2 MB")
      expect(result["buyers_receive"].last).to eq("label" => "1 more file", "detail" => "")
    end

    it "reads the product from product_id too" do
      result = rpc("tools/call", { name: "preview_product", arguments: { product_id: product.external_id } })["result"]

      expect(result.dig("structuredContent", "product", "id")).to eq(product.external_id)
    end

    it "shows both prices of a product to buy or rent" do
      product.update!(purchase_type: "buy_and_rent", rental_price_cents: 500)

      expect(preview.dig("structuredContent", "product", "price")).to eq("$5 / $19")
    end

    it "shows no rental price when the product has none" do
      product.update!(purchase_type: "buy_and_rent", rental_price_cents: 500)
      product.prices.alive.is_rental.each(&:mark_deleted!)

      expect(preview.dig("structuredContent", "product", "price")).to eq("$19")
    end

    it "names the main cover when it is a video, which the card cannot draw" do
      cover = create(:asset_preview_youtube, link: product)
      create(:asset_preview_jpg, link: product)

      expect(preview["structuredContent"]).to include("cover_id" => cover.guid, "cover_url" => nil)
    end

    it "is the last step that create_draft_product names, except for a membership" do
      message = ->(arguments) { rpc("tools/call", { name: "create_draft_product", arguments: }).dig("result", "structuredContent", "message") }

      expect(message[{ name: "Field guide", price_cents: 900 }]).to include("then preview_product")
      expect(message[{ name: "Club", product_type: "membership", tiers: [{ name: "Member", price_cents: 900, recurrence: "monthly" }] }]).to include("then publish_product")
    end

    it "says when the seller cannot publish yet" do
      seller.update!(payment_address: nil)
      expect(preview["structuredContent"]).to include("publish_blocked_reason" => "no_payout_method", "message" => a_string_including("/settings/payments"))

      allow_any_instance_of(User).to receive(:latest_payout_setup_rejection_note).and_return(build(:comment))
      expect(preview["structuredContent"]).to include("publish_blocked_reason" => "payout_setup_rejected")
    end

    it "counts content on the download page, and not the blank page that the editor saves" do
      content = create(:rich_content, entity: product, description: [{ "type" => "paragraph" }])
      expect(preview["structuredContent"]).to include("buyers_receive" => [], "missing" => include("content"))

      content.update!(description: [{ "type" => "paragraph", "content" => [{ "type" => "text", "text" => "Thank you" }] }])
      result = preview["structuredContent"]
      expect(result["buyers_receive"]).to eq([{ "label" => "Content on the download page", "detail" => "" }])
      expect(result["missing"]).not_to include("content")
    end

    it "sends every product that is not a plain digital one to publish_product" do
      others = [create(:membership_product, user: seller), create(:product, :bundle, user: seller), create(:physical_product, user: seller), create(:coffee_product, user: create(:user, :eligible_for_service_products))]
      others.last.update_columns(user_id: seller.id)
      others.each do |other|
        result = preview(other.external_id)

        expect(result["isError"]).to be(true)
        expect(result.dig("content", 0, "text")).to include("covers digital products only")
      end
    end

    context "with a token that cannot publish" do
      let(:scopes) { "view_public" }

      it "asks for the scope the button needs" do
        rpc("tools/call", { name: "preview_product", arguments: { id: product.external_id } })

        expect(response).to have_http_status(:forbidden)
      end
    end
  end
end
