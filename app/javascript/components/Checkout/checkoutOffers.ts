import { sortBy } from "lodash-es";

import {
  type CartItem,
  type CartState,
  type CrossSell,
  findCartItem,
  lacksMainProduct,
} from "$app/components/Checkout/cartState";
import { type OfferedUpsell } from "$app/components/Checkout/UpsellModal";

export type CheckoutOffer = (CrossSell & { type: "cross-sell" }) | (OfferedUpsell & { type: "upsell" });

const isSource = (crossSell: CrossSell, item: CartItem) =>
  item.product.cross_sells.some(({ id }) => id === crossSell.id);

// The seller of the product that carries the offer can offer a product they are an affiliate of.
export const isOtherSellersOffer = (offer: CheckoutOffer, cart: CartState) =>
  offer.type === "cross-sell" &&
  cart.items.some(
    (item) => isSource(offer, item) && item.product.creator.id !== offer.offered_product.product.creator.id,
  );

// Also covers items a replacement bundle already contains, such as an add-on accepted earlier. Those
// carry no cross-sells of their own, so their source alone would not remove them.
export const isReplacedBy = (crossSell: CrossSell, item: CartItem) =>
  isSource(crossSell, item) ||
  crossSell.offered_product.product.bundle_products.some(({ product_id }) => product_id === item.product.id);

// An offer that replaces a membership must not change the length the buyer picked for it. When the
// replaced picks differ, "ends" wins, because the buyer must never start open-ended billing unasked.
export const keepPickedLength = (
  crossSell: CrossSell,
  cart: CartState,
): Pick<CrossSell["offered_product"], "renews_after_duration"> => {
  if (!crossSell.replace_selected_products || !crossSell.offered_product.product.membership_length_choice) return {};
  const picks = cart.items.filter((item) => item.product.membership_length_choice && isReplacedBy(crossSell, item));
  return picks.length > 0 ? { renews_after_duration: picks.every((item) => !!item.renews_after_duration) } : {};
};

// The server refuses an accepted add-on once the product it was offered with has left the cart.
const strandsAcceptedAddOn = (crossSell: CrossSell, cart: CartState) =>
  crossSell.replace_selected_products &&
  cart.items.some(
    (addOn) =>
      addOn.accepted_offer?.original_product_id &&
      addOn.accepted_offer.original_product_id !== addOn.product.id &&
      !isReplacedBy(crossSell, addOn) &&
      cart.items.some(
        (item) => item.product.id === addOn.accepted_offer?.original_product_id && isReplacedBy(crossSell, item),
      ),
  );

const strandsProductNotSoldAlone = (crossSell: CrossSell, cart: CartState) => {
  if (!crossSell.replace_selected_products) return false;
  const kept = cart.items.filter((item) => !isReplacedBy(crossSell, item));
  return kept.some((item) => lacksMainProduct(item, [...kept, crossSell.offered_product]));
};

const isInCartBundle = (cart: CartState, productId: string) =>
  cart.items.some(({ product }) => product.bundle_products.some(({ product_id }) => product_id === productId));

export const offerApplies = (offer: CheckoutOffer, cart: CartState) =>
  offer.type === "cross-sell"
    ? cart.items.some((item) => isSource(offer, item)) &&
      !findCartItem(cart, offer.offered_product.product.permalink, offer.offered_product.option_id) &&
      !isInCartBundle(cart, offer.offered_product.product.id) &&
      !strandsAcceptedAddOn(offer, cart) &&
      !strandsProductNotSoldAlone(offer, cart)
    : cart.items.includes(offer.item) && !findCartItem(cart, offer.item.product.permalink, offer.offeredOption.id);

export const offersForCart = (cart: CartState, completedOfferIds: ReadonlySet<string>): CheckoutOffer[] => {
  const crossSells = new Map(cart.items.flatMap(({ product }) => product.cross_sells).map((c) => [c.id, c]));
  const offers: CheckoutOffer[] = [
    // Replacements first: one accepted after an add-on would remove the product the add-on needs.
    ...[...crossSells.values()]
      .sort((a, b) => Number(b.replace_selected_products) - Number(a.replace_selected_products))
      .map((crossSell) => ({ type: "cross-sell", ...crossSell }) as const),
    ...cart.items.flatMap((item) => {
      const currentOption = item.product.options.find(({ id }) => id === item.option_id);
      const offeredOption = item.product.options.find(({ id }) => id === currentOption?.upsell_offered_variant_id);
      return item.product.upsell && offeredOption
        ? [{ type: "upsell", ...item.product.upsell, item, offeredOption } as const]
        : [];
    }),
  ];
  return sortBy(
    offers.filter((offer) => !completedOfferIds.has(offer.id) && offerApplies(offer, cart)),
    // Offers the seller has not placed keep the order above, after the placed ones.
    ({ position }) => position ?? Number.MAX_SAFE_INTEGER,
  );
};
