import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { PLACEHOLDER_CART_ITEM } from "$app/utils/cart";

import { type CartItem, type CartState, newCartState } from "$app/components/Checkout/cartState";

import { rememberRestartIntents, restoreRestartIntents } from "./restartIntentStore";

const recurrences = {
  default: "yearly" as const,
  enabled: [{ recurrence: "yearly" as const, price_cents: 1000, id: "y" }],
};

const line = (
  permalink: string,
  { recurring = true, intent }: { recurring?: boolean; intent?: string } = {},
): CartItem => ({
  ...PLACEHOLDER_CART_ITEM,
  product: { ...PLACEHOLDER_CART_ITEM.product, permalink, recurrences: recurring ? recurrences : null },
  recurrence: recurring ? "yearly" : null,
  ...(intent ? { restart_intent: intent } : {}),
});

const cartOf = (...items: CartItem[]): CartState => ({ ...newCartState(), items });

// Vitest runs in a node environment with no sessionStorage, so install a minimal in-memory
// implementation that behaves like the browser API for these tests.
const installSessionStorage = () => {
  const store = new Map<string, string>();
  vi.stubGlobal("sessionStorage", {
    getItem: (key: string) => store.get(key) ?? null,
    setItem: (key: string, value: string) => store.set(key, value),
    removeItem: (key: string) => store.delete(key),
    clear: () => store.clear(),
  });
};

describe("restart intent store", () => {
  beforeEach(() => {
    installSessionStorage();
    sessionStorage.clear();
  });

  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it("keeps the new subscription choice on reload only for the same buyer", () => {
    const item = { ...line("studio", { intent: "signed" }), force_new_subscription: true };
    rememberRestartIntents(cartOf(item), sessionStorage, 1_000, "owner");
    expect(
      restoreRestartIntents(cartOf(line("studio")), sessionStorage, 2_000, "owner").items[0]?.force_new_subscription,
    ).toBe(true);
    for (const buyerId of ["other", undefined]) {
      const restored = restoreRestartIntents(cartOf(line("studio")), sessionStorage, 2_000, buyerId);
      expect(restored.items[0]?.force_new_subscription).toBeFalsy();
      expect(restored.items[0]?.restart_intent).toBeUndefined();
    }
  });

  it("gives a reloaded page's membership line the intent its arrival was given", () => {
    rememberRestartIntents(cartOf(line("fqhgoy", { intent: "signed-intent" })), sessionStorage, 1_000);

    const reloaded = restoreRestartIntents(
      cartOf(line("fqhgoy"), line("pack", { recurring: false })),
      sessionStorage,
      2_000,
    );

    expect(reloaded.items.map((i) => [i.product.permalink, i.restart_intent])).toEqual([
      ["fqhgoy", "signed-intent"],
      ["pack", undefined],
    ]);
  });

  it("discards the restart intent when the buyer signs in or changes accounts", () => {
    for (const buyer of [undefined, "first"]) {
      rememberRestartIntents(cartOf(line("studio", { intent: "token" })), sessionStorage, 1_000, buyer);
      expect(
        restoreRestartIntents(cartOf(line("studio")), sessionStorage, 2_000, "second").items[0]?.restart_intent,
      ).toBeUndefined();
    }
  });

  it("gives nothing to a tab that never arrived through the link (the saved cart alone)", () => {
    const cart = restoreRestartIntents(cartOf(line("fqhgoy")), sessionStorage);

    expect(cart.items[0]?.restart_intent).toBeUndefined();
  });

  it("gives nothing back once the server token's hour is over", () => {
    rememberRestartIntents(cartOf(line("fqhgoy", { intent: "signed-intent" })), sessionStorage, 0);

    const cart = restoreRestartIntents(cartOf(line("fqhgoy")), sessionStorage, 60 * 60 * 1000);

    expect(cart.items[0]?.restart_intent).toBeUndefined();
  });

  it("keeps the first storage time when the same intent is remembered again", () => {
    rememberRestartIntents(cartOf(line("fqhgoy", { intent: "signed-intent" })), sessionStorage, 0);
    rememberRestartIntents(cartOf(line("fqhgoy", { intent: "signed-intent" })), sessionStorage, 59 * 60 * 1000);

    const cart = restoreRestartIntents(cartOf(line("fqhgoy")), sessionStorage, 60 * 60 * 1000);

    expect(cart.items[0]?.restart_intent).toBeUndefined();
  });

  it("forgets the intent when the line leaves the cart, so a later re-added line has none", () => {
    rememberRestartIntents(cartOf(line("fqhgoy", { intent: "signed-intent" })), sessionStorage);
    rememberRestartIntents(cartOf(line("pack", { recurring: false })), sessionStorage);

    const cart = restoreRestartIntents(cartOf(line("fqhgoy")), sessionStorage);

    expect(cart.items[0]?.restart_intent).toBeUndefined();
  });

  it("keeps a fresher intent from a new arrival over the stored one", () => {
    rememberRestartIntents(cartOf(line("fqhgoy", { intent: "old-intent" })), sessionStorage);

    const cart = restoreRestartIntents(cartOf(line("fqhgoy", { intent: "new-intent" })), sessionStorage);

    expect(cart.items[0]?.restart_intent).toBe("new-intent");
  });

  it("reads unreadable storage as nothing stored", () => {
    sessionStorage.setItem("checkout:restart_intents", "{not json");
    expect(restoreRestartIntents(cartOf(line("fqhgoy")), sessionStorage).items[0]?.restart_intent).toBeUndefined();

    sessionStorage.setItem("checkout:restart_intents", JSON.stringify({ fqhgoy: { token: 1, storedAt: "x" } }));
    expect(restoreRestartIntents(cartOf(line("fqhgoy")), sessionStorage).items[0]?.restart_intent).toBeUndefined();
  });

  it("does nothing without storage", () => {
    expect(() => rememberRestartIntents(cartOf(line("fqhgoy", { intent: "x" })), null)).not.toThrow();
    expect(restoreRestartIntents(cartOf(line("fqhgoy")), null).items[0]?.restart_intent).toBeUndefined();
  });
});
