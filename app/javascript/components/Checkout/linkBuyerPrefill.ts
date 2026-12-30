import * as React from "react";

import { isNumber, isRecord, isString } from "$app/utils/guards";

import { type CartState } from "$app/components/Checkout/cartState";
import { sessionStorageOrNull } from "$app/components/Checkout/restartIntentStore";

const STORAGE_KEY = "checkout:link_buyer";
const MAX_AGE_MS = 60_000;

type Buyer = { email: string; fullName: string; country: string };

type PrefillKey = { cartId: string | null; scope: string };

// An absent feature prop disables storage. A null ID means the first save has not answered yet.
export const buyerPrefillKey = (
  cartId: string | null | undefined,
  userId: string | undefined,
  cart: CartState,
): PrefillKey | null => {
  if (cartId === undefined || !cart.items.length) return null;
  const items = cart.items.map(({ product, option_id }) => `${product.id}:${option_id ?? ""}`).sort();
  return { cartId, scope: JSON.stringify([userId, items]) };
};

export const restoreBuyerPrefill = (key: PrefillKey | null, countries: Record<string, string>): Buyer | null => {
  if (!key?.cartId) return null;
  const navigation = performance.getEntriesByType("navigation")[0];
  if (!navigation || !("type" in navigation) || navigation.type !== "reload") return null;

  try {
    const saved: unknown = JSON.parse(sessionStorageOrNull()?.getItem(STORAGE_KEY) ?? "null");
    if (
      isRecord(saved) &&
      saved.scope === key.scope &&
      (saved.cartId === null || saved.cartId === key.cartId) &&
      isNumber(saved.at) &&
      saved.at <= Date.now() &&
      Date.now() - saved.at < MAX_AGE_MS &&
      isString(saved.email) &&
      isString(saved.fullName) &&
      isString(saved.country) &&
      isString(countries[saved.country])
    )
      return { email: saved.email, fullName: saved.fullName, country: saved.country };
  } catch {
    // Blocked storage or unreadable data leaves the checkout defaults in place.
  }
  return null;
};

// Checkout strips the link parameters. Hand only these fields to a reload of this tab,
// without writing on every keystroke or adding them to a shared cart.
export const useRememberBuyerPrefill = (key: PrefillKey | null, { email, fullName, country }: Buyer) => {
  const { cartId, scope } = key ?? {};
  React.useEffect(() => {
    try {
      sessionStorageOrNull()?.removeItem(STORAGE_KEY);
    } catch {
      // Some browsers block all storage in private tabs.
    }
  }, []);

  React.useEffect(() => {
    if (!scope) return;
    const save = () => {
      try {
        sessionStorageOrNull()?.setItem(
          STORAGE_KEY,
          JSON.stringify({ cartId, scope, email, fullName, country, at: Date.now() }),
        );
      } catch {
        // Checkout also works when the browser refuses storage.
      }
    };
    window.addEventListener("pagehide", save);
    return () => window.removeEventListener("pagehide", save);
  }, [cartId, scope, email, fullName, country]);
};
