// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import ClipboardJS from "clipboard";
import * as React from "react";
import { afterEach, describe, expect, it, vi } from "vitest";

import { InAppBrowserNotice } from "$app/components/Checkout/InAppBrowserNotice";

const setClipboard = (value: unknown) =>
  Object.defineProperty(navigator, "clipboard", { value, configurable: true, writable: true });

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  vi.useRealTimers();
});

describe("InAppBrowserNotice", () => {
  it("copies the page URL and shows Copied, then resets", async () => {
    vi.useFakeTimers();
    const writeText = vi.fn(() => Promise.resolve());
    setClipboard({ writeText });
    render(<InAppBrowserNotice />);

    await act(async () => {
      fireEvent.click(screen.getByRole("button", { name: "Copy link" }));
      await Promise.resolve();
    });

    expect(writeText).toHaveBeenCalledWith(window.location.href);
    expect(screen.getByRole("button", { name: "Copied" })).toBeTruthy();
    expect(screen.getByRole("status").textContent).toBe("Link copied");

    act(() => {
      vi.advanceTimersByTime(2000);
    });
    expect(screen.getByRole("button", { name: "Copy link" })).toBeTruthy();
  });

  it("copies the cart link it is given rather than the stripped page URL", async () => {
    const writeText = vi.fn(() => Promise.resolve());
    setClipboard({ writeText });
    render(<InAppBrowserNotice url="https://gumroad.com/checkout?cart_id=token" />);

    await act(async () => {
      fireEvent.click(screen.getByRole("button", { name: "Copy link" }));
      await Promise.resolve();
    });

    expect(writeText).toHaveBeenCalledWith("https://gumroad.com/checkout?cart_id=token");
  });

  it("falls back to execCommand copy when the webview has no clipboard API", async () => {
    setClipboard(undefined);
    const copy = vi.spyOn(ClipboardJS, "copy").mockImplementation((text) => {
      document.dispatchEvent(new Event("copy"));
      return String(text);
    });
    render(<InAppBrowserNotice />);

    await act(async () => {
      fireEvent.click(screen.getByRole("button", { name: "Copy link" }));
      await Promise.resolve();
    });

    expect(copy).toHaveBeenCalledWith(window.location.href);
    expect(screen.getByRole("button", { name: "Copied" })).toBeTruthy();
  });

  it("points the buyer at the app's menu when nothing could copy", async () => {
    setClipboard({ writeText: vi.fn(() => Promise.reject(new Error("denied"))) });
    vi.spyOn(ClipboardJS, "copy").mockImplementation((text) => String(text));
    render(<InAppBrowserNotice />);

    await act(async () => {
      fireEvent.click(screen.getByRole("button", { name: "Copy link" }));
      await Promise.resolve();
    });

    expect(screen.getByRole("button", { name: "Copy link" })).toBeTruthy();
    expect(screen.getAllByText("Couldn't copy. Use the app's menu instead.").length).toBeGreaterThan(0);
  });
});
