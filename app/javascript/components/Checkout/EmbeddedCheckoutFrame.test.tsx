// @vitest-environment happy-dom
import { act, cleanup, render } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { cast } from "$app/utils/cast";

import { type Result } from "$app/components/Checkout/cartState";
import { EmbeddedCheckoutFrame, tellParentOfPurchase } from "$app/components/Checkout/EmbeddedCheckoutFrame";

vi.mock("@inertiajs/react", () => ({ Head: ({ children }: { children: React.ReactNode }) => children }));

describe("a checkout in a frame on the seller's site", () => {
  let resize: () => void;
  const messages = vi.fn();
  const paid = (permalink: string, quantity: number) =>
    cast<Result>({
      result: { success: true, id: `sale-of-${permalink}`, permalink, quantity, email: "a@example.com" },
    });
  const refused = (permalink: string) => cast<Result>({ result: { success: false, permalink } });

  beforeEach(() => {
    messages.mockReset();
    vi.spyOn(window.parent, "postMessage").mockImplementation(messages);
    vi.stubGlobal(
      "ResizeObserver",
      class {
        constructor(callback: () => void) {
          resize = callback;
        }
        observe = vi.fn();
        disconnect = vi.fn();
      },
    );
  });

  afterEach(() => {
    cleanup();
    vi.restoreAllMocks();
    vi.unstubAllGlobals();
  });

  it("tells the seller's page that the checkout is there, once, and how tall it is", () => {
    const height = vi.spyOn(HTMLElement.prototype, "clientHeight", "get").mockReturnValue(900);
    render(<EmbeddedCheckoutFrame>Pay here</EmbeddedCheckoutFrame>);

    height.mockReturnValue(1200);
    act(() => resize());

    expect(messages.mock.calls).toEqual([
      [{ type: "loaded" }, "*"],
      [{ type: "height", height: 900 }, "*"],
      [{ type: "height", height: 1200 }, "*"],
    ]);
  });

  it("opens links in a tab of their own, so none replaces the checkout", () => {
    render(<EmbeddedCheckoutFrame>Pay here</EmbeddedCheckoutFrame>);

    expect(document.querySelector("base")?.target).toBe("_blank");
  });

  it("names the paid sales and nothing about the buyer", () => {
    tellParentOfPurchase([paid("first", 3), refused("second")]);

    expect(messages.mock.calls).toEqual([
      [{ type: "purchase", sales: [{ id: "sale-of-first", permalink: "first", quantity: 3 }] }, "*"],
    ]);
  });

  it("reports no purchase when nothing was paid", () => {
    tellParentOfPurchase([refused("first")]);

    expect(messages).not.toHaveBeenCalled();
  });
});
