# frozen_string_literal: true

# Turns the HTML of a help center article into Markdown. It knows the tags the articles use, and
# keeps only the text of any other tag.
class HelpCenter::HtmlToMarkdown
  BLOCK_TAGS = %w[p div ul ol h1 h2 h3 h4 h5 h6 table pre hr].freeze
  BLOCK_SELECTOR = BLOCK_TAGS.join(", ").freeze

  def self.call(...)
    new(...).call
  end

  def initialize(html, base_url:)
    @document = Nokogiri::HTML::DocumentFragment.parse(html)
    @base_url = base_url
  end

  def call
    document.css(HelpCenter::ArticleText::IGNORED_SELECTORS).each(&:remove)
    blocks(document)
  end

  private
    attr_reader :document, :base_url

    def blocks(node)
      runs = node.children.slice_when { |before, after| block?(before) || block?(after) }
      runs.map { |run| block?(run.first) ? block(run.first) : paragraph(run) }.compact_blank.join("\n\n")
    end

    def block?(node)
      BLOCK_TAGS.include?(node.name) || (node.element? && node.at_css(BLOCK_SELECTOR).present?)
    end

    def block(node)
      case node.name
      when /\Ah(\d)\z/ then "#{"#" * $1.to_i} #{paragraph(node.children).squish}"
      when "ul", "ol" then list(node)
      when "table" then table(node)
      when "pre" then "```\n#{preformatted(node)}\n```"
      when "hr" then "---"
      else blocks(node)
      end
    end

    def list(node)
      # Some articles put a nested list beside its item, not inside it.
      entries = node.element_children.slice_when { |_, after| after.name == "li" }
      items = entries.map.with_index(1) do |(item, *nested), number|
        marker = node.name == "ol" ? "#{number}. " : "- "
        # A nested list follows its item directly, and every line of an item starts under its text.
        content = [blocks(item), *nested.map { |list| block(list) }].join("\n").gsub(/\n+(?=- |\d+\. )/, "\n")
        marker + content.gsub(/\n(?=.)/, "\n#{" " * marker.length}")
      end
      items.join(items.any? { |item| item.include?("\n\n") } ? "\n\n" : "\n")
    end

    def table(node)
      header, *rows = node.css("tr").map do |row|
        row.element_children.map { |cell| blocks(cell).squish.gsub("|", "\\|") }
      end
      [header, header.map { "---" }, *rows].map { |cells| "| #{cells.join(" | ")} |" }.join("\n")
    end

    def preformatted(node)
      node.css("p, br").each { |line| line.add_next_sibling("\n") }
      node.text.strip
    end

    def paragraph(nodes)
      nodes.map { |node| inline(node) }.join.gsub(/ *\n */, "\n").squeeze(" ").strip
    end

    def inline(node)
      # An escaped "<" keeps a placeholder such as <affiliate_id> from being read as an HTML tag.
      return node.text.gsub(/[[:space:]]+/, " ").gsub(/<(?=[a-z\/])/i, "\\<") if node.text?

      content = node.children.map { |child| inline(child) }.join
      case node.name
      when "a" then link(content, node["href"].to_s)
      when "b", "strong" then wrap(content, "**", "**")
      when "i", "em" then wrap(content, "*", "*")
      when "code" then wrap(node.text.squish, "`", "`")
      when "br" then "\n\n"
      else content
      end
    end

    # A Markdown copy has no anchors, so a link inside the article keeps only its text.
    def link(content, href)
      return content if href.blank? || href.start_with?("#")

      url = Addressable::URI.join(base_url, href.strip).to_s.gsub(/[()]/, "(" => "%28", ")" => "%29")
      wrap(content, "[", "](#{url})")
    end

    # Markdown ignores marks that touch a space, so spaces move outside them.
    def wrap(content, open, close)
      content.sub(/\A(\s*)(\S|\S.*\S)(\s*)\z/m) { "#{$1}#{open}#{$2}#{close}#{$3}" }
    end
end
