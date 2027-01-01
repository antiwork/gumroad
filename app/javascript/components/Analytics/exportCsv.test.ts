import { describe, expect, it } from "vitest";

import {
  type AnalyticsDataByReferral,
  type AnalyticsDataByState,
  type AnalyticsReturningCustomers,
} from "$app/data/analytics";

import {
  buildAnalyticsCsvFiles,
  formatBucketDate,
  toCsv,
  type AnalyticsCsvInput,
} from "$app/components/Analytics/exportCsv";

const byReferral: AnalyticsDataByReferral = {
  start_date: "Dec 14, 2026",
  end_date: "Dec 15, 2026",
  dates_and_months: [
    { date: "Monday, December 14th", month: "December 2026", month_index: 0 },
    { date: "Tuesday, December 15th", month: "December 2026", month_index: 0 },
  ],
  by_referral: {
    views: {
      guide: { direct: [10, 5], "google.com": [0, 3] },
      course: {},
      unselected: { direct: [9, 9] },
    },
    sales: {
      guide: { direct: [1, 2], "google.com": [0, 1] },
      course: {},
      unselected: { direct: [5, 5] },
    },
    totals: {
      guide: { direct: [1000, 2500], "google.com": [0, 500] },
      course: {},
      unselected: { direct: [9900, 9900] },
    },
  },
};

const byState: AnalyticsDataByState = {
  by_state: {
    views: {
      guide: { "United States": [7, 0], Canada: 12, India: 3 },
      course: { "United States": [0, 0] },
      unselected: { France: 50 },
    },
    sales: {
      guide: { "United States": [1, 0], India: 1 },
      course: { "United States": [0, 0] },
      unselected: { France: 2 },
    },
    totals: {
      guide: { "United States": [500, 0], India: 999, France: 0 },
      course: { "United States": [0, 0] },
      unselected: { France: 4200 },
    },
  },
};

const returned = { returned_within_30_days: 1, returned_within_60_days: 2, returned_within_90_days: 3 };
const returningCustomers: AnalyticsReturningCustomers = {
  summary: { customers: 9, returning_customers: 3, revenue_cents: 9000, returning_revenue_cents: 3000 },
  products: [
    { product_permalink: "course", product_name: "Course", customers: 3, ...returned },
    { product_permalink: "guide", product_name: "Guide, Second Edition", customers: 8, ...returned },
    { product_permalink: "unselected", product_name: "Unselected", customers: 5, ...returned },
  ],
  referrers: [
    { referrer: "direct", customers: 6, ...returned },
    { referrer: "google.com", customers: 3, ...returned },
  ],
};

const baseInput: AnalyticsCsvInput = {
  byReferral,
  byState,
  selectedProducts: ["guide", "course"],
  products: [
    { name: "Guide, Second Edition", unique_permalink: "guide" },
    { name: "Course", unique_permalink: "course" },
  ],
  stateNames: { 0: "California", 1: "Oregon" },
  startTime: "2026-12-14",
  endTime: "2026-12-15",
  timeZone: "America/New_York",
  hourly: false,
  returningCustomers: null,
};

const csvLines = (content: string) => content.trim().split("\n");
const csvFor = (label: string) => (input: AnalyticsCsvInput) =>
  buildAnalyticsCsvFiles(input)
    .find((file) => file.label === label)
    ?.build() ?? "";
const productsCsv = csvFor("Products by day");
const referrersCsv = csvFor("Referrers by day");
const locationsCsv = csvFor("Locations");

describe("formatBucketDate", () => {
  it("names consecutive days from the range start", () => {
    expect(formatBucketDate("Whatever", 0, "2026-12-31", false)).toBe("2026-12-31");
    expect(formatBucketDate("Whatever", 1, "2026-12-31", false)).toBe("2027-01-01");
  });

  it("parses the wall-clock hour out of the hourly label", () => {
    expect(formatBucketDate("Friday, July 16th, 1 PM", 999, "2026-07-16", true)).toBe("2026-07-16 13:00");
    expect(formatBucketDate("Friday, July 16th, 12 AM", 0, "2026-07-16", true)).toBe("2026-07-16 00:00");
    expect(formatBucketDate("Friday, December 31st, 12 PM", 0, "2026-12-31", true)).toBe("2026-12-31 12:00");
    expect(formatBucketDate("Saturday, January 2nd, 6 AM", 0, "2026-12-31", true)).toBe("2027-01-02 06:00");
  });
});

describe("products file", () => {
  it("sums each selected product over referrers per day with the conversion rate", () => {
    const lines = csvLines(productsCsv(baseInput));
    expect(lines[0]).toBe("Date (America/New_York),Product,Views,Sales,Revenue ($),Conversion rate");
    expect(lines).toContain('2026-12-14,"Guide, Second Edition",10,1,10.00,10%');
    expect(lines).toContain('2026-12-15,"Guide, Second Edition",8,3,30.00,37.5%');
    expect(lines.every((line) => !line.includes("unselected"))).toBe(true);
  });

  it("escapes product names that carry a comma", () => {
    expect(productsCsv(baseInput)).toContain('"Guide, Second Edition"');
  });

  it("leaves out a selected product with no activity in the range", () => {
    const csv = productsCsv(baseInput);
    expect(csv).not.toContain("Course");
  });
});

describe("referrers file", () => {
  it("writes one row per day, product and referrer with activity", () => {
    const lines = csvLines(referrersCsv(baseInput));
    expect(lines[0]).toBe("Date (America/New_York),Product,Referrer,Views,Sales,Revenue ($),Conversion rate");
    // Direct traffic carries the label the Referrer table shows.
    expect(lines).toContain('2026-12-14,"Guide, Second Edition","Direct, email, IM",10,1,10.00,10%');
    expect(lines).toContain('2026-12-15,"Guide, Second Edition","Direct, email, IM",5,2,25.00,40%');
    expect(lines).toContain('2026-12-15,"Guide, Second Edition",google.com,3,1,5.00,33.3%');
    // No views, sales or revenue on Dec 14 for google.com: left out rather than a zero row.
    expect(lines.filter((line) => line.includes("google.com"))).toHaveLength(1);
  });
});

describe("locations file", () => {
  it("writes countries and US states separately with a blank state outside the US", () => {
    const lines = csvLines(locationsCsv(baseInput));
    expect(lines[0]).toBe("Product,Country,State,Views,Sales,Revenue ($)");
    expect(lines).toContain('"Guide, Second Edition",United States,California,7,1,5.00');
    expect(lines).toContain('"Guide, Second Edition",India,,3,1,9.99');
    // Canada has views and no sale, so it is listed with zero sales and revenue.
    expect(lines).toContain('"Guide, Second Edition",Canada,,12,0,0.00');
    // France exists only as a zero for the selected product: left out.
    expect(lines.some((line) => line.includes("France"))).toBe(false);
    expect(lines.some((line) => line.includes("Course") || line.includes("unselected"))).toBe(false);
  });

  it("fills the state name from stateNames and falls back to Other", () => {
    const csv = locationsCsv({
      ...baseInput,
      byState: {
        by_state: {
          views: { guide: { "United States": [2, 4] } },
          sales: { guide: { "United States": [0, 0] } },
          totals: { guide: { "United States": [0, 0] } },
        },
      },
      stateNames: { 1: "Oregon" },
    });
    expect(csv).toContain('"Guide, Second Edition",United States,Oregon,4,0,0.00');
    expect(csv).toContain('"Guide, Second Edition",United States,Other,2,0,0.00');
  });
});

describe("returning customers files", () => {
  const input = { ...baseInput, returningCustomers };

  it("writes the selected products, most customers first", () => {
    expect(csvLines(csvFor("Returning customers by product")(input))).toEqual([
      "Product,Customers,Back in 30 days (customers),Back in 60 days (customers),Back in 90 days (customers),Back in 30 days (%),Back in 60 days (%),Back in 90 days (%)",
      '"Guide, Second Edition",8,1,2,3,12.5%,25%,37.5%',
      "Course,3,1,2,3,33.3%,66.7%,100%",
    ]);
  });

  it("writes every referrer, whatever products are selected", () => {
    expect(csvLines(csvFor("Returning customers by referrer")({ ...input, selectedProducts: [] }))).toEqual([
      "Referrer,New customers,Back in 30 days (customers),Back in 60 days (customers),Back in 90 days (customers),Back in 30 days (%),Back in 60 days (%),Back in 90 days (%)",
      '"Direct, email, IM",6,1,2,3,16.7%,33.3%,50%',
      "google.com,3,1,2,3,33.3%,66.7%,100%",
    ]);
  });

  it("joins the other files only when the report has loaded", () => {
    const names = (files: ReturnType<typeof buildAnalyticsCsvFiles>) => files.map(({ filename }) => filename);

    expect(names(buildAnalyticsCsvFiles(input)).slice(3)).toEqual([
      "returning-customers-by-product-2026-12-14-2026-12-15.csv",
      "returning-customers-by-referrer-2026-12-14-2026-12-15.csv",
    ]);
    expect(buildAnalyticsCsvFiles(baseInput)).toHaveLength(3);
  });
});

describe("buildAnalyticsCsvFiles", () => {
  it("names each file after its button label and the range", () => {
    expect(buildAnalyticsCsvFiles(baseInput).map(({ label, filename }) => [label, filename])).toEqual([
      ["Products by day", "products-by-day-2026-12-14-2026-12-15.csv"],
      ["Referrers by day", "referrers-by-day-2026-12-14-2026-12-15.csv"],
      ["Locations", "locations-2026-12-14-2026-12-15.csv"],
    ]);
  });

  it("says by hour on the product and referrer files for an hourly range", () => {
    expect(
      buildAnalyticsCsvFiles({ ...baseInput, hourly: true }).map(({ label, filename }) => [label, filename]),
    ).toEqual([
      ["Products by hour", "products-by-hour-2026-12-14-2026-12-15.csv"],
      ["Referrers by hour", "referrers-by-hour-2026-12-14-2026-12-15.csv"],
      ["Locations", "locations-2026-12-14-2026-12-15.csv"],
    ]);
  });

  it("marks a file with only a header row as empty", () => {
    expect(buildAnalyticsCsvFiles(baseInput).map(({ isEmpty }) => isEmpty)).toEqual([false, false, false]);

    const files = buildAnalyticsCsvFiles({ ...baseInput, selectedProducts: ["course"] });
    expect(files.map(({ isEmpty }) => isEmpty)).toEqual([true, true, true]);
    expect(files.map((file) => csvLines(file.build()).length)).toEqual([1, 1, 1]);
  });
});

describe("toCsv", () => {
  it("prefixes text cells that a spreadsheet would read as a formula", () => {
    expect(toCsv([["=1+1", "+1+1", "-A1", "@SUM(A1)", "|cmd", "%x"]])).toBe("'=1+1,'+1+1,'-A1,'@SUM(A1),'|cmd,'%x\n");
    expect(toCsv([['=HYPERLINK("x")']])).toBe(`"'=HYPERLINK(""x"")"\n`);
  });

  it("leaves numbers, signed numeric text and plain text alone", () => {
    expect(toCsv([[-5, "-5.00", "+3", "google.com", ""]])).toBe("-5,-5.00,+3,google.com,\n");
  });
});
