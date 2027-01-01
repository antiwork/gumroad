import {
  buildAuthenticatedWebViewUrl,
  bundledPurchaseFromUrl,
  isSignedInPageUrl,
  isStorefrontUrl,
  isWebBuildContentPageUrl,
  isWebBuildPlayerUrl,
  nativeScreenForWebViewUrl,
  purchaseTokenFromUrl,
} from "@/lib/webview-url";

describe("nativeScreenForWebViewUrl", () => {
  it("maps the payout settings page to its native screen", () => {
    expect(nativeScreenForWebViewUrl("https://example.com/settings/payments")).toBe("/settings/payments");
    expect(nativeScreenForWebViewUrl("https://example.com/settings/payments?display=mobile_app")).toBe(
      "/settings/payments",
    );
    expect(nativeScreenForWebViewUrl("https://example.com/settings/payments/")).toBe("/settings/payments");
  });

  it("leaves every other URL for the WebView", () => {
    expect(nativeScreenForWebViewUrl("https://example.com/products/abc123/edit")).toBeNull();
    expect(nativeScreenForWebViewUrl("https://example.com/settings/profile")).toBeNull();
    expect(nativeScreenForWebViewUrl("https://example.com/settings/payments/other")).toBeNull();
    expect(nativeScreenForWebViewUrl("https://example.org/settings/payments")).toBeNull();
    expect(nativeScreenForWebViewUrl("about:blank")).toBeNull();
    expect(nativeScreenForWebViewUrl("mailto:support@example.com")).toBeNull();
  });

  it("leaves the authenticated URLs built for the WebView alone", () => {
    const url = buildAuthenticatedWebViewUrl("/products/new", "test-access-token", { display: "mobile_app" });
    expect(nativeScreenForWebViewUrl(url)).toBeNull();
  });
});

describe("isWebBuildPlayerUrl", () => {
  it("recognizes a purchase's player page however it is linked", () => {
    expect(isWebBuildPlayerUrl("https://example.com/d/token-1/play", "token-1")).toBe(true);
    expect(isWebBuildPlayerUrl("https://example.com/d/token-1/play/", "token-1")).toBe(true);
    expect(isWebBuildPlayerUrl("https://example.com/d/token-1/play?display=mobile_app", "token-1")).toBe(true);
  });

  it("leaves the content page, the frame inside it and other hosts alone", () => {
    expect(isWebBuildPlayerUrl("https://example.com/d/token-1", "token-1")).toBe(false);
    expect(isWebBuildPlayerUrl("https://example.com/d/token-1/play/grant/", "token-1")).toBe(false);
    expect(isWebBuildPlayerUrl("https://example.com/d/token-2/play", "token-1")).toBe(false);
    expect(isWebBuildPlayerUrl("https://example.org/d/token-1/play", "token-1")).toBe(false);
    expect(isWebBuildPlayerUrl("about:blank", "token-1")).toBe(false);
  });
});

describe("isWebBuildContentPageUrl", () => {
  it("recognizes the page the player's own back link points at", () => {
    expect(isWebBuildContentPageUrl("https://example.com/d/token-1", "token-1")).toBe(true);
    expect(isWebBuildContentPageUrl("https://example.com/d/token-1/?display=mobile_app", "token-1")).toBe(true);
  });

  it("does not claim the player page or another purchase", () => {
    expect(isWebBuildContentPageUrl("https://example.com/d/token-1/play", "token-1")).toBe(false);
    expect(isWebBuildContentPageUrl("https://example.com/d/token-2", "token-1")).toBe(false);
    expect(isWebBuildContentPageUrl("https://example.org/d/token-1", "token-1")).toBe(false);
  });
});

describe("isStorefrontUrl", () => {
  it.each(["/", "/discover", "/l/abc", "/checkout", "/checkout/returns", "/pricing", "/subscriptions/abc/manage"])(
    "finds a page that sells: %s",
    (path) => expect(isStorefrontUrl(`https://example.com${path}`)).toBe(true),
  );

  it.each(["/checkout/discounts", "/checkout/upsells", "/library", "/products/abc/edit", "/emails"])(
    "keeps a signed-in page in the app: %s",
    (path) => {
      expect(isStorefrontUrl(`https://example.com${path}`)).toBe(false);
      expect(isSignedInPageUrl(`https://example.com${path}`)).toBe(true);
    },
  );

  it("does not claim other sites", () => {
    expect(isStorefrontUrl("https://example.org/discover")).toBe(false);
    expect(isSignedInPageUrl("https://example.org/library")).toBe(false);
  });
});

describe("purchaseTokenFromUrl", () => {
  it("reads the token of a purchase's content page", () => {
    expect(purchaseTokenFromUrl("https://example.com/d/token123")).toBe("token123");
    expect(purchaseTokenFromUrl("https://example.com/d/token123/?receipt=true")).toBe("token123");
  });

  it("leaves the pages under it and other sites alone", () => {
    expect(purchaseTokenFromUrl("https://example.com/d/token123/play")).toBeNull();
    expect(purchaseTokenFromUrl("https://example.com/library")).toBeNull();
    expect(purchaseTokenFromUrl("https://example.org/d/token123")).toBeNull();
  });
});

describe("bundledPurchaseFromUrl", () => {
  it("reads the token and the ID of a product on its bundle's page", () => {
    expect(
      bundledPurchaseFromUrl("https://example.com/d/token123?display=mobile_app&url_redirect_external_id=id%3D%3D"),
    ).toEqual({ token: "token123", urlRedirectExternalId: "id==" });
  });

  it("leaves other URLs alone", () => {
    expect(bundledPurchaseFromUrl("https://example.com/d/token123?display=mobile_app")).toBeNull();
    expect(bundledPurchaseFromUrl("https://example.com/library?url_redirect_external_id=id")).toBeNull();
    expect(bundledPurchaseFromUrl("https://example.org/d/token123?url_redirect_external_id=id")).toBeNull();
  });
});
