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
    percent_caps: { below_minor: number | null; max_percent: number }[];
    wide_step_max_per_thousand: number;
    whole_price_from_units: number;
    max_down_per_thousand: number;
  } | null;
};

// The browser's copy of Checkout::CleanPrice.
const cleanPrice = (
  exactCents: number,
  listedCents: number,
  { ending: rules, whole_units, subunit_to_unit: unit }: BuyerLocalPricing,
): number => {
  if (!rules || exactCents < unit || listedCents <= 0) return exactCents;

  const wholeOnly = whole_units || unit === 1;
  const justBelowCents = listedCents % 100 >= 90;
  const justBelowUnits = listedCents % 1000 === 900 && listedCents > 1000;

  const wideSteps: number[] = [];
  for (let step = unit; step * 5 <= exactCents; ) {
    wideSteps.unshift(step * 5);
    step *= 10;
    if (step <= exactCents) wideSteps.unshift(step);
  }
  const steps = [...wideSteps, ...(wholeOnly ? [unit] : [unit, unit / 2, unit / 10])];

  // How far below the round number the price sits: 0.01 for €8.99, 1 for ₹899, 1,000 for Rp159,000.
  // The round number decides, not the exact amount, so two near amounts get the same ending.
  const offsetFor = (roundNumber: number, step: number) => {
    if (!justBelowCents && !justBelowUnits) return 0;
    if (justBelowCents && !wholeOnly && roundNumber <= rules.whole_price_from_units * unit) return 1;

    let offset = unit;
    if (roundNumber > unit * 10_000) while (offset * 1000 < roundNumber) offset *= 10;
    return step >= offset * 10 ? offset : 0;
  };

  const capPercent =
    rules.percent_caps.find(({ below_minor }) => below_minor === null || exactCents < below_minor)?.max_percent ?? 0;
  const maxDownCents = Math.floor((exactCents * rules.max_down_per_thousand) / 1000);

  for (const step of steps) {
    const slot = Math.floor(exactCents / step);
    const maxPerThousand = step > unit ? rules.wide_step_max_per_thousand : capPercent * 10;
    const [nearest] = [slot, slot + 1, slot + 2]
      .map((index) => index * step - offsetFor(index * step, step))
      .filter(
        (price) =>
          price > 0 &&
          exactCents - price <= maxDownCents &&
          Math.abs(price - exactCents) * 1000 <= exactCents * maxPerThousand,
      )
      // A tie goes to the lower price.
      .sort((a, b) => Math.abs(a - exactCents) - Math.abs(b - exactCents) || a - b);
    if (nearest !== undefined) return nearest;
  }
  return exactCents;
};

// A discount is taken from the clean price, as the buyer would work it out: 10% off €9 is €8.10.
const roundDiscounted = (
  cents: number,
  exactCents: number,
  { ending: rules, whole_units, subunit_to_unit: unit }: BuyerLocalPricing,
): number => {
  if (!rules) return exactCents;

  const smallestStep = whole_units ? unit : 1;
  const step = cents < rules.whole_price_from_units * unit ? smallestStep : unit;
  const lowestCents = exactCents - Math.floor((exactCents * rules.max_down_per_thousand) / 1000);
  return Math.max(Math.floor(cents / step) * step, Math.ceil(lowestCents / smallestStep) * smallestStep);
};

// What one unit with this listed price costs in the buyer's currency. `exact` keeps the
// converted amount, for amounts that are not the price of a product: "€5 off", an installment.
// `undiscountedCents` is the listed price before a discount.
export const buyerLocalPriceCents = (
  listedCents: number,
  pricing: BuyerLocalPricing,
  { exact = false, undiscountedCents }: { exact?: boolean; undiscountedCents?: number | null | undefined } = {},
): number => {
  const usdCents = Math.round(listedCents / pricing.exchange_rate);
  const converted = Math.round(usdCents * pricing.rate);
  const exactCents =
    pricing.whole_units && converted > 0 ? Math.max(Math.round(converted / 100) * 100, 100) : converted;
  if (exact) return exactCents;
  if (undiscountedCents == null || undiscountedCents <= listedCents)
    return cleanPrice(exactCents, listedCents, pricing);

  const fullCents = buyerLocalPriceCents(undiscountedCents, pricing);
  return roundDiscounted((fullCents * listedCents) / undiscountedCents, exactCents, pricing);
};
