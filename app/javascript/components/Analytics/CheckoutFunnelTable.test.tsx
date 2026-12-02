// @vitest-environment happy-dom
import { cleanup, render, screen, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it } from "vitest";

import { type AnalyticsCheckoutFunnel } from "$app/data/analytics";

import { CheckoutFunnelTable } from "$app/components/Analytics/CheckoutFunnelTable";

afterEach(cleanup);

const row = (overrides: Partial<AnalyticsCheckoutFunnel["rows"][number]>) => ({
  date: "2026-11-20",
  product_permalink: "guide",
  product_name: "Guide",
  visitors: 10,
  abandoned: 4,
  provisional: false,
  ...overrides,
});

const funnel: AnalyticsCheckoutFunnel = {
  since: "2026-11-01",
  rows: [
    row({}),
    row({ date: "2026-11-21", visitors: 10, abandoned: 6 }),
    row({ product_permalink: "course", product_name: "Course", visitors: 3, abandoned: 0 }),
  ],
};

const range = {
  startTime: "2026-10-25",
  endTime: "2026-11-21",
  locale: "en-US",
  download: <button>Download daily CSV</button>,
};

describe("CheckoutFunnelTable", () => {
  it("sums each selected product across days and shows the abandonment rate", () => {
    render(<CheckoutFunnelTable funnel={funnel} selectedProducts={["guide", "course"]} {...range} />);

    const cells = within(screen.getByRole("row", { name: /Guide/u })).getAllByRole("cell");
    expect(cells.map((cell) => cell.lastChild?.textContent)).toEqual(["Guide", "20", "10", "10", "50%"]);
    expect(screen.getByText("Course").closest("tr")?.textContent).toContain("0%");
    expect(screen.getByText(/We count each browser once/u)).toBeTruthy();
    expect(screen.queryByText(/can still change/u)).toBeNull();
  });

  it("leaves out products that are not selected", () => {
    render(<CheckoutFunnelTable funnel={funnel} selectedProducts={["course"]} {...range} />);

    expect(screen.queryByText("Guide")).toBeNull();
  });

  it("distinguishes the selected UTC range, first recorded checkout and recent counts", () => {
    const provisional = { ...funnel, rows: [row({ provisional: true })] };
    render(<CheckoutFunnelTable funnel={provisional} selectedProducts={["guide"]} {...range} />);

    expect(screen.getByRole("button", { name: "Download daily CSV" })).toBeTruthy();
    expect(screen.getByText(/Oct 25.*Nov 21, 2026.*UTC/u)).toBeTruthy();
    expect(screen.getByText(/first recorded checkout visit was on Nov 1, 2026/u)).toBeTruthy();
    expect(screen.getByText(/can still change/u)).toBeTruthy();
  });

  it("distinguishes an empty date range from an empty selection", () => {
    const { rerender } = render(
      <CheckoutFunnelTable funnel={{ ...funnel, rows: [] }} selectedProducts={["guide"]} {...range} />,
    );
    expect(screen.getByText(/No checkout data/u)).toBeTruthy();
    rerender(<CheckoutFunnelTable funnel={funnel} selectedProducts={[]} {...range} />);
    expect(screen.getByText(/Select a product/u)).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Download daily CSV" })).toBeNull();
  });

  it("says so when the counts could not be loaded", () => {
    render(<CheckoutFunnelTable funnel={null} selectedProducts={["guide"]} {...range} />);

    expect(screen.getByText(/couldn't load/u)).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Download daily CSV" })).toBeNull();
  });
});
