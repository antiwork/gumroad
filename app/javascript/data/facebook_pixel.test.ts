// @vitest-environment happy-dom
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { trackProductEvent } from "./facebook_pixel";

const config = {
  id: "seller-1",
  googleAnalyticsId: null,
  facebookPixelId: "1234567890",
  tiktokPixelId: null,
  trackFreeSales: false,
};

const purchase = {
  action: "purchased" as const,
  permalink: "demo",
  purchase_external_id: "purchase-external-id",
  seller_id: "seller-1",
  product_name: "Demo",
  value: 2000,
  valueIsSingleUnit: false,
  currency: "usd",
  quantity: 1,
  tax: "0",
};

describe("trackProductEvent", () => {
  let fbq: ReturnType<typeof vi.fn>;

  beforeEach(() => {
    document.head.innerHTML = '<meta property="gr:fb_pixel:enabled" content="true">';
    fbq = vi.fn();
    vi.stubGlobal("fbq", fbq);
  });

  afterEach(() => {
    vi.unstubAllGlobals();
    document.head.innerHTML = "";
  });

  it("sends the purchase's external ID as the event ID of the Purchase event", () => {
    trackProductEvent(config, purchase);

    expect(fbq).toHaveBeenCalledExactlyOnceWith(
      "trackSingle",
      "1234567890",
      "Purchase",
      { content_ids: ["demo"], content_type: "product", value: 20, currency: "usd" },
      { eventID: "purchase-external-id" },
    );
  });

  it("sends a free sale only when the seller tracks free sales", () => {
    trackProductEvent(config, { ...purchase, value: 0 });
    expect(fbq).not.toHaveBeenCalled();

    trackProductEvent({ ...config, trackFreeSales: true }, { ...purchase, value: 0 });
    expect(fbq).toHaveBeenCalledTimes(1);
  });

  it("sends no event ID with the other events", () => {
    trackProductEvent(config, { action: "viewed", permalink: "demo", product_name: "Demo" });
    trackProductEvent(config, { action: "iwantthis", permalink: "demo", product_name: "Demo" });

    expect(fbq.mock.calls).toEqual([
      ["trackSingle", "1234567890", "ViewContent", { content_ids: ["demo"], content_type: "product" }],
      ["trackSingle", "1234567890", "InitiateCheckout", { content_ids: ["demo"], content_type: "product" }],
    ]);
  });

  it("sends value and currency with InitiateCheckout when the event carries a price", () => {
    trackProductEvent(config, {
      action: "iwantthis",
      permalink: "demo",
      product_name: "Demo",
      value: 26,
      currency: "USD",
    });

    expect(fbq).toHaveBeenCalledExactlyOnceWith("trackSingle", "1234567890", "InitiateCheckout", {
      content_ids: ["demo"],
      content_type: "product",
      value: 26,
      currency: "USD",
    });
  });

  it("sends only AddToCart on the buy click when enabled for the seller", () => {
    const enabled = { ...config, facebookAddToCart: true };
    trackProductEvent(enabled, { action: "viewed", permalink: "demo", product_name: "Demo" });
    trackProductEvent(enabled, {
      action: "iwantthis",
      permalink: "demo",
      product_name: "Demo",
      value: 26,
      currency: "USD",
    });

    const payload = { content_ids: ["demo"], content_type: "product", value: 26, currency: "USD" };
    expect(fbq.mock.calls).toEqual([
      ["trackSingle", "1234567890", "ViewContent", { content_ids: ["demo"], content_type: "product" }],
      ["trackSingle", "1234567890", "AddToCart", payload],
    ]);
  });

  describe("at checkout", () => {
    const beginCheckout = {
      action: "begin_checkout" as const,
      seller_id: "seller-1",
      price: 25,
      products: [
        { permalink: "demo", name: "Demo", quantity: 2, price: 10 },
        { permalink: "other", name: "Other", quantity: 1, price: 5 },
      ],
    };

    it("sends one InitiateCheckout for the seller's products when enabled for the seller", () => {
      trackProductEvent({ ...config, facebookAddToCart: true }, beginCheckout);

      expect(fbq).toHaveBeenCalledExactlyOnceWith("trackSingle", "1234567890", "InitiateCheckout", {
        content_ids: ["demo", "other"],
        content_type: "product",
        contents: [
          { id: "demo", quantity: 2 },
          { id: "other", quantity: 1 },
        ],
        num_items: 3,
        value: 25,
        currency: "USD",
      });
    });

    it("sends nothing when not enabled, because the buy click already sent InitiateCheckout", () => {
      trackProductEvent(config, beginCheckout);

      expect(fbq).not.toHaveBeenCalled();
    });
  });
});
