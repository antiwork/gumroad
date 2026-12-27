import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("$vendor/tiktok_pixel", () => ({ default: vi.fn() }));
vi.mock("$vendor/facebook_pixel", () => ({ default: vi.fn() }));
vi.mock("$vendor/google_analytics_4", () => ({ default: vi.fn() }));

const facebookTrack = vi.fn();
const tiktokTrack = vi.fn();
const googleTrack = vi.fn();

vi.mock("$app/data/facebook_pixel", () => ({
  trackProductEvent: (...args: unknown[]) => {
    facebookTrack(...args);
  },
  startTrackingForSeller: vi.fn(),
  trackProfilePageView: vi.fn(),
}));
vi.mock("$app/data/tiktok_pixel", () => ({
  trackProductEvent: (...args: unknown[]) => {
    tiktokTrack(...args);
  },
  startTrackingForSeller: vi.fn(),
}));
vi.mock("$app/data/google_analytics", () => ({
  trackProductEvent: (...args: unknown[]) => {
    googleTrack(...args);
  },
  startTrackingForSeller: vi.fn(),
}));

import { startTrackingForSeller, trackProductEvent } from "$app/utils/user_analytics";

const analytics = {
  google_analytics_id: "G-TEST",
  facebook_pixel_id: "1234567890",
  tiktok_pixel_id: "CTESTPIXELID1234567",
  free_sales: false,
};

const beginCheckout = {
  action: "begin_checkout" as const,
  seller_id: "seller-1",
  price: 9,
  products: [{ permalink: "demo", name: "Demo", quantity: 1, price: 9 }],
};

describe("trackProductEvent begin_checkout routing", () => {
  beforeEach(() => {
    facebookTrack.mockReset();
    tiktokTrack.mockReset();
    googleTrack.mockReset();
    startTrackingForSeller("seller-1", analytics);
  });

  it("forwards begin_checkout to Google, Facebook and TikTok", () => {
    trackProductEvent("seller-1", beginCheckout);

    expect(googleTrack).toHaveBeenCalledWith(expect.anything(), beginCheckout);
    expect(tiktokTrack).toHaveBeenCalledWith(expect.anything(), beginCheckout);
    expect(facebookTrack).toHaveBeenCalledWith(expect.anything(), beginCheckout);
  });

  it("still forwards iwantthis to Facebook and TikTok", () => {
    const event = { action: "iwantthis" as const, permalink: "demo", product_name: "Demo" };
    trackProductEvent("seller-1", event);

    expect(facebookTrack).toHaveBeenCalledWith(expect.anything(), event);
    expect(tiktokTrack).toHaveBeenCalledWith(expect.anything(), event);
  });
});

describe("startTrackingForSeller Meta AddToCart switch", () => {
  const event = { action: "iwantthis" as const, permalink: "demo", product_name: "Demo" };

  beforeEach(() => {
    facebookTrack.mockReset();
  });

  it("passes the switch to the Facebook pixel when the seller has it on", () => {
    startTrackingForSeller("seller-add-to-cart-on", { ...analytics, facebook_add_to_cart: true });
    trackProductEvent("seller-add-to-cart-on", event);

    expect(facebookTrack).toHaveBeenCalledWith(expect.objectContaining({ facebookAddToCart: true }), event);
  });

  it("leaves the switch off when the server omits it", () => {
    startTrackingForSeller("seller-add-to-cart-off", analytics);
    trackProductEvent("seller-add-to-cart-off", event);

    expect(facebookTrack).toHaveBeenCalledWith(expect.objectContaining({ facebookAddToCart: false }), event);
  });
});
