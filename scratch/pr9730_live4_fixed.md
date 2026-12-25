`/js/gumroad.js` and `/js/gumroad-embed.js` load on every seller page that uses the overlay or embed widget, and the response is the same for every visitor. Rails still set the session, `_gumroad_guid` and `XSRF-TOKEN` cookies on it, so Cloudflare answered `cf-cache-status: BYPASS` and sent every request to the origin, although the response already says `cache-control: public, max-age=3600`.

This makes the overlay and embed actions cookie-free, the same way `RobotsController` and `MediaEmbedsController` do: Rails writes no session cookie for them, `set_gumroad_guid` and the mini-profiler hook do not run, and forgery protection is off, so `XSRF-TOKEN` is never written. They now set `Cache-Control: max-age=300, public` themselves. The loader names this build's hashed stylesheets next to the unversioned `/js/gumroad-bundle.js`, so a short TTL limits how long after a deploy a cached loader pairs old stylesheets with the new bundle (review comment below). `/js/gumroad-analytics.js` is unchanged and stays uncacheable, since it mints a per-referrer token.

The loader no longer mints `_gumroad_guid`. On a seller's own site that cookie came from a cross-site script response with `SameSite=Lax`, which browsers do not store, and the overlay's checkout frame on gumroad.com still sets it.

- [x] Scope: overlay and embed loader actions only
- [x] Design: follow `RobotsController` and `MediaEmbedsController`
- [x] Build: no session, guid, mini-profiler or XSRF cookie on them; public cache header for 5 minutes
- [x] Tests: request spec for the four loader paths (no Set-Cookie, public Cache-Control) and the analytics script; it fails on main (4 of 5) and passes here
- [x] QA: no set-cookie and a public Cache-Control on all four loader paths in the request spec

Review panel at this head: patch is correct (Opus 5.5, confidence 0.80), no accepted or actionable findings.

Premerge review: clean @ f087b2abe2e5d9b7a09b922f2f8a0c3998c73eef

Verification: verified @ f087b2abe2e5d9b7a09b922f2f8a0c3998c73eef (ran: bundle exec rspec spec/requests/embedded_javascripts_caching_spec.rb spec/controllers/embedded_javascripts_controller_spec.rb and rubocop; saw: 11 examples, 0 failures, no offenses)

AI-Model: claude-opus-5-5
AI-Provider: Anthropic
AI-Prompt: Make the widget loader scripts cookie-free so the CDN
 caches them (gumroad-private#6458).

