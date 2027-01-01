import React from "react";

import CodeSnippet from "$app/components/ui/CodeSnippet";

import { ApiEndpoint } from "../ApiEndpoint";
import { ApiParameter, ApiParameters } from "../ApiParameters";
import { ApiResponseFields, renderFields } from "../ApiResponseFields";
import { USER_FIELDS } from "../responseFieldDefinitions";

export const GetUser = () => (
  <ApiEndpoint method="get" path="/user" description="Retrieve the user's data.">
    <ApiResponseFields>
      {renderFields([
        { name: "success", type: "boolean", description: "Whether the request succeeded" },
        { name: "user", type: "object", description: "The user object", children: USER_FIELDS },
      ])}
    </ApiResponseFields>
    <CodeSnippet caption="cURL example">
      {`curl https://api.gumroad.com/v2/user \\
  -d "access_token=ACCESS_TOKEN" \\
  -X GET`}
    </CodeSnippet>
    <CodeSnippet caption="Gumroad CLI">gumroad user</CodeSnippet>
    <CodeSnippet caption="Example response:">
      {`{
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
}`}
    </CodeSnippet>
  </ApiEndpoint>
);

export const UpdateUser = () => (
  <ApiEndpoint
    method="put"
    path="/user"
    description={
      <>
        <p>
          Update the user's profile details and how their storefront appears in search results and link previews.
          Requires the <code>edit_profile</code> scope and a confirmed email address. Parameters you leave out are not
          changed.
        </p>
        <p>
          The share image replaces the generated subscribe card (or the profile picture, for a seller without one) in
          link previews of the storefront and its pages. It doesn't change any product's images. Upload a JPG or PNG of
          up to 5 MB: reserve it with <code>POST /v2/direct_uploads</code> passing <code>purpose=media</code>, upload
          the bytes to the URL it returns with every header from <code>direct_upload.headers</code>, then pass the
          returned signed ID here. The image is served as uploaded. The recommended size is 1024x536px (1.91:1). Apps
          that show link previews may crop it, some to a square, so keep important content in the center.
        </p>
      </>
    }
  >
    <ApiParameters>
      <ApiParameter name="name" description="(optional) - The user's display name" />
      <ApiParameter name="bio" description="(optional) - The user's bio" />
      <ApiParameter
        name="seo_title"
        description="(optional) - The storefront's title in search results, up to 70 characters; null or an empty string uses the default"
      />
      <ApiParameter
        name="seo_description"
        description="(optional) - The storefront's description in search results, up to 320 characters; null or an empty string uses the default"
      />
      <ApiParameter
        name="share_image_signed_blob_id"
        description="(optional) - A signed blob ID from a POST /v2/direct_uploads reservation made by this account, which hasn't been used anywhere else yet; null or an empty string removes the share image"
      />
    </ApiParameters>
    <ApiResponseFields>
      {renderFields([
        { name: "success", type: "boolean", description: "Whether the request succeeded" },
        { name: "user", type: "object", description: "The updated user object", children: USER_FIELDS },
      ])}
    </ApiResponseFields>
    <CodeSnippet caption="cURL example">
      {`curl https://api.gumroad.com/v2/user \\
  -X PUT \\
  -H "Authorization: Bearer ACCESS_TOKEN" \\
  -H "Content-Type: application/json" \\
  -d '{"seo_title":"Hand-lettered posters","share_image_signed_blob_id":"SIGNED_BLOB_ID"}'`}
    </CodeSnippet>
  </ApiEndpoint>
);

const ProfileCustomHtmlDocumentation = () => (
  <div id="profile-custom-html" className="grid gap-4">
    <h4>Custom HTML profile page</h4>
    <p>
      You can give your public profile at <code>/:username</code> a custom HTML landing page, stored in the profile's{" "}
      <code>custom_html</code> field. While it's set, visitors see it instead of the default profile sections.
      Authenticate with a Bearer token that has the <code>edit_profile</code> scope (the <code>view_profile</code> scope
      is enough to read it). This is the same sanitized, sandboxed rendering as a{" "}
      <a href="#custom-html">product landing page</a>, scoped to your profile.
    </p>
    <ul>
      <li>
        <code>GET /v2/user/custom_html</code> returns the current <code>custom_html</code>, a <code>rendered_html</code>{" "}
        starting point (the published HTML, or a render of the default storefront when none is set — pull it, edit,
        preview, and push back), a <code>has_landing_page</code> flag, and your public <code>profile_url</code>.
      </li>
      <li>
        <code>PUT /v2/user/custom_html</code> sets it; send <code>null</code> or an empty string to clear it and fall
        back to the default profile.
      </li>
      <li>
        <code>POST /v2/user/preview_custom_html</code> returns the sanitized HTML and a sanitization report without
        saving — use it to iterate before you publish.
      </li>
      <li>
        Both <code>PUT</code> and preview return a <code>sanitization_report</code> listing what was stripped.
      </li>
      <li>
        A successful <code>PUT</code> also returns <code>previous_custom_html</code> (the prior value, for one-step
        rollback) and your <code>profile_url</code>.
      </li>
      <li>Only the latest version is stored — there's no history, so keep your source under version control.</li>
      <li>The HTML is capped at 500,000 characters.</li>
      <li>
        Rate limits per token: 30 <code>PUT</code>s/min, 60 previews/min.
      </li>
    </ul>
    <p>
      Your HTML is sanitized — disallowed tags and attributes are stripped — then served inside a sandboxed iframe (
      <code>sandbox=&quot;allow-scripts allow-forms allow-popups allow-popups-to-escape-sandbox&quot;</code>
      ). It can run inline JavaScript, load scripts from the Tailwind, jsDelivr, and unpkg CDNs, load fonts from Google
      Fonts and Bunny Fonts, and open links in a new tab. It can't read your Gumroad cookies or session (it runs on an
      opaque origin), touch the parent page, or make <code>fetch</code>/<code>XHR</code>/WebSocket requests (
      <code>connect-src 'none'</code>). Images and media may only load from Gumroad. It also can't download files: the
      sandbox omits <code>allow-downloads</code>, so a link to a PDF, zip, or similar is cancelled silently with no
      error — the link simply looks dead, and <code>target=&quot;_blank&quot;</code> does not work around it. Deliver
      the file as product content and link to the product instead.
    </p>
    <h5>Live values</h5>
    <p>Mark elements with data attributes that Gumroad fills in server-side so the page always shows current values:</p>
    <ul>
      <li>
        <code>data-gumroad-field="name"</code> — replaced with your profile name (HTML-escaped).
      </li>
      <li>
        <code>data-gumroad-field="bio"</code> — replaced with your profile bio (HTML-escaped).
      </li>
      <li>
        <code>data-gumroad-field="price"</code> together with <code>data-gumroad-product="&lt;permalink&gt;"</code> —
        replaced with that product's current price, converted to the visitor's own currency when Gumroad can localize
        your checkout (the amount charged may still be in US dollars), otherwise your own currency. Use{" "}
        <code>data-gumroad-field="currency"</code> the same way for the three-letter code that price is in (rendered
        uppercase, e.g. <code>EUR</code>), and <code>data-gumroad-field="original-price"</code> for the pre-discount
        amount — filled only while a default offer code discounts the product, so leave that element empty and it stays
        empty outside a sale. Add <code>data-gumroad-option="&lt;variant name&gt;"</code> to any of these three to show
        one variant's, version's or tier's values instead. The permalink is the last path segment of the product's URL.
        An unrecognized permalink or variant name leaves the element's own text alone, so write your set price inside it
        as a fallback.
      </li>
    </ul>
    <p>
      Every visitor's request is priced afresh, so these never go stale after a price edit and never show one visitor's
      currency to another. The same values are also served as a{" "}
      <code>&lt;script type="application/json" id="gumroad-prices"&gt;</code> blob keyed by permalink — each entry has{" "}
      <code>price</code>, <code>price_cents</code>, <code>currency_code</code> (lowercase) and <code>localized</code>,
      plus <code>original_price</code> and <code>original_price_cents</code> while a default offer code discounts the
      product — for pages that build their cards in JavaScript rather than marking up each price. A product with
      variants, versions or tiers also has an <code>options</code> array, in the product's own order, whose items carry
      the variant's <code>id</code> and <code>name</code> plus those same price keys. For pay-what-you-want products,{" "}
      <code>price_cents</code> is the minimum. These are the prices checkout honors — your default offer code applied,
      memberships quoted at their default recurrence — while the <code>price</code> in <code>gumroad-data</code> is your
      raw set price, so prefer these whenever you display one. They're included only when your page references them: use
      a <code>data-gumroad-product</code> attribute or the literal id <code>gumroad-prices</code> in your HTML. Both
      cover the same products as <code>gumroad-data</code> — your newest 100 — so on a larger catalogue, keep price
      markup to products that appear there. Both are specific to your profile page; your slug pages are served without
      them.
    </p>
    <p>
      Unlike a product landing page, a profile has no native checkout, so there are no buy buttons —{" "}
      <code>data-gumroad-action="buy"</code> and the <code>gumroad:checkout</code> bridge don't apply. Link to your
      products or profile sections instead.
    </p>
    <h5>Values that last between visits</h5>
    <p>
      The page runs on an opaque origin, so what its script puts in <code>localStorage</code>,{" "}
      <code>sessionStorage</code> or a cookie is gone on the next load. To remember something small about a visitor,
      such as a popup they closed or the language they picked, use <code>window.gumroadStorage</code>. It keeps the
      value in the visitor's browser, for your profile page only.
    </p>
    <CodeSnippet caption="Show a popup once per visitor">
      {`<div id="popup" hidden>Join my newsletter</div>
<script>
  (async () => {
    if (await window.gumroadStorage?.getItem("popup-seen")) return;
    document.getElementById("popup").hidden = false;
    await window.gumroadStorage?.setItem("popup-seen", "yes");
  })();
</script>`}
    </CodeSnippet>
    <ul>
      <li>
        <code>getItem(key)</code>, <code>setItem(key, value)</code> and <code>removeItem(key)</code> each return a
        promise. <code>getItem</code> resolves with the saved text, or <code>null</code> when there is none. The other
        two resolve with <code>true</code> when they worked and <code>false</code> when they didn't.
      </li>
      <li>
        A key is 1 to 64 letters, numbers, dots, dashes or underscores. A value is text of up to 1,024 characters. Each
        visitor's browser keeps up to 32 keys for your page.
      </li>
      <li>
        Gumroad adds <code>gumroadStorage</code> when your HTML contains that name, so call it from a script in the HTML
        itself, not only from a file that a script loads.
      </li>
      <li>
        Values are saved on your published profile page. Previews save nothing, and product landing pages and your slug
        pages don't have <code>gumroadStorage</code>, which is why the example writes <code>?.</code> after it.
      </li>
      <li>
        Your custom domain and your <code>gumroad.com</code> subdomain each keep their own values.
      </li>
    </ul>
    <h5>Your catalogue as JSON</h5>
    <p>
      Your profile page is served with a <code>&lt;script type="application/json" id="gumroad-data"&gt;</code> blob
      carrying your products, posts and the names of the pages on your profile, so the page can render its own cards
      instead of hardcoding them. Read it with{" "}
      <code>JSON.parse(document.getElementById("gumroad-data").textContent)</code>. The page's{" "}
      <code>connect-src 'none'</code> policy means this blob is the only catalogue source available to it — it can't
      fetch one.
    </p>
    <p>
      Only the profile page gets it. Product landing pages and your slug pages are served without the element, so guard
      the lookup (<code>const el = document.getElementById("gumroad-data")</code>) if you share one script across pages
      — reading <code>.textContent</code> off a missing element throws and leaves the page blank.
    </p>
    <p>
      Each entry in <code>products</code> has:
    </p>
    <ul>
      <li>
        <code>name</code>, <code>url</code>, <code>description</code> (plain text, truncated to 200 characters) and{" "}
        <code>native_type</code>.
      </li>
      <li>
        <code>url</code> is absolute and already on the host visitors should stay on: your custom domain when that exact
        hostname points at Gumroad and has a certificate, otherwise your <code>gumroad.com</code> subdomain, which
        serves the same product. Because a certificate covering <code>example.com</code> may not cover{" "}
        <code>www.example.com</code>, the counterpart of your domain isn't assumed to work. Use these URLs as given
        rather than rebuilding them from a name or a permalink.
      </li>
      <li>
        <code>price</code> — the price you set, formatted in the product's own currency, e.g. <code>$14</code> or{" "}
        <code>$0+</code>. This blob is cached per seller rather than per visitor, so the figure is identical for every
        visitor and is not converted to their local currency. To display a price, prefer the <code>gumroad-prices</code>{" "}
        blob or <code>data-gumroad-field=&quot;price&quot;</code> described above: those are priced per request in the
        visitor's currency, with your default offer code applied.
      </li>
      <li>
        <code>thumbnail_url</code> and <code>cover_url</code> — either or both may be null, so fall back from one to the
        other and render a text-only card when neither is set.
      </li>
    </ul>
    <p>
      <code>posts</code> entries carry <code>name</code>, <code>url</code> (built on the same host as product URLs) and{" "}
      <code>published_at</code>, and <code>pages</code> entries carry a <code>name</code> — the pages of your profile,
      the ones visitors switch between, not the sections inside them. At most 100 products and 100 posts are included;{" "}
      <code>products_total</code> and <code>posts_total</code> give the true counts, so a page can say "showing 100 of
      114" rather than implying the catalogue is complete.
    </p>
    <p>
      The blob is cached per seller and rebuilt when a product, a post or your page layout changes — including a price
      edit, whether you change the base price or a version's. Editing what's inside a section doesn't rebuild it, since
      no section content is carried here.
    </p>
    <CodeSnippet caption="cURL example">
      {`curl https://api.gumroad.com/v2/user/custom_html \\
  -X PUT \\
  -H "Authorization: Bearer <user_api_token>" \\
  -H "Content-Type: application/json" \\
  -d '{"custom_html":"<main><h1 data-gumroad-field=\\"name\\"></h1></main>"}'`}
    </CodeSnippet>
    <CodeSnippet caption="Gumroad CLI">
      {`gumroad user page preview ./landing.html
gumroad user page publish ./landing.html`}
    </CodeSnippet>
  </div>
);

export const GetUserCustomHtml = () => (
  <ApiEndpoint method="get" path="/user/custom_html" description="Retrieve your profile's custom HTML landing page.">
    <ProfileCustomHtmlDocumentation />
    <ApiResponseFields>
      {renderFields([
        { name: "success", type: "boolean", description: "Whether the request succeeded" },
        { name: "custom_html", type: "string", description: "The published profile HTML, or null if none is set" },
        {
          name: "rendered_html",
          type: "string",
          description:
            "A standalone HTML render of the profile as it serves today — the published custom HTML, or a faithful render of the default storefront when none is set. Pull this as the starting point for going custom.",
        },
        { name: "has_landing_page", type: "boolean", description: "Whether a custom profile page is currently set" },
        { name: "profile_url", type: "string", description: "Your public profile URL" },
      ])}
    </ApiResponseFields>
    <CodeSnippet caption="cURL example">
      {`curl https://api.gumroad.com/v2/user/custom_html \\
  -d "access_token=ACCESS_TOKEN" \\
  -X GET`}
    </CodeSnippet>
    <CodeSnippet caption="Gumroad CLI">gumroad user page url</CodeSnippet>
    <CodeSnippet caption="Example response:">
      {`{
  "success": true,
  "custom_html": "<main><h1>Moonwalk Records</h1></main>",
  "rendered_html": "<main><h1>Moonwalk Records</h1></main>",
  "has_landing_page": true,
  "profile_url": "https://sailorjohn.gumroad.com"
}`}
    </CodeSnippet>
  </ApiEndpoint>
);

export const UpdateUserCustomHtml = () => (
  <ApiEndpoint
    method="put"
    path="/user/custom_html"
    description="Publish or clear your profile's custom HTML landing page."
  >
    <ApiParameters>
      <ApiParameter
        name="custom_html"
        description="(required) the profile landing page HTML; null or an empty string clears it"
      />
    </ApiParameters>
    <ApiResponseFields>
      {renderFields([
        { name: "success", type: "boolean", description: "Whether the request succeeded" },
        { name: "custom_html", type: "string", description: "The sanitized HTML that was stored, or null if cleared" },
        {
          name: "previous_custom_html",
          type: "string",
          description: "The value before this write, for one-step rollback (null if there was none)",
        },
        { name: "profile_url", type: "string", description: "Your public profile URL" },
        {
          name: "sanitization_report",
          type: "object",
          description: "What the sanitizer removed (removed_tags, removed_attributes, total_removed, truncated)",
        },
      ])}
    </ApiResponseFields>
    <CodeSnippet caption="cURL example">
      {`curl https://api.gumroad.com/v2/user/custom_html \\
  -X PUT \\
  -H "Authorization: Bearer ACCESS_TOKEN" \\
  -H "Content-Type: application/json" \\
  -d '{"custom_html":"<main><h1>My profile</h1></main>"}'`}
    </CodeSnippet>
    <CodeSnippet caption="Gumroad CLI">gumroad user page publish ./landing.html</CodeSnippet>
    <CodeSnippet caption="Example response:">
      {`{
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
}`}
    </CodeSnippet>
  </ApiEndpoint>
);

export const PreviewUserCustomHtml = () => (
  <ApiEndpoint
    method="post"
    path="/user/preview_custom_html"
    description="Sanitize profile HTML and return the result without saving."
  >
    <ApiParameters>
      <ApiParameter name="custom_html" description="(required) the HTML to sanitize" />
    </ApiParameters>
    <ApiResponseFields>
      {renderFields([
        { name: "success", type: "boolean", description: "Whether the request succeeded" },
        { name: "custom_html", type: "string", description: "The sanitized HTML (not saved)" },
        {
          name: "sanitization_report",
          type: "object",
          description: "What the sanitizer removed (removed_tags, removed_attributes, total_removed, truncated)",
        },
      ])}
    </ApiResponseFields>
    <CodeSnippet caption="cURL example">
      {`curl https://api.gumroad.com/v2/user/preview_custom_html \\
  -X POST \\
  -H "Authorization: Bearer ACCESS_TOKEN" \\
  -H "Content-Type: application/json" \\
  -d '{"custom_html":"<main><h1>My profile</h1></main>"}'`}
    </CodeSnippet>
    <CodeSnippet caption="Gumroad CLI">gumroad user page preview ./landing.html</CodeSnippet>
    <CodeSnippet caption="Example response:">
      {`{
  "success": true,
  "custom_html": "<main><h1>My profile</h1></main>",
  "sanitization_report": {
    "removed_tags": [],
    "removed_attributes": [],
    "total_removed": 0,
    "truncated": false
  }
}`}
    </CodeSnippet>
  </ApiEndpoint>
);
