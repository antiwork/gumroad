// @vitest-environment happy-dom
import { cleanup, render } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it } from "vitest";

import { PriceTag } from "$app/components/Product/PriceTag";

import pricingCases from "../../../../spec/fixtures/buyer_local_pricing.json";

afterEach(cleanup);

const tagText = (prices: Pick<React.ComponentProps<typeof PriceTag>, "price" | "oldPrice" | "undiscountedPrice">) => {
  const { container } = render(
    <PriceTag
      currencyCode="usd"
      isPayWhatYouWant={false}
      isSalesLimited={false}
      buyerCurrency="eur"
      buyerLocalPricing={pricingCases.find(({ name }) => name === "US dollars to euros at a real rate")?.pricing}
      {...prices}
    />,
  );
  return container.querySelector("[itemprop='price']")?.textContent;
};

describe("PriceTag in the buyer's currency", () => {
  it("takes a discount from the price it crosses out", () => {
    expect(tagText({ price: 900, oldPrice: 1_000, undiscountedPrice: 1_000 })).toBe("€9 €8.10");
  });

  it("prices a bundle on its own beside what its products cost apart", () => {
    expect(tagText({ price: 2_500, oldPrice: 4_000, undiscountedPrice: 2_500 })).toBe("€34 €21");
  });
});
