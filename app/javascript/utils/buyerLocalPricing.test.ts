import { describe, expect, it } from "vitest";

import { type BuyerLocalPricing, buyerLocalPriceCents } from "$app/utils/buyerLocalPricing";
import { formatBuyerLocalOrSetPrice } from "$app/utils/currency";
import { formatInstallmentPaymentSchedule } from "$app/utils/price";

import sharedCases from "../../../spec/fixtures/buyer_local_pricing.json";

const cases: {
  name: string;
  pricing: BuyerLocalPricing;
  prices: { listed: number; undiscounted?: number; exact: number; price: number }[];
}[] = sharedCases;

describe("buyerLocalPriceCents", () => {
  for (const { name, pricing, prices } of cases) {
    it(`matches Checkout::PagePrice for ${name}`, () => {
      expect(
        prices.map((example) => ({
          ...example,
          exact: buyerLocalPriceCents(example.listed, pricing, { exact: true }),
          price: buyerLocalPriceCents(example.listed, pricing, { undiscountedCents: example.undiscounted }),
        })),
      ).toEqual(prices);
    });
  }
});

describe("formatting with the checkout's pricing", () => {
  const context = {
    currencyCode: "usd",
    buyerCurrency: "eur",
    // The older hourly rate, which must lose to the checkout's own pricing.
    buyerLocalCurrencyRate: 0.5,
    buyerLocalCurrencySubunitToUnit: 100,
    buyerLocalPricing: cases[0]?.pricing,
  } as const;

  it("shows the price the checkout charges", () => {
    expect(formatBuyerLocalOrSetPrice(2_500, context)).toBe("€22");
    expect(formatBuyerLocalOrSetPrice(1_999, context)).toBe("€17.99");
  });

  it("takes a discount from the price the page shows without it", () => {
    // 10% off €22.
    expect(formatBuyerLocalOrSetPrice(2_250, context, { undiscountedCents: 2_500 })).toBe("€19.80");
  });

  it("leaves the price ending off amounts that are not a product's price", () => {
    expect(formatBuyerLocalOrSetPrice(2_500, context, { exact: true })).toBe("€22.50");
    expect(formatInstallmentPaymentSchedule(5_000, context, 2)).toBe("2 equal monthly installments of €22.50");
  });

  it("keeps the older conversion when the server sent no pricing", () => {
    expect(formatBuyerLocalOrSetPrice(2_500, { ...context, buyerLocalPricing: undefined })).toBe("€12.50");
  });
});
