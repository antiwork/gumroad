import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import {
  MAX_SAVED_SELECTIONS,
  MAX_SELECTION_NAME_LENGTH,
  loadSavedSelections,
  removeSelection,
  saveSelection,
} from "$app/components/Analytics/savedProductSelections";

const KEY = "gr_analytics_saved_product_selections:seller-1";

// Vitest runs in a node environment with no localStorage, so install a minimal in-memory
// implementation that behaves like the browser API for these tests.
const installLocalStorage = () => {
  const store = new Map<string, string>();
  vi.stubGlobal("localStorage", {
    getItem: (key: string) => store.get(key) ?? null,
    setItem: (key: string, value: string) => store.set(key, value),
    removeItem: (key: string) => store.delete(key),
    clear: () => store.clear(),
  });
  return store;
};

beforeEach(() => {
  installLocalStorage();
});
afterEach(() => {
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe("savedProductSelections", () => {
  it("starts empty", () => {
    expect(loadSavedSelections("seller-1")).toEqual([]);
  });

  it("saves a named set and loads it back", () => {
    saveSelection("seller-1", "Season 1", ["a", "b"]);

    expect(loadSavedSelections("seller-1")).toEqual([{ name: "Season 1", permalinks: ["a", "b"] }]);
  });

  it("trims the name, drops duplicate permalinks and keeps the newest first", () => {
    saveSelection("seller-1", "  Season 1  ", ["a", "a", "b"]);
    const saved = saveSelection("seller-1", "Season 2", ["c"]);

    expect(saved).toEqual([
      { name: "Season 2", permalinks: ["c"] },
      { name: "Season 1", permalinks: ["a", "b"] },
    ]);
  });

  it("replaces a name already used, ignoring case", () => {
    saveSelection("seller-1", "Season 1", ["a"]);
    saveSelection("seller-1", "season 1", ["b"]);

    expect(loadSavedSelections("seller-1")).toEqual([{ name: "season 1", permalinks: ["b"] }]);
  });

  it("ignores a blank name or an empty set", () => {
    saveSelection("seller-1", "   ", ["a"]);
    saveSelection("seller-1", "Season 1", []);

    expect(loadSavedSelections("seller-1")).toEqual([]);
  });

  it("caps the number of saved selections", () => {
    for (let index = 0; index < MAX_SAVED_SELECTIONS + 5; index++) {
      saveSelection("seller-1", `Set ${index}`, ["a"]);
    }

    const saved = loadSavedSelections("seller-1");
    expect(saved).toHaveLength(MAX_SAVED_SELECTIONS);
    expect(saved[0]?.name).toBe(`Set ${MAX_SAVED_SELECTIONS + 4}`);
  });

  it("truncates a name that is too long", () => {
    saveSelection("seller-1", "x".repeat(MAX_SELECTION_NAME_LENGTH + 10), ["a"]);

    expect(loadSavedSelections("seller-1")[0]?.name).toHaveLength(MAX_SELECTION_NAME_LENGTH);
  });

  it("removes a selection", () => {
    saveSelection("seller-1", "Season 1", ["a"]);
    saveSelection("seller-1", "Season 2", ["b"]);

    expect(removeSelection("seller-1", "season 1")).toEqual([{ name: "Season 2", permalinks: ["b"] }]);
  });

  it("keeps sellers apart", () => {
    saveSelection("seller-1", "Season 1", ["a"]);

    expect(loadSavedSelections("seller-2")).toEqual([]);
  });

  it("falls back to the anonymous key without a seller", () => {
    saveSelection(null, "Season 1", ["a"]);

    expect(loadSavedSelections(null)).toEqual([{ name: "Season 1", permalinks: ["a"] }]);
    expect(loadSavedSelections("seller-1")).toEqual([]);
  });

  it("drops malformed stored entries instead of throwing", () => {
    localStorage.setItem(KEY, JSON.stringify([{ name: "Good", permalinks: ["a"] }, { name: 42 }, null, "nope"]));

    expect(loadSavedSelections("seller-1")).toEqual([{ name: "Good", permalinks: ["a"] }]);
  });

  it("drops a stored value that is not a list", () => {
    localStorage.setItem(KEY, JSON.stringify({ name: "Season 1" }));

    expect(loadSavedSelections("seller-1")).toEqual([]);
  });

  it("treats unparseable JSON as no saved selections", () => {
    localStorage.setItem(KEY, "{not json");

    expect(loadSavedSelections("seller-1")).toEqual([]);
  });

  it("survives a storage that throws, and still returns the new set", () => {
    vi.stubGlobal("localStorage", {
      getItem: () => {
        throw new Error("denied");
      },
      setItem: () => {
        throw new Error("denied");
      },
    });

    expect(saveSelection("seller-1", "Season 1", ["a"])).toEqual([{ name: "Season 1", permalinks: ["a"] }]);
    expect(loadSavedSelections("seller-1")).toEqual([]);
  });
});
