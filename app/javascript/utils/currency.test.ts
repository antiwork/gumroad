import { describe, it, expect } from "vitest";

import {
  currencyCodeList,
  findCurrencyByCode,
  formatMinorUnitPriceWithIntl,
  getIsSingleUnitCurrency,
  getMinPriceCents,
  withExpandedUSDSymbol,
} from "$app/utils/currency";

describe("findCurrencyByCode", () => {
  it("returns the USD spec with a dollar symbol and two-decimal (non-single-unit) handling", () => {
    const usd = findCurrencyByCode("usd");
    expect(usd.code).toBe("usd");
    expect(usd.longSymbol).toBe("$");
    expect(usd.isSingleUnit).toBe(false);
  });

  it("includes VND with a whole-dong minimum and display name", () => {
    expect(currencyCodeList).toContain("vnd");
    expect(getIsSingleUnitCurrency("vnd")).toBe(true);
    expect(getMinPriceCents("vnd")).toBe(25618);
    expect(findCurrencyByCode("vnd").longSymbol).toBe("₫");
    expect(findCurrencyByCode("vnd").displayFormat).toBe("₫ (Vietnamese Dong)");
    expect(formatMinorUnitPriceWithIntl("vnd", 25618, 1)).toBe("₫25,618");
  });

  it("marks JPY as a single-unit currency", () => {
    const jpy = findCurrencyByCode("jpy");
    expect(jpy.isSingleUnit).toBe(true);
    expect(jpy.longSymbol).toBe("¥");
  });

  it("defaults the short symbol to the long symbol when no short symbol is configured", () => {
    const usd = findCurrencyByCode("usd");
    expect(usd.shortSymbol).toBe(usd.longSymbol);
  });

  it("uses the spelled-out name for GBP, same pattern as USD", () => {
    expect(findCurrencyByCode("gbp").displayFormat).toBe("£ (British Pounds)");
    expect(findCurrencyByCode("usd").displayFormat).toBe("$ (US Dollars)");
  });
});

describe("getIsSingleUnitCurrency", () => {
  it("reports false for USD and true for JPY", () => {
    expect(getIsSingleUnitCurrency("usd")).toBe(false);
    expect(getIsSingleUnitCurrency("jpy")).toBe(true);
  });
});

describe("getMinPriceCents", () => {
  it("returns the configured minimum price for USD", () => {
    expect(getMinPriceCents("usd")).toBe(99);
  });
});

describe("currencyCodeList", () => {
  it("includes usd, pinning the config/currencies.json wiring through the JSON import", () => {
    expect(currencyCodeList).toContain("usd");
  });

  it("includes Nordic, Mexican and the eight new buyer currencies with 100 subunits and configured floors", () => {
    const added = [
      { code: "sek", min: 999, longSymbol: "kr", displayFormat: "kr (Swedish Krona)" },
      { code: "nok", min: 949, longSymbol: "kr", displayFormat: "kr (Norwegian Krone)" },
      { code: "dkk", min: 649, longSymbol: "kr", displayFormat: "kr (Danish Krone)" },
      { code: "mxn", min: 1699, longSymbol: "MX$", displayFormat: "MX$ (Mexican Peso)" },
      { code: "sar", min: 372, longSymbol: "SAR", displayFormat: "SAR (Saudi Riyal)" },
      { code: "aed", min: 364, longSymbol: "AED", displayFormat: "AED (UAE Dirham)" },
      { code: "try", min: 4812, longSymbol: "₺", displayFormat: "₺ (Turkish Lira)" },
      { code: "cop", min: 307474, longSymbol: "COL$", displayFormat: "COL$ (Colombian Peso)" },
      { code: "ron", min: 449, longSymbol: "lei", displayFormat: "lei (Romanian Leu)" },
      { code: "thb", min: 3270, longSymbol: "฿", displayFormat: "฿ (Thai Baht)" },
      { code: "myr", min: 403, longSymbol: "RM", displayFormat: "RM (Malaysian Ringgit)" },
      { code: "idr", min: 1743007, longSymbol: "Rp", displayFormat: "Rp (Indonesian Rupiah)" },
    ] as const;

    for (const { code, min, longSymbol, displayFormat } of added) {
      expect(currencyCodeList).toContain(code);
      expect(getIsSingleUnitCurrency(code)).toBe(false);
      expect(getMinPriceCents(code)).toBe(min);
      expect(findCurrencyByCode(code).longSymbol).toBe(longSymbol);
      expect(findCurrencyByCode(code).displayFormat).toBe(displayFormat);
    }

    expect(findCurrencyByCode("mxn").shortSymbol).toBe("$");
    expect(findCurrencyByCode("cop").shortSymbol).toBe("$");
    expect(findCurrencyByCode("sek").shortSymbol).toBe("kr");
  });
});

describe("formatMinorUnitPriceWithIntl", () => {
  it("hides cents on whole amounts and keeps them on fractional ones", () => {
    expect(formatMinorUnitPriceWithIntl("gbp", 0, 100)).toBe("£0");
    expect(formatMinorUnitPriceWithIntl("gbp", 800, 100)).toBe("£8");
    expect(formatMinorUnitPriceWithIntl("gbp", 749, 100)).toBe("£7.49");
  });

  it("never shows decimals for a 1-subunit currency", () => {
    expect(formatMinorUnitPriceWithIntl("jpy", 1441, 1)).toBe("¥1,441");
  });

  it("uses the currency convention when an internal 100-subunit amount is fractional", () => {
    expect(formatMinorUnitPriceWithIntl("krw", 1_343_250, 100)).toBe("₩13,433");
  });

  it("shows cents on a whole amount when the caller is matching a column that has them", () => {
    expect(formatMinorUnitPriceWithIntl("usd", 1_000, 100, { noCentsIfWhole: false })).toBe("$10.00");
    expect(formatMinorUnitPriceWithIntl("usd", 1_000, 100)).toBe("$10");
  });

  it("keeps a zero-decimal currency whole even when the caller asks for cents", () => {
    expect(formatMinorUnitPriceWithIntl("krw", 1_000_000, 100, { noCentsIfWhole: false })).toBe("₩10,000");
  });
});

describe("withExpandedUSDSymbol", () => {
  it.each([
    ["$12 a month", "usd", "US$12 a month"],
    ["$0", "USD", "US$0"],
    ["CAD$12", "cad", "CAD$12"],
    ["$12", "CAD", "$12"],
    ["", "usd", ""],
  ])("writes %j in %s as %j", (formattedPrice, currencyCode, expected) => {
    expect(withExpandedUSDSymbol(formattedPrice, currencyCode)).toBe(expected);
  });
});
