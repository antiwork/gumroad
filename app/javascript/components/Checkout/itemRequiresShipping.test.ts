import { describe, expect, it } from "vitest";

import { type CartItem, getShippableCountryCodes, itemRequiresShipping, itemShipsNowhere } from "./cartState";

const item = (optionId: string, requireShipping = false, codes = ["US"], printCodes?: string[]) =>
  // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- only the fields the helper reads
  ({
    option_id: optionId,
    product: {
      require_shipping: requireShipping,
      shippable_country_codes: codes,
      ships_nowhere: false,
      options: [{ id: "print", requires_shipping: true, shippable_country_codes: printCodes }, { id: "pdf" }],
    },
  }) as unknown as CartItem;

describe("itemRequiresShipping", () => {
  it("follows the chosen option", () => {
    expect(itemRequiresShipping(item("print"))).toBe(true);
    expect(itemRequiresShipping(item("pdf"))).toBe(false);
  });

  it("keeps the product setting", () => {
    expect(itemRequiresShipping(item("pdf", true))).toBe(true);
  });
});

describe("where a printed copy ships", () => {
  it("limits the country for the printed copy, not for the ebook of the same product", () => {
    expect(getShippableCountryCodes(item("print"))).toEqual(["US"]);
    expect(getShippableCountryCodes(item("pdf", true))).toEqual([]);
  });

  it("follows the limit of the version when it has its own", () => {
    expect(getShippableCountryCodes(item("print", false, ["US", "DE"], ["US"]))).toEqual(["US"]);
    expect(getShippableCountryCodes(item("pdf", false, ["US", "DE"], ["US"]))).toEqual([]);
    expect(itemShipsNowhere(item("print", false, ["DE"], []))).toBe(true);
    expect(itemShipsNowhere(item("pdf", false, ["DE"], []))).toBe(false);
  });

  it("blocks only the printed copy when no country is left", () => {
    expect(itemShipsNowhere(item("print", false, []))).toBe(true);
    expect(itemShipsNowhere(item("pdf", false, []))).toBe(false);
    expect(itemShipsNowhere(item("print"))).toBe(false);
  });
});
