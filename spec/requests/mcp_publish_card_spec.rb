# frozen_string_literal: true

require "spec_helper"

# The page plays the chat app: it draws the card in a sandboxed frame under the rules the card asks
# for, and passes each tool call on to the real MCP endpoint.
describe "MCP publish card", type: :system, js: true do
  let(:seller) { create(:user) }
  let(:token) { create("doorkeeper/access_token", application: create(:oauth_application), resource_owner_id: seller.id, scopes: "edit_products") }
  let(:product) { create(:product, :unpublished, user: seller, name: "Night bus", price_cents: 1900) }

  before { Feature.activate_user(:mcp_publish_card, seller) }

  def rpc(method, params)
    server = page.server
    request = Net::HTTP::Post.new("/claude/v1/mcp", "Content-Type" => "application/json", "Host" => DOMAIN, "Authorization" => "Bearer #{token.token}")
    request.body = { jsonrpc: "2.0", id: 1, method:, params: }.to_json
    JSON.parse(Net::HTTP.start(server.host, server.port) { _1.request(request) }.body).fetch("result")
  end

  def preview = rpc("tools/call", { name: "preview_product", arguments: { id: product.external_id } })

  def open_card(result = preview)
    view = rpc("resources/read", { uri: Mcp::PublishCard::URI })["contents"].first
    images = view.dig("_meta", "ui", "csp", "resourceDomains").join(" ")
    csp = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: #{images}"
    html = view["text"].sub("<head>", %(<head><meta http-equiv="Content-Security-Policy" content="#{csp}">))

    visit "about:blank"
    execute_script(<<~JS, html, result)
      const [html, result] = arguments;
      const frame = Object.assign(document.createElement("iframe"), { srcdoc: html, title: "Card" });
      frame.sandbox = "allow-scripts";
      frame.style = "width: 640px; border: 0";
      window.sent = [];
      window.send = (message) => frame.contentWindow.postMessage({ jsonrpc: "2.0", ...message }, "*");
      window.addEventListener("message", ({ data }) => {
        if (data.method === "ui/initialize") send({ id: data.id, result: { hostContext: { theme: "light" } } });
        else if (data.method === "ui/notifications/initialized") send({ method: "ui/notifications/tool-result", params: result });
        else if (data.method === "ui/notifications/size-changed") frame.style.height = `${data.params.height}px`;
        else window.sent.push(data);
      });
      document.body.append(frame);
    JS
  end

  def card(&) = within_frame(find("iframe"), &)

  def next_request(method)
    request = page.document.synchronize { evaluate_script("window.sent.shift()") || raise(Capybara::ElementNotFound, "the card sent no #{method}") }
    expect(request["method"]).to eq(method)
    request
  end

  # The next request of the card, answered with the block's result.
  def answer(method)
    request = next_request(method)
    execute_script("send(arguments[0])", { id: request["id"], result: yield(request["params"]) })
    request["params"]
  end

  def drop_tool_call
    execute_script("send(arguments[0])", { id: next_request("tools/call")["id"], error: { code: -32000, message: "Connection lost" } })
  end

  def pass_on_tool_call = answer("tools/call") { |params| rpc("tools/call", params) }

  def complete_listing
    create(:asset_preview_youtube, link: product)
    create(:product_file, link: product, url: "#{S3_BASE_URL}specs/sounds.zip", display_name: "Sounds", size: 2.megabytes)
    product.update!(taxonomy: Taxonomy.find_or_create_by!(slug: "design"))
    product.save_tags!(["fonts"])
  end

  it "publishes the product the creator sees" do
    complete_listing
    open_card
    card do
      expect(page).to have_text("Ready to publish")
      expect(page).to have_text("Night bus").and have_text("$19").and have_text("Sounds").and have_text("ZIP, 2 MB")
      click_on "Publish"
      expect(page).to have_button("Publishing...", disabled: true)
    end

    # A chat app can also announce the results of the card's own calls.
    2.times do |step|
      announced = step.zero? ? preview : { "structuredContent" => { "product" => {} } }
      execute_script("send(arguments[0])", { method: "ui/notifications/tool-result", params: announced })
      params = pass_on_tool_call
      expect(params).to eq("name" => "publish_product", "arguments" => { "id" => product.external_id }) if step == 1
    end

    card do
      expect(page).to have_text("Buyers can see it now.")
      expect(page).to have_link(product.long_url.sub(%r{\Ahttps?://}, ""))
      expect(page).not_to have_button("Publish")
    end
    expect(product.reload).to be_published
    expect(answer("ui/update-model-context") { {} }.dig("content", 0, "text")).to include(product.long_url)
  end

  # The frame has no clipboard permission, as in the desktop app of Claude.
  it "copies the link when the chat app refuses the clipboard" do
    complete_listing
    product.publish!
    open_card
    card do
      execute_script(<<~JS)
        Object.defineProperty(navigator, "clipboard", { value: { writeText: () => Promise.reject(new DOMException("Denied")) } });
      JS
      click_on "Copy link"
      expect(page).to have_button("Copied")
    end

    execute_script("document.body.append(Object.assign(document.createElement('textarea'), { id: 'pasted' }))")
    find("#pasted").click
    page.driver.browser.execute_cdp("Input.dispatchKeyEvent", type: "keyDown", commands: ["paste"])

    expect(page).to have_field("pasted", with: product.long_url)
  end

  it "does not intercept the next copy if the fallback throws" do
    complete_listing
    product.publish!
    open_card
    card do
      execute_script(<<~JS)
        Object.defineProperty(navigator, "clipboard", { value: undefined });
        document.execCommand = () => { throw new DOMException("Copy refused", "NotAllowedError"); };
      JS
      click_on "Copy link"
      expect(page).to have_button("Could not copy")
      intercepted = evaluate_script(<<~JS)
        !document.dispatchEvent(new ClipboardEvent("copy", { cancelable: true, clipboardData: new DataTransfer() }))
      JS
      expect(intercepted).to be(false)
      expect(evaluate_script("getSelection().rangeCount")).to eq(0)
    end
  end

  it "asks the assistant for what is missing" do
    complete_listing
    product.asset_previews.each(&:mark_deleted!)
    product.save_tags!([])
    open_card
    card do
      expect(page).to have_text("No cover or tags yet")
      expect(page).to have_button("Publish anyway")
      click_on "Add cover and tags"
    end

    message = answer("ui/message") { {} }

    expect(message).to eq("role" => "user", "content" => [{ "type" => "text", "text" => "Add a cover and tags to this product (id #{product.external_id}), then show me the preview again." }])
    card { expect(page).to have_button("Asked in the chat", disabled: true) }
  end

  it "waits for a payment method and then publishes" do
    complete_listing
    payment_address = seller.payment_address
    seller.update!(payment_address: nil)
    open_card
    card do
      expect(page).to have_text("Connect a payment method to publish")
      expect(page).not_to have_button("Publish")
      click_on "Connect payment method"
    end
    expect(answer("ui/open-link") { {} }["url"]).to end_with("/settings/payments")

    seller.update!(payment_address:)
    card { click_on "Check again" }
    pass_on_tool_call

    card { expect(page).to have_text("Ready to publish") }
  end

  it "stays published when the chat answers an older click" do
    open_card
    card do
      click_on "Add what's missing"
      click_on "Publish anyway"
    end
    message = next_request("ui/message")
    2.times { pass_on_tool_call }
    card { expect(page).to have_text("Buyers can see it now.") }

    execute_script("send(arguments[0])", { id: message["id"], result: {} })

    answer("ui/update-model-context") { {} }
    card do
      expect(page).to have_text("Buyers can see it now.")
      expect(page).not_to have_button("Publish anyway")
    end
  end

  it "asks the seller to confirm their email before offering to publish" do
    complete_listing
    seller.update!(confirmed_at: nil)
    open_card
    card do
      expect(page).to have_text("Confirm your email to publish")
      expect(page).not_to have_button("Publish")
      click_on "Open settings"
    end
    expect(answer("ui/open-link") { {} }["url"]).to eq(Rails.application.routes.url_helpers.settings_main_url(host: UrlService.domain_with_protocol))

    seller.update!(confirmed_at: Time.current)
    card { click_on "Check again" }
    pass_on_tool_call
    card { expect(page).to have_button("Publish") }
  end

  it "shows why Gumroad refused the publish" do
    complete_listing
    open_card
    card { click_on "Publish" }
    pass_on_tool_call
    seller.update!(confirmed_at: nil)
    pass_on_tool_call

    card do
      expect(page).to have_text("Not published")
      expect(page).to have_text("You have to confirm your email address before you can do that.")
      expect(page).to have_button("Try again")
    end
    expect(product.reload).not_to be_published
  end

  it "does not call a publish failed when it cannot tell" do
    complete_listing
    open_card
    card { click_on "Publish" }
    pass_on_tool_call
    execute_script("send(arguments[0])", { method: "ui/notifications/tool-cancelled", params: { reason: "Cancelled" } })
    2.times { drop_tool_call }
    product.publish!
    card do
      expect(page).to have_text("The product may be live")
      click_on "Check again"
    end
    pass_on_tool_call

    card { expect(page).to have_text("Buyers can see it now.") }
  end

  it "keeps checking when the draft still looks unpublished after the connection drops" do
    complete_listing
    open_card
    card { click_on "Publish" }
    pass_on_tool_call
    2.times { drop_tool_call }
    card { click_on "Check again" }
    pass_on_tool_call

    card do
      expect(page).to have_text("The product may be live")
      expect(page).not_to have_button("Try again")
      expect(page).to have_button("Check again", disabled: false)
      click_on "Open in Gumroad"
    end
    expect(answer("ui/open-link") { {} }["url"]).to eq(Rails.application.routes.url_helpers.edit_link_url(product.unique_permalink, host: UrlService.domain_with_protocol))

    product.publish!
    card { click_on "Check again" }
    pass_on_tool_call
    card { expect(page).to have_text("Buyers can see it now.") }
  end

  it "shows a changed product again before it publishes" do
    complete_listing
    open_card
    card { expect(page).to have_text("$19") }
    product.update!(price_currency_type: "nok", price_cents: 2900)
    product.save_tags!([])
    card { click_on "Publish" }
    pass_on_tool_call

    card do
      expect(page).to have_text("The product changed since this preview.")
      expect(page).to have_text("29 kr NOK").and have_text("No tags yet")
      expect(page).to have_button("Publish anyway")
    end
    expect(product.reload).not_to be_published
  end

  it "reads the product again when an old chat replays its first result" do
    complete_listing
    old = preview
    text = old["content"].first
    text["text"] = JSON.parse(text["text"]).then { _1.merge("previewed_at" => _1["previewed_at"] - 1.hour.to_i) }.to_json
    old.delete("structuredContent")
    product.publish!
    open_card(old)

    pass_on_tool_call

    card { expect(page).to have_text("Buyers can see it now.") }
  end
end
