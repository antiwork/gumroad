# frozen_string_literal: true

# Stubs the itch.io API as one account, and builds a project's public page.
module ItchIoApiHelpers
  def stub_itch_io_account(api_key: "itch-key", user_id: 55, games: [])
    stub_itch_io("/profile", { user: { id: user_id, username: "maker" } }, api_key:)
    stub_itch_io("/profile/games", { games: }, api_key:)
  end

  def stub_itch_io(path, body, status: 200, api_key: "itch-key", headers: {})
    stub_request(:get, "#{ItchIo::Api::BASE_URL}#{path}").with(headers: { "Authorization" => "Bearer #{api_key}" })
      .to_return(status:, body: body.is_a?(String) ? body : body.to_json, headers: { "Content-Type" => "application/json" }.merge(headers))
  end

  def stub_itch_io_download(upload_id, location)
    stub_itch_io("/uploads/#{upload_id}/download", "", status: 302, headers: { "Location" => location })
  end

  def itch_io_game(id, **attributes)
    { id:, title: "Project #{id}", short_text: "Short & sweet", url: "http://maker.itch.io/project-#{id}", cover_url: "https://img.itch.zone/cover-#{id}.png", min_price: 0, traits: ["can_be_bought"], published: true }.merge(attributes)
  end

  # The markup of a live itch.io page, cut down to what ItchIo::Page reads. `uploads` maps a name to its price text.
  def itch_io_page(game_id, description: "<p>Full text</p>", currency: "USD", cover: "https://img.itch.zone/cover.png", screenshots: [], uploads: {})
    offers = currency ? { offers: { "@type": "Offer", priceCurrency: currency, price: "5.00" } } : {}
    <<~HTML
      <!DOCTYPE HTML><html><head>
      <meta property="og:image" content="#{cover}"/><meta content="games/#{game_id}" name="itch:path"/>
      <script type="application/ld+json">{"@type":"BreadcrumbList","itemListElement":[]}</script>
      <script type="application/ld+json">#{{ "@type": "Product", **offers }.to_json}</script>
      </head><body>
      <div class="formatted_description user_formatted">#{description}</div>
      <div class="screenshot_list">#{screenshots.map { %(<a href="#{_1}" target="_blank"><img src="#{_1}"/></a>) }.join}</div>
      <div class="upload_list_widget">#{uploads.map { |name, price| %(<div class="upload"><div class="upload_name"><strong class="name" title="#{name}">#{name}</strong></div>#{%(<div class="min_price">if you pay <strong class="file_price">#{price}</strong> or more</div>) if price}</div>) }.join}</div>
      </body></html>
    HTML
  end

  # Answers the SSRF-safe downloads from a map of URL => body. Any other URL is a 404. An Integer in place
  # of a body is the HTTP status of a failure, and an Array answers one request after another.
  def stub_itch_io_pages(pages)
    pages = pages.transform_values { _1.is_a?(Array) ? _1.dup : _1 }
    allow(SsrfFilter).to receive(:get) do |url, &block|
      body = pages[url.to_s]
      body = body.size > 1 ? body.shift : body.first if body.is_a?(Array)
      response = case body
                 when Integer then Net::HTTPResponse::CODE_TO_OBJ.fetch(body.to_s).new("1.1", body.to_s, "")
                 when nil then Net::HTTPNotFound.new("1.1", "404", "")
                 else Net::HTTPOK.new("1.1", "200", "")
      end
      allow(response).to receive(:read_body).and_yield(body.to_s)
      block&.call(response)
      response
    end
  end
end

RSpec.configure { _1.include ItchIoApiHelpers }
