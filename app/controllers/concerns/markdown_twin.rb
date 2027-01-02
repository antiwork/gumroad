# frozen_string_literal: true

# Serves a page's Markdown copy to readers that do not run JavaScript.
module MarkdownTwin
  extend ActiveSupport::Concern

  MARKDOWN_EXTENSIONS = { fenced_code_blocks: true, no_intra_emphasis: true, tables: true }.freeze

  private
    # Coding agents send "text/markdown, text/html, */*", and Rails reads any list with "*/*" as HTML.
    def prefer_markdown
      response.headers["Vary"] = [response.headers["Vary"], "Accept"].compact_blank.join(", ")
      request.format = :md if request.accept.to_s.start_with?("text/markdown")
    end

    def render_markdown(markdown, canonical_url:)
      response.headers["Link"] = %(<#{canonical_url}>; rel="canonical")
      render plain: markdown, content_type: "text/markdown"
    end

    def set_markdown_twin(markdown, url:)
      heading, body = markdown.split("\n", 2)
      html = Redcarpet::Markdown.new(Redcarpet::Render::HTML.new(escape_html: true), MARKDOWN_EXTENSIONS).render(body)

      @seo_article_fallback = { title: heading.delete_prefix("# "), html: }
      link_markdown_twin(url)
    end

    def link_markdown_twin(url)
      set_meta_tag(tag_name: "link", rel: "alternate", type: "text/markdown", href: url, head_key: "markdown-twin")
    end
end
