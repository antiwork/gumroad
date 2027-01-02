# Gumroad API: User

### GET /user

Retrieve the user's data.

```
https://api.gumroad.com/v2/user
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **user** *(object)* — The user object
  - **bio** *(string | null)* — User's bio
  - **name** *(string)* — User's display name
  - **twitter_handle** *(string | null)* — User's Twitter handle
  - **id** *(string)* — Unique identifier for the user
  - **user_id** *(string)* — Alternate user ID, not currently used
  - **email** *(string)* — User's email address (available with the 'view_sales' scope)
  - **url** *(string)* — User's Gumroad profile URL
  - **profile_picture_url** *(string)* — URL of the user's profile picture
  - **share_image_url** *(string | null)* — URL of the seller's storefront share image, shown in link previews of their storefront and its pages. Null when unset, in which case previews use the generated subscribe card or the profile picture. Available with the 'view_profile', 'edit_profile' or 'account' scope.

cURL example:

```
curl https://api.gumroad.com/v2/user \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Gumroad CLI:

```
gumroad user
```

Example response:

```
{
  "success": true,
  "user": {
    "bio": "a sailor, a tailor",
    "name": "John Smith",
    "twitter_handle": null,
    "user_id": "G_-mnBf9b1j9A7a4ub4nFQ==",
    "email": "johnsmith@gumroad.com", # available with the 'view_sales' scope
    "url": "https://gumroad.com/sailorjohn", # only if username is set
    "profile_picture_url": "https://assets.gumroad.com/user/abc/avatar",
    "share_image_url": null # available with the 'view_profile', 'edit_profile' or 'account' scope
  }
}
```

### PUT /user

Update the user's profile details and how their storefront appears in search results and link previews. Requires the `edit_profile` scope and a confirmed email address. Parameters you leave out are not changed.

The share image replaces the generated subscribe card (or the profile picture, for a seller without one) in link previews of the storefront and its pages. It doesn't change any product's images. Upload a JPG or PNG of up to 5 MB: reserve it with `POST /v2/direct_uploads` passing `purpose=media`, upload the bytes to the URL it returns with every header from `direct_upload.headers`, then pass the returned signed ID here. The image is served as uploaded. The recommended size is 1024x536px (1.91:1). Apps that show link previews may crop it, some to a square, so keep important content in the center.

```
https://api.gumroad.com/v2/user
```

#### Parameters:

- **name** (optional) - The user's display name
- **bio** (optional) - The user's bio
- **seo_title** (optional) - The storefront's title in search results, up to 70 characters; null or an empty string uses the default
- **seo_description** (optional) - The storefront's description in search results, up to 320 characters; null or an empty string uses the default
- **share_image_signed_blob_id** (optional) - A signed blob ID from a POST /v2/direct_uploads reservation made by this account, which hasn't been used anywhere else yet; null or an empty string removes the share image

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **user** *(object)* — The updated user object
  - **bio** *(string | null)* — User's bio
  - **name** *(string)* — User's display name
  - **twitter_handle** *(string | null)* — User's Twitter handle
  - **id** *(string)* — Unique identifier for the user
  - **user_id** *(string)* — Alternate user ID, not currently used
  - **email** *(string)* — User's email address (available with the 'view_sales' scope)
  - **url** *(string)* — User's Gumroad profile URL
  - **profile_picture_url** *(string)* — URL of the user's profile picture
  - **share_image_url** *(string | null)* — URL of the seller's storefront share image, shown in link previews of their storefront and its pages. Null when unset, in which case previews use the generated subscribe card or the profile picture. Available with the 'view_profile', 'edit_profile' or 'account' scope.

cURL example:

```
curl https://api.gumroad.com/v2/user \
  -X PUT \
  -H "Authorization: Bearer ACCESS_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"seo_title":"Hand-lettered posters","share_image_signed_blob_id":"SIGNED_BLOB_ID"}'
```

### GET /user/custom_html

Retrieve your profile's custom HTML landing page.

```
https://api.gumroad.com/v2/user/custom_html
```

#### Custom HTML profile page

You can give your public profile at `/:username` a custom HTML landing page, stored in the profile's `custom_html` field. While it's set, visitors see it instead of the default profile sections. Authenticate with a Bearer token that has the `edit_profile` scope (the `view_profile` scope is enough to read it). This is the same sanitized, sandboxed rendering as a [product landing page](https://gumroad.com/api/products.md), scoped to your profile.

- `GET /v2/user/custom_html` returns the current `custom_html`, a `rendered_html` starting point (the published HTML, or a render of the default storefront when none is set — pull it, edit, preview, and push back), a `has_landing_page` flag, and your public `profile_url`.
- `PUT /v2/user/custom_html` sets it; send `null` or an empty string to clear it and fall back to the default profile.
- `POST /v2/user/preview_custom_html` returns the sanitized HTML and a sanitization report without saving — use it to iterate before you publish.
- Both `PUT` and preview return a `sanitization_report` listing what was stripped.
- A successful `PUT` also returns `previous_custom_html` (the prior value, for one-step rollback) and your `profile_url`.
- Only the latest version is stored — there's no history, so keep your source under version control.
- The HTML is capped at 500,000 characters.
- Rate limits per token: 30 `PUT`s/min, 60 previews/min.

Your HTML is sanitized — disallowed tags and attributes are stripped — then served inside a sandboxed iframe (`sandbox="allow-scripts allow-forms allow-popups allow-popups-to-escape-sandbox"`). It can run inline JavaScript, load scripts from the Tailwind, jsDelivr, and unpkg CDNs, load fonts from Google Fonts and Bunny Fonts, and open links in a new tab. It can't read your Gumroad cookies or session (it runs on an opaque origin), touch the parent page, or make `fetch`/`XHR`/WebSocket requests (`connect-src 'none'`). Images and media may only load from Gumroad. It also can't download files: the sandbox omits `allow-downloads`, so a link to a PDF, zip, or similar is cancelled silently with no error — the link simply looks dead, and `target="_blank"` does not work around it. Deliver the file as product content and link to the product instead.

##### Live values

Mark elements with data attributes that Gumroad fills in server-side so the page always shows current values:

- `data-gumroad-field="name"` — replaced with your profile name (HTML-escaped).
- `data-gumroad-field="bio"` — replaced with your profile bio (HTML-escaped).
- `data-gumroad-field="price"` together with `data-gumroad-product="<permalink>"` — replaced with that product's current price, converted to the visitor's own currency when Gumroad can localize your checkout (the amount charged may still be in US dollars), otherwise your own currency. Use `data-gumroad-field="currency"` the same way for the three-letter code that price is in (rendered uppercase, e.g. `EUR`), and `data-gumroad-field="original-price"` for the pre-discount amount — filled only while a default offer code discounts the product, so leave that element empty and it stays empty outside a sale. Add `data-gumroad-option="<variant name>"` to any of these three to show one variant's, version's or tier's values instead. The permalink is the last path segment of the product's URL. An unrecognized permalink or variant name leaves the element's own text alone, so write your set price inside it as a fallback.

Every visitor's request is priced afresh, so these never go stale after a price edit and never show one visitor's currency to another. The same values are also served as a `<script type="application/json" id="gumroad-prices">` blob keyed by permalink — each entry has `price`, `price_cents`, `currency_code` (lowercase) and `localized`, plus `original_price` and `original_price_cents` while a default offer code discounts the product — for pages that build their cards in JavaScript rather than marking up each price. A product with variants, versions or tiers also has an `options` array, in the product's own order, whose items carry the variant's `id` and `name` plus those same price keys. For pay-what-you-want products, `price_cents` is the minimum. These are the prices checkout honors — your default offer code applied, memberships quoted at their default recurrence — while the `price` in `gumroad-data` is your raw set price, so prefer these whenever you display one. They're included only when your page references them: use a `data-gumroad-product` attribute or the literal id `gumroad-prices` in your HTML. Both cover the same products as `gumroad-data` — your newest 100 — so on a larger catalogue, keep price markup to products that appear there. Both are specific to your profile page; your slug pages are served without them.

Unlike a product landing page, a profile has no native checkout, so there are no buy buttons — `data-gumroad-action="buy"` and the `gumroad:checkout` bridge don't apply. Link to your products or profile sections instead.

##### Values that last between visits

To remember something small about a visitor, such as a popup they closed or the language they picked, use `window.gumroadStorage`. It keeps the value in the visitor's browser, for your profile page only. Anything your script puts in `localStorage`, `sessionStorage` or a cookie is gone on the next load.

Show a popup once per visitor:

```
<div id="popup" hidden>Join my newsletter</div>
<script>
  (async () => {
    if (await window.gumroadStorage?.getItem("popup-seen")) return;
    document.getElementById("popup").hidden = false;
    await window.gumroadStorage?.setItem("popup-seen", "yes");
  })();
</script>
```

- `getItem(key)`, `setItem(key, value)` and `removeItem(key)` each return a promise. `getItem` resolves with the saved text, or `null` when there is none. The other two resolve with `true` when they worked and `false` when they didn't.
- A key is 1 to 64 letters, numbers, dots, dashes or underscores. A value is text of up to 1,024 characters. Each visitor's browser keeps up to 32 keys for your page.
- Call `gumroadStorage` from a script in your HTML, not only from a file it loads. Gumroad adds it only when your HTML contains that name.
- Saving works only on your published profile page, not in previews. Product landing pages and standalone pages don't have `gumroadStorage`. The `?.` in the example keeps your script running there.
- Your custom domain and your `gumroad.com` subdomain each keep their own values.

##### Your catalogue as JSON

Your profile page is served with a `<script type="application/json" id="gumroad-data">` blob carrying your products, posts and the names of the pages on your profile, so the page can render its own cards instead of hardcoding them. Read it with `JSON.parse(document.getElementById("gumroad-data").textContent)`. The page's `connect-src 'none'` policy means this blob is the only catalogue source available to it — it can't fetch one.

Only the profile page gets it. Product landing pages and your slug pages are served without the element, so guard the lookup (`const el = document.getElementById("gumroad-data")`) if you share one script across pages — reading `.textContent` off a missing element throws and leaves the page blank.

Each entry in `products` has:

- `name`, `url`, `description` (plain text, truncated to 200 characters) and `native_type`.
- `url` is absolute and already on the host visitors should stay on: your custom domain when that exact hostname points at Gumroad and has a certificate, otherwise your `gumroad.com` subdomain, which serves the same product. Because a certificate covering `example.com` may not cover `www.example.com`, the counterpart of your domain isn't assumed to work. Use these URLs as given rather than rebuilding them from a name or a permalink.
- `price` — the price you set, formatted in the product's own currency, e.g. `$14` or `$0+`. This blob is cached per seller rather than per visitor, so the figure is identical for every visitor and is not converted to their local currency. To display a price, prefer the `gumroad-prices` blob or `data-gumroad-field="price"` described above: those are priced per request in the visitor's currency, with your default offer code applied.
- `thumbnail_url` and `cover_url` — either or both may be null, so fall back from one to the other and render a text-only card when neither is set.

`posts` entries carry `name`, `url` (built on the same host as product URLs) and `published_at`, and `pages` entries carry a `name` — the pages of your profile, the ones visitors switch between, not the sections inside them. At most 100 products and 100 posts are included; `products_total` and `posts_total` give the true counts, so a page can say "showing 100 of 114" rather than implying the catalogue is complete.

The blob is cached per seller and rebuilt when a product, a post or your page layout changes — including a price edit, whether you change the base price or a version's. Editing what's inside a section doesn't rebuild it, since no section content is carried here.

cURL example:

```
curl https://api.gumroad.com/v2/user/custom_html \
  -X PUT \
  -H "Authorization: Bearer <user_api_token>" \
  -H "Content-Type: application/json" \
  -d '{"custom_html":"<main><h1 data-gumroad-field=\"name\"></h1></main>"}'
```

Gumroad CLI:

```
gumroad user page preview ./landing.html
gumroad user page publish ./landing.html
```

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **custom_html** *(string)* — The published profile HTML, or null if none is set
- **rendered_html** *(string)* — A standalone HTML render of the profile as it serves today — the published custom HTML, or a faithful render of the default storefront when none is set. Pull this as the starting point for going custom.
- **has_landing_page** *(boolean)* — Whether a custom profile page is currently set
- **profile_url** *(string)* — Your public profile URL

cURL example:

```
curl https://api.gumroad.com/v2/user/custom_html \
  -d "access_token=ACCESS_TOKEN" \
  -X GET
```

Gumroad CLI:

```
gumroad user page url
```

Example response:

```
{
  "success": true,
  "custom_html": "<main><h1>Moonwalk Records</h1></main>",
  "rendered_html": "<main><h1>Moonwalk Records</h1></main>",
  "has_landing_page": true,
  "profile_url": "https://sailorjohn.gumroad.com"
}
```

### PUT /user/custom_html

Publish or clear your profile's custom HTML landing page.

```
https://api.gumroad.com/v2/user/custom_html
```

#### Parameters:

- **custom_html** (required) the profile landing page HTML; null or an empty string clears it

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **custom_html** *(string)* — The sanitized HTML that was stored, or null if cleared
- **previous_custom_html** *(string)* — The value before this write, for one-step rollback (null if there was none)
- **profile_url** *(string)* — Your public profile URL
- **sanitization_report** *(object)* — What the sanitizer removed (removed_tags, removed_attributes, total_removed, truncated)

cURL example:

```
curl https://api.gumroad.com/v2/user/custom_html \
  -X PUT \
  -H "Authorization: Bearer ACCESS_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"custom_html":"<main><h1>My profile</h1></main>"}'
```

Gumroad CLI:

```
gumroad user page publish ./landing.html
```

Example response:

```
{
  "success": true,
  "custom_html": "<main><h1>My profile</h1></main>",
  "previous_custom_html": null,
  "profile_url": "https://sailorjohn.gumroad.com",
  "sanitization_report": {
    "removed_tags": [],
    "removed_attributes": [],
    "total_removed": 0,
    "truncated": false
  }
}
```

### POST /user/preview_custom_html

Sanitize profile HTML and return the result without saving.

```
https://api.gumroad.com/v2/user/preview_custom_html
```

#### Parameters:

- **custom_html** (required) the HTML to sanitize

#### Response fields

- **success** *(boolean)* — Whether the request succeeded
- **custom_html** *(string)* — The sanitized HTML (not saved)
- **sanitization_report** *(object)* — What the sanitizer removed (removed_tags, removed_attributes, total_removed, truncated)

cURL example:

```
curl https://api.gumroad.com/v2/user/preview_custom_html \
  -X POST \
  -H "Authorization: Bearer ACCESS_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"custom_html":"<main><h1>My profile</h1></main>"}'
```

Gumroad CLI:

```
gumroad user page preview ./landing.html
```

Example response:

```
{
  "success": true,
  "custom_html": "<main><h1>My profile</h1></main>",
  "sanitization_report": {
    "removed_tags": [],
    "removed_attributes": [],
    "total_removed": 0,
    "truncated": false
  }
}
```
