// @vitest-environment happy-dom
import { cleanup, renderHook } from "@testing-library/react";
import { afterEach, expect, it, vi } from "vitest";

import { PLACEHOLDER_CART_ITEM } from "$app/utils/cart";

import { newCartState } from "$app/components/Checkout/cartState";

import { buyerPrefillKey, restoreBuyerPrefill, useRememberBuyerPrefill } from "./linkBuyerPrefill";

const cart = { ...newCartState(), items: [PLACEHOLDER_CART_ITEM] };
const key = buyerPrefillKey("cart", "buyer", cart);
const buyer = { email: "jane@example.com", fullName: "Jane Doe", country: "DE" };
const countries = { DE: "Germany" };

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  vi.useRealTimers();
  sessionStorage.clear();
});

it("restores only a reload of the same buyer's current cart", () => {
  vi.useFakeTimers();
  const navigation = { type: "navigate" };
  vi.stubGlobal("performance", { now: () => 0, getEntriesByType: () => [navigation] });
  renderHook(() => useRememberBuyerPrefill(key, buyer));
  window.dispatchEvent(new Event("pagehide"));
  expect(restoreBuyerPrefill(key, countries)).toBeNull();

  navigation.type = "reload";
  expect(restoreBuyerPrefill(key, countries)).toEqual(buyer);
  expect(restoreBuyerPrefill(buyerPrefillKey("other", "buyer", cart), countries)).toBeNull();
  expect(restoreBuyerPrefill(buyerPrefillKey("cart", undefined, cart), countries)).toBeNull();
  expect(restoreBuyerPrefill(buyerPrefillKey("cart", "buyer", newCartState()), countries)).toBeNull();
  expect(restoreBuyerPrefill(null, countries)).toBeNull();
  expect(restoreBuyerPrefill(key, {})).toBeNull();

  vi.advanceTimersByTime(60_000);
  expect(restoreBuyerPrefill(key, countries)).toBeNull();
});

it("covers a reload before the first save responds only for the same buyer and items", () => {
  vi.stubGlobal("performance", { now: () => 0, getEntriesByType: () => [{ type: "reload" }] });
  const saving = buyerPrefillKey(null, "buyer", cart);
  renderHook(() => useRememberBuyerPrefill(saving, buyer));
  window.dispatchEvent(new Event("pagehide"));
  expect(restoreBuyerPrefill(key, countries)).toEqual(buyer);
  expect(restoreBuyerPrefill(saving, countries)).toBeNull();
  expect(restoreBuyerPrefill(buyerPrefillKey("cart", "other", cart), countries)).toBeNull();
  const changed = { ...cart, items: [{ ...PLACEHOLDER_CART_ITEM, option_id: "different" }] };
  expect(restoreBuyerPrefill(buyerPrefillKey("cart", "buyer", changed), countries)).toBeNull();
  expect(buyerPrefillKey(undefined, "buyer", cart)).toBeNull();
});

it("keeps checkout usable when the browser blocks storage", () => {
  vi.stubGlobal("performance", { now: () => 0, getEntriesByType: () => [{ type: "reload" }] });
  const blocked = () => {
    throw new Error("Blocked");
  };
  vi.stubGlobal("sessionStorage", { getItem: blocked, setItem: blocked, removeItem: blocked });
  renderHook(() => useRememberBuyerPrefill(key, buyer));
  window.dispatchEvent(new Event("pagehide"));
  expect(restoreBuyerPrefill(key, countries)).toBeNull();
});
