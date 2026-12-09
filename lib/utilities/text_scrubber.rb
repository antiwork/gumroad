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
  # and `&amp;` stay encoded, so this is safe for a value that is later interpolated into HTML.
  def self.plain_text(text)
    html_strip_tags(text).gsub("&quot;", '"').gsub("&#39;", "'")
  end

  def self.html_strip_tags(text)
    ActionController::Base.helpers.strip_tags(text.to_s)
  end
  private_class_method :html_strip_tags
end
