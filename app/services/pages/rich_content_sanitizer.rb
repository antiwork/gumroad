# frozen_string_literal: true

# Sanitizes the rich text content of a first-class page (Page#content) down to
# what the in-app rich text editor can produce. Pages built as full HTML go
# through Ai::PageSanitizer instead — this one is intentionally much stricter
# because rich text pages render inside the storefront layout, not in the
# sandboxed custom-HTML wrapper.
class Pages::RichContentSanitizer
  # The tags the TipTap-based RichTextEditor emits: paragraphs, headings,
  # lists, links, emphasis, quotes, code, images, horizontal rules, and the
  # frames of media embeds (see EmbedScrubber for which frames).
  ALLOWED_TAGS = %w[
    p h1 h2 h3 h4 h5 h6 ul ol li a strong b em i u s del blockquote hr br
    code pre img figure figcaption span div table thead tbody tr th td iframe
  ].freeze

  # The data attributes are what the editor reads back from a saved embed.
  ALLOWED_ATTRIBUTES = %w[
    href src alt title target rel class colspan rowspan
    data-title data-url data-thumbnail data-original-height
  ].freeze

  # Allowing href/src here does NOT allow arbitrary URI schemes:
  # Rails::HTML5::SafeListSanitizer only keeps URI attributes whose scheme is
  # in Loofah's safe list (http, https, mailto, ftp, and a few other inert
  # ones), so javascript:, data: and vbscript: links are stripped — including
  # mixed-case and entity-encoded variants. spec/models/page_spec.rb asserts
  # this so a sanitizer swap can't silently reopen the XSS hole.
  def self.sanitize(html)
    return nil if html.blank?

    Rails::HTML5::SafeListSanitizer.new.sanitize(html, scrubber: EmbedScrubber.new).presence
  end

  # Keeps an iframe only when it is a player that product descriptions accept
  # too. A submitted style is never kept: an embed's own is written again from
  # its size, so a frame can't be placed over the rest of the page.
  class EmbedScrubber < Rails::HTML::PermitScrubber
    HEIGHT = /\A(?!0+(?:\.0+)?px)\d{1,5}(?:\.\d{1,4})?px\z/
    RATIO = /\A(?!0+(?:\.0+)?%)\d{1,4}(?:\.\d{1,4})?%\z/
    MAX_WIDTH = /\A\d{1,4}(?:\.\d{1,4})?(?:px|vh)\z/

    def initialize
      super
      self.tags = ALLOWED_TAGS
      self.attributes = ALLOWED_ATTRIBUTES
    end

    protected
      def allowed_node?(node)
        super && (node.name != "iframe" || embed_frame?(node))
      end

      # Children are scrubbed before their parent, so the box around a frame
      # still has its submitted style when the frame is reached.
      def scrub_attributes(node)
        style = node.name == "iframe" ? frame_style(node) : box_style(node) || max_width_style(node)
        super
        node["style"] = style if style
        # A link too, which the scheme checks on href and src don't cover.
        node.delete("data-url") unless node["data-url"].to_s.match?(%r{\Ahttps?://}i)
        return unless node.name == "iframe"

        node.children.remove
        node["allow"] = MediaEmbeds::Resolver::FRAME_ALLOW
        node["allowfullscreen"] = ""
      end

    private
      def embed_frame?(node)
        MediaEmbeds::Providers.frame?(node["src"]) || MediaEmbeds::LegacyEmbeds.frame?(node["src"])
      end

      # The frame fills its box. One without a box stays in the text flow.
      def frame_style(frame)
        return unless box_style(frame.parent)

        [MediaEmbeds::Resolver::FRAME_STYLE, MediaEmbeds::Providers.for_frame(frame["src"])&.provider&.frame_style].compact.join(" ")
      end

      def box_style(node)
        return unless node&.name == "div" && node.element_children.any? { _1.name == "iframe" }

        styles = declarations(node)
        if RATIO.match?(styles["padding-bottom"])
          "left: 0; width: 100%; height: 0; position: relative; padding-bottom: #{styles["padding-bottom"]};"
        elsif HEIGHT.match?(styles["height"])
          "left: 0; width: 100%; height: #{styles["height"]}; position: relative;"
        end
      end

      def max_width_style(node)
        return unless node.name == "div" && node.element_children.any? { box_style(_1) }

        max_width = declarations(node)["max-width"]
        "max-width: #{max_width};" if MAX_WIDTH.match?(max_width)
      end

      def declarations(node)
        node["style"].to_s.downcase.split(";").to_h do |declaration|
          property, value = declaration.split(":", 2)
          [property.to_s.strip, value.to_s.strip]
        end
      end
  end
  private_constant :EmbedScrubber
end
