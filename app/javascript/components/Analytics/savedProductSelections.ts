// Named sets of products in the analytics filter. A seller whose catalogue is one series of
// installments re-checks the same products by hand on every visit to /dashboard/sales, because the
// filter only ever holds the current selection. A saved selection names that set once and applies it
// in one click.
//
// Stored in localStorage, keyed per seller id, all access wrapped because localStorage can throw
// (Safari private browsing, disabled storage); when it cannot be read the filter degrades to the
// plain checkboxes it had before. A missing or malformed entry is dropped, never repaired in place,
// so a bad write from an older build cannot wedge the control.

import { cast } from "$app/utils/cast";

export type SavedProductSelection = {
  name: string;
  // `unique_permalink` of the selected products. A product the seller later deletes simply no longer
  // matches anything, which the display count re-derives against the live catalogue.
  permalinks: string[];
};

const STORAGE_KEY_PREFIX = "gr_analytics_saved_product_selections:";

// A seller may keep a handful of sets (one per series); the cap keeps a shared browser's entry small.
export const MAX_SAVED_SELECTIONS = 20;
export const MAX_SELECTION_NAME_LENGTH = 40;

const storageKey = (sellerId: string | null) => `${STORAGE_KEY_PREFIX}${sellerId ?? "anonymous"}`;

const isSelection = (value: unknown): value is SavedProductSelection => {
  if (typeof value !== "object" || value === null) return false;
  const { name, permalinks } = cast<Record<string, unknown>>(value);
  return (
    typeof name === "string" &&
    name.length > 0 &&
    Array.isArray(permalinks) &&
    permalinks.every((permalink) => typeof permalink === "string")
  );
};

const readAll = (sellerId: string | null): SavedProductSelection[] => {
  try {
    const raw = localStorage.getItem(storageKey(sellerId));
    if (!raw) return [];
    const parsed: unknown = JSON.parse(raw);
    if (!Array.isArray(parsed)) return [];
    return parsed.filter(isSelection).slice(0, MAX_SAVED_SELECTIONS);
  } catch {
    return [];
  }
};

const writeAll = (sellerId: string | null, selections: SavedProductSelection[]): void => {
  try {
    localStorage.setItem(storageKey(sellerId), JSON.stringify(selections));
  } catch {
    // Best effort: the selection still applies for this page load.
  }
};

export const loadSavedSelections = (sellerId: string | null): SavedProductSelection[] => readAll(sellerId);

// Newest first, so the set the seller just saved is the one at the top of the list. A name already
// in use is replaced rather than duplicated (case-insensitive, so "Series" cannot shadow "series"),
// which is also how the seller re-saves an edited set under the same name.
export const saveSelection = (sellerId: string | null, name: string, permalinks: string[]): SavedProductSelection[] => {
  const trimmed = name.trim().slice(0, MAX_SELECTION_NAME_LENGTH);
  if (!trimmed || permalinks.length === 0) return readAll(sellerId);

  const selection = { name: trimmed, permalinks: [...new Set(permalinks)] };
  const others = readAll(sellerId).filter((saved) => saved.name.toLowerCase() !== trimmed.toLowerCase());
  const selections = [selection, ...others].slice(0, MAX_SAVED_SELECTIONS);
  writeAll(sellerId, selections);
  return selections;
};

export const removeSelection = (sellerId: string | null, name: string): SavedProductSelection[] => {
  const selections = readAll(sellerId).filter((saved) => saved.name.toLowerCase() !== name.toLowerCase());
  writeAll(sellerId, selections);
  return selections;
};
