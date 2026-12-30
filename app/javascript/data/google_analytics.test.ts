// @vitest-environment happy-dom
import loadGoogleAnalyticsScript from "$vendor/google_analytics_4";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import {
  sanitizedPageLocation,
  sanitizedPageReferrer,
  startTrackingForGumroad,
  startTrackingForSeller,
  trackHelpVideoEvent,
  trackProductEvent,
} from "./google_analytics";

vi.mock("$vendor/google_analytics_4", () => ({ default: vi.fn() }));

const mockedLoadGoogleAnalyticsScript = vi.mocked(loadGoogleAnalyticsScript);

function enableGa() {
  document.head.innerHTML = '<meta property="gr:google_analytics:enabled" content="true">';
}

function stubGtag() {
  const gtag = vi.fn();
  vi.stubGlobal("gtag", gtag);
  return gtag;
}

const sellerConfig = {
  id: "seller-1",
  googleAnalyticsId: "G-SELLERTEST1",
  facebookPixelId: null,
  tiktokPixelId: null,
  trackFreeSales: false,
};

describe("sanitizedPageLocation", () => {
  it("strips reset_password_token so it never reaches analytics (gumroad-private#1260)", () => {
    expect(sanitizedPageLocation("https://gumroad.com/users/password/edit?reset_password_token=abc123SECRET")).toBe(
      "https://gumroad.com/users/password/edit",
    );
  });

  it("strips other single-use secret tokens while keeping harmless params", () => {
    expect(
      sanitizedPageLocation(
        "https://gumroad.com/some/page?confirmation_token=s1&invitation_token=s2&unlock_token=s3&utm_source=email",
      ),
    ).toBe("https://gumroad.com/some/page?utm_source=email");
  });

  it("strips the mobile app's sign-in", () => {
    expect(
      sanitizedPageLocation("https://gumroad.com/payouts?display=mobile_app&access_token=SECRET1&mobile_token=SECRET2"),
    ).toBe("https://gumroad.com/payouts?display=mobile_app");
  });

  it("strips the session of a membership page that a seller's site opened", () => {
    expect(sanitizedPageLocation("https://gumroad.com/subscriptions/abc/manage?manage_session=SECRET&quantity=3")).toBe(
      "https://gumroad.com/subscriptions/abc/manage?quantity=3",
    );
  });

  it("strips the token of an emailed membership link, and keeps a token that a seller added", () => {
    const membershipPage = "https://gumroad.com/subscriptions/abc/manage";
    expect(sanitizedPageLocation(`${membershipPage}?token=SECRET&quantity=3`)).toBe(`${membershipPage}?quantity=3`);
    expect(sanitizedPageReferrer(`${membershipPage}?token=SECRET`)).toBe(membershipPage);

    const sellersLink = "https://seller.gumroad.com/l/abc?token=campaign-7";
    expect(sanitizedPageLocation(sellersLink)).toBe(sellersLink);
  });

  it("strips a secret that a redirect nested inside another parameter", () => {
    expect(
      sanitizedPageLocation(
        "https://app.gumroad.com/login?next=%2Fusers%2Fforgot_password%2Fedit%3Freset_password_token%3DABC%26a%3D1",
      ),
    ).toBe("https://app.gumroad.com/login?next=%2Fusers%2Fforgot_password%2Fedit%3Fa%3D1");
    expect(
      sanitizedPageLocation("https://app.gumroad.com/login?next=https%3A%2F%2Fx.test%2Fy%3Fconfirmation_token%3DABC"),
    ).toBe("https://app.gumroad.com/login?next=https%3A%2F%2Fx.test%2Fy");
  });

  it("keeps the host of a protocol-relative nested URL", () => {
    expect(
      sanitizedPageLocation("https://app.gumroad.com/login?next=%2F%2Fx.test%2Fy%3Fconfirmation_token%3DABC"),
    ).toBe("https://app.gumroad.com/login?next=https%3A%2F%2Fx.test%2Fy");
  });

  it("returns a URL without a secret exactly as given, without re-encoding its query", () => {
    for (const url of [
      "https://gumroad.com/l/demo?q=a%20b",
      "https://gumroad.com/l/demo?foo",
      "https://gumroad.com/l/demo?",
      "https://gumroad.com/l/demo?a=1#reviews",
    ])
      expect(sanitizedPageLocation(url)).toBe(url);
  });

  it("leaves URLs without sensitive params unchanged", () => {
    expect(sanitizedPageLocation("https://gumroad.com/l/demo?wanted=true")).toBe(
      "https://gumroad.com/l/demo?wanted=true",
    );
  });

  it("returns an empty string for unparseable URLs rather than forwarding them", () => {
    expect(sanitizedPageLocation("not a url")).toBe("");
  });
});

describe("sanitizedPageReferrer", () => {
  it("strips reset_password_token from the referrer so page_referrer never leaks it (gumroad-private#1260)", () => {
    expect(sanitizedPageReferrer("https://gumroad.com/users/password/edit?reset_password_token=abc123SECRET")).toBe(
      "https://gumroad.com/users/password/edit",
    );
  });

  it("keeps an empty referrer empty (GA treats it as no referrer)", () => {
    expect(sanitizedPageReferrer("")).toBe("");
  });

  it("leaves harmless referrers unchanged", () => {
    expect(sanitizedPageReferrer("https://google.com/search?q=gumroad")).toBe("https://google.com/search?q=gumroad");
  });

  it("drops unparseable referrers rather than forwarding them unstripped", () => {
    expect(sanitizedPageReferrer("not a url")).toBe("");
  });
});

describe("startTrackingForSeller", () => {
  beforeEach(() => {
    document.head.innerHTML = "";
    vi.unstubAllGlobals();
    mockedLoadGoogleAnalyticsScript.mockReset();
  });

  afterEach(() => {
    vi.unstubAllGlobals();
    mockedLoadGoogleAnalyticsScript.mockReset();
  });

  it("loads gtag for seller-only pages, then issues js before seller config so custom landing events transmit", () => {
    enableGa();
    const gtag = vi.fn();
    mockedLoadGoogleAnalyticsScript.mockImplementation(() => {
      vi.stubGlobal("gtag", gtag);
    });

    startTrackingForSeller(sellerConfig);

    expect(mockedLoadGoogleAnalyticsScript).toHaveBeenCalledOnce();

    expect(gtag).toHaveBeenNthCalledWith(1, "js", expect.any(Date));
    expect(gtag).toHaveBeenNthCalledWith(
      2,
      "config",
      "G-SELLERTEST1",
      expect.objectContaining({ groups: "sellerseller-1" }),
    );
    expect(gtag).toHaveBeenCalledTimes(2);
  });

  it("leaves the load-time page_view on and sanitizes its URL, so every property reports exactly one", () => {
    enableGa();
    const gtag = vi.fn();
    mockedLoadGoogleAnalyticsScript.mockImplementation(() => {
      vi.stubGlobal("gtag", gtag);
    });

    startTrackingForSeller(sellerConfig);

    expect(gtag).toHaveBeenNthCalledWith(
      2,
      "config",
      "G-SELLERTEST1",
      expect.not.objectContaining({ send_page_view: false }),
    );
    expect(gtag).toHaveBeenNthCalledWith(
      2,
      "config",
      "G-SELLERTEST1",
      expect.objectContaining({ page_location: window.location.href, page_referrer: document.referrer }),
    );
  });

  it("removes a secret from the address bar and referrer before the tag reports its first page_view", () => {
    enableGa();
    const originalUrl = window.location.href;
    const originalReferrer = Object.getOwnPropertyDescriptor(document, "referrer");
    window.history.replaceState(null, "", "/l/demo?reset_password_token=SECRET&wanted=true");
    Object.defineProperty(document, "referrer", {
      configurable: true,
      get: () => `${window.location.origin}/r?confirmation_token=REFSECRET`,
    });
    let urlWhenTagConfigured = "";
    let referrerWhenTagConfigured = "";
    const gtag = vi.fn((command: string) => {
      if (command !== "config") return;
      urlWhenTagConfigured = window.location.href;
      referrerWhenTagConfigured = document.referrer;
    });
    mockedLoadGoogleAnalyticsScript.mockImplementation(() => {
      vi.stubGlobal("gtag", gtag);
    });

    startTrackingForSeller(sellerConfig);

    expect(urlWhenTagConfigured).toBe(`${window.location.origin}/l/demo?wanted=true`);
    expect(referrerWhenTagConfigured).toBe(`${window.location.origin}/r`);
    window.history.replaceState(null, "", originalUrl);
    if (originalReferrer) Object.defineProperty(document, "referrer", originalReferrer);
    else Reflect.deleteProperty(document, "referrer");
  });

  describe("when the secret cannot be removed from the page", () => {
    const originalUrl = window.location.href;
    const originalReferrer = Object.getOwnPropertyDescriptor(document, "referrer");

    afterEach(() => {
      vi.restoreAllMocks();
      window.history.replaceState(null, "", originalUrl);
      if (originalReferrer) Object.defineProperty(document, "referrer", originalReferrer);
      else Reflect.deleteProperty(document, "referrer");
    });

    function expectNoTag(start: () => void) {
      const gtag = stubGtag();
      start();
      expect(mockedLoadGoogleAnalyticsScript).not.toHaveBeenCalled();
      expect(gtag).not.toHaveBeenCalled();
    }

    it.each([
      ["seller", () => startTrackingForSeller(sellerConfig)],
      ["Gumroad", () => startTrackingForGumroad()],
    ])("does not load or configure the %s tag when the address bar cannot be cleaned", (_name, start) => {
      enableGa();
      window.history.replaceState(null, "", "/l/demo?reset_password_token=SECRET");
      vi.spyOn(window.history, "replaceState").mockImplementation(() => {
        throw new Error("blocked");
      });
      expectNoTag(start);
    });

    it("does not configure the tag when the address bar stays unchanged after replaceState", () => {
      enableGa();
      window.history.replaceState(null, "", "/l/demo?reset_password_token=SECRET");
      vi.spyOn(window.history, "replaceState").mockImplementation(() => undefined);
      expectNoTag(() => startTrackingForSeller(sellerConfig));
    });

    function withSecretReferrer(onOverride: (target: unknown) => unknown) {
      Object.defineProperty(document, "referrer", {
        configurable: true,
        get: () => `${window.location.origin}/r?confirmation_token=REFSECRET`,
      });
      const real = Object.defineProperty;
      vi.spyOn(Object, "defineProperty").mockImplementation((target, key, attrs) =>
        key === "referrer" ? onOverride(target) : real(target, key, attrs),
      );
    }

    it.each([
      ["seller", () => startTrackingForSeller(sellerConfig)],
      ["Gumroad", () => startTrackingForGumroad()],
    ])("does not load or configure the %s tag when the referrer override throws", (_name, start) => {
      enableGa();
      withSecretReferrer(() => {
        throw new TypeError("Cannot redefine property: referrer");
      });
      expectNoTag(start);
    });

    it("does not configure the tag when the referrer override does not take effect", () => {
      enableGa();
      withSecretReferrer((target) => target);
      expectNoTag(() => startTrackingForSeller(sellerConfig));
    });
  });

  it("leaves a URL and referrer without secrets untouched", () => {
    enableGa();
    window.history.replaceState(null, "", "/l/demo?wanted=true");
    const before = window.location.href;
    const referrerBefore = document.referrer;
    const replaceState = vi.spyOn(window.history, "replaceState");
    mockedLoadGoogleAnalyticsScript.mockImplementation(() => {
      vi.stubGlobal("gtag", vi.fn());
    });

    startTrackingForSeller(sellerConfig);

    expect(replaceState).not.toHaveBeenCalled();
    expect(window.location.href).toBe(before);
    expect(document.referrer).toBe(referrerBefore);
    replaceState.mockRestore();
  });

  it("does not bootstrap gtag when tracking is off", () => {
    document.head.innerHTML = '<meta property="gr:google_analytics:enabled" content="false">';
    const gtag = stubGtag();

    startTrackingForSeller(sellerConfig);

    expect(gtag).not.toHaveBeenCalled();
  });

  it("does not bootstrap gtag when the seller has no measurement id", () => {
    enableGa();
    const gtag = stubGtag();

    startTrackingForSeller({ ...sellerConfig, googleAnalyticsId: null });

    expect(gtag).not.toHaveBeenCalled();
  });
});

describe("trackHelpVideoEvent", () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it("sends recommended video events to the Gumroad GA property", () => {
    enableGa();
    const gtag = stubGtag();

    trackHelpVideoEvent("video_start", {
      videoId: "beginner-walkthrough",
      title: "Beginner walkthrough: set up a course",
      url: "/images/help_center/beginner-walkthrough.mp4",
    });
    trackHelpVideoEvent("video_progress", {
      videoId: "beginner-walkthrough",
      title: "Beginner walkthrough: set up a course",
      url: "/images/help_center/beginner-walkthrough.mp4",
      percent: 50,
    });

    expect(gtag).toHaveBeenCalledWith(
      "event",
      "video_start",
      expect.objectContaining({
        send_to: "gumroad",
        video_id: "beginner-walkthrough",
        video_provider: "gumroad",
      }),
    );
    expect(gtag).toHaveBeenCalledWith(
      "event",
      "video_progress",
      expect.objectContaining({ video_percent: 50, send_to: "gumroad" }),
    );
  });

  it("does not send when tracking is off", () => {
    document.head.innerHTML = '<meta property="gr:google_analytics:enabled" content="false">';
    const gtag = stubGtag();

    trackHelpVideoEvent("video_complete", {
      videoId: "beginner-walkthrough",
      title: "Walkthrough",
      url: "/video.mp4",
      percent: 100,
    });

    expect(gtag).not.toHaveBeenCalled();
  });
});

describe("seller event routing", () => {
  const otherSellerConfig = { ...sellerConfig, id: "seller-2", googleAnalyticsId: "G-SELLERTEST2" };
  const purchase = {
    action: "purchased" as const,
    permalink: "demo",
    purchase_external_id: "p1",
    seller_id: "seller-1",
    product_name: "Demo",
    value: 500,
    valueIsSingleUnit: false,
    currency: "usd",
    quantity: 1,
    tax: "0",
  };

  beforeEach(() => {
    enableGa();
  });

  afterEach(() => {
    vi.unstubAllGlobals();
  });

  // Records [event name, send_to] for each gtag("event", ...) call.
  function recordSentEvents() {
    const sent: [string, string][] = [];
    vi.stubGlobal("gtag", (_command: string, name: string, params: { send_to: string }) => {
      sent.push([name, params.send_to]);
    });
    return sent;
  }

  it("sends a free sale to the seller only when the seller tracks free sales", () => {
    const sent = recordSentEvents();
    const freeSale = { ...purchase, value: 0 };
    const sellerSales = () => sent.filter(([name, target]) => name === "purchase" && target === "G-SELLERTEST1");

    trackProductEvent(sellerConfig, freeSale);
    expect(sellerSales()).toEqual([]);

    trackProductEvent({ ...sellerConfig, trackFreeSales: true }, freeSale);
    expect(sellerSales()).toHaveLength(1);
  });

  it("sends every product event to the seller's measurement id, not the seller<id> group", () => {
    const sent = recordSentEvents();

    trackProductEvent(sellerConfig, { action: "viewed", permalink: "demo", product_name: "Demo" });
    trackProductEvent(sellerConfig, { action: "iwantthis", permalink: "demo", product_name: "Demo" });
    trackProductEvent(sellerConfig, {
      action: "begin_checkout",
      seller_id: "seller-1",
      price: 5,
      products: [{ permalink: "demo", name: "Demo", quantity: 1, price: 5 }],
    });
    trackProductEvent({ ...sellerConfig, trackFreeSales: true }, purchase);

    const toSeller = sent.filter(([, target]) => target === "G-SELLERTEST1");
    // The page load's own page_view comes from the tag config, so "viewed" adds none.
    expect(toSeller.map(([name]) => name)).toEqual([
      "view_item",
      "page_view",
      "add_to_cart",
      "page_view",
      "begin_checkout",
      "page_view",
      "purchase",
    ]);
    expect(sent.some(([, target]) => String(target).startsWith("seller"))).toBe(false);
  });

  it("keeps each seller's events on that seller's own measurement id", () => {
    const sent = recordSentEvents();

    trackProductEvent(sellerConfig, { action: "viewed", permalink: "a", product_name: "A" });
    trackProductEvent(otherSellerConfig, { action: "viewed", permalink: "b", product_name: "B" });

    expect(sent).toEqual([
      ["view_item", "G-SELLERTEST1"],
      ["view_item", "G-SELLERTEST2"],
    ]);
  });

  it("sends nothing to any tag when the seller has no measurement id", () => {
    const sent = recordSentEvents();
    const noGa = { ...sellerConfig, googleAnalyticsId: null };

    trackProductEvent(noGa, { action: "viewed", permalink: "demo", product_name: "Demo" });
    trackProductEvent(noGa, { action: "iwantthis", permalink: "demo", product_name: "Demo" });

    expect(sent).toEqual([]);
  });

  it("keeps Gumroad's purchase events on the gumroad group next to the seller's purchase", () => {
    const sent = recordSentEvents();

    trackProductEvent({ ...sellerConfig, trackFreeSales: true }, purchase);

    expect(sent).toEqual([
      ["page_view", "G-SELLERTEST1"],
      ["purchase", "G-SELLERTEST1"],
      ["purchase", "gumroad"],
      ["made_sale", "gumroad"],
    ]);
  });

  it("skips the seller's free purchase unless free sales are tracked, but still reports to Gumroad", () => {
    const sent = recordSentEvents();

    trackProductEvent(sellerConfig, { ...purchase, value: 0 });

    expect(sent).toEqual([
      ["page_view", "G-SELLERTEST1"],
      ["purchase", "gumroad"],
      ["made_sale", "gumroad"],
    ]);
  });
});
