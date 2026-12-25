import loadFacebookPixelScript from "$vendor/facebook_pixel";

import {
  AnalyticsConfig,
  BeginCheckoutEvent,
  BuyerCurrencyDisplayViewedEvent,
  GumroadEvents,
  ProductAnalyticsEvent,
} from "$app/utils/user_analytics";

export type FacebookPixelConfig = { facebookPixelId: string | null; facebookAddToCart?: boolean };

type FacebookProductAnalyticsEvent = Exclude<
  ProductAnalyticsEvent,
  BeginCheckoutEvent | BuyerCurrencyDisplayViewedEvent
>;

// InitiateCheckout fires on the buy click, so begin_checkout is excluded to avoid sending it twice.
const FacebookEvents: Record<Exclude<GumroadEvents, "begin_checkout" | "buyer_currency_display_viewed">, string> = {
  viewed: "ViewContent",
  iwantthis: "InitiateCheckout",
  purchased: "Purchase",
};

const initializedPixels = new Set<string>();

function shouldTrack() {
  return document.querySelector('meta[property="gr:fb_pixel:enabled"]')?.getAttribute("content") === "true";
}

export function trackProductEvent(config: AnalyticsConfig, data: FacebookProductAnalyticsEvent) {
  if (!shouldTrack() || !config.facebookPixelId || typeof fbq === "undefined") return;

  if (data.action === "purchased") {
    if (config.trackFreeSales || data.value !== 0) {
      fbq(
        "trackSingle",
        config.facebookPixelId,
        FacebookEvents[data.action],
        {
          content_ids: [data.permalink],
          content_type: "product",
          value: data.value / (data.valueIsSingleUnit ? 1 : 100), // Value in main currency unit
          currency: data.currency,
        },
        { eventID: data.purchase_external_id },
      );
    }
  } else {
    const payload = {
      content_ids: [data.permalink],
      content_type: "product",
      ...(data.action === "iwantthis" && data.value !== undefined && data.currency
        ? { value: data.value, currency: data.currency }
        : {}),
    };
    fbq("trackSingle", config.facebookPixelId, FacebookEvents[data.action], payload);
    // Meta catalog ads need AddToCart. InitiateCheckout stays for ad sets that optimize on it.
    if (data.action === "iwantthis" && config.facebookAddToCart)
      fbq("trackSingle", config.facebookPixelId, "AddToCart", payload);
  }
}

// startTrackingForSeller only inits the pixel — on product pages the first
// event is ViewContent. A profile has no product, so it fires the standard
// PageView instead.
export function trackProfilePageView(config: AnalyticsConfig) {
  if (!shouldTrack() || !config.facebookPixelId || typeof fbq === "undefined") return;

  fbq("trackSingle", config.facebookPixelId, "PageView", {});
}

export function startTrackingForSeller(data: FacebookPixelConfig) {
  if (!shouldTrack() || !data.facebookPixelId || initializedPixels.has(data.facebookPixelId)) return;

  loadFacebookPixelScript();
  // @ts-expect-error - Facebook Pixel type definitions are incorrect
  fbq("dataProcessingOptions", ["LDU"], 0, 0);
  fbq("init", data.facebookPixelId);
  initializedPixels.add(data.facebookPixelId);
}
