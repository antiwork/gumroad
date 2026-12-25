`/js/gumroad.js` and `/js/gumroad-embed.js` load on every seller page that uses the overlay or embed widget, and the response is the same for every visitor. Rails still set the session, `_gumroad_guid` and `XSRF-TOKEN` cookies on it, so Cloudflare answered `cf-cache-status: BYPASS` and sent every request to the origin, although the response already says `cache-control: public, max-age=3600`.

This makes the overlay and embed actions cookie-free, the same way `RobotsController` and `MediaEmbedsController` do: Rails writes no session cookie for them, `set_gumroad_guid` and the mini-profiler hook do not run, and forgery protection is off, so `XSRF-TOKEN` is never written. They now set `Cache-Control: max-age=3600, public` themselves. `/js/gumroad-analytics.js` is unchanged and stays uncacheable, since it mints a per-referrer token.

The loader no longer mints `_gumroad_guid`. On a seller's own site that cookie came from a cross-site script response with `SameSite=Lax`, which browsers do not store, and the overlay's checkout frame on gumroad.com still sets it.

- [x] Scope: overlay and embed loader actions only
- [x] Design: follow `RobotsController` and `MediaEmbedsController`
- [x] Build: no session, guid, mini-profiler or XSRF cookie on them; explicit public cache header
- [x] Tests: request spec for the four loader paths (no Set-Cookie, public Cache-Control) and the analytics script; it fails on main (4 of 5) and passes here
- [x] QA: no set-cookie and a public Cache-Control on all four loader paths in the request spec

Risk: high — it stops the widget loader responses from setting `_gumroad_guid`, and that cookie feeds guest carts, affiliate credit and platform blocks, so the merge call stays a person's.

Premerge review: clean @ e33271ce5da1cc85b625e0a8b04a46ebac0ebeb1

Verification: verified @ e33271ce5da1cc85b625e0a8b04a46ebac0ebeb1 (ran: bundle exec rspec spec/requests/embedded_javascripts_caching_spec.rb spec/controllers/embedded_javascripts_controller_spec.rb and rubocop; saw: 11 examples, 0 failures, no offenses)

AI-Model: claude-opus-5-5
AI-Provider: Anthropic
AI-Prompt: Make the widget loader scripts cookie-free so the CDN
 caches them (gumroad-private#6458).


