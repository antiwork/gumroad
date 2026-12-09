# frozen_string_literal: true

class TextScrubber
  def self.format(text, opts = {})
    Loofah.fragment(text).to_text(opts).strip
  end

  # Tags stripped, and settled back to exactly what strip_tags returned before Rails 8.1.4.1.
  #
  # 8.1.4.1 made strip_tags encode `"` and `'` too (GHSA-rq8q-p985-fjq7). That is right in a
  # template, where a browser decodes it, but the same string in JSON, a mail subject, a search
  # query or a model prompt reaches the reader literally as `&#39;` — a seller's apostrophe became
  # five characters in an AI prompt. Decode those two references and nothing else: `&lt;`, `&gt;`
  # and `&amp;` stay encoded.
  #
  # Only for a text sink: a string, a JSON field, a search query, a model prompt, or text inserted
  # between tags. NOT for an HTML attribute value or a tag name, where the raw `"` and `'` this
  # puts back would end the attribute. Those callers keep strip_tags, whose encoded output is what
  # an attribute needs.
  #
  # Returns an html_safe buffer, because strip_tags before 8.1.4.1 returned one: callers that
  # escape the result again (`ERB::Util.html_escape` in the blog noscript fallback is one) skip a
  # safe buffer, and a plain String here turns a post's `Tom & Jerry` into `Tom &amp;amp; Jerry`.
  def self.plain_text(text)
    html_strip_tags(text).gsub("&quot;", '"').gsub("&#39;", "'").html_safe
  end

  def self.html_strip_tags(text)
    ActionController::Base.helpers.strip_tags(text.to_s)
  end
  private_class_method :html_strip_tags
end
