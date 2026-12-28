import { describe, expect, it } from "vitest";

import { type CartItem, itemRequiresShipping } from "./cartState";

const item = (optionId: string, requireShipping = false) =>
  // eslint-disable-next-line @typescript-eslint/consistent-type-assertions -- only the fields the helper reads
  ({
    option_id: optionId,
    product: { require_shipping: requireShipping, options: [{ id: "print", requires_shipping: true }, { id: "pdf" }] },
  }) as unknown as CartItem;

describe("itemRequiresShipping", () => {
  it("follows the chosen option", () => {
    expect(itemRequiresShipping(item("print"))).toBe(true);
    expect(itemRequiresShipping(item("pdf"))).toBe(false);
  });

  it("keeps the product setting", () => {
    expect(itemRequiresShipping(item("pdf", true))).toBe(true);
  });
});
