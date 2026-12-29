// The browser's copy of Checkout::PagePrice, driven by the numbers it sends. The product page
// uses it for option and discount prices, and the cart for the price before a discount, so both
// match what the server charges. Change the two together: spec/fixtures/buyer_local_pricing.json
// holds cases that both test suites run.
export type BuyerLocalPricing = {
  // Units of the listed currency's smallest amount for one US dollar cent.
  exchange_rate: number;
  // Smallest charge units of the buyer's currency for one US dollar cent.
  rate: number;
  subunit_to_unit: number;
  // The currency is charged only in whole units, but its amounts are written in hundredths.
  whole_units: boolean;
  // null when the converted amount is charged as it is.
  ending: {
    min_cents: number;
    step: number;
    percent_caps: { below_minor: number | null; max_percent: number }[];
    max_down_per_thousand: number;
  } | null;
};

const withPriceEnding = (
  exactCents: number,
  usdCents: number,
  { ending, whole_units }: Pick<BuyerLocalPricing, "ending" | "whole_units">,
) => {
  if (!ending || exactCents <= 0 || usdCents <= 0 || exactCents < ending.min_cents) return exactCents;

  const endingCents = whole_units ? 0 : Math.floor(((usdCents % 100) * ending.step) / 100);
  const slot = Math.floor(exactCents / ending.step);
  const candidates = [slot - 1, slot, slot + 1].map((index) => index * ending.step + endingCents);
  if (candidates.includes(exactCents)) return exactCents;

  const maxPercent =
    ending.percent_caps.find(({ below_minor }) => below_minor === null || exactCents < below_minor)?.max_percent ?? 0;
  const maxDownCents = Math.floor((exactCents * ending.max_down_per_thousand) / 1000);

  return candidates
    .filter((candidate) => {
      const delta = candidate - exactCents;
      return candidate > 0 && -delta <= maxDownCents && Math.abs(delta) * 100 <= exactCents * maxPercent;
    })
    .reduce<number>(
      (nearest, candidate) =>
        // Candidates go up, so a tie keeps the lower one.
        nearest === exactCents || Math.abs(candidate - exactCents) < Math.abs(nearest - exactCents)
          ? candidate
          : nearest,
      exactCents,
    );
};

// What one unit with this listed price costs in the buyer's currency. `exact` leaves out the
// price ending, for amounts that are not the price of a product: "€5 off", an installment.
export const buyerLocalPriceCents = (
  listedCents: number,
  pricing: BuyerLocalPricing,
  { exact = false }: { exact?: boolean } = {},
): number => {
  const usdCents = Math.round(listedCents / pricing.exchange_rate);
  const converted = Math.round(usdCents * pricing.rate);
  const exactCents =
    pricing.whole_units && converted > 0 ? Math.max(Math.round(converted / 100) * 100, 100) : converted;
  return exact ? exactCents : withPriceEnding(exactCents, usdCents, pricing);
};
