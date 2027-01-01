// @vitest-environment happy-dom
import { act, cleanup, render } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { cast } from "$app/utils/cast";

import { type Result } from "$app/components/Checkout/cartState";
import {
  EmbeddedCheckoutFrame,
  tellParentOfPurchase,
  useHoldsBackReady,
  useIsFramed,
} from "$app/components/Checkout/EmbeddedCheckoutFrame";
import { setRecaptchaChallengeOpen } from "$app/components/recaptchaChallenge";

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

  it("grows for as long as Google's picture test is open", () => {
    vi.spyOn(HTMLElement.prototype, "clientHeight", "get").mockReturnValue(300);
    render(<EmbeddedCheckoutFrame>Pay here</EmbeddedCheckoutFrame>);
    act(() => setRecaptchaChallengeOpen(true));
    act(() => setRecaptchaChallengeOpen(false));

    expect(messages.mock.calls).toEqual([
      [{ type: "loaded" }, "*"],
      ...[300, 600, 300].map((height) => [{ type: "height", height }, "*"]),
    ]);
  });

  describe("ready", () => {
    const Part = ({ loading }: { loading: boolean }) => {
      useHoldsBackReady(loading);
      return useIsFramed() ? "in a frame" : "on our page";
    };
    const checkout = (...parts: boolean[]) => (
      <EmbeddedCheckoutFrame>
        {parts.map((loading, index) => (
          <Part key={index} loading={loading} />
        ))}
      </EmbeddedCheckoutFrame>
    );
    const sent = () => messages.mock.calls.map(([message]) => cast<{ type: string }>(message).type);
    const wait = (ms: number) =>
      act(() => {
        vi.advanceTimersByTime(ms);
      });

    beforeEach(() => vi.useFakeTimers());
    afterEach(() => vi.useRealTimers());

    it("waits for every part that still loads, and says it once", () => {
      const { rerender } = render(checkout(true, true));
      rerender(checkout(false, true));
      wait(60_000);
      expect(sent()).not.toContain("ready");

      rerender(checkout(false, false));
      wait(1_000);
      expect(sent().filter((type) => type === "ready")).toHaveLength(1);

      rerender(checkout(true, false));
      rerender(checkout(false, false));
      wait(1_000);
      expect(sent().filter((type) => type === "ready")).toHaveLength(1);
    });

    it("does not wait for a part that is gone", () => {
      const { rerender } = render(checkout(false, true));
      rerender(checkout(false));
      wait(1_000);
      expect(sent()).toContain("ready");
    });

    it("comes after the last height, so the page around can show the form in one step", () => {
      const height = vi.spyOn(HTMLElement.prototype, "clientHeight", "get").mockReturnValue(453);
      const { rerender } = render(checkout(true));
      rerender(checkout(false));
      wait(100);
      height.mockReturnValue(607);
      act(() => resize());
      wait(100);
      expect(sent()).toEqual(["loaded", "height", "height"]);

      wait(100);
      expect(sent()).toEqual(["loaded", "height", "height", "ready"]);
    });

    it("brings the last height along when the browser has not painted it yet", () => {
      const height = vi.spyOn(HTMLElement.prototype, "clientHeight", "get").mockReturnValue(438);
      const { rerender } = render(checkout(true));
      height.mockReturnValue(554);
      rerender(checkout(false));
      wait(1_000);

      expect(messages.mock.calls.map(([message]) => cast<unknown>(message))).toEqual([
        { type: "loaded" },
        { type: "height", height: 438 },
        { type: "height", height: 554 },
        { type: "ready" },
      ]);
    });

    it("means nothing on our own page", () => {
      const { container } = render(<Part loading />);
      wait(1_000);
      expect(container.textContent).toBe("on our page");
      expect(messages).not.toHaveBeenCalled();
    });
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
