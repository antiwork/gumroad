import { addDays, lightFormat, parseISO } from "date-fns";

import {
  type AnalyticsDataByReferral,
  type AnalyticsDataByState,
  type AnalyticsReturnCounts,
  type AnalyticsReturningCustomers,
  type LocationDataValue,
} from "$app/data/analytics";

import { referrerLabel } from "$app/components/Analytics/referrerLabel";

export type AnalyticsCsvInput = {
  byReferral: AnalyticsDataByReferral;
  byState: AnalyticsDataByState;
  selectedProducts: string[];
  products: { name: string; unique_permalink: string }[];
  stateNames: Record<string, string>;
  startTime: string;
  endTime: string;
  timeZone: string;
  hourly: boolean;
  returningCustomers: AnalyticsReturningCustomers | null;
};

export type AnalyticsCsvFile = {
  label: string;
  filename: string;
  isEmpty: boolean;
  build: () => string;
};

type CsvCell = string | number;
type ReferralSeries = Record<string, Record<string, number[]>>;

const REVENUE_HEADER = "Revenue ($)";
const DAILY_BY_PRODUCT_HEADERS = ["Product", "Views", "Sales", REVENUE_HEADER, "Conversion rate"];
const DAILY_BY_REFERRER_HEADERS = ["Product", "Referrer", "Views", "Sales", REVENUE_HEADER, "Conversion rate"];
const COUNTRIES_HEADERS = ["Product", "Country", "State", "Views", "Sales", REVENUE_HEADER];
const RETURN_HEADERS = [
  "Back in 30 days (customers)",
  "Back in 60 days (customers)",
  "Back in 90 days (customers)",
  "Back in 30 days (%)",
  "Back in 60 days (%)",
  "Back in 90 days (%)",
];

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

// Referrer hosts come from visitors and product names from sellers, so a cell that a spreadsheet
// would read as a formula gets a leading quote. Same rule as CsvSafe on the server: signed numbers
// such as a refunded "-5.00" stay as they are.
const neutralizeFormula = (text: string) => {
  if (/^[+-]\d+\.?\d*$/u.test(text)) return text;
  return /^[=@|%+\-\t\r]/u.test(text) ? `'${text}` : text;
};

const escapeCell = (value: CsvCell) => {
  const text = typeof value === "number" ? String(value) : neutralizeFormula(value);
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

function* dailyByProductRows(input: AnalyticsCsvInput): Generator<CsvCell[]> {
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

  for (const [index, bucket] of buckets.entries()) {
    const date = formatBucketDate(bucket.date, index, input.startTime, input.hourly);
    for (const permalink of permalinks) {
      const views = sumOverReferrers(byReferral.by_referral.views, permalink, index);
      const sales = sumOverReferrers(byReferral.by_referral.sales, permalink, index);
      const revenue = sumOverReferrers(byReferral.by_referral.totals, permalink, index);
      yield [
        date,
        productNameFor(permalink, input.products),
        views,
        sales,
        formatRevenue(revenue),
        formatConversion(sales, views),
      ];
    }
  }
}

function* dailyByReferrerRows(input: AnalyticsCsvInput): Generator<CsvCell[]> {
  const { byReferral } = input;
  const buckets = byReferral.dates_and_months;
  const dataPermalinks = uniqueKeys(
    byReferral.by_referral.views,
    byReferral.by_referral.sales,
    byReferral.by_referral.totals,
  );
  const permalinks = orderedPermalinks(input, dataPermalinks);

  for (const [index, bucket] of buckets.entries()) {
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
        yield [
          date,
          productNameFor(permalink, input.products),
          referrerLabel(referrer),
          views,
          sales,
          formatRevenue(revenue),
          formatConversion(sales, views),
        ];
      }
    }
  }
}

const prepareValue = (value: LocationDataValue | undefined) =>
  Array.isArray(value) ? value.reduce((acc, curr) => acc + curr, 0) : (value ?? 0);

function* countriesRows(input: AnalyticsCsvInput): Generator<CsvCell[]> {
  const { byState } = input;
  const dataPermalinks = uniqueKeys(byState.by_state.views, byState.by_state.sales, byState.by_state.totals);
  const permalinks = orderedPermalinks(input, dataPermalinks);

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
    for (const entry of entries) yield entry.slice(0, 6);
  }
}

const returnCells = (counts: AnalyticsReturnCounts): CsvCell[] => {
  const returned = [counts.returned_within_30_days, counts.returned_within_60_days, counts.returned_within_90_days];
  return [counts.customers, ...returned, ...returned.map((count) => formatConversion(count, counts.customers))];
};

function* returningCustomersByProductRows({
  returningCustomers,
  selectedProducts,
}: AnalyticsCsvInput): Generator<CsvCell[]> {
  const selected = new Set(selectedProducts);
  const products = (returningCustomers?.products ?? []).filter((product) => selected.has(product.product_permalink));
  for (const product of products.sort((a, b) => b.customers - a.customers)) {
    yield [product.product_name, ...returnCells(product)];
  }
}

function* returningCustomersByReferrerRows({ returningCustomers }: AnalyticsCsvInput): Generator<CsvCell[]> {
  for (const row of returningCustomers?.referrers ?? []) yield [referrerLabel(row.referrer), ...returnCells(row)];
}

export const buildAnalyticsCsvFiles = (input: AnalyticsCsvInput): AnalyticsCsvFile[] => {
  const grain = input.hourly ? "hour" : "day";
  // The checkout funnel CSV from this page is in UTC, so the header says which zone these dates use.
  const date = `Date (${input.timeZone})`;
  const file = (label: string, headers: string[], rows: (input: AnalyticsCsvInput) => Generator<CsvCell[]>) => ({
    label,
    // The file name comes from the button label, so a download matches what the seller clicked.
    filename: `${label.toLowerCase().replace(/ /gu, "-")}-${input.startTime}-${input.endTime}.csv`,
    // Stops at the first row. A wide range takes seconds to serialize, so that waits for the click.
    isEmpty: rows(input).next().done === true,
    build: () => toCsv([headers, ...rows(input)]),
  });
  return [
    file(`Products by ${grain}`, [date, ...DAILY_BY_PRODUCT_HEADERS], dailyByProductRows),
    file(`Referrers by ${grain}`, [date, ...DAILY_BY_REFERRER_HEADERS], dailyByReferrerRows),
    file("Locations", COUNTRIES_HEADERS, countriesRows),
    ...(input.returningCustomers
      ? [
          file(
            "Returning customers by product",
            ["Product", "Customers", ...RETURN_HEADERS],
            returningCustomersByProductRows,
          ),
          file(
            "Returning customers by referrer",
            ["Referrer", "New customers", ...RETURN_HEADERS],
            returningCustomersByReferrerRows,
          ),
        ]
      : []),
  ];
};

export const downloadCsvFile = ({ filename, build }: AnalyticsCsvFile) => {
  const blob = new Blob([build()], { type: "text/csv;charset=utf-8" });
  const url = URL.createObjectURL(blob);
  const link = document.createElement("a");
  link.href = url;
  link.download = filename;
  link.click();
  URL.revokeObjectURL(url);
};
