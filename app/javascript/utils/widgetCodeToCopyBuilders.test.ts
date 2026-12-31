import { describe, expect, it } from "vitest";

import {
  buildAnalyticsCodeToCopy,
  buildCheckoutCodeToCopy,
  permalinkFromProductUrl,
} from "$app/utils/widgetCodeToCopyBuilders";

describe("permalinkFromProductUrl", () => {
  it("takes the last path segment of a product URL", () => {
    expect(permalinkFromProductUrl("https://example.gumroad.com/l/demo")).toBe("demo");
  });

  it("takes the last path segment of an affiliate URL", () => {
    expect(permalinkFromProductUrl("https://gumroad.com/a/123/demo")).toBe("demo");
  });

  it("returns empty string for an invalid URL", () => {
    expect(permalinkFromProductUrl("not a url")).toBe("");
  });
});

describe("buildAnalyticsCodeToCopy", () => {
  it("builds a drop-in script tagged with the product permalink", () => {
    expect(
      buildAnalyticsCodeToCopy({
        scriptBaseUrl: "https://gumroad.com",
        productUrl: "https://example.gumroad.com/l/demo",
        analyticsScriptToken: "signed-token",
      }),
    ).toBe(
      `<script async referrerpolicy="origin" src="https://gumroad.com/js/gumroad-analytics.js?id=demo&token=signed-token"></script>`,
    );
  });
});

describe("buildCheckoutCodeToCopy", () => {
  it("builds the tag with a link for browsers that cannot show the checkout", () => {
    const checkoutUrl = "https://example.gumroad.com/l/demo?price=10";
    expect(buildCheckoutCodeToCopy({ scriptBaseUrl: "https://gumroad.com", checkoutUrl })).toBe(
      `<script src="https://gumroad.com/js/gumroad.js"></script>
<gumroad-checkout product="${checkoutUrl}">
  <a href="${checkoutUrl}">Buy</a>
</gumroad-checkout>`,
    );
  });
});
