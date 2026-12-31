import { describe, expect, it } from "vitest";

import { PLACEHOLDER_CART_ITEM } from "$app/utils/cart";

import { type ProductToAdd } from "$app/components/Checkout/cartState";

import { computeInitialCheckout } from "./initialCheckout";

const baseProduct = PLACEHOLDER_CART_ITEM.product;

const makeProductToAdd = (overrides: {
  permalink: string;
  creatorId: string;
  price?: number;
  optionId?: string | null;
  withAnalytics?: boolean;
}): ProductToAdd => ({
  product: {
    ...baseProduct,
    permalink: overrides.permalink,
    creator: { ...baseProduct.creator, id: overrides.creatorId },
    analytics: overrides.withAnalytics
      ? { google_analytics_id: "GA-1", facebook_pixel_id: null, tiktok_pixel_id: null, free_sales: false }
      : baseProduct.analytics,
  },
  recurrence: null,
  price: overrides.price ?? 100,
  option_id: overrides.optionId ?? null,
  rent: false,
  quantity: 1,
  affiliate_id: null,
  recommended_by: null,
  call_start_time: null,
  accepted_offer: null,
  pay_in_installments: false,
  force_new_subscription: false,
});

const makeArgs = (
  addProducts: ProductToAdd[],
  overrides: Partial<Parameters<typeof computeInitialCheckout>[0]> = {},
) => ({
  cart: null,
  clearCart: false,
  addProducts,
  maxAllowedCartProducts: 50,
  url: new URL("https://gumroad.com/checkout"),
  documentReferrer: "",
  ...overrides,
});

describe("computeInitialCheckout", () => {
  it("emits exactly one begin_checkout event per seller (no per-render duplication) — gumroad-private#658", () => {
    const products = [
      makeProductToAdd({ permalink: "a", creatorId: "seller-1" }),
      makeProductToAdd({ permalink: "b", creatorId: "seller-1" }),
      makeProductToAdd({ permalink: "c", creatorId: "seller-2" }),
    ];

    const result = computeInitialCheckout(makeArgs(products));

    expect(result.beginCheckoutEvents).toHaveLength(2);
    const sellerIds = result.beginCheckoutEvents.map((e) => e.seller_id).sort();
    expect(sellerIds).toEqual(["seller-1", "seller-2"]);
    expect(result.beginCheckoutEvents.map((e) => e.action)).toEqual(["begin_checkout", "begin_checkout"]);
  });

  it("reports per-unit product prices and a quantity-adjusted checkout total", () => {
    const products = [
      { ...makeProductToAdd({ permalink: "a", creatorId: "seller-1", price: 500 }), quantity: 3 },
      { ...makeProductToAdd({ permalink: "b", creatorId: "seller-1", price: 250 }), quantity: 1 },
    ];

    const result = computeInitialCheckout(makeArgs(products));

    expect(result.beginCheckoutEvents).toEqual([
      {
        action: "begin_checkout",
        seller_id: "seller-1",
        price: 17.5,
        products: [
          { permalink: "a", name: baseProduct.name, quantity: 3, price: 5 },
          { permalink: "b", name: baseProduct.name, quantity: 1, price: 2.5 },
        ],
      },
    ]);
  });

  it("is pure: repeated invocations on a shared multi-product array produce identical results (the render-loop regression + no input mutation)", () => {
    // Multi-element + a stable reference: if the function mutated the caller's
    // array (e.g. an in-place reverse), successive calls would diverge. A
    // single-element array would hide that, since reversing one item is a no-op.
    const products = [
      makeProductToAdd({ permalink: "a", creatorId: "seller-1" }),
      makeProductToAdd({ permalink: "b", creatorId: "seller-2" }),
    ];
    const orderBefore = products.map((p) => p.product.permalink);

    // Simulate the multiple renders that the old function-initializer triggered.
    const cartOrders = Array.from({ length: 10 }, () =>
      computeInitialCheckout(makeArgs(products)).cart.items.map((i) => i.product.permalink),
    );

    // Every render must yield the same cart order...
    for (const order of cartOrders) expect(order).toEqual(cartOrders[0]);
    // ...and the caller's input array must never be mutated.
    expect(products.map((p) => p.product.permalink)).toEqual(orderBefore);
  });

  it("collects sellers to track, deduped per begin_checkout but one tracking entry per cart item", () => {
    const products = [
      makeProductToAdd({ permalink: "a", creatorId: "seller-1", withAnalytics: true }),
      makeProductToAdd({ permalink: "b", creatorId: "seller-2", withAnalytics: true }),
    ];

    const result = computeInitialCheckout(makeArgs(products));

    expect(result.sellersToTrack.map((s) => s.id).sort()).toEqual(["seller-1", "seller-2"]);
    expect(result.overLimit).toBe(false);
  });

  it("flags overLimit and does not emit tracking when the cart exceeds the max", () => {
    const products = [
      makeProductToAdd({ permalink: "a", creatorId: "seller-1" }),
      makeProductToAdd({ permalink: "b", creatorId: "seller-1" }),
      makeProductToAdd({ permalink: "c", creatorId: "seller-1" }),
    ];

    const result = computeInitialCheckout(makeArgs(products, { maxAllowedCartProducts: 2 }));

    expect(result.overLimit).toBe(true);
    expect(result.beginCheckoutEvents).toHaveLength(0);
    expect(result.sellersToTrack).toHaveLength(0);
  });

  it("emits no events when there are no add_products (direct cart visit)", () => {
    const result = computeInitialCheckout(makeArgs([]));

    expect(result.beginCheckoutEvents).toHaveLength(0);
    expect(result.sellersToTrack).toHaveLength(0);
    expect(result.overLimit).toBe(false);
    expect(result.cart.items).toHaveLength(0);
  });

  it("adds the products to the returned cart", () => {
    const products = [
      makeProductToAdd({ permalink: "a", creatorId: "seller-1" }),
      makeProductToAdd({ permalink: "b", creatorId: "seller-2" }),
    ];

    const result = computeInitialCheckout(makeArgs(products));

    expect(result.cart.items.map((i) => i.product.permalink).sort()).toEqual(["a", "b"]);
    expect(result.cart.rejectPppDiscount).toBe(false);
  });

  describe("a link that asks for an empty cart", () => {
    const arriving = makeProductToAdd({ permalink: "arriving", creatorId: "seller-1" });
    const url = new URL("https://gumroad.com/checkout?product=arriving&clear_cart=true&size=large");
    const savedCart = {
      ...computeInitialCheckout(makeArgs([makeProductToAdd({ permalink: "saved", creatorId: "seller-2" })])).cart,
      discountCodes: [{ code: "OLD", products: {}, fromUrl: false }],
    };

    it("holds only the arriving product, without the saved products and discount codes", () => {
      const result = computeInitialCheckout(makeArgs([arriving], { cart: savedCart, clearCart: true, url }));

      expect(result.cart.items.map((i) => i.product.permalink)).toEqual(["arriving"]);
      expect(result.cart.discountCodes).toEqual([]);
      expect(result.beginCheckoutEvents.map((e) => e.seller_id)).toEqual(["seller-1"]);
    });

    it("does not pass clear_cart on as one of the seller's own URL parameters", () => {
      const result = computeInitialCheckout(makeArgs([arriving], { cart: savedCart, clearCart: true, url }));

      expect(result.cart.items[0]?.url_parameters).toEqual({ size: "large" });
    });
  });

  it("does not pass the lists of a link to several products on as the seller's own URL parameters", () => {
    const url = new URL("https://gumroad.com/checkout?product[]=a&quantity[]=2&variant[]=Pro&option[]=&size=large");
    const result = computeInitialCheckout(
      makeArgs([makeProductToAdd({ permalink: "a", creatorId: "seller-1" })], { url }),
    );

    expect(result.cart.items[0]?.url_parameters).toEqual({ size: "large" });
  });

  describe("Gumroad's own link parameters", () => {
    const reserved =
      "code=A&wanted=true&referrer=x&email=a%40b.co&as_modal=true&as_embed=true&debug=1&affiliate_id=1&affiliate_clicked_at=1";

    it("keeps them out of an arriving product and passes the seller's own on", () => {
      const url = new URL(`https://gumroad.com/checkout?product=a&${reserved}&full_name=Jane&country=DE&size=large`);
      const result = computeInitialCheckout(
        makeArgs([makeProductToAdd({ permalink: "a", creatorId: "seller-1" })], { url }),
      );

      expect(result.cart.items[0]?.url_parameters).toEqual({ full_name: "Jane", country: "DE", size: "large" });
    });

    it("takes them out of a cart that was saved with them", () => {
      const { cart } = computeInitialCheckout(makeArgs([makeProductToAdd({ permalink: "a", creatorId: "seller-1" })]));
      for (const item of cart.items) item.url_parameters = { email: "a@b.co", wanted: "true", size: "large" };

      const result = computeInitialCheckout(makeArgs([], { cart }));

      expect(result.cart.items[0]?.url_parameters).toEqual({ size: "large" });
    });
  });

  describe("an arrival for a product already in the cart", () => {
    const recurrences = {
      default: "monthly" as const,
      enabled: [
        { recurrence: "monthly" as const, price_cents: 100, id: "m" },
        { recurrence: "yearly" as const, price_cents: 1000, id: "y" },
      ],
    };
    const membership = (optionId: string, recurrence: "monthly" | "yearly") => {
      const product = makeProductToAdd({ permalink: "space", creatorId: "seller-1", optionId });
      return { ...product, product: { ...product.product, recurrences }, recurrence };
    };
    const cartHolding = (product: ProductToAdd) =>
      computeInitialCheckout(makeArgs([product], { url: new URL("https://gumroad.com/checkout") })).cart;

    it("replaces the line when a recurring product arrives with a different tier and period", () => {
      const cart = cartHolding(membership("rocket", "monthly"));

      const result = computeInitialCheckout(makeArgs([membership("moon", "yearly")], { cart }));

      expect(result.overLimit).toBe(false);
      expect(result.cart.items.map((i) => [i.product.permalink, i.option_id, i.recurrence])).toEqual([
        ["space", "moon", "yearly"],
      ]);
    });

    it("contract only (passes without the feature): gives the replaced saved line the arriving restart intent and leaves other saved lines without one", () => {
      const savedMembership = membership("rocket", "monthly");
      const otherSavedLine = makeProductToAdd({ permalink: "pack", creatorId: "seller-1" });
      const cart = computeInitialCheckout(makeArgs([savedMembership, otherSavedLine])).cart;
      expect(cart.items.map((i) => i.restart_intent)).toEqual([undefined, undefined]);

      const result = computeInitialCheckout(
        makeArgs([{ ...membership("moon", "yearly"), restart_intent: "signed-intent" }], { cart }),
      );

      expect(result.cart.items.map((i) => [i.product.permalink, i.restart_intent])).toEqual([
        ["space", "signed-intent"],
        ["pack", undefined],
      ]);
    });

    it("keeps separate lines for different options of a non-recurring product", () => {
      const cart = cartHolding(makeProductToAdd({ permalink: "pack", creatorId: "seller-1", optionId: "small" }));

      const result = computeInitialCheckout(
        makeArgs([makeProductToAdd({ permalink: "pack", creatorId: "seller-1", optionId: "large" })], { cart }),
      );

      expect(result.cart.items.map((i) => i.option_id)).toEqual(["large", "small"]);
    });

    it("collapses tiers of the same membership a saved cart already holds into the arriving one", () => {
      const cart = cartHolding(membership("rocket", "monthly"));
      const galaxy = cartHolding(membership("galaxy", "monthly")).items[0];
      if (galaxy) cart.items.push(galaxy);

      const result = computeInitialCheckout(makeArgs([membership("moon", "yearly")], { cart }));

      expect(result.cart.items.map((i) => i.option_id)).toEqual(["moon"]);
    });

    it("counts two tiers of one membership arriving together as one line against the cart limit", () => {
      const cart = cartHolding(makeProductToAdd({ permalink: "other", creatorId: "seller-1" }));

      const result = computeInitialCheckout(
        makeArgs([membership("rocket", "monthly"), membership("moon", "yearly")], { cart, maxAllowedCartProducts: 2 }),
      );

      expect(result.overLimit).toBe(false);
      expect(result.cart.items.map((i) => [i.product.permalink, i.option_id])).toEqual([
        ["space", "rocket"],
        ["other", null],
      ]);
    });

    it("does not count a replaced recurring line against the cart limit", () => {
      const cart = cartHolding(membership("rocket", "monthly"));

      const result = computeInitialCheckout(
        makeArgs([membership("moon", "yearly")], { cart, maxAllowedCartProducts: 1 }),
      );

      expect(result.overLimit).toBe(false);
      expect(result.cart.items).toHaveLength(1);
    });
  });
});
