# frozen_string_literal: true

module Mcp
  # The card a creator sees in the chat before a product goes live, served as an MCP Apps view:
  # https://github.com/modelcontextprotocol/ext-apps/blob/main/specification/2026-01-26/apps.mdx
  module PublishCard
    EXTENSION = "io.modelcontextprotocol/ui"
    MIME_TYPE = "text/html;profile=mcp-app"
    # Hosts cache a view by its URI, and an old chat asks for the URI it was drawn with. A change
    # that reads other fields from preview_product needs a new URI, with the old one still served.
    URI = "ui://gumroad/publish-card-v1.html"
    HTML = Rails.root.join("app/views/mcp/publish_card.html").read.freeze
    RESOURCE = {
      uri: URI,
      name: "publish_card",
      title: "Publish card",
      description: "A product as buyers see it, with what is missing and a button to publish it.",
      mimeType: MIME_TYPE
    }.freeze
    # The host blocks an image from any origin that is not listed here.
    IMAGE_ORIGINS = [PUBLIC_STORAGE_CDN_S3_PROXY_HOST, CDN_S3_PROXY_HOST].compact.uniq.freeze
    CONTENTS = {
      uri: URI,
      mimeType: MIME_TYPE,
      text: HTML,
      _meta: {
        ui: {
          csp: { resourceDomains: IMAGE_ORIGINS },
          permissions: { clipboardWrite: {} },
          # The card draws its own border.
          prefersBorder: false
        }
      }
    }.freeze

    # ChatGPT wants the app's own origin here; Claude reads the same field as one of its sandbox hosts.
    def self.contents_for(connector)
      return CONTENTS unless connector == "chatgpt"

      CONTENTS.deep_merge(_meta: { ui: { domain: "#{PROTOCOL}://#{DOMAIN}" } })
    end
  end
end
