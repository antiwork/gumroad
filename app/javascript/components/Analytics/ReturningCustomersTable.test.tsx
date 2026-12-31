// @vitest-environment happy-dom
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import * as React from "react";
import { afterEach, describe, expect, it } from "vitest";

import { type AnalyticsReturningCustomers } from "$app/data/analytics";

import { ReturningCustomersTable } from "$app/components/Analytics/ReturningCustomersTable";

afterEach(cleanup);

type Product = AnalyticsReturningCustomers["products"][number];

const counts = { customers: 8, returned_within_30_days: 1, returned_within_60_days: 2, returned_within_90_days: 4 };
const product = (overrides: Partial<Product>): Product => ({
  product_permalink: "guide",
  product_name: "Guide",
  ...counts,
  ...overrides,
});

const data: AnalyticsReturningCustomers = {
  summary: { customers: 1200, returning_customers: 300, revenue_cents: 1000000, returning_revenue_cents: 400050 },
  products: [
    product({}),
    product({ product_permalink: "course", product_name: "Course", customers: 1000, returned_within_90_days: 100 }),
  ],
  referrers: [
    { ...counts, referrer: "direct", customers: 500 },
    { ...counts, referrer: "Twitter" },
  ],
};

const props = { locale: "en-US", mayStillGrow: false };

const table = (title = "By product") => screen.getByRole("table", { name: `Returning customers ${title}` });
// Each cell repeats its column label for the mobile layout, so a value reads as "Customers8".
const rows = (title?: string) =>
  [...table(title).querySelectorAll("tbody tr")].map((row) =>
    [...row.querySelectorAll("td")].map((cell) => cell.textContent.trim()),
  );
const names = () => rows().map((row) => row[0]);
const summary = () => [...document.querySelectorAll("dd")].map((value) => value.textContent);

describe("ReturningCustomersTable", () => {
  it("shows the share and the number of customers who came back, most customers first", () => {
    render(<ReturningCustomersTable data={data} selectedProducts={["guide", "course"]} {...props} />);

    expect(names()).toEqual(["ProductCourse", "ProductGuide"]);
    expect(rows()[1]).toEqual([
      "ProductGuide",
      "Customers8",
      "Back in 30 days12.5% (1)",
      "Back in 60 days25% (2)",
      "Back in 90 days50% (4)",
    ]);
  });

  it("shows the new customers of each referrer under the names of the referrer table", () => {
    render(<ReturningCustomersTable data={data} selectedProducts={["guide"]} {...props} />);

    expect(rows("By referrer")).toEqual([
      [
        "ReferrerDirect, email, IM",
        "New customers500",
        "Back in 30 days0.2% (1)",
        "Back in 60 days0.4% (2)",
        "Back in 90 days0.8% (4)",
      ],
      [
        "ReferrerTwitter",
        "New customers8",
        "Back in 30 days12.5% (1)",
        "Back in 60 days25% (2)",
        "Back in 90 days50% (4)",
      ],
    ]);
  });

  it("says when everyone who paid in the range had bought before", () => {
    render(<ReturningCustomersTable data={{ ...data, referrers: [] }} selectedProducts={["guide"]} {...props} />);

    expect(screen.getByText("No new customers in this date range.")).toBeTruthy();
    expect(names()).toEqual(["ProductGuide"]);
  });

  it("filters the product rows but not the referrers or the summary", () => {
    render(<ReturningCustomersTable data={data} selectedProducts={["guide"]} {...props} />);

    expect(names()).toEqual(["ProductGuide"]);
    expect(rows("By referrer")).toHaveLength(2);
    expect(summary()).toEqual(["300 of 1,200 (25%)", "$4,000.50 of $10,000 (40%)"]);
    expect(screen.getByText("Across all your products, not just the ones you selected")).toBeTruthy();
  });

  it("sorts by the percentage, not the count", () => {
    render(<ReturningCustomersTable data={data} selectedProducts={["guide", "course"]} {...props} />);

    const sort = within(table()).getByRole("button", { name: /Back in 90 days/u });
    fireEvent.click(sort);
    expect(names()).toEqual(["ProductCourse", "ProductGuide"]);
    fireEvent.click(sort);
    expect(names()).toEqual(["ProductGuide", "ProductCourse"]);
  });

  it("shows ten products at a time", () => {
    const products = Array.from({ length: 12 }, (_, i) => product({ product_permalink: `p${i}` }));
    render(
      <ReturningCustomersTable
        data={{ ...data, products }}
        selectedProducts={products.map((row) => row.product_permalink)}
        {...props}
      />,
    );

    expect(rows()).toHaveLength(10);
    fireEvent.click(screen.getByRole("button", { name: "Show more products" }));
    expect(rows()).toHaveLength(12);
    expect(screen.queryByRole("button", { name: "Show more products" })).toBeNull();
  });

  it("says when the percentages can still go up", () => {
    const { rerender } = render(
      <ReturningCustomersTable data={data} selectedProducts={["guide"]} {...props} mayStillGrow />,
    );
    expect(screen.getByText(/can still go up/u)).toBeTruthy();

    rerender(<ReturningCustomersTable data={data} selectedProducts={["guide"]} {...props} />);
    expect(screen.queryByText(/can still go up/u)).toBeNull();
  });

  it("keeps the summary when the product filter leaves no rows", () => {
    const { rerender } = render(<ReturningCustomersTable data={data} selectedProducts={[]} {...props} />);
    expect(screen.getByText("Select a product to see how many of its customers come back.")).toBeTruthy();
    expect(summary()).toHaveLength(2);

    rerender(<ReturningCustomersTable data={data} selectedProducts={["other"]} {...props} />);
    expect(screen.getByText("No paid orders for these products in this date range.")).toBeTruthy();
    expect(summary()).toHaveLength(2);
  });

  it("says when the range has no paid orders", () => {
    const empty = {
      summary: { customers: 0, returning_customers: 0, revenue_cents: 0, returning_revenue_cents: 0 },
      products: [],
      referrers: [],
    };
    render(<ReturningCustomersTable data={empty} selectedProducts={["guide"]} {...props} mayStillGrow />);

    expect(screen.getByText("No paid orders in this date range.")).toBeTruthy();
    expect(summary()).toEqual([]);
    expect(screen.queryByText(/can still go up/u)).toBeNull();
  });

  it("shows 0% instead of dividing by zero", () => {
    const zero = {
      summary: { customers: 1, returning_customers: 0, revenue_cents: 0, returning_revenue_cents: 0 },
      products: [product({ customers: 0, returned_within_30_days: 0 })],
      referrers: [],
    };
    render(<ReturningCustomersTable data={zero} selectedProducts={["guide"]} {...props} />);

    expect(summary()[1]).toBe("$0 of $0 (0%)");
    expect(rows()[0]?.[2]).toBe("Back in 30 days0% (0)");
  });

  it("suggests a shorter range when the data could not be loaded", () => {
    render(<ReturningCustomersTable data={null} selectedProducts={["guide"]} {...props} />);

    expect(
      screen.getByText("We couldn't load returning customers for this date range. Try a shorter one."),
    ).toBeTruthy();
    expect(summary()).toEqual([]);
  });
});
