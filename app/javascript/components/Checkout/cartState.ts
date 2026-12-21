import type { LineItemResult } from "$app/data/purchase";
import { Discount } from "$app/parsers/checkout";
import {
  AnalyticsData,
  BuyerCurrencyDisplay,
  CustomFieldDescriptor,
  FreeTrial,
  ProductNativeType,
} from "$app/parsers/product";
import { CurrencyCode, getMinPriceCents } from "$app/utils/currency";
import { applyOfferCodeToCents, discountAppliesToOption } from "$app/utils/offer-code";
import { RecurrenceId } from "$app/utils/recurringPricing";

import {
  Rental,
  Option,
  Recurrences,
  PurchasingPowerParityDetails,
  computeDiscountedPrice,
  hasMetDiscountConditions,
} from "$app/components/Product/ConfigurationSelector";

export type Creator = { name: string; profile_url: string; avatar_url: string; id: string };
export type RestartSchedule = {
  payments_left: number | null;
  plan_change_blocked?: boolean;
  has_original_discount?: boolean;
  has_limited_discount?: boolean;
  current_price_cents?: number;
  custom_price_cents?: number;
  previous_offer_id?: string;
  discount_payments_left?: number;
  change_at_renewal?: boolean;
  next_charge_at: string | null;
  last_charge_at: string | null;
};

export type Product = {
  id: string;
  permalink: string;
  name: string;
  creator: Creator;
  url: string;
  thumbnail_url: string | null;
  currency_code: CurrencyCode;
  price_cents: number;
  buyer_currency_display?: BuyerCurrencyDisplay;
  quantity_remaining: number | null;
  pwyw: { suggested_price_cents: number | null } | null;
  installment_plan: { number_of_installments: number } | null;
  is_preorder: boolean;
  is_tiered_membership: boolean;
  is_legacy_subscription: boolean;
  is_multiseat_license: boolean;
  is_quantity_enabled: boolean;
  free_trial: FreeTrial | null;
  // The product setting stays true when this buyer's lapsed membership makes the trial unavailable.
  free_trial_enabled?: boolean;
  restart_without_charge?: boolean;
  restart_credit_cents?: number | undefined;
  restart_previous_price_cents?: number | undefined;
  restart_schedule?: RestartSchedule | undefined;
  // Either an SKU or a variant from the user's first alive variant_category
  options: (Option & { upsell_offered_variant_id: string | null })[];
  recurrences: Recurrences | null;
  duration_in_months: number | null;
  native_type: ProductNativeType;
  custom_fields: CustomFieldDescriptor[];
  require_shipping: boolean;
  paypal_order_merchant_id?: string | null;
  supports_paypal: "native" | "braintree" | null;
  paypal_card_funding_disabled: boolean;
  has_offer_codes: boolean;
  has_tipping_enabled: boolean;
  analytics: AnalyticsData;
  exchange_rate: number;
  rental: Rental | null;
  shippable_country_codes: string[];
  ships_nowhere?: boolean;
  ppp_details: PurchasingPowerParityDetails | null;
  upsell: Upsell | null;
  cross_sells: CrossSell[];
  archived: boolean;
  can_gift: boolean;
  bundle_products: {
    product_id: string;
    name: string;
    thumbnail_url: string | null;
    native_type: ProductNativeType;
    url: string;
    quantity: number;
    variant: { id: string; name: string } | null;
    custom_fields: CustomFieldDescriptor[];
  }[];
};

export type Upsell = {
  id: string;
  text: string;
  description: string;
};

export type DiscountCode = {
  code: string;
  products: Record<string, Discount>;
  fromUrl: boolean;
  // A seller's default the server weighs on every save, so removing it would only bring it back.
  automatic?: boolean;
};

export type CartItem = {
  product: Product;
  price: number;
  quantity: number;
  recurrence: RecurrenceId | null;
  option_id: string | null;
  recommended_by: string | null;
  affiliate_id: string | null;
  rent: boolean;
  url_parameters: Record<string, string>;
  referrer: string;
  recommender_model_name: string | null;
  accepted_offer?: {
    original_product_id?: string | null;
    id: string;
    original_variant_id?: string | null;
    discount?: Discount | null;
  } | null;
  call_start_time: string | null;
  pay_in_installments: boolean;
  force_new_subscription: boolean;
  // Server-signed proof the buyer just asked for this cancelled membership to be restarted. Only
  // present on a product added in this page load; saved cart lines never carry one.
  restart_intent?: string | null;
};

export type CrossSell = {
  id: string;
  replace_selected_products: boolean;
  text: string;
  description: string;
  offered_product: ProductToAdd;
  discount: Discount | null;
  ratings: { average: number; count: number } | null;
};

export type ProductToAdd = {
  product: Product;
  recurrence: RecurrenceId | null;
  price: number;
  option_id: string | null;
  rent: boolean;
  quantity: number | null;
  affiliate_id: string | null;
  recommended_by: string | null;
  call_start_time: string | null;
  accepted_offer: { id: string } | null;
  pay_in_installments: boolean;
  force_new_subscription: boolean;
  // Server-signed proof the buyer just asked for this cancelled membership to be restarted. Only
  // present on a product added in this page load; saved cart lines never carry one.
  restart_intent?: string | null;
};

export type CartState = {
  isGift?: boolean;
  items: CartItem[];
  discountCodes: DiscountCode[];
  returnUrl?: string;
  rejectPppDiscount?: boolean;
  email?: string | null;
};

export const convertToUSD = (item: CartItem, price: number) => price / item.product.exchange_rate;

// Copies the server's current exchange rates onto the cart the buyer is already holding,
// matching items by product permalink (the rate is a property of the product's listed
// currency, not of the selected option or quantity).
//
// The rate the checkout converts listed prices with is baked into the page props when the
// page renders, but the server refreshes stored rates every hour. A checkout left open
// across that refresh keeps converting at the old rate, which is how a buyer ends up
// confirming a local-currency total the charge then refuses to honour. The caller supplies
// the server's current rates, read out of the charge-refusal response itself; this merges
// only those rates back in, leaving everything
// the buyer chose (quantity, pay-what-you-want price, option, accepted offers, discounts)
// untouched. Returns the original cart object when no rate actually moved, so an unchanged
// cart doesn't trigger a needless save round-trip.
export const withRefreshedExchangeRates = (cart: CartState, refreshedRates: ReadonlyMap<string, number>): CartState => {
  const items = cart.items.map((item) => {
    const rate = refreshedRates.get(item.product.permalink);
    // Keep the rate the cart already has rather than adopting an unusable one: a rate of 0 would
    // make convertToUSD produce Infinity. This is defence for the exported helper rather than a
    // case the checkout reaches — refreshedRatesFromLineItems already drops non-positive rates
    // before building the map, and that is where the server's 0.0 for an unknown currency is
    // actually filtered out.
    if (rate === undefined || !(rate > 0) || rate === item.product.exchange_rate) return item;
    return { ...item, product: { ...item.product, exchange_rate: rate } };
  });
  return items.some((item, index) => item !== cart.items[index]) ? { ...cart, items } : cart;
};
export const noChargeToday = (item: CartItem, cart: CartState, isGift = cart.isGift) =>
  !isGift &&
  (!!item.product.free_trial ||
    !!item.product.restart_without_charge ||
    (item.product.restart_previous_price_cents !== undefined && !!getDiscountedPrice(cart, item).withoutCharge));

// The cart save re-quotes trial eligibility after the buyer enters an email. Keep the buyer's
// unsaved choices and restart token; only the server's trial answer may replace this field.
const freeTrialLineKey = (item: CartItem) => `${item.product.permalink} ${item.option_id ?? ""}`;
export const withSavedFreeTrialEligibility = (cart: CartState, savedCart: CartState): CartState => {
  if (!Array.isArray(savedCart.items)) return cart;
  const savedProducts = new Map(savedCart.items.map((item) => [freeTrialLineKey(item), item.product]));
  const items = cart.items.map((item) => {
    const saved = savedProducts.get(freeTrialLineKey(item));
    if (saved?.free_trial === undefined) return item;
    if (
      saved.free_trial?.duration.amount === item.product.free_trial?.duration.amount &&
      saved.free_trial?.duration.unit === item.product.free_trial?.duration.unit &&
      !!saved.restart_without_charge === !!item.product.restart_without_charge &&
      saved.restart_credit_cents === item.product.restart_credit_cents &&
      saved.restart_previous_price_cents === item.product.restart_previous_price_cents &&
      saved.restart_schedule?.plan_change_blocked === item.product.restart_schedule?.plan_change_blocked &&
      saved.restart_schedule?.previous_offer_id === item.product.restart_schedule?.previous_offer_id &&
      saved.restart_schedule?.discount_payments_left === item.product.restart_schedule?.discount_payments_left &&
      saved.restart_schedule?.custom_price_cents === item.product.restart_schedule?.custom_price_cents &&
      saved.restart_schedule?.current_price_cents === item.product.restart_schedule?.current_price_cents &&
      saved.restart_schedule?.has_original_discount === item.product.restart_schedule?.has_original_discount &&
      saved.restart_schedule?.has_limited_discount === item.product.restart_schedule?.has_limited_discount &&
      saved.restart_schedule?.change_at_renewal === item.product.restart_schedule?.change_at_renewal &&
      saved.restart_schedule?.payments_left === item.product.restart_schedule?.payments_left &&
      saved.restart_schedule?.next_charge_at === item.product.restart_schedule?.next_charge_at &&
      saved.restart_schedule?.last_charge_at === item.product.restart_schedule?.last_charge_at
    )
      return item;
    return {
      ...item,
      product: {
        ...item.product,
        free_trial: saved.free_trial,
        restart_without_charge: !!saved.restart_without_charge,
        restart_credit_cents: saved.restart_credit_cents,
        restart_previous_price_cents: saved.restart_previous_price_cents,
        restart_schedule: saved.restart_schedule,
      },
    };
  });
  return items.some((item, index) => item !== cart.items[index]) ? { ...cart, items } : cart;
};

// A change of tier must not clear a pending confirmation for this membership.
export const trialConfirmationKey = (item: CartItem) => item.product.permalink;

export const freeTrialChanges = (before: CartState, after: CartState) => {
  const trialsBefore = new Map(before.items.map((item) => [trialConfirmationKey(item), noChargeToday(item, before)]));
  const withdrawn: string[] = [];
  const restored: string[] = [];
  for (const item of after.items) {
    const key = trialConfirmationKey(item);
    const hadTrial = trialsBefore.get(key);
    if (hadTrial === undefined || hadTrial === noChargeToday(item, after)) continue;
    (hadTrial ? withdrawn : restored).push(key);
  }
  return { withdrawn, restored };
};

export const findCartItem = (cart: CartState, permalink: string, optionId: string | null) =>
  cart.items.find((item) => item.product.permalink === permalink && item.option_id === optionId);

export const ACCEPTED_OFFER_UNAVAILABLE_ERROR_CODE = "accepted_offer_unavailable";

// Refused lines go back into the cart for the buyer to retry. The server's refreshed product never carries
// the accepted offer, so keep it from the cart item: dropping it charges list price after a reload. Only the
// server knows whether the offer still applies, so drop it once a refusal says it doesn't.
export const cartItemsForRetry = (lines: { item: CartItem; result: LineItemResult | undefined }[]): CartItem[] =>
  lines.flatMap(({ item, result }) => {
    if (!result || result.success) return [];
    const updated = result.updated_product;
    const offerRefused = "error_code" in result && result.error_code === ACCEPTED_OFFER_UNAVAILABLE_ERROR_CODE;
    return {
      ...item,
      ...updated,
      // The error response can include the public trial. Only a fresh cart quote can restore it.
      product:
        updated?.product && item.product.free_trial_enabled && !item.product.free_trial
          ? {
              ...updated.product,
              free_trial: null,
              restart_without_charge: !!item.product.restart_without_charge,
              restart_credit_cents: item.product.restart_credit_cents,
              restart_previous_price_cents: item.product.restart_previous_price_cents,
              restart_schedule: item.product.restart_schedule,
            }
          : (updated?.product ?? item.product),
      quantity: updated?.quantity || item.quantity,
      accepted_offer: offerRefused ? null : (item.accepted_offer ?? null),
    };
  });

type DiscountedPrice = {
  discount:
    | { type: "code"; value: Discount; code: string }
    | { type: "cross-sell"; value: Discount }
    | { type: "ppp" }
    | null;
  price: number;
  planPrice?: number;
  withoutCharge?: boolean;
};

export const hasUnsupportedRestartDiscount = (item: CartItem, discounted: DiscountedPrice) => {
  const { discount } = discounted;
  const schedule = item.product.restart_schedule;
  // A fixed plan cannot replace its original purchase to add or clear a discount.
  if (schedule?.payments_left != null)
    return !!schedule.has_original_discount || discount?.type === "code" || discount?.type === "cross-sell";
  const deferred =
    schedule?.custom_price_cents !== undefined
      ? (discounted.planPrice ?? discounted.price) < schedule.custom_price_cents
      : schedule?.change_at_renewal || discounted.withoutCharge;
  return (
    !!deferred &&
    discounted.price > 0 &&
    (discount?.type === "code" || discount?.type === "cross-sell") &&
    (discount.value.duration_in_billing_cycles != null || !!schedule?.has_limited_discount)
  );
};

const discountCycles = ({ discount }: DiscountedPrice) =>
  discount?.type === "code" || discount?.type === "cross-sell" ? discount.value.duration_in_billing_cycles : null;

const isRestart = (item: CartItem) =>
  !!item.product.restart_schedule ||
  !!item.product.restart_without_charge ||
  item.product.restart_credit_cents !== undefined;

export const getDiscountedRestartRenewal = (item: CartItem, discounted: DiscountedPrice) => {
  const cycles = discountCycles(discounted);
  if (!cycles || !isRestart(item)) return null;

  // Only a payment uses a cycle. Credit for unused time applies to today's charge alone.
  const paidToday = item.product.restart_without_charge || discounted.withoutCharge ? 0 : 1;
  const remaining = (item.product.restart_schedule?.payments_left ?? Infinity) - paidToday;
  const count = Math.min(cycles - paidToday, remaining);
  if (count <= 0) return null;
  return { price: discounted.planPrice ?? discounted.price, count, throughEnd: count === remaining };
};

export const getRenewalPrice = (item: CartItem, discounted: DiscountedPrice) => {
  const cycles = discountCycles(discounted);
  if (cycles === 1 || (cycles && isRestart(item))) return item.price * item.quantity;
  return discounted.planPrice ?? discounted.price;
};

const hasMetCartDiscountConditions = (cart: CartState, item: CartItem, discount: Discount) =>
  hasMetDiscountConditions(
    discount,
    cart.items
      .filter(
        (cartItem) =>
          cartItem.product.permalink === item.product.permalink &&
          discountAppliesToOption(discount, cartItem.product, cartItem.option_id),
      )
      .reduce((total, cartItem) => total + cartItem.quantity, 0),
  ) &&
  (!discount.minimum_amount_cents ||
    cart.items
      .filter(
        ({ product, option_id }) =>
          // A null product_ids means the code is universal, so it scopes to its owner's catalogue:
          // another creator's lines in a multi-seller cart must not count toward this code's minimum
          // (the server refuses the code in that case, so showing the discount would be a lie).
          (discount.product_ids
            ? discount.product_ids.includes(product.id)
            : product.creator.id === item.product.creator.id) &&
          !discount.excluded_product_ids?.includes(product.id) &&
          discountAppliesToOption(discount, product, option_id),
      )
      .reduce((total, cartItem) => total + cartItem.price * cartItem.quantity, 0) >= discount.minimum_amount_cents);

export const checkoutDiscount = (discount: Discount | null | undefined, isGift = false) => {
  if (!isGift || !discount) return discount;
  if (discount.existing_customers_only) return null;
  if (discount.type === "percent" && discount.gift_percents != null)
    return { ...discount, percents: discount.gift_percents };
  return discount;
};

const remainingDiscount = (cart: CartState, item: CartItem, value?: Discount | null) => {
  const discount = checkoutDiscount(value, cart.isGift);
  const schedule = item.product.restart_schedule;
  if (
    cart.isGift ||
    !discount?.duration_offer_code_id ||
    discount.duration_offer_code_id !== schedule?.previous_offer_id ||
    schedule.discount_payments_left === undefined
  )
    return discount;
  if (schedule.discount_payments_left === 0) return null;
  return { ...discount, duration_in_billing_cycles: schedule.discount_payments_left };
};

const getNonCodeDiscountedPrice = (cart: CartState, item: CartItem): DiscountedPrice => {
  const schedule = item.product.restart_schedule;
  const keptPrice = cart.isGift ? undefined : schedule?.current_price_cents;
  let applicable: DiscountedPrice = { discount: null, price: keptPrice ?? item.price * item.quantity };
  const offer = remainingDiscount(cart, item, item.accepted_offer?.discount);
  if (offer) {
    if (keptPrice !== undefined && schedule?.payments_left != null) return applicable;
    const discounted = applyOfferCodeToCents(offer, item.price) * item.quantity;
    if (discounted < applicable.price)
      applicable = { discount: { type: "cross-sell", value: offer }, price: discounted };
    return applicable;
  }
  if (item.product.ppp_details && !cart.rejectPppDiscount) {
    const pppDiscountedPrice = computeDiscountedPrice(item.price * item.quantity, null, item.product);
    if (
      keptPrice !== undefined
        ? pppDiscountedPrice.value === keptPrice && keptPrice < item.price * item.quantity
        : pppDiscountedPrice.value < applicable.price
    )
      applicable = { discount: { type: "ppp" }, price: pppDiscountedPrice.value };
  }
  return applicable;
};

const getDiscountedPriceForItem = (
  cart: CartState,
  item: CartItem,
  remainingOncePerCartDiscounts: Map<string, number>,
): DiscountedPrice => {
  let applicable = getNonCodeDiscountedPrice(cart, item);
  let winningOncePerCartAllocation: { key: string; cents: number; remaining: number } | null = null;
  for (const [discountCodeIndex, discountCode] of cart.discountCodes.entries()) {
    // The buyer cannot remove an automatic code. Keep the agreed price on a fixed plan.
    if (!cart.isGift && item.product.restart_schedule?.payments_left != null && discountCode.automatic) continue;
    const discount = remainingDiscount(cart, item, discountCode.products[item.product.permalink]);
    if (!discount) continue;
    if (!discountAppliesToOption(discount, item.product, item.option_id)) continue;
    if (!hasMetCartDiscountConditions(cart, item, discount)) continue;
    const oncePerCart = discount.type === "fixed" && discount.once_per_cart;
    const allocationKey = oncePerCart
      ? `${item.product.creator.id}:${discount.once_per_cart_id ?? `${discountCodeIndex}:${discountCode.code}`}`
      : null;
    const configuredAmount = oncePerCart ? (discount.once_per_cart_amount_cents ?? discount.cents) : 0;
    const remaining = allocationKey ? (remainingOncePerCartDiscounts.get(allocationKey) ?? configuredAmount) : 0;
    const fullPrice = item.price * item.quantity;
    let allocatedCents = oncePerCart ? Math.min(remaining, fullPrice) : 0;
    const priceAfterAllocation = fullPrice - allocatedCents;
    const minimumPrice = getMinPriceCents(item.product.currency_code);
    if (priceAfterAllocation > 0 && priceAfterAllocation < minimumPrice) {
      allocatedCents = Math.max(fullPrice - minimumPrice, 0);
    }
    if (oncePerCart && allocatedCents <= 0) continue;
    const discounted = oncePerCart
      ? fullPrice - allocatedCents
      : applyOfferCodeToCents(discount, item.price) * item.quantity;
    if (discounted <= applicable.price) {
      const effectiveDiscount = oncePerCart ? { ...discount, cents: allocatedCents } : discount;
      applicable = { discount: { type: "code", value: effectiveDiscount, code: discountCode.code }, price: discounted };
      winningOncePerCartAllocation = allocationKey ? { key: allocationKey, cents: allocatedCents, remaining } : null;
    }
  }
  if (winningOncePerCartAllocation) {
    remainingOncePerCartDiscounts.set(
      winningOncePerCartAllocation.key,
      winningOncePerCartAllocation.remaining - winningOncePerCartAllocation.cents,
    );
  }
  return applicable;
};

export function getDiscountedPrice(cart: CartState, item: CartItem, sourceItem: CartItem = item): DiscountedPrice {
  const candidates = getDiscountCandidates(cart, item, sourceItem);

  const remainingOncePerCartDiscounts = new Map<string, number>();
  for (const candidate of candidates) {
    const discountedPrice = getDiscountedPriceForItem(cart, candidate.item, remainingOncePerCartDiscounts);
    if (!candidate.isTarget) continue;
    const credit = item.product.restart_credit_cents;
    if (cart.isGift || credit === undefined) return discountedPrice;
    // A free plan starts now. A cheaper paid plan starts at renewal. Neither charges today.
    if (
      discountedPrice.price === 0 ||
      discountedPrice.price === item.product.restart_schedule?.custom_price_cents ||
      discountedPrice.price < (item.product.restart_previous_price_cents ?? 0)
    ) {
      return { ...discountedPrice, withoutCharge: true };
    }
    return {
      ...discountedPrice,
      price: Math.max(discountedPrice.price - credit, getMinPriceCents(item.product.currency_code)),
      planPrice: discountedPrice.price,
    };
  }

  throw new Error("Discount target is missing from the candidate list");
}

const getDiscountCandidates = (cart: CartState, item: CartItem, sourceItem: CartItem) => {
  const alternativeSavingsCents = (candidate: CartItem) => {
    const fullPrice = candidate.price * candidate.quantity;
    return fullPrice - getNonCodeDiscountedPrice(cart, candidate).price;
  };
  const candidates = cart.items.map((candidate, index) => ({
    item: candidate === sourceItem ? item : candidate,
    isTarget: candidate === sourceItem,
    index,
    alternativeSavingsCents: alternativeSavingsCents(candidate === sourceItem ? item : candidate),
  }));
  if (!candidates.some(({ isTarget }) => isTarget)) {
    candidates.push({
      item,
      isTarget: true,
      index: candidates.length,
      alternativeSavingsCents: alternativeSavingsCents(item),
    });
  }
  candidates.sort((left, right) => {
    const savingsDifference = left.alternativeSavingsCents - right.alternativeSavingsCents;
    if (savingsDifference !== 0) return savingsDifference;
    if (left.item.product.permalink !== right.item.product.permalink)
      return left.item.product.permalink < right.item.product.permalink ? -1 : 1;
    return left.index - right.index;
  });
  return candidates;
};

export function newCartState(): CartState {
  return { items: [], discountCodes: [] };
}

export type Result = { item: CartItem; result: LineItemResult };
