import { describe, expect, it } from "vitest";

import { PLACEHOLDER_CART_ITEM } from "$app/utils/cart";

import { type CartItem, type CartState, type CrossSell, type Product } from "$app/components/Checkout/cartState";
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

const product = (permalink: string, overrides: Partial<Product> = {}): Product => ({
  ...cartItem(permalink).product,
  ...overrides,
});

const crossSell = (offered: Product, overrides: Partial<CrossSell> = {}): CrossSell => ({
  ...addOn(`offer-of-${offered.permalink}`, null),
  offered_product: { ...cartItem(offered.permalink), product: offered, accepted_offer: null },
  ...overrides,
});

const offeredIn = (...products: Product[]) => {
  const cart: CartState = {
    items: products.map((product) => ({ ...cartItem(product.permalink), product })),
    discountCodes: [],
  };
  return offersForCart(cart, new Set()).map(({ id }) => id);
};

describe("offersForCart with a product that isn't sold on its own", () => {
  const workbook = (permalinks: string[]) => product("workbook", { sold_with: { any: false, permalinks } });
  const replacement = crossSell(product("deluxe"), { replace_selected_products: true });

  it("offers it with a product it is sold with", () => {
    expect(offeredIn(product("course", { cross_sells: [crossSell(workbook(["course"]))] }))).toEqual([
      "offer-of-workbook",
    ]);
  });

  it("does not count a replacement add-on as a main product for a universal offer", () => {
    const replacement = crossSell(product("extra", { add_on_only: true }), { replace_selected_products: true });
    const course = product("course", { cross_sells: [replacement] });
    const notes = product("notes", { sold_with: { any: true, permalinks: [] } });

    expect(offeredIn(course, notes)).toEqual([]);
    expect(offeredIn(course, notes, product("pro"))).toEqual(["offer-of-extra"]);
  });

  it("skips a replacement that leaves it without a product it is sold with", () => {
    const course = product("course", { cross_sells: [replacement] });

    expect(offeredIn(course, workbook(["course"]))).toEqual([]);
  });

  it.each([
    ["the replacement is a product it is sold with", ["course", "deluxe"], []],
    ["another product it is sold with stays in the cart", ["course", "pro"], [product("pro")]],
  ])("keeps the replacement when %s", (_, permalinks, others) => {
    const course = product("course", { cross_sells: [replacement] });

    expect(offeredIn(course, workbook(permalinks), ...others)).toEqual(["offer-of-deluxe"]);
  });
});
