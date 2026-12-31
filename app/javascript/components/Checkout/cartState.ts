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
import { MembershipLengthChoice, RecurrenceId } from "$app/utils/recurringPricing";

import type { WithdrawalConsentTerms } from "$app/components/Checkout/withdrawalConsent";
import {
  Rental,
  Option,
  Recurrences,
  PurchasingPowerParityDetails,
  computeDiscountedPrice,
  hasMetDiscountConditions,
} from "$app/components/Product/ConfigurationSelector";

export type Creator = { name: string; profile_url: string; avatar_url: string; id: string };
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
  // Set by the server when this line restarts the signed-in buyer's lapsed membership, which is
  // charged at once with no free trial.
  restarts_lapsed_membership?: boolean;
  restart_url?: string;
  // Either an SKU or a variant from the user's first alive variant_category
  options: (Option & { upsell_offered_variant_id: string | null })[];
  recurrences: Recurrences | null;
  duration_in_months: number | null;
  membership_length_choice?: MembershipLengthChoice | null;
  native_type: ProductNativeType;
  // Null when the product needs no consent; see Product::WithdrawalConsent on the server.
  withdrawal_consent?: WithdrawalConsentTerms | null;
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
  // Set when the product isn't sold on its own, so the cart must hold one it is sold with: any other
  // product of the seller, or one of these.
  add_on_only?: boolean;
  sold_with?: { any: boolean; permalinks: string[] };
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
  position: number | null;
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
  renews_after_duration?: boolean;
  force_new_subscription: boolean;
  // Server-signed proof the buyer just asked for this cancelled membership to be restarted. Only
  // present on a product added in this page load; saved cart lines never carry one.
  restart_intent?: string | null;
};

export type CrossSell = {
  id: string;
  position: number | null;
  replace_selected_products: boolean;
  text: string;
  description: string;
  offered_product: ProductToAdd;
  // The offers that the offered product carries too.
  offered_product_cross_sell_ids: string[];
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
  renews_after_duration?: boolean;
  force_new_subscription: boolean;
  // Server-signed proof the buyer just asked for this cancelled membership to be restarted. Only
  // present on a product added in this page load; saved cart lines never carry one.
  restart_intent?: string | null;
};

// Why a /checkout link added nothing. See CheckoutPresenter#sold_out_arrival_notice.
export type ArrivalNotice = {
  message: string;
  // The link comes after the message, and can be a part of its last sentence.
  url: string | null;
  link_text?: string;
  message_after_link?: string;
  variant?: "warning";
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
export const usesFreeTrial = (item: CartItem) =>
  !!item.product.free_trial && (!item.product.restarts_lapsed_membership || item.force_new_subscription);

export const hasFreeTrial = (item: CartItem, isGift: boolean) => usesFreeTrial(item) && !isGift;

export const findCartItem = (cart: CartState, permalink: string, optionId: string | null) =>
  cart.items.find((item) => item.product.permalink === permalink && item.option_id === optionId);

// Another add-on doesn't count: two of them would sell each other. The server checks the same at payment.
export const lacksMainProduct = (
  { product }: Pick<CartItem, "product">,
  lines: Pick<CartItem, "product">[],
): boolean => {
  const { sold_with: soldWith } = product;
  return (
    !!soldWith &&
    !lines.some(
      ({ product: other }) =>
        !other.add_on_only &&
        !other.sold_with &&
        (soldWith.any ? other.creator.id === product.creator.id : soldWith.permalinks.includes(other.permalink)),
    )
  );
};

// An add-on leaves the cart with the last product it is sold with. One that had no such product
// before doesn't: the removed product has nothing to do with it.
export const cartItemsWithout = (items: CartItem[], removed: CartItem) => {
  const others = items.filter((item) => item !== removed);
  return others.filter((item) => lacksMainProduct(item, items) || !lacksMainProduct(item, others));
};

export const ACCEPTED_OFFER_UNAVAILABLE_ERROR_CODE = "accepted_offer_unavailable";

// Refused lines go back into the cart for the buyer to retry. The server's refreshed product never carries
// the accepted offer, so keep it from the cart item: dropping it charges list price after a reload. Only the
// server knows whether the offer still applies, so drop it once a refusal says it doesn't.
// It also answers with defaults for the buyer's other choices and for who referred them, so those stay as the
// cart has them. Installments go only when the seller no longer offers a plan.
export const cartItemsForRetry = (lines: { item: CartItem; result: LineItemResult | undefined }[]): CartItem[] =>
  lines.flatMap(({ item, result }) => {
    if (!result || result.success) return [];
    const updated = result.updated_product;
    const offerRefused = "error_code" in result && result.error_code === ACCEPTED_OFFER_UNAVAILABLE_ERROR_CODE;
    const { installment_plan } = updated?.product ?? item.product;
    return {
      ...item,
      ...updated,
      pay_in_installments: item.pay_in_installments && installment_plan !== null,
      call_start_time: item.call_start_time,
      force_new_subscription: item.force_new_subscription,
      recommender_model_name: item.recommender_model_name,
      quantity: updated?.quantity || item.quantity,
      affiliate_id: item.affiliate_id,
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

const getNonCodeDiscountedPrice = (cart: CartState, item: CartItem): DiscountedPrice => {
  let applicable: DiscountedPrice = { discount: null, price: item.price * item.quantity };
  const offer = checkoutDiscount(item.accepted_offer?.discount, cart.isGift);
  if (offer) {
    const discounted = applyOfferCodeToCents(offer, item.price) * item.quantity;
    if (discounted < applicable.price)
      applicable = { discount: { type: "cross-sell", value: offer }, price: discounted };
    return applicable;
  }
  if (item.product.ppp_details && !cart.rejectPppDiscount) {
    const pppDiscountedPrice = computeDiscountedPrice(item.price * item.quantity, null, item.product);
    if (pppDiscountedPrice.value < applicable.price)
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
    const discount = checkoutDiscount(discountCode.products[item.product.permalink], cart.isGift);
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
    if (candidate.isTarget) return discountedPrice;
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

// A printed copy sold as one version of a digital product. The other versions stay digital.
export const isPrintedEditionItem = (item: CartItem) =>
  item.product.options.some((option) => option.id === item.option_id && option.requires_shipping);

export const itemRequiresShipping = (item: CartItem) => item.product.require_shipping || isPrintedEditionItem(item);

// The product carries the printed copy's destinations, and they must not limit where its ebook can be sold.
export const getShippableCountryCodes = (item: CartItem) =>
  item.product.options.some((option) => option.requires_shipping) && !isPrintedEditionItem(item)
    ? []
    : (item.product.options.find((option) => option.id === item.option_id)?.shippable_country_codes ??
      item.product.shippable_country_codes);

export const itemShipsNowhere = (item: CartItem) =>
  item.product.ships_nowhere === true || (isPrintedEditionItem(item) && getShippableCountryCodes(item).length === 0);
