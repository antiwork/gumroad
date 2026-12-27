# frozen_string_literal: true

# Renders a rich text page (Page#content) into the standalone HTML document
# the public page serves. Shared by:
#
# - UserPagesController#show — the actual public render at /<slug>
# - Api::V2::PagesController#show (`rendered_html`) — the pull path: when an
#   agent takes over a rich text page with custom HTML, it starts from this
#   faithful render of the current page instead of reverse-engineering the
#   layout from raw rich text.
class Pages::RichTextDocument
  TWEET_FRAME = "https://platform.twitter.com/embed/"
  # X's frame posts its rendered height. This applies it, as resizeTweetEmbed
  # does in MediaEmbed.tsx: without it a short post leaves a gap under it, and
  # a long one is cut.
  TWEET_RESIZE_SCRIPT = <<~JS
    window.addEventListener("message", function (event) {
      if (event.origin !== "https://platform.twitter.com") return;
      var message = event.data && event.data["twttr.embed"];
      if (!message || message.method !== "twttr.private.resize" || !Array.isArray(message.params)) return;
      var height = message.params[0] && message.params[0].height;
      if (typeof height !== "number" || !(height > 0)) return;
      document.querySelectorAll(".tiptap__raw iframe").forEach(function (frame) {
        if (frame.contentWindow !== event.source) return;
        frame.parentElement.style.paddingBottom = "0";
        frame.parentElement.style.height = Math.ceil(height) + "px";
      });
    });
  JS

  # head_extra: canonical/OG meta tags (request-dependent, so callers build it).
  # profile_href: where the header byline links; "/" on custom domains.
  # nonce: lets the page run the script that sizes X posts; without it they
  # keep the height they were saved with.
  def self.render(page:, seller_name:, profile_href: "/", head_extra: "", nonce: nil)
    title = ERB::Util.h(page.title.to_s)
    seller = ERB::Util.h(seller_name.to_s)
    document_title = ERB::Util.h(Pages::DocumentTitle.for(page_title: page.title, seller_name:, seo_title: page.seo_title))
    href = ERB::Util.h(profile_href)
    tweet_script = if nonce && page.content.to_s.include?(TWEET_FRAME)
      %(<script nonce="#{ERB::Util.h(nonce)}" data-cfasync="false">#{TWEET_RESIZE_SCRIPT}</script>)
    end
    <<~HTML.html_safe
      <!doctype html>
      <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>#{document_title}</title>
          #{head_extra}
          #{tweet_script}
          <style>
            :root { color-scheme: light dark; }
            body { margin: 0; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif; line-height: 1.6; background: #fff; color: #000; }
            main { max-width: 42rem; margin: 0 auto; padding: 3rem 1.5rem; }
            header a { font-size: 0.875rem; color: inherit; }
            h1.page-title { margin: 0.5rem 0 2rem; font-size: 2rem; line-height: 1.2; }
            article img { max-width: 100%; height: auto; }
            article iframe { max-width: 100%; border: 0; }
            article .tiptap__raw { margin: 1rem 0; }
            article pre { overflow-x: auto; padding: 1rem; background: rgba(127, 127, 127, 0.1); border-radius: 4px; }
            article blockquote { margin: 1rem 0; padding-left: 1rem; border-left: 3px solid currentColor; opacity: 0.8; }
            article table { border-collapse: collapse; }
            article th, article td { border: 1px solid rgba(127, 127, 127, 0.4); padding: 0.4rem 0.6rem; }
            article a.tiptap__button { display: inline-block; margin: 0.25rem 0; padding: 0.6rem 1rem; background: #ff90e8; color: #000; text-decoration: none; border: 1px solid #000; border-radius: 4px; box-shadow: 0.25rem 0.25rem 0 #000; }
            @media (prefers-color-scheme: dark) { body { background: #000; color: #fff; } }
          </style>
        </head>
        <body>
          <main>
            <header>
              <a href="#{href}">#{seller}</a>
              <h1 class="page-title">#{title}</h1>
            </header>
            <article>#{page.content}</article>
          </main>
        </body>
      </html>
    HTML
  end
end
