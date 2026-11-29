// @vitest-environment happy-dom
import { cleanup, render, screen } from "@testing-library/react";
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

describe("CheckoutFunnelTable", () => {
  it("sums each selected product across days and shows the abandonment rate", () => {
    render(<CheckoutFunnelTable funnel={funnel} selectedProducts={["guide", "course"]} csvUrl="/x.csv" />);

    const guide = screen.getByText("Guide").closest("tr");
    expect(guide?.textContent).toContain("20");
    expect(guide?.textContent).toContain("10");
    expect(guide?.textContent).toContain("50%");
    expect(screen.getByText("Course").closest("tr")?.textContent).toContain("0%");
  });

  it("leaves out products that are not selected", () => {
    render(<CheckoutFunnelTable funnel={funnel} selectedProducts={["course"]} csvUrl="/x.csv" />);

    expect(screen.queryByText("Guide")).toBeNull();
  });

  it("links the CSV, shows the start date and flags provisional days", () => {
    const provisional = { ...funnel, rows: [row({ provisional: true })] };
    render(<CheckoutFunnelTable funnel={provisional} selectedProducts={["guide"]} csvUrl="/x.csv" />);

    expect(screen.getByRole("link", { name: "Download CSV" }).getAttribute("href")).toBe("/x.csv");
    expect(screen.getByText(/since 2026-11-01/u)).toBeTruthy();
    expect(screen.getByText(/provisional/u)).toBeTruthy();
  });

  it("says so when the counts could not be loaded", () => {
    render(<CheckoutFunnelTable funnel={null} selectedProducts={["guide"]} csvUrl="/x.csv" />);

    expect(screen.getByText(/couldn't load/u)).toBeTruthy();
    expect(screen.queryByRole("link")).toBeNull();
  });
});
