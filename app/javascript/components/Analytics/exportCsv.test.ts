import { describe, expect, it } from "vitest";

import { type AnalyticsDataByReferral, type AnalyticsDataByState } from "$app/data/analytics";

import {
  buildAnalyticsCsvFiles,
  buildCountriesCsv,
  buildDailyByProductCsv,
  buildDailyByReferrerCsv,
  formatBucketDate,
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
  hourly: false,
};

const csvLines = (content: string) => content.trim().split("\n");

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

describe("buildDailyByProductCsv", () => {
  it("sums each selected product over referrers per day with the conversion rate", () => {
    const lines = csvLines(buildDailyByProductCsv(baseInput));
    expect(lines[0]).toBe("Date,Product,Views,Sales,Revenue,Conversion rate");
    expect(lines).toContain('2026-12-14,"Guide, Second Edition",10,1,10.00,10%');
    expect(lines).toContain('2026-12-15,"Guide, Second Edition",8,3,30.00,37.5%');
    expect(lines.every((line) => !line.includes("unselected"))).toBe(true);
  });

  it("escapes product names that carry a comma", () => {
    expect(buildDailyByProductCsv(baseInput)).toContain('"Guide, Second Edition"');
  });

  it("leaves out a selected product with no activity in the range", () => {
    const csv = buildDailyByProductCsv(baseInput);
    expect(csv).not.toContain("Course");
  });
});

describe("buildDailyByReferrerCsv", () => {
  it("writes one row per day, product and referrer with activity", () => {
    const lines = csvLines(buildDailyByReferrerCsv(baseInput));
    expect(lines[0]).toBe("Date,Product,Referrer,Views,Sales,Revenue,Conversion rate");
    expect(lines).toContain('2026-12-14,"Guide, Second Edition",direct,10,1,10.00,10%');
    expect(lines).toContain('2026-12-15,"Guide, Second Edition",direct,5,2,25.00,40%');
    expect(lines).toContain('2026-12-15,"Guide, Second Edition",google.com,3,1,5.00,33.3%');
    // No views, sales or revenue on Dec 14 for google.com: left out rather than a zero row.
    expect(lines.filter((line) => line.includes("google.com"))).toHaveLength(1);
  });
});

describe("buildCountriesCsv", () => {
  it("writes countries and US states separately with a blank state outside the US", () => {
    const lines = csvLines(buildCountriesCsv(baseInput));
    expect(lines[0]).toBe("Product,Country,State,Views,Sales,Revenue");
    expect(lines).toContain('"Guide, Second Edition",United States,California,7,1,5.00');
    expect(lines).toContain('"Guide, Second Edition",India,,3,1,9.99');
    // Canada has views and no sale, so it is listed with zero sales and revenue.
    expect(lines).toContain('"Guide, Second Edition",Canada,,12,0,0.00');
    // France exists only as a zero for the selected product: left out.
    expect(lines.some((line) => line.includes("France"))).toBe(false);
    expect(lines.some((line) => line.includes("Course") || line.includes("unselected"))).toBe(false);
  });

  it("fills the state name from stateNames and falls back to Other", () => {
    const csv = buildCountriesCsv({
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

describe("buildAnalyticsCsvFiles", () => {
  it("names the three files after the range", () => {
    expect(buildAnalyticsCsvFiles(baseInput).map(({ filename }) => filename)).toEqual([
      "daily-by-product-2026-12-14-2026-12-15.csv",
      "daily-by-referrer-2026-12-14-2026-12-15.csv",
      "countries-2026-12-14-2026-12-15.csv",
    ]);
  });
});
