import loadFacebookPixelScript from "$vendor/facebook_pixel";

import {
  AnalyticsConfig,
  BuyerCurrencyDisplayViewedEvent,
  GumroadEvents,
  ProductAnalyticsEvent,
} from "$app/utils/user_analytics";

export type FacebookPixelConfig = { facebookPixelId: string | null; facebookAddToCart?: boolean };

type FacebookProductAnalyticsEvent = Exclude<ProductAnalyticsEvent, BuyerCurrencyDisplayViewedEvent>;

const FacebookEvents: Record<Exclude<GumroadEvents, "buyer_currency_display_viewed">, string> = {
  viewed: "ViewContent",
  iwantthis: "AddToCart",
  begin_checkout: "InitiateCheckout",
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
  } else if (data.action === "begin_checkout") {
    // Without facebookAddToCart, the buy click already sent InitiateCheckout.
    if (!config.facebookAddToCart) return;
    fbq("trackSingle", config.facebookPixelId, FacebookEvents[data.action], {
      content_ids: data.products.map((product) => product.permalink),
      content_type: "product",
      contents: data.products.map((product) => ({ id: product.permalink, quantity: product.quantity })),
      num_items: data.products.reduce((sum, product) => sum + product.quantity, 0),
      value: data.price,
      currency: "USD",
    });
  } else {
    const event =
      data.action === "iwantthis" && !config.facebookAddToCart ? "InitiateCheckout" : FacebookEvents[data.action];
    const payload = {
      content_ids: [data.permalink],
      content_type: "product",
      ...(data.action === "iwantthis" && data.value !== undefined && data.currency
        ? { value: data.value, currency: data.currency }
        : {}),
    };
    fbq("trackSingle", config.facebookPixelId, event, payload);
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
