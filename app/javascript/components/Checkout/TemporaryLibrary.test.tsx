// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, expect, it, vi } from "vitest";

import type { SuccessfulLineItemResult } from "$app/data/purchase";
import { cast } from "$app/utils/cast";

import type { CartItem } from "$app/components/Checkout/cartState";
import { TemporaryLibrary } from "$app/components/Checkout/TemporaryLibrary";

vi.mock("$app/components/Checkout/payment", () => ({
  useState: () => [
    { status: { type: "finished", paymentMethod: { type: "not-applicable" } }, email: "buyer@example.com" },
  ],
}));
vi.mock("$app/components/LoggedInUser", () => ({ useLoggedInUser: () => null }));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));

afterEach(cleanup);

const cardsOfBundle = (hasBundlePage: boolean) => {
  const item = cast<CartItem>({
    option_id: null,
    product: {
      name: "Drum bundle",
      options: [],
      thumbnail_url: null,
      native_type: "bundle",
      creator: null,
      bundle_products: [
        { product_id: "loops", name: "Drum loops", variant: null, thumbnail_url: null, native_type: "digital" },
      ],
    },
  });
  const result = cast<SuccessfulLineItemResult>({
    success: true,
    id: "purchase",
    content_url: "https://example.com/d/bundle",
    bundle_products: [{ id: "loops", content_url: "https://example.com/d/loops" }],
    has_bundle_page: hasBundlePage,
  });
  render(<TemporaryLibrary results={[{ item, result }]} canBuyerSignUp={false} />);
  return screen.getAllByRole("link").map((link) => [link.getAttribute("aria-label"), link.getAttribute("href")]);
};

it("gives a bundle with files of its own a card before the products in it", () => {
  expect(cardsOfBundle(true)).toEqual([
    ["Drum bundle", "https://example.com/d/bundle"],
    ["Drum loops", "https://example.com/d/loops"],
  ]);
});

it("shows only the products of any other bundle", () => {
  expect(cardsOfBundle(false)).toEqual([["Drum loops", "https://example.com/d/loops"]]);
});
