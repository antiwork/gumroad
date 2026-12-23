import type { Product, State } from "$app/components/Checkout/payment";

export type WithdrawalConsentTerms = {
  version: string;
  country_codes: string[];
  statements: { immediate_supply: string; loss_of_right: string };
};

type ConsentState = Pick<State, "country" | "products" | "customFieldValues">;

const isCovered = (product: Product, country: string) =>
  !!product.withdrawalConsent?.country_codes.includes(country) && product.price > 0;

export const getWithdrawalConsent = ({ country, products }: ConsentState) => {
  const covered = products.filter((product) => isCovered(product, country));
  const terms = covered[0]?.withdrawalConsent;
  if (!terms) return null;

  // The keys carry what was agreed to, so a product added later needs its own agreement.
  const scope = `${terms.version}.${[...new Set(covered.map((product) => product.permalink))].sort().join(",")}`;
  return {
    version: terms.version,
    productNames: [...new Set(covered.map((product) => product.name))],
    coversWholeCart: covered.length === products.length,
    statements: terms.statements,
    keys: {
      immediate_supply: `withdrawalConsent.immediate_supply.${scope}`,
      loss_of_right: `withdrawalConsent.loss_of_right.${scope}`,
    },
  };
};

export const needsWithdrawalConsent = (state: ConsentState) =>
  Object.values(getWithdrawalConsent(state)?.keys ?? {}).some((key) => state.customFieldValues[key] !== "true");

export const getAgreedWithdrawalConsent = (state: ConsentState, permalink: string) => {
  const consent = getWithdrawalConsent(state);
  if (!consent) return null;
  if (!state.products.some((product) => product.permalink === permalink && isCovered(product, state.country)))
    return null;
  const immediateSupply = state.customFieldValues[consent.keys.immediate_supply] === "true";
  const lossOfRight = state.customFieldValues[consent.keys.loss_of_right] === "true";
  return immediateSupply && lossOfRight ? { version: consent.version, immediateSupply, lossOfRight } : null;
};
