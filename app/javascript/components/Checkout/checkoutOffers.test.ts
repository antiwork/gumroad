import { expect, it } from "vitest";

import { PLACEHOLDER_CART_ITEM } from "$app/utils/cart";

import { type CartItem, type CrossSell } from "$app/components/Checkout/cartState";
import { offersForCart } from "$app/components/Checkout/checkoutOffers";

const cartItem = (id: string, cross_sells: CrossSell[] = []): CartItem => ({
  ...PLACEHOLDER_CART_ITEM,
  product: { ...PLACEHOLDER_CART_ITEM.product, id, permalink: id, cross_sells },
});

const addOn = (id: string, position: number | null): CrossSell => ({
  id,
  position,
  replace_selected_products: false,
  text: "",
  description: "",
  offered_product: { ...cartItem(`${id}-product`), accepted_offer: null },
  offered_product_cross_sell_ids: [],
  discount: null,
  ratings: null,
});

it("keeps the order of each seller in a cart with several sellers", () => {
  const cart = {
    items: [
      cartItem("first-seller-product", [addOn("first-seller-9", 9), addOn("first-seller-2", 2)]),
      cartItem("second-seller-product", [addOn("second-seller-unplaced", null), addOn("second-seller-0", 0)]),
    ],
    discountCodes: [],
  };

  expect(offersForCart(cart, new Set()).map(({ id }) => id)).toEqual([
    "second-seller-0",
    "first-seller-2",
    "first-seller-9",
    "second-seller-unplaced",
  ]);
});
