import { isNumber, isRecord } from "$app/utils/guards";
import { freeSignupSummary } from "$app/utils/purchaseConfirmation";

import { type Creator, type Result } from "$app/components/Checkout/cartState";

// A buyer who goes back after paying loads the checkout again, and its cart is empty by then. This tab's
// sessionStorage keeps what was bought, so that page can lead to the purchase.
const STORAGE_KEY = "checkout:completed_purchase";
const MAX_AGE_MS = 60 * 60 * 1000;

export type CompletedPurchase = {
  free: boolean;
  items: { id: string; name: string; thumbnailUrl: string | null; contentUrl: string | null }[];
  // Only when one seller sold everything.
  store: { name: string; url: string; avatarUrl: string } | null;
};

const isStringOrNull = (value: unknown): value is string | null => value === null || typeof value === "string";

const isItem = (value: unknown): value is CompletedPurchase["items"][number] =>
  isRecord(value) &&
  typeof value.id === "string" &&
  typeof value.name === "string" &&
  isStringOrNull(value.thumbnailUrl) &&
  isStringOrNull(value.contentUrl);

const isStore = (value: unknown): value is CompletedPurchase["store"] =>
  value === null ||
  (isRecord(value) &&
    typeof value.name === "string" &&
    typeof value.url === "string" &&
    typeof value.avatarUrl === "string");

const soleCreator = (results: Result[]): Creator | null => {
  const creator = results[0]?.item.product.creator;
  return creator && results.every(({ item }) => item.product.creator.id === creator.id) ? creator : null;
};

export const rememberCompletedPurchase = (results: Result[], storage: Storage | null, now = Date.now()) => {
  if (!storage) return;
  const creator = soleCreator(results);
  const purchase: CompletedPurchase = {
    free: freeSignupSummary(results).free,
    items: results.flatMap(({ result, item }) =>
      result.success
        ? {
            id: result.id,
            name: [item.product.name, result.variants_displayable].filter(Boolean).join(" "),
            thumbnailUrl: item.product.thumbnail_url,
            contentUrl: result.content_url,
          }
        : [],
    ),
    store: creator ? { name: creator.name, url: creator.profile_url, avatarUrl: creator.avatar_url } : null,
  };
  try {
    storage.setItem(STORAGE_KEY, JSON.stringify({ ...purchase, at: now }));
  } catch {
    // Storage full or blocked: the next load shows the general empty cart.
  }
};

// Anything unreadable (blocked storage, bad JSON, another shape) reads as "nothing bought".
export const recallCompletedPurchase = (storage: Storage | null, now = Date.now()): CompletedPurchase | null => {
  try {
    const stored: unknown = JSON.parse(storage?.getItem(STORAGE_KEY) ?? "null");
    if (!isRecord(stored) || !isNumber(stored.at) || now - stored.at >= MAX_AGE_MS) return null;
    const { free, items, store } = stored;
    if (typeof free !== "boolean") return null;
    if (!Array.isArray(items) || !items.length || !items.every(isItem) || !isStore(store)) return null;
    return { free, items, store };
  } catch {
    return null;
  }
};

export const forgetCompletedPurchase = (storage: Storage | null) => {
  try {
    storage?.removeItem(STORAGE_KEY);
  } catch {
    // Blocked storage holds nothing to forget.
  }
};
