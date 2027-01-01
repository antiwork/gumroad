// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
import * as React from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { LuluCopy } from "$app/data/customers";

import { LuluCopiesSection, luluAddressNote } from "$app/components/Audience/LuluCopiesSection";
import { CurrentSellerProvider } from "$app/components/CurrentSeller";
import { UserAgentProvider } from "$app/components/UserAgent";

const NOW = new Date("2027-02-01T12:00:00Z");

const copy = (overrides: Partial<LuluCopy> = {}): LuluCopy => ({
  id: "1",
  name: null,
  quantity: 1,
  status: "waiting",
  prints_at: "2027-02-02T10:00:00Z",
  tracking_url: null,
  cost: "$14.84",
  ...overrides,
});

const show = (copies: LuluCopy[], sale: { isRefunded?: boolean; isMarkedAsShipped?: boolean } = {}) => {
  cleanup();
  render(
    <UserAgentProvider value={{ isMobile: false, locale: "en-US" }}>
      <CurrentSellerProvider value={null}>
        <LuluCopiesSection copies={copies} isRefunded={false} isMarkedAsShipped={false} {...sale} />
      </CurrentSellerProvider>
    </UserAgentProvider>,
  );
  return document.body.textContent;
};

beforeEach(() => {
  vi.useFakeTimers({ now: NOW });
});
afterEach(() => {
  cleanup();
  vi.useRealTimers();
});

describe("LuluCopiesSection", () => {
  it("offers to cancel only while Lulu waits", () => {
    expect(show([copy()])).toMatch(/Lulu starts printing this copy on Feb 2, .+ To cancel, refund the whole sale/u);
    expect(show([copy({ prints_at: NOW.toISOString() })])).toContain(
      "Lulu is about to start printing this copy. If you refund the sale now, the buyer may still get it and you may pay for it.",
    );
    expect(show([copy({ status: "printing" })])).toContain("If you refund the sale now, the buyer still gets it");
    expect(show([copy()], { isRefunded: true })).toContain("We're cancelling this copy.");
  });

  it("asks the seller to act on a copy that was not printed, until the sale is refunded or marked as shipped", () => {
    const notPrinted = [copy({ status: "not_printed", quantity: 2 })];

    expect(show(notPrinted)).toContain("Refund them, or send the copies yourself");
    expect(show(notPrinted, { isRefunded: true })).toContain(
      "Lulu didn't print these 2 copies. You don't pay for them.",
    );
    expect(show(notPrinted, { isMarkedAsShipped: true })).not.toContain("Refund them");
    expect(document.body.textContent).not.toContain("$14.84");
  });

  it("still asks when a bundle is marked as shipped, because that can be for another of its books", () => {
    const text = show(
      [copy({ id: "1", name: "Atlas", status: "shipped" }), copy({ id: "2", name: "Handbook", status: "not_printed" })],
      { isMarkedAsShipped: true },
    );

    expect(text).toContain("We didn't tell the buyer. If you haven't yet, refund them or send a copy yourself.");
  });

  it("says once what is the same for all books of a bundle", () => {
    const text = show([
      copy({ id: "1", name: "Handbook", status: "printing" }),
      copy({ id: "2", name: "Planner", status: "printing" }),
      copy({ id: "3", name: "Atlas", status: "shipped", tracking_url: "https://track.example.com/1" }),
    ]);

    expect(text?.match(/Lulu is printing/gu)).toHaveLength(1);
    expect(text).toContain("Lulu is printing these 2 copies.");
    expect(screen.getByRole("link", { name: "Track shipment" }).getAttribute("href")).toBe(
      "https://track.example.com/1",
    );
  });
});

describe("luluAddressNote", () => {
  it("says what a wrong address means for the copies that Lulu still has to ship", () => {
    const sale = { isRefunded: false, canEdit: false };

    expect(luluAddressNote([copy()], sale)).toContain("refund the whole sale and ask the buyer to order again");
    expect(luluAddressNote([copy({ status: "printing" })], sale)).toBe("This address can't be changed.");
    expect(luluAddressNote([copy()], { ...sale, canEdit: true })).toContain(
      "the copy from Lulu still goes to the old one",
    );
    expect(luluAddressNote([copy({ status: "shipped" })], sale)).toBeNull();
    expect(luluAddressNote([copy()], { ...sale, isRefunded: true })).toBeNull();
  });
});
