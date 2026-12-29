import { isNumber, isRecord } from "$app/utils/guards";

import { type CartState } from "$app/components/Checkout/cartState";

// A buyer can choose to buy a membership again as a new one. The saved cart leaves that choice out so
// it never reaches a later visit, but a declined card sends the buyer back through a page load, and the
// second try was then refused or restarted the old membership. This tab's sessionStorage keeps the
// choice for that load.
const STORAGE_KEY = "checkout:new_subscriptions";
const MAX_AGE_MS = 60 * 60 * 1000;

// Anything unreadable (blocked storage, bad JSON, another shape) reads as "nothing stored".
const read = (storage: Storage): Record<string, unknown> => {
  try {
    const parsed: unknown = JSON.parse(storage.getItem(STORAGE_KEY) ?? "{}");
    return isRecord(parsed) ? parsed : {};
  } catch {
    return {};
  }
};

/** Gives the choice back to saved lines. A line that just arrived through a link carries its own. */
export const restoreNewSubscriptions = (
  cart: CartState,
  arrivedPermalinks: string[],
  storage: Storage | null,
  now = Date.now(),
): CartState => {
  if (!storage) return cart;
  const stored = read(storage);
  for (const item of cart.items) {
    const { permalink, recurrences } = item.product;
    if (!recurrences || item.restart_intent || arrivedPermalinks.includes(permalink)) continue;
    const storedAt = stored[permalink];
    if (isNumber(storedAt) && now - storedAt < MAX_AGE_MS) item.force_new_subscription = true;
  }
  return cart;
};

/** Keeps exactly the choices of the lines now in the cart; a removed or bought line loses its choice. */
export const rememberNewSubscriptions = (
  cart: CartState,
  storage: Storage | null,
  arrivedAt = Date.now(),
  arrivedPermalinks: string[] = [],
) => {
  if (!storage) return;
  const stored = read(storage);
  const chosen = cart.items
    .filter((item) => item.force_new_subscription)
    .map(({ product: { permalink } }) => {
      const storedAt = stored[permalink];
      return [permalink, isNumber(storedAt) && !arrivedPermalinks.includes(permalink) ? storedAt : arrivedAt];
    });
  try {
    if (chosen.length) storage.setItem(STORAGE_KEY, JSON.stringify(Object.fromEntries(chosen)));
    else storage.removeItem(STORAGE_KEY);
  } catch {
    // Storage full or blocked: the next load asks the buyer to choose again.
  }
};
