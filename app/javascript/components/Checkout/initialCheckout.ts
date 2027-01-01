import { type AnalyticsData } from "$app/parsers/product";
import { type BeginCheckoutEvent } from "$app/utils/user_analytics";

import {
  type CartItem,
  type CartState,
  convertToUSD,
  findCartItem,
  getDiscountedPrice,
  newCartState,
  type ProductToAdd,
} from "$app/components/Checkout/cartState";

// Query-string params that Gumroad consumes itself and should NOT be forwarded
// as arbitrary product url_parameters.
const GUMROAD_PARAMS = [
  "product",
  "option",
  "recurrence",
  "quantity",
  "price",
  "recommended_by",
  "affiliate_id",
  "affiliate_clicked_at",
  "referrer",
  "rent",
  "recommender_model_name",
  "call_start_time",
  "pay_in_installments",
  "renews_after_duration",
  "force_new_subscription",
  "clear_cart",
  "code",
  "wanted",
  "email",
  "as_modal",
  "as_embed",
  "debug",
  // The lists of a link that names several products.
  "product[]",
  "option[]",
  "variant[]",
  "quantity[]",
];

const sellerUrlParameters = (entries: Iterable<[string, string]>): Record<string, string> =>
  Object.fromEntries([...entries].filter(([key]) => !GUMROAD_PARAMS.includes(key)));

// A buyer holds at most one tier/billing period of a recurring product, so arriving with a
// different option replaces that line instead of adding a second subscription to the order.
const findLineToReplace = (cart: CartState, product: ProductToAdd) =>
  product.product.recurrences
    ? cart.items.find((item) => item.product.permalink === product.product.permalink)
    : findCartItem(cart, product.product.permalink, product.option_id);

const lineKey = (product: ProductToAdd) =>
  product.product.recurrences ? product.product.permalink : `${product.product.permalink} ${product.option_id ?? ""}`;

const addProduct = ({
  cart,
  product,
  url,
  referrer,
}: {
  cart: CartState;
  product: ProductToAdd;
  url: URL;
  referrer: string | null;
}) => {
  const existing = findLineToReplace(cart, product);

  const option = product.product.options.find(({ id }) => id === product.option_id);
  const newItem = {
    ...product,
    quantity: Math.min(
      product.quantity || 1,
      (option ? option.quantity_left : product.product.quantity_remaining) ?? Infinity,
    ),
    url_parameters: sellerUrlParameters(url.searchParams.entries()),
    referrer: referrer || "direct",
    recommender_model_name: url.searchParams.get("recommender_model_name"),
  };
  if (existing) Object.assign(existing, newItem);
  else cart.items.unshift(newItem);
  // A saved or merged cart can already hold several tiers of one membership; keep only this one.
  if (product.product.recurrences)
    cart.items = cart.items.filter(
      (item) => item.product.permalink !== product.product.permalink || item === (existing ?? newItem),
    );
};

export type InitialCheckout = {
  cart: CartState;
  // The buyer tried to add more than max_allowed_cart_products; the caller must
  // surface the "too many products" alert (a side effect kept out of this pure fn).
  overLimit: boolean;
  // Sellers whose third-party analytics should be initialized, once, on mount.
  sellersToTrack: { id: string; analytics: AnalyticsData }[];
  // begin_checkout events that should fire, once, on mount.
  beginCheckoutEvents: BeginCheckoutEvent[];
};

/**
 * Pure computation of the initial checkout cart and the one-time tracking
 * intentions for the checkout page.
 *
 * This function MUST stay free of side effects (no analytics calls, no alerts,
 * no DOM mutation). It is invoked from a `useRef` initializer in the checkout
 * page precisely because Inertia's `useForm` re-invokes a *function* initializer
 * on every render; any side effect placed inline there fires on every render and
 * (on the add_products arrival flow) re-emitted begin_checkout/pixel events until
 * mobile Safari crashed. See gumroad-private#658. The caller flushes the returned
 * `overLimit` / `sellersToTrack` / `beginCheckoutEvents` exactly once via useRunOnce.
 */
export const computeInitialCheckout = ({
  cart,
  clearCart,
  addProducts,
  maxAllowedCartProducts,
  url,
  documentReferrer,
}: {
  cart: CartState | null;
  clearCart: boolean;
  addProducts: ProductToAdd[];
  maxAllowedCartProducts: number;
  url: URL;
  documentReferrer: string;
}): InitialCheckout => {
  const initialCart = clearCart ? newCartState() : (cart ?? newCartState());
  // A cart saved before all of these names were filtered here can still hold some of them.
  for (const item of initialCart.items) item.url_parameters = sellerUrlParameters(Object.entries(item.url_parameters));
  const urlReferrer = url.searchParams.get("referrer");
  const referrer = urlReferrer && decodeURIComponent(urlReferrer);
  const returnUrl = referrer || documentReferrer;
  if (returnUrl) initialCart.returnUrl = returnUrl;

  const newLineKeys = new Set(addProducts.filter((product) => !findLineToReplace(initialCart, product)).map(lineKey));
  const collapsedLines = [...new Set(addProducts.filter((product) => product.product.recurrences).map(lineKey))].reduce(
    (count, permalink) =>
      count + Math.max(0, initialCart.items.filter((item) => item.product.permalink === permalink).length - 1),
    0,
  );
  if (initialCart.items.length - collapsedLines + newLineKeys.size > maxAllowedCartProducts) {
    initialCart.items = initialCart.items.slice(0, maxAllowedCartProducts);
    return { cart: initialCart, overLimit: true, sellersToTrack: [], beginCheckoutEvents: [] };
  }

  const sellersToTrack: { id: string; analytics: AnalyticsData }[] = [];
  const beginCheckoutEvents: BeginCheckoutEvent[] = [];

  if (addProducts.length) {
    for (const product of [...addProducts].reverse()) {
      addProduct({ cart: initialCart, product, url, referrer });
    }

    const creatorCarts = new Map<string, CartItem[]>();
    for (const item of initialCart.items) {
      sellersToTrack.push({ id: item.product.creator.id, analytics: item.product.analytics });

      creatorCarts.set(item.product.creator.id, [...(creatorCarts.get(item.product.creator.id) ?? []), item]);
    }

    for (const [creatorId, creatorCart] of creatorCarts) {
      const products = creatorCart.map((item) => {
        const linePriceUsd = convertToUSD(item, getDiscountedPrice(initialCart, item).price) / 100.0;
        return {
          permalink: item.product.permalink,
          name: item.product.name,
          quantity: item.quantity,
          price: linePriceUsd / item.quantity,
        };
      });
      beginCheckoutEvents.push({
        action: "begin_checkout",
        seller_id: creatorId,
        price: products.reduce((sum, { price, quantity }) => sum + price * quantity, 0),
        products,
      });
    }

    initialCart.rejectPppDiscount = false;
  }

  return { cart: initialCart, overLimit: false, sellersToTrack, beginCheckoutEvents };
};
