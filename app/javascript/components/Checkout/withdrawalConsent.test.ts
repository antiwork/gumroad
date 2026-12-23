import { describe, expect, it } from "vitest";

import type { Product } from "$app/components/Checkout/payment";
import { getAgreedWithdrawalConsent, getWithdrawalConsent } from "$app/components/Checkout/withdrawalConsent";

const terms = {
  version: "v1",
  country_codes: ["GB", "DE"],
  statements: { immediate_supply: "Supply", loss_of_right: "Loss" },
};

const product = (permalink: string, overrides: Partial<Product> = {}): Product => ({
  permalink,
  name: `Product ${permalink}`,
  creator: { id: "seller", name: "Seller", profile_url: "", avatar_url: "" },
  quantity: 1,
  price: 1000,
  payInInstallments: false,
  requireShipping: false,
  customFields: [],
  bundleProductCustomFields: [],
  supportsPaypal: null,
  listedCurrency: "usd",
  paypalOrderMerchantId: "",
  paypalCardFundingDisabled: false,
  testPurchase: false,
  requirePayment: true,
  hasFreeTrial: false,
  hasTippingEnabled: false,
  isPreorder: false,
  canGift: false,
  nativeType: "digital",
  recurrence: null,
  shippableCountryCodes: [],
  withdrawalConsent: terms,
  ...overrides,
});

const state = (products: Product[], country = "GB", customFieldValues: Record<string, string> = {}) => ({
  products,
  country,
  customFieldValues,
});

const agree = (products: Product[]) =>
  Object.fromEntries(Object.values(getWithdrawalConsent(state(products))?.keys ?? {}).map((key) => [key, "true"]));

describe("withdrawalConsent", () => {
  it("is asked only for a paid covered product in a listed country", () => {
    expect(getWithdrawalConsent(state([product("a")]))?.version).toBe("v1");
    expect(getWithdrawalConsent(state([product("a")], "US"))).toBeNull();
    expect(getWithdrawalConsent(state([product("a", { price: 0 })]))).toBeNull();
    expect(getWithdrawalConsent(state([product("a", { withdrawalConsent: null })]))).toBeNull();
  });

  it("names only the covered products of a mixed cart", () => {
    const consent = getWithdrawalConsent(state([product("a"), product("b", { withdrawalConsent: null })]));

    expect(consent).toMatchObject({ productNames: ["Product a"], coversWholeCart: false });
  });

  it("is agreed only when both boxes are ticked, and only for covered products", () => {
    const products = [product("a"), product("b", { withdrawalConsent: null })];
    const both = agree(products);

    expect(getAgreedWithdrawalConsent(state(products, "GB", both), "a")).toEqual({
      version: "v1",
      immediateSupply: true,
      lossOfRight: true,
    });
    expect(getAgreedWithdrawalConsent(state(products, "GB", both), "b")).toBeNull();
    for (const key of Object.keys(both)) {
      expect(getAgreedWithdrawalConsent(state(products, "GB", { ...both, [key]: "" }), "a")).toBeNull();
    }
  });

  it("asks again when a covered product joins the cart", () => {
    const values = agree([product("a")]);

    expect(getAgreedWithdrawalConsent(state([product("a"), product("c")], "GB", values), "a")).toBeNull();
  });
});
