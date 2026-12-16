import { addDays, lightFormat, parseISO } from "date-fns";

import { type AnalyticsDataByReferral, type AnalyticsDataByState, type LocationDataValue } from "$app/data/analytics";

export type AnalyticsCsvInput = {
  byReferral: AnalyticsDataByReferral;
  byState: AnalyticsDataByState;
  selectedProducts: string[];
  products: { name: string; unique_permalink: string }[];
  stateNames: Record<string, string>;
  startTime: string;
  endTime: string;
  hourly: boolean;
};

export type AnalyticsCsvFile = {
  key: "daily-by-product" | "daily-by-referrer" | "countries";
  filename: string;
  content: string;
};

type CsvCell = string | number;
type ReferralSeries = Record<string, Record<string, number[]>>;

const DAILY_BY_PRODUCT_HEADERS = ["Date", "Product", "Views", "Sales", "Revenue", "Conversion rate"];
const DAILY_BY_REFERRER_HEADERS = ["Date", "Product", "Referrer", "Views", "Sales", "Revenue", "Conversion rate"];
const COUNTRIES_HEADERS = ["Product", "Country", "State", "Views", "Sales", "Revenue"];

const MONTH_NAMES = [
  "January",
  "February",
  "March",
  "April",
  "May",
  "June",
  "July",
  "August",
  "September",
  "October",
  "November",
  "December",
];

const escapeCell = (value: CsvCell) => {
  const text = String(value);
  return /[",\r\n]/u.test(text) ? `"${text.replace(/"/gu, '""')}"` : text;
};

export const toCsv = (rows: CsvCell[][]) => `${rows.map((row) => row.map(escapeCell).join(",")).join("\n")}\n`;

// The referral and location payloads label buckets by position only, so the date column is
// rebuilt from the range: consecutive days for the daily view, and the wall-clock hour parsed
// out of the backend's hourly label ("Friday, July 16th, 1 PM") for ranges of 7 days or fewer.
export const formatBucketDate = (label: string, index: number, startTime: string, hourly: boolean) => {
  const start = parseISO(startTime);
  if (!hourly) return lightFormat(addDays(start, index), "yyyy-MM-dd");

  const match = /^\w+, ([A-Za-z]+) (\d+)\w*, (\d{1,2}) ([AP]M)$/u.exec(label);
  if (!match) return label;
  const [, monthName = "", day = "1", hourText = "12", meridiem = "AM"] = match;
  const monthIndex = MONTH_NAMES.indexOf(monthName);
  if (monthIndex < 0) return label;
  const year = monthIndex < start.getMonth() ? start.getFullYear() + 1 : start.getFullYear();
  const hour12 = Number(hourText) % 12;
  const hour24 = meridiem === "PM" ? hour12 + 12 : hour12;
  return `${year}-${String(monthIndex + 1).padStart(2, "0")}-${day.padStart(2, "0")} ${String(hour24).padStart(2, "0")}:00`;
};

// Matches the chart tooltip: the share of views that became sales, as a percentage.
const formatConversion = (sales: number, views: number) => {
  if (views <= 0) return "0%";
  return `${Math.round((sales / views) * 1000) / 10}%`;
};

const formatRevenue = (cents: number) => (cents / 100).toFixed(2);

const productNameFor = (permalink: string, products: AnalyticsCsvInput["products"]) =>
  products.find((product) => product.unique_permalink === permalink)?.name ?? permalink;

const orderedPermalinks = (input: AnalyticsCsvInput, dataPermalinks: string[]) => {
  const selected = new Set(input.selectedProducts);
  const ordered = input.products
    .map((product) => product.unique_permalink)
    .filter((permalink) => selected.has(permalink) && dataPermalinks.includes(permalink));
  const seen = new Set(ordered);
  for (const permalink of dataPermalinks) {
    if (selected.has(permalink) && !seen.has(permalink)) {
      seen.add(permalink);
      ordered.push(permalink);
    }
  }
  return ordered;
};

const uniqueKeys = (...objects: (Record<string, unknown> | undefined)[]) => {
  const keys = new Set<string>();
  for (const object of objects) {
    for (const key of Object.keys(object ?? {})) keys.add(key);
  }
  return [...keys];
};

const sumOverReferrers = (series: ReferralSeries, permalink: string, index: number) =>
  Object.values(series[permalink] ?? {}).reduce((sum, values) => sum + (values[index] ?? 0), 0);

const hasReferralActivity = (byReferral: AnalyticsDataByReferral, permalink: string, bucketCount: number) => {
  for (let index = 0; index < bucketCount; index += 1) {
    if (
      sumOverReferrers(byReferral.by_referral.views, permalink, index) !== 0 ||
      sumOverReferrers(byReferral.by_referral.sales, permalink, index) !== 0 ||
      sumOverReferrers(byReferral.by_referral.totals, permalink, index) !== 0
    ) {
      return true;
    }
  }
  return false;
};

export const buildDailyByProductCsv = (input: AnalyticsCsvInput) => {
  const { byReferral } = input;
  const buckets = byReferral.dates_and_months;
  const dataPermalinks = uniqueKeys(
    byReferral.by_referral.views,
    byReferral.by_referral.sales,
    byReferral.by_referral.totals,
  );
  const permalinks = orderedPermalinks(input, dataPermalinks).filter((permalink) =>
    hasReferralActivity(byReferral, permalink, buckets.length),
  );

  const rows: CsvCell[][] = [DAILY_BY_PRODUCT_HEADERS];
  buckets.forEach((bucket, index) => {
    const date = formatBucketDate(bucket.date, index, input.startTime, input.hourly);
    for (const permalink of permalinks) {
      const views = sumOverReferrers(byReferral.by_referral.views, permalink, index);
      const sales = sumOverReferrers(byReferral.by_referral.sales, permalink, index);
      const revenue = sumOverReferrers(byReferral.by_referral.totals, permalink, index);
      rows.push([
        date,
        productNameFor(permalink, input.products),
        views,
        sales,
        formatRevenue(revenue),
        formatConversion(sales, views),
      ]);
    }
  });

  return toCsv(rows);
};

export const buildDailyByReferrerCsv = (input: AnalyticsCsvInput) => {
  const { byReferral } = input;
  const buckets = byReferral.dates_and_months;
  const dataPermalinks = uniqueKeys(
    byReferral.by_referral.views,
    byReferral.by_referral.sales,
    byReferral.by_referral.totals,
  );
  const permalinks = orderedPermalinks(input, dataPermalinks);

  const rows: CsvCell[][] = [DAILY_BY_REFERRER_HEADERS];
  buckets.forEach((bucket, index) => {
    const date = formatBucketDate(bucket.date, index, input.startTime, input.hourly);
    for (const permalink of permalinks) {
      const referrers = uniqueKeys(
        byReferral.by_referral.views[permalink],
        byReferral.by_referral.sales[permalink],
        byReferral.by_referral.totals[permalink],
      )
        .map((referrer) => ({
          referrer,
          views: byReferral.by_referral.views[permalink]?.[referrer]?.[index] ?? 0,
          sales: byReferral.by_referral.sales[permalink]?.[referrer]?.[index] ?? 0,
          revenue: byReferral.by_referral.totals[permalink]?.[referrer]?.[index] ?? 0,
        }))
        .filter(({ views, sales, revenue }) => views !== 0 || sales !== 0 || revenue !== 0)
        .sort(
          (a, b) =>
            b.revenue - a.revenue || b.sales - a.sales || b.views - a.views || a.referrer.localeCompare(b.referrer),
        );

      for (const { referrer, views, sales, revenue } of referrers) {
        rows.push([
          date,
          productNameFor(permalink, input.products),
          referrer,
          views,
          sales,
          formatRevenue(revenue),
          formatConversion(sales, views),
        ]);
      }
    }
  });

  return toCsv(rows);
};

const prepareValue = (value: LocationDataValue | undefined) =>
  Array.isArray(value) ? value.reduce((acc, curr) => acc + curr, 0) : (value ?? 0);

export const buildCountriesCsv = (input: AnalyticsCsvInput) => {
  const { byState } = input;
  const dataPermalinks = uniqueKeys(byState.by_state.views, byState.by_state.sales, byState.by_state.totals);
  const permalinks = orderedPermalinks(input, dataPermalinks);

  const rows: CsvCell[][] = [COUNTRIES_HEADERS];
  for (const permalink of permalinks) {
    const productTotals = byState.by_state.totals[permalink] ?? {};
    const productSales = byState.by_state.sales[permalink] ?? {};
    const productViews = byState.by_state.views[permalink] ?? {};
    const productName = productNameFor(permalink, input.products);

    const entries: CsvCell[][] = [];
    for (const country of uniqueKeys(productTotals, productSales, productViews)) {
      const totalsValue = productTotals[country];
      const salesValue = productSales[country];
      const viewsValue = productViews[country];

      const isStateBreakdown = Array.isArray(totalsValue) || Array.isArray(salesValue) || Array.isArray(viewsValue);
      if (isStateBreakdown) {
        const stateCount = Math.max(
          Array.isArray(totalsValue) ? totalsValue.length : 0,
          Array.isArray(salesValue) ? salesValue.length : 0,
          Array.isArray(viewsValue) ? viewsValue.length : 0,
          Object.keys(input.stateNames).length,
        );
        for (let stateIndex = 0; stateIndex < stateCount; stateIndex += 1) {
          const views = Array.isArray(viewsValue) ? (viewsValue[stateIndex] ?? 0) : 0;
          const sales = Array.isArray(salesValue) ? (salesValue[stateIndex] ?? 0) : 0;
          const revenue = Array.isArray(totalsValue) ? (totalsValue[stateIndex] ?? 0) : 0;
          if (!views && !sales && !revenue) continue;
          entries.push([
            productName,
            country,
            input.stateNames[String(stateIndex)] ?? "Other",
            views,
            sales,
            formatRevenue(revenue),
            revenue,
          ]);
        }
      } else {
        const views = prepareValue(viewsValue);
        const sales = prepareValue(salesValue);
        const revenue = prepareValue(totalsValue);
        if (!views && !sales && !revenue) continue;
        entries.push([productName, country, "", views, sales, formatRevenue(revenue), revenue]);
      }
    }

    entries.sort(
      (a, b) =>
        Number(b[6]) - Number(a[6]) ||
        Number(b[3]) - Number(a[3]) ||
        String(a[1]).localeCompare(String(b[1])) ||
        String(a[2]).localeCompare(String(b[2])),
    );
    for (const entry of entries) rows.push(entry.slice(0, 6));
  }

  return toCsv(rows);
};

export const buildAnalyticsCsvFiles = (input: AnalyticsCsvInput): AnalyticsCsvFile[] => [
  {
    key: "daily-by-product",
    filename: `daily-by-product-${input.startTime}-${input.endTime}.csv`,
    content: buildDailyByProductCsv(input),
  },
  {
    key: "daily-by-referrer",
    filename: `daily-by-referrer-${input.startTime}-${input.endTime}.csv`,
    content: buildDailyByReferrerCsv(input),
  },
  {
    key: "countries",
    filename: `countries-${input.startTime}-${input.endTime}.csv`,
    content: buildCountriesCsv(input),
  },
];

export const downloadCsvFile = ({ filename, content }: AnalyticsCsvFile) => {
  const blob = new Blob([content], { type: "text/csv;charset=utf-8" });
  const url = URL.createObjectURL(blob);
  const link = document.createElement("a");
  link.href = url;
  link.download = filename;
  link.click();
  URL.revokeObjectURL(url);
};

export const downloadAnalyticsCsvs = (input: AnalyticsCsvInput) => {
  for (const file of buildAnalyticsCsvFiles(input)) downloadCsvFile(file);
};
