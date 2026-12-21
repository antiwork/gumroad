import { isNumber, isRecord, isString } from "$app/utils/guards";

import { type CartState } from "$app/components/Checkout/cartState";

// A restart intent is issued only on the page load that arrives through a product link, and saved
// cart lines never carry one. Reloading that checkout tab would otherwise drop it, and the payment
// for a lapsed membership is then refused. The intent is kept in this tab's sessionStorage (never
// the saved cart, so another device or a later visit cannot supply it) and given back on reload
// to the line of the same product. The server still checks the signature, product, buyer, expiry
// and that it was issued after the latest cancellation.
const STORAGE_KEY = "checkout:restart_intents";
// The server token lives for an hour; one held longer is useless, so it is not given back.
const MAX_AGE_MS = 60 * 60 * 1000;

type StoredIntent = { token: string; storedAt: number; newSubscriptionFor?: string };
type StoredIntents = Record<string, StoredIntent>;

const isStoredIntent = (value: unknown): value is StoredIntent =>
  isRecord(value) && isString(value.token) && isNumber(value.storedAt);

// Anything unreadable (blocked storage, bad JSON, another shape) reads as "nothing stored".
const read = (storage: Storage): StoredIntents => {
  try {
    const parsed: unknown = JSON.parse(storage.getItem(STORAGE_KEY) ?? "{}");
    if (!isRecord(parsed)) return {};
    const intents: StoredIntents = {};
    for (const [permalink, value] of Object.entries(parsed)) if (isStoredIntent(value)) intents[permalink] = value;
    return intents;
  } catch {
    return {};
  }
};

/** Gives each restartable line without an intent the one this tab stored for its product. */
export const restoreRestartIntents = (
  cart: CartState,
  storage: Storage | null,
  now = Date.now(),
  buyerId?: string,
): CartState => {
  if (!storage) return cart;
  const stored = read(storage);
  for (const item of cart.items) {
    if (item.restart_intent || !item.product.recurrences) continue;
    const entry = stored[item.product.permalink];
    if (!entry || now - entry.storedAt >= MAX_AGE_MS) continue;
    // A buyer who chose a new subscription never consented to restart the old one.
    if (entry.newSubscriptionFor !== undefined) {
      if (!buyerId || entry.newSubscriptionFor !== buyerId) continue;
      item.force_new_subscription = true;
    }
    item.restart_intent = entry.token;
  }
  return cart;
};

/** Keeps exactly the intents of the lines now in the cart; a removed line loses its intent. */
export const rememberRestartIntents = (
  cart: CartState,
  storage: Storage | null,
  now = Date.now(),
  buyerId?: string,
) => {
  if (!storage) return;
  const previous = read(storage);
  const next: StoredIntents = {};
  for (const item of cart.items) {
    if (!item.restart_intent) continue;
    const kept = previous[item.product.permalink];
    if (item.force_new_subscription && !buyerId) continue;
    next[item.product.permalink] = {
      token: item.restart_intent,
      storedAt: kept?.token === item.restart_intent ? kept.storedAt : now,
      ...(item.force_new_subscription && buyerId ? { newSubscriptionFor: buyerId } : {}),
    };
  }
  try {
    if (Object.keys(next).length) storage.setItem(STORAGE_KEY, JSON.stringify(next));
    else storage.removeItem(STORAGE_KEY);
  } catch {
    // Storage full or blocked: the reload falls back to the server's refusal message.
  }
};

export const sessionStorageOrNull = (): Storage | null => {
  try {
    return window.sessionStorage;
  } catch {
    return null;
  }
};
