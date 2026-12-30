import { beforeEach, describe, expect, it } from "vitest";

import { PLACEHOLDER_CART_ITEM } from "$app/utils/cart";

import { type CartItem, type CartState, newCartState } from "$app/components/Checkout/cartState";

import { rememberNewSubscriptions, restoreNewSubscriptions } from "./newSubscriptionStore";

const line = (permalink: string, extra: Partial<CartItem> = {}): CartItem => ({
  ...PLACEHOLDER_CART_ITEM,
  product: {
    ...PLACEHOLDER_CART_ITEM.product,
    permalink,
    recurrences: { default: "monthly", enabled: [{ recurrence: "monthly", price_cents: 900, id: "m" }] },
  },
  recurrence: "monthly",
  force_new_subscription: false,
  ...extra,
});
const cartOf = (...items: CartItem[]): CartState => ({ ...newCartState(), items });

let values: Map<string, string>;
let storage: Storage;
const restored = (cart: CartState, arrived: string[] = [], now = 2_000) =>
  restoreNewSubscriptions(cart, arrived, storage, now).items.map((item) => item.force_new_subscription);

describe("new subscription store", () => {
  beforeEach(() => {
    values = new Map();
    storage = {
      get length() {
        return values.size;
      },
      key: (index) => [...values.keys()][index] ?? null,
      getItem: (key) => values.get(key) ?? null,
      setItem: (key, value) => void values.set(key, value),
      removeItem: (key) => void values.delete(key),
      clear: () => values.clear(),
    };
  });

  it("gives the choice back to the same membership after a page load", () => {
    rememberNewSubscriptions(cartOf(line("club", { force_new_subscription: true }), line("other")), storage, 1_000);
    expect(restored(cartOf(line("club"), line("other")))).toEqual([true, false]);
  });

  it("does not override a line that just arrived, or one that restarts the old membership", () => {
    rememberNewSubscriptions(cartOf(line("club", { force_new_subscription: true })), storage, 1_000);
    expect(restored(cartOf(line("club")), ["club"])).toEqual([false]);
    expect(restored(cartOf(line("club", { restart_intent: "signed" })))).toEqual([false]);
  });

  it("forgets the choice when the line leaves the cart, and after an hour", () => {
    rememberNewSubscriptions(cartOf(line("club", { force_new_subscription: true })), storage, 0);
    expect(restored(cartOf(line("club")), [], 60 * 60 * 1000)).toEqual([false]);
    rememberNewSubscriptions(cartOf(), storage, 1_000);
    expect(restored(cartOf(line("club")))).toEqual([false]);
  });

  it("treats unreadable or missing storage as nothing stored", () => {
    storage.setItem("checkout:new_subscriptions", "{not json");
    expect(restored(cartOf(line("club")))).toEqual([false]);
    expect(restoreNewSubscriptions(cartOf(line("club")), [], null).items[0]?.force_new_subscription).toBe(false);
  });

  it("keeps the original expiry when checkout saves a restored choice", () => {
    const minute = 60 * 1000;
    rememberNewSubscriptions(cartOf(line("club", { force_new_subscription: true })), storage, 0);
    const reload = restoreNewSubscriptions(cartOf(line("club")), [], storage, 55 * minute);
    expect(reload.items[0]?.force_new_subscription).toBe(true);
    rememberNewSubscriptions(reload, storage, 55 * minute);
    expect(restored(cartOf(line("club")), [], 59 * minute)).toEqual([true]);
    expect(restored(cartOf(line("club")), [], 65 * minute)).toEqual([false]);
  });
});
