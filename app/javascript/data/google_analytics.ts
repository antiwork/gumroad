import loadGoogleAnalyticsScript from "$vendor/google_analytics_4";

import { AnalyticsConfig, ProductAnalyticsEvent, ProductEventsTitles } from "$app/utils/user_analytics";

export type GoogleAnalyticsConfig = {
  googleAnalyticsId: string | null;
};

// Address the seller's own measurement ID, not the "seller<id>" tag group. gtag
// delivers the first group-addressed event (page_view) but silently drops the
// ones after it (view_item, add_to_cart, begin_checkout, purchase) for real GA4
// properties, while a measurement-ID target transports them. The ID also keeps
// events scoped to this seller's tag: a missing ID must never become an
// untargeted event, which gtag would broadcast to every configured tag,
// including Gumroad's own.
function logSellerEvent(config: AnalyticsConfig, eventName: string, payload: Record<string, unknown>) {
  if (!config.googleAnalyticsId) return;
  gtag("event", eventName, { ...payload, send_to: config.googleAnalyticsId });
}

function logGumroadEvent(eventName: string, payload: Record<string, unknown>) {
  gtag("event", eventName, { ...payload, send_to: "gumroad" });
}

function shouldTrack() {
  return document.querySelector('meta[property="gr:google_analytics:enabled"]')?.getAttribute("content") === "true";
}

// Query parameters that carry secrets. If these reach an analytics
// provider, anyone with access to the analytics property (or a network
// intercept of the collect request) can read a live credential — e.g. a
// password reset link (gumroad-private#1260, external security report).
const SENSITIVE_QUERY_PARAMS = [
  "reset_password_token",
  "confirmation_token",
  "invitation_token",
  "unlock_token",
  // The mobile app opens web pages with its sign-in in the URL.
  "access_token",
  "mobile_token",
  // A seller's own site opens a buyer's membership page with this.
  "manage_session",
];

// The emailed link to a membership page. On other pages "token" can be a parameter
// of the seller, which the checkout passes on, so it is no secret there.
const MEMBERSHIP_PAGE = /^\/subscriptions\/[^/]+\/manage$/u;

const secretParams = ({ pathname }: URL) =>
  MEMBERSHIP_PAGE.test(pathname) ? [...SENSITIVE_QUERY_PARAMS, "token"] : SENSITIVE_QUERY_PARAMS;

// GA4 auto-collects the full browser URL as page_location unless we override
// it. This builds the URL GA should see instead: the real URL with any
// secret-bearing query parameters removed (the parameter is dropped entirely,
// not blanked, so the value can never appear in the collect request).
export function sanitizedPageLocation(url: string = window.location.href): string {
  try {
    const parsed = new URL(url);
    // Re-serializing the query rewrites harmless URLs too (?q=a%20b becomes ?q=a+b,
    // ?foo becomes ?foo=). Only a URL that held a secret may change.
    let changed = false;
    for (const param of secretParams(parsed)) {
      if (!parsed.searchParams.has(param)) continue;
      parsed.searchParams.delete(param);
      changed = true;
    }
    // A redirect can carry the secret URL inside another parameter, e.g.
    // /login?next=/users/forgot_password/edit%3Freset_password_token%3D... Clean
    // such a value as a URL too; drop it when it is not one.
    for (const [name, value] of Array.from(parsed.searchParams.entries())) {
      if (!SENSITIVE_QUERY_PARAMS.some((param) => value.includes(param))) continue;
      const nested = new URL(sanitizedPageLocation(new URL(value, parsed).href));
      changed = true;
      if (SENSITIVE_QUERY_PARAMS.some((param) => nested.href.includes(param))) parsed.searchParams.delete(name);
      else
        parsed.searchParams.set(
          name,
          /^([a-z][a-z0-9+.-]*:|\/\/)/iu.test(value) ? nested.href : nested.pathname + nested.search + nested.hash,
        );
    }
    return changed ? parsed.toString() : url;
  } catch {
    // An unparseable URL shouldn't break analytics init; send nothing rather
    // than risk forwarding a token we failed to strip.
    return "";
  }
}

// GA4 also auto-collects document.referrer as page_referrer. After a
// same-origin navigation away from (say) the password reset page, the
// referrer still carries the full token-bearing URL, so it needs the same
// stripping as page_location — otherwise the secret reaches Google
// Analytics anyway via the referrer field (gumroad-private#1260).
// An empty referrer stays empty (GA treats "" as no referrer); an
// unparseable one is dropped entirely rather than forwarded unstripped.
export function sanitizedPageReferrer(referrer: string = document.referrer): string {
  if (referrer === "") return "";
  return sanitizedPageLocation(referrer);
}

// Same stripping for the relative "page" values we attach to seller/Gumroad
// events (pathname + search).
export function sanitizedPagePath(): string {
  const location = sanitizedPageLocation();
  if (location === "") return window.location.pathname;
  const parsed = new URL(location);
  return parsed.pathname + parsed.search;
}

// Some GA4 properties report their first page_view from the browser's own URL
// and referrer and ignore the page_location / page_referrer config values (the
// later view_item and scroll events do honor them). So when either carries a
// secret, change what the browser reports before the tag is configured: replace
// the address-bar URL (same page, no navigation, no reload) and shadow
// document.referrer. Nothing changes for URLs and referrers without a secret.
// Do not restore the old values later: a history change makes the tag send an
// extra page_view.
// Fails closed: returns false when the address bar or the referrer could not be
// cleaned. The caller must then not load or configure the tag on this page,
// because the tag would read the secret from the browser and ignore any
// page_location / page_referrer override.
function hideSecretsFromTag(): boolean {
  const location = sanitizedPageLocation();
  if (location === "") return false;
  if (location !== window.location.href) {
    try {
      window.history.replaceState(window.history.state, "", location);
    } catch {
      return false;
    }
    if (window.location.href !== location) return false;
  }
  const referrer = sanitizedPageReferrer();
  if (referrer !== document.referrer) {
    try {
      Object.defineProperty(document, "referrer", { configurable: true, get: () => referrer });
    } catch {
      return false;
    }
    if (document.referrer !== referrer) return false;
  }
  return true;
}

// Entry scripts run in no fixed order. Inertia's entry must see the cleaned
// address bar before it reads its first page, whether or not the base entry
// (which starts the tags) ran first. Same work as the tags do, only when they
// will run, and safe to repeat: a clean URL and a shadowed referrer stay as they
// are. The result is not needed here: a failed cleanup fails again in the tag
// start, which then does not run.
export function cleanAddressBarForTag() {
  if (shouldTrack()) hideSecretsFromTag();
}

export function trackProductEvent(config: AnalyticsConfig | undefined, data: ProductAnalyticsEvent) {
  if (!shouldTrack() || typeof gtag === "undefined") return;

  const page = sanitizedPagePath();
  const payload = { page, title: ProductEventsTitles[data.action] };

  switch (data.action) {
    case "viewed":
      if (!config) return;
      // No explicit page_view: the seller's tag config already reports one for
      // this page load (see startTrackingForSeller), so a second would count
      // every product view twice.
      logSellerEvent(config, "view_item", {
        ...payload,
        items: [{ item_id: data.permalink, item_name: data.product_name }],
      });
      break;
    case "iwantthis":
      if (!config) return;
      payload.page += `?${data.action}`;
      logSellerEvent(config, "page_view", payload);
      logSellerEvent(config, "add_to_cart", {
        ...payload,
        items: [{ item_id: data.permalink, item_name: data.product_name }],
      });
      break;
    case "begin_checkout":
      if (!config) return;
      logSellerEvent(config, "page_view", payload);
      logSellerEvent(config, "begin_checkout", {
        ...payload,
        currency: "USD",
        value: data.price,
        items: data.products.map((product) => ({
          item_id: product.permalink,
          item_name: product.name,
          quantity: product.quantity,
          price: product.price,
        })),
      });
      break;
    case "purchased": {
      const value = data.value / (data.valueIsSingleUnit ? 1 : 100);
      payload.page += `?${data.action}`;
      const purchasePayload = {
        ...payload,
        items: [{ item_id: data.permalink, price: value, item_name: data.product_name, quantity: data.quantity }],
        transaction_id: data.purchase_external_id,
        affiliation: "Gumroad",
        tax: data.tax,
        currency: data.currency,
        value,
        ...(data.buyer_currency_display
          ? {
              buyer_currency_shown: data.buyer_currency_display.buyer_currency_shown,
              product_currency: data.buyer_currency_display.product_currency,
              display_mode: data.buyer_currency_display.display_mode,
            }
          : {}),
        // Buyer-currency dimension for sales charged in the buyer's own currency. `currency`
        // and `value` above remain the canonical amounts, so existing revenue reports keep
        // working; these are what the buyer's card was actually charged. Omitted for
        // canonical-USD sales so their event payload is unchanged.
        ...(data.buyer_presentment_currency
          ? {
              buyer_presentment_currency: data.buyer_presentment_currency,
              buyer_presentment_value: data.buyer_presentment_value,
            }
          : {}),
      };

      if (config) logSellerEvent(config, "page_view", payload);
      if (config && (config.trackFreeSales || data.value !== 0)) {
        logSellerEvent(config, "purchase", purchasePayload);
      }

      logGumroadEvent("purchase", purchasePayload);
      logGumroadEvent("made_sale", {
        ...purchasePayload,
        user_properties: { user_id: data.seller_id },
      });
      break;
    }
    case "buyer_currency_display_viewed":
      logGumroadEvent("buyer_currency_display_view", {
        ...payload,
        product_id: data.product_id,
        buyer_currency_shown: data.buyer_currency_shown,
        product_currency: data.product_currency,
        buyer_local_price_cents: data.buyer_local_price_cents,
        rate: data.rate,
        display_mode: data.display_mode,
      });
      break;
  }
}

export function startTrackingForSeller(data: AnalyticsConfig) {
  if (!shouldTrack() || !data.googleAnalyticsId) return;
  if (!hideSecretsFromTag()) return;
  if (typeof gtag === "undefined") loadGoogleAnalyticsScript();

  // Custom landing / mobile tracking never call startTrackingForGumroad, so this
  // path has to issue the gtag("js") bootstrap itself or seller events stay queued.
  gtag("js", new Date());
  // The tag reports the load-time page_view itself, so no explicit one is sent.
  // Do not set send_page_view: false. A property that honors it would then get
  // no page_view, while a property that ignores it reports one anyway.
  gtag("config", data.googleAnalyticsId, {
    groups: `seller${data.id}`,
    cookie_flags: "SameSite=None; Secure",
    // Never let GA auto-collect a URL that could carry a secret token
    // (gumroad-private#1260). The referrer needs the same treatment: after a
    // same-origin navigation from the reset page, document.referrer still
    // holds the token-bearing URL.
    page_location: sanitizedPageLocation(),
    page_referrer: sanitizedPageReferrer(),
  });
}

export function trackHelpVideoEvent(
  eventName: "video_start" | "video_progress" | "video_complete",
  data: { videoId: string; title: string; url: string; percent?: number },
) {
  if (!shouldTrack() || typeof gtag === "undefined") return;

  logGumroadEvent(eventName, {
    video_title: data.title,
    video_url: data.url,
    video_provider: "gumroad",
    video_id: data.videoId,
    ...(data.percent == null ? {} : { video_percent: data.percent }),
  });
}

export function startTrackingForGumroad() {
  if (!shouldTrack()) return;
  if (!hideSecretsFromTag()) return;
  if (typeof gtag === "undefined") loadGoogleAnalyticsScript();

  const isLoggedIn = document.querySelector('meta[property="gr:logged_in_user:id"]')?.getAttribute("content") !== "";
  gtag("js", new Date());
  gtag("config", "G-6LJN6D94N6", {
    groups: "gumroad",
    cookie_flags: "SameSite=None; Secure",
    dimension1: isLoggedIn ? "Logged in" : "Not logged in",
    // Override GA4's automatic page_location so secret-bearing query params
    // (e.g. reset_password_token on the password reset page) are never sent
    // to Google Analytics (gumroad-private#1260). The referrer gets the same
    // treatment: after a same-origin navigation from the reset page,
    // document.referrer still holds the token-bearing URL.
    page_location: sanitizedPageLocation(),
    page_referrer: sanitizedPageReferrer(),
  });
}
