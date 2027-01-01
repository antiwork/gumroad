import { beforeEach, describe, expect, it } from "vitest";

import { PLACEHOLDER_CART_ITEM } from "$app/utils/cart";
import { cast } from "$app/utils/cast";

import { type Creator, type Result } from "$app/components/Checkout/cartState";

import { forgetCompletedPurchase, recallCompletedPurchase, rememberCompletedPurchase } from "./completedPurchaseStore";

const studio: Creator = {
  id: "studio",
  name: "Example Studio",
  profile_url: "https://studio.example.com",
  avatar_url: "https://example.com/studio.png",
};
const bought = (name: string, creator = studio, sale: object = {}): Result => ({
  item: { ...PLACEHOLDER_CART_ITEM, product: { ...PLACEHOLDER_CART_ITEM.product, name, creator } },
  result: cast<Result["result"]>({
    success: true,
    id: `sale-of-${name}`,
    permalink: name,
    content_url: `https://example.com/d/${name}`,
    variants_displayable: "",
    is_free_purchase: false,
    ...sale,
  }),
});
const HOUR = 60 * 60 * 1000;

let values: Map<string, string>;
let storage: Storage;

describe("completed purchase store", () => {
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

  it("gives back what was bought and who sold it", () => {
    rememberCompletedPurchase([bought("guide")], storage, 0);

    expect(recallCompletedPurchase(storage, HOUR - 1)).toEqual({
      free: false,
      items: [{ id: "sale-of-guide", name: "guide", thumbnailUrl: "", contentUrl: "https://example.com/d/guide" }],
      store: { name: "Example Studio", url: "https://studio.example.com", avatarUrl: "https://example.com/studio.png" },
    });
  });

  it("keeps the version that was bought, and that it was free", () => {
    const sale = { variants_displayable: "(Team)", is_free_purchase: true };
    rememberCompletedPurchase([bought("guide", studio, sale)], storage, 0);
    expect(recallCompletedPurchase(storage, 1)).toMatchObject({ free: true, items: [{ name: "guide (Team)" }] });
  });

  it("forgets the purchase after an hour", () => {
    rememberCompletedPurchase([bought("guide")], storage, 0);
    expect(recallCompletedPurchase(storage, HOUR)).toBeNull();
  });

  it("names no store when several sellers sold the products", () => {
    rememberCompletedPurchase([bought("guide"), bought("mug", { ...studio, id: "other" })], storage, 0);
    expect(recallCompletedPurchase(storage, 1)).toMatchObject({
      items: [{ name: "guide" }, { name: "mug" }],
      store: null,
    });
  });

  it("forgets on request", () => {
    rememberCompletedPurchase([bought("guide")], storage, 0);
    forgetCompletedPurchase(storage);
    expect(recallCompletedPurchase(storage, 1)).toBeNull();
  });

  it.each([
    "{",
    "null",
    "[]",
    '{"at":0}',
    '{"at":0,"free":false,"items":[],"store":null}',
    '{"at":0,"free":false,"items":[{"id":1}],"store":null}',
  ])("reads %s as nothing bought", (stored) => {
    values.set("checkout:completed_purchase", stored);
    expect(recallCompletedPurchase(storage, 1)).toBeNull();
  });

  it("does without storage that is missing or blocked", () => {
    const refuse = () => {
      throw new Error("blocked");
    };
    const blocked: Storage = { ...storage, getItem: refuse, setItem: refuse, removeItem: refuse };

    for (const unusable of [null, blocked]) {
      rememberCompletedPurchase([bought("guide")], unusable, 0);
      forgetCompletedPurchase(unusable);
      expect(recallCompletedPurchase(unusable, 1)).toBeNull();
    }
  });
});
