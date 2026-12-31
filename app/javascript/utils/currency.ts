import { buyerLocalPriceCents, type BuyerLocalPricing } from "$app/utils/buyerLocalPricing";
import { formatPrice, parseUnitStringToPriceCents, priceCentsToUnit } from "$app/utils/price";

import currenciesInfo from "../../../config/currencies.json";

const currenciesMap = currenciesInfo.currencies;

// Some terminology:
//
// We call `cents` the lowest possible denomination of a given currency that can be represented in integer numbers.
// For example, $1.23 is 123 cents, EUR 5.67 is 567 (euro)cents, etc. The term "cents" in this context is not tied to a particular currency, like US dollars.
//
// We call `units` the (usually double) representation of a money amount. $1.23 is 1.23 "units"; EUR 5.67 is 5.67 "units"; etc.
//
// (In some currencies, like JPY, units _are_ cents.)

export type CurrencyCode = keyof typeof currenciesMap;
type Currency = {
  code: CurrencyCode;
  isSingleUnit: boolean;
  longSymbol: string;
  shortSymbol: string;
  displayFormat: string;
  minPriceCents: number;
};

export const currencyCodeList: CurrencyCode[] = Object.keys(currenciesMap);

// Narrows a currency code that came from outside the app (a cookie, a query parameter, a server
// response) before it is used to index the currency table.
export const isCurrencyCode = (code: string): code is CurrencyCode =>
  Object.prototype.hasOwnProperty.call(currenciesMap, code);

export const findCurrencyByCode = (code: CurrencyCode): Currency => {
  const spec = currenciesMap[code];
  return {
    code,
    isSingleUnit: "single_unit" in spec ? spec.single_unit : false,
    longSymbol: spec.symbol,
    shortSymbol: "short_symbol" in spec ? spec.short_symbol : spec.symbol, // default to long symbol
    displayFormat: spec.display_format,
    minPriceCents: spec.min_price,
  };
};

export const getIsSingleUnitCurrency = (code: CurrencyCode): boolean => {
  const currency = findCurrencyByCode(code);
  return currency.isSingleUnit;
};

export const getLongCurrencySymbol = (code: CurrencyCode): string => {
  const currency = findCurrencyByCode(code);
  return currency.longSymbol;
};

export const getShortCurrencySymbol = (code: CurrencyCode): string => {
  const currency = findCurrencyByCode(code);
  return currency.shortSymbol;
};

// Gumroad's configured minimum sale amounts; these are kept at or above Stripe's processing floors.
export const getMinPriceCents = (code: CurrencyCode): number => {
  const currency = findCurrencyByCode(code);
  return currency.minPriceCents;
};

export const parseCurrencyUnitStringToCents = (code: CurrencyCode, unitAmount: string | null): number | null => {
  const currency = findCurrencyByCode(code);
  return parseUnitStringToPriceCents(unitAmount, currency.isSingleUnit);
};

export const formatPriceCentsWithCurrencySymbol = (
  code: CurrencyCode,
  amountCents: number,
  { symbolFormat, noCentsIfWhole }: { symbolFormat: "long" | "short"; noCentsIfWhole?: boolean },
): string => {
  const currency = findCurrencyByCode(code);
  const currencySymbol = symbolFormat === "long" ? currency.longSymbol : currency.shortSymbol;

  return formatPrice(
    currencySymbol,
    priceCentsToUnit(amountCents, currency.isSingleUnit),
    currency.isSingleUnit ? 0 : 2,
    { noCentsIfWhole: noCentsIfWhole !== undefined ? noCentsIfWhole : true },
  );
};

// USD's long symbol is set to $, which is often what we want.
// In some places, though, we want to be more explicit (like cart total), and for these, we want to use US$ as the symbol.
export const formatUSDCentsWithExpandedCurrencySymbol = (
  amountCents: number,
  { noCentsIfWhole = true }: { noCentsIfWhole?: boolean } = {},
) => formatPrice("US$", priceCentsToUnit(amountCents, false), 2, { noCentsIfWhole });

// The same for a price that the server has written out, such as "$12 a month".
export const withExpandedUSDSymbol = (formattedPrice: string, currencyCode: string) =>
  currencyCode.toLowerCase() === "usd" ? formattedPrice.replace(/^\$/u, "US$") : formattedPrice;

export const formatPriceCentsWithoutCurrencySymbol = (code: CurrencyCode, amountCents: number): string => {
  const currency = findCurrencyByCode(code);
  return formatPrice("", priceCentsToUnit(amountCents, currency.isSingleUnit), currency.isSingleUnit ? 0 : 2, {
    noCentsIfWhole: true,
  });
};

export const formatPriceCentsWithoutCurrencySymbolAndComma = (code: CurrencyCode, amountCents: number): string => {
  const currency = findCurrencyByCode(code);
  const price = priceCentsToUnit(amountCents, currency.isSingleUnit);
  const precision = currency.isSingleUnit || price % 1 === 0 ? 0 : 2;
  return price.toLocaleString("en-US", {
    minimumFractionDigits: precision,
    maximumFractionDigits: precision,
    useGrouping: false,
  });
};

export const formatMinorUnitPriceWithIntl = (
  currencyCode: string,
  amountMinorUnits: number,
  subunitToUnit?: number | null,
  { noCentsIfWhole = true }: { noCentsIfWhole?: boolean } = {},
): string => {
  const currency = currencyCode.toUpperCase();
  // Prefer the backend's authoritative subunit_to_unit (the Money gem's value, which is
  // the single source of truth and is non-ISO for some currencies, e.g. KRW/HUF/IDR use
  // 100). Only fall back to the currencies.json heuristic when the caller didn't pass it.
  const resolvedSubunitToUnit =
    subunitToUnit != null && subunitToUnit > 0
      ? subunitToUnit
      : (() => {
          const configuredCurrency = Object.entries(currenciesMap).find(
            ([code]) => code === currencyCode.toLowerCase(),
          )?.[1];
          return configuredCurrency && "single_unit" in configuredCurrency && configuredCurrency.single_unit ? 1 : 100;
        })();
  const units = amountMinorUnits / resolvedSubunitToUnit;
  // Match USD checkout amounts by dropping .00 on whole units. Fractional values
  // use the currency's own convention, so KRW stays whole even though Gumroad stores it in 100 subunits.
  // Callers rendering a column of amounts together pass noCentsIfWhole: false, so one line holding
  // cents doesn't leave its neighbours looking truncated.
  const currencyFractionDigits = new Intl.NumberFormat("en-US", { style: "currency", currency }).resolvedOptions()
    .maximumFractionDigits;
  const fractionDigits = Number.isInteger(units) && noCentsIfWhole ? 0 : currencyFractionDigits;
  return new Intl.NumberFormat("en-US", {
    style: "currency",
    currency,
    minimumFractionDigits: fractionDigits,
    maximumFractionDigits: fractionDigits,
  }).format(units);
};

export type BuyerLocalCurrencyContext = {
  currencyCode: CurrencyCode;
  buyerCurrency?: string | null | undefined;
  buyerLocalCurrencyRate?: number | null | undefined;
  buyerLocalCurrencySubunitToUnit?: number | null | undefined;
  buyerLocalPricing?: BuyerLocalPricing | null | undefined;
};

// Formats a price for product-page display: the buyer's approximate local currency when the
// seller has not opted out and a rate is available, otherwise the seller's set currency. The rate
// is a minor-unit rate (set-currency cents -> buyer-currency minor units), so it applies to
// any amount denominated in the product's currency. Use only for visible browsing prices —
// never for amounts the buyer enters/pays or for schema.org microdata, which stay set-currency.
// TODO(#5281): visible price is buyer-local but schema.org microdata stays set-currency — revisit
// whether to localize microdata (consistency) or keep set-currency (real charged price).
//
// With `buyerLocalPricing` the result is the price the checkout charges, price ending included.
// Pass `exact` for an amount that is not a product's price, such as a discount or an installment.
export const formatBuyerLocalOrSetPrice = (
  amountCents: number,
  {
    currencyCode,
    buyerCurrency,
    buyerLocalCurrencyRate,
    buyerLocalCurrencySubunitToUnit,
    buyerLocalPricing,
  }: BuyerLocalCurrencyContext,
  {
    symbolFormat = "long",
    fallbackLocalCents,
    exact = false,
    undiscountedCents,
  }: {
    symbolFormat?: "long" | "short";
    fallbackLocalCents?: number | null | undefined;
    exact?: boolean;
    // The price before a discount, when `amountCents` holds one.
    undiscountedCents?: number | null | undefined;
  } = {},
): string => {
  if (buyerCurrency != null && buyerLocalPricing) {
    return formatMinorUnitPriceWithIntl(
      buyerCurrency,
      buyerLocalPriceCents(amountCents, buyerLocalPricing, { exact, undiscountedCents }),
      buyerLocalPricing.subunit_to_unit,
    );
  }

  const localCents =
    buyerLocalCurrencyRate != null ? Math.round(amountCents * buyerLocalCurrencyRate) : fallbackLocalCents;
  return buyerCurrency != null && localCents != null
    ? formatMinorUnitPriceWithIntl(buyerCurrency, localCents, buyerLocalCurrencySubunitToUnit ?? undefined)
    : formatPriceCentsWithCurrencySymbol(currencyCode, amountCents, { symbolFormat });
};
