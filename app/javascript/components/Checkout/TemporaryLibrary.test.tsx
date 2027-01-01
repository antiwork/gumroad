// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import type { SuccessfulLineItemResult } from "$app/data/purchase";
import { cast } from "$app/utils/cast";

import type { CartItem } from "$app/components/Checkout/cartState";
import { TemporaryLibrary } from "$app/components/Checkout/TemporaryLibrary";
import { showAlert } from "$app/components/server-components/Alert";

vi.mock("$app/components/Checkout/payment", () => ({
  useState: () => [
    { status: { type: "finished", paymentMethod: { type: "not-applicable" } }, email: "buyer@example.com" },
  ],
}));
vi.mock("$app/components/LoggedInUser", () => ({ useLoggedInUser: () => null }));
vi.mock("$app/components/server-components/Alert", () => ({ showAlert: vi.fn() }));

afterEach(cleanup);

const renderBundle = (
  hasBundlePage: boolean,
  openFilesAction?: boolean,
  loopsUrl: string | null = "https://example.com/d/loops",
) => {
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
    bundle_products: [{ id: "loops", content_url: loopsUrl }],
    has_bundle_page: hasBundlePage,
  });
  render(
    <TemporaryLibrary
      results={[{ item, result }]}
      canBuyerSignUp={false}
      {...(openFilesAction === undefined ? {} : { openFilesAction })}
    />,
  );
};

const cardsOfBundle = (...args: Parameters<typeof renderBundle>) => {
  renderBundle(...args);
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

describe("open files action", () => {
  const confirmation = "Your purchase was successful! We sent a receipt to buyer@example.com.";

  beforeEach(() => vi.mocked(showAlert).mockClear());

  it("shows the action on each card without adding a link", () => {
    expect(cardsOfBundle(true, true)).toEqual([
      ["Drum bundle", "https://example.com/d/bundle"],
      ["Drum loops", "https://example.com/d/loops"],
    ]);
    expect(screen.getAllByText("Open")).toHaveLength(2);
    expect(screen.queryByRole("button", { name: "Open" })).toBeNull();
  });

  it("shows no action on a card without a content URL", () => {
    renderBundle(true, true, null);

    expect(screen.getByText("Drum loops").closest("article")?.textContent).not.toContain("Open");
    expect(screen.getByText("Drum bundle").closest("article")?.textContent).toContain("Open");
  });

  it("keeps the confirmation on the page until the buyer closes it", () => {
    vi.useFakeTimers();
    try {
      renderBundle(true, true);
      act(() => void vi.advanceTimersByTime(60_000));

      expect(screen.getByRole("status").textContent).toBe(confirmation);
      expect(showAlert).not.toHaveBeenCalled();

      fireEvent.click(screen.getByRole("button", { name: "Close" }));
      expect(screen.queryByText(confirmation)).toBeNull();
    } finally {
      vi.useRealTimers();
    }
  });

  it("keeps the toast and shows no action without the flag", () => {
    renderBundle(true);

    expect(showAlert).toHaveBeenCalledWith(confirmation, "success");
    expect(screen.queryByText("Open")).toBeNull();
    expect(screen.queryByRole("status")).toBeNull();
  });
});
