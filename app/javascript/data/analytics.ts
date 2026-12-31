import { cast } from "$app/utils/cast";
import { request, ResponseError, readJson } from "$app/utils/request";

export type AnalyticsDataByReferral = {
  dates_and_months: {
    date: string;
    month: string;
    month_index: number;
  }[];
  start_date: string;
  end_date: string;
  by_referral: {
    views: Record<string, Record<string, number[]>>;
    sales: Record<string, Record<string, number[]>>;
    totals: Record<string, Record<string, number[]>>;
  };
};

export const fetchAnalyticsDataByReferral = ({
  startTime,
  endTime,
  interval,
}: {
  startTime: string;
  endTime: string;
  interval?: "hour" | undefined;
}) => {
  const abort = new AbortController();
  const response = request({
    method: "GET",
    accept: "json",
    url: Routes.analytics_data_by_referral_path({ start_time: startTime, end_time: endTime, interval }),
    abortSignal: abort.signal,
  })
    .then((response) => {
      if (!response.ok) throw new ResponseError();
      return response.json();
    })
    .then((json) => cast<AnalyticsDataByReferral>(json));
  return { response, abort };
};

// CountryData values can be int (country total), int[] (breakdown by states in country)
// or undefined (ex: when country has views but no sales)
export type LocationDataValue = number | number[] | undefined;
export type LocationData = Record<string, Record<string, LocationDataValue>>;
export type AnalyticsDataByState = {
  by_state: {
    sales: LocationData;
    totals: LocationData;
    views: LocationData;
  };
};

export const fetchAnalyticsDataByState = ({ startTime, endTime }: { startTime: string; endTime: string }) => {
  const abort = new AbortController();
  const response = request({
    method: "GET",
    accept: "json",
    url: Routes.analytics_data_by_state_path({ start_time: startTime, end_time: endTime }),
    abortSignal: abort.signal,
  }).then((response) => readJson<AnalyticsDataByState>(response));
  return { response, abort };
};

export type AnalyticsFileDownloads = {
  id: string;
  product_permalink: string;
  product_name: string;
  name: string;
  deleted: boolean;
  downloads: number;
  unique_buyers: number;
};

export const fetchAnalyticsDataByFile = ({ startTime, endTime }: { startTime: string; endTime: string }) => {
  const abort = new AbortController();
  const response = request({
    method: "GET",
    accept: "json",
    url: Routes.analytics_data_by_file_path({ start_time: startTime, end_time: endTime }),
    abortSignal: abort.signal,
  }).then((response) => readJson<{ files: AnalyticsFileDownloads[] }>(response));
  return { response, abort };
};

export type AnalyticsCheckoutFunnel = {
  since: string | null;
  rows: {
    date: string;
    product_permalink: string;
    product_name: string;
    visitors: number;
    abandoned: number;
    provisional: boolean;
  }[];
};

export const fetchAnalyticsDataByCheckout = ({ startTime, endTime }: { startTime: string; endTime: string }) => {
  const abort = new AbortController();
  const response = request({
    method: "GET",
    accept: "json",
    url: Routes.analytics_data_by_checkout_path({ start_time: startTime, end_time: endTime }),
    abortSignal: abort.signal,
  }).then((response) => readJson<AnalyticsCheckoutFunnel>(response));
  return { response, abort };
};

export type AnalyticsReturnCounts = {
  customers: number;
  returned_within_30_days: number;
  returned_within_60_days: number;
  returned_within_90_days: number;
};
export type AnalyticsReturningCustomers = {
  summary: {
    customers: number;
    returning_customers: number;
    revenue_cents: number;
    returning_revenue_cents: number;
  };
  products: ({ product_permalink: string; product_name: string } & AnalyticsReturnCounts)[];
  referrers: ({ referrer: string } & AnalyticsReturnCounts)[];
};

export const fetchAnalyticsDataByCustomer = ({ startTime, endTime }: { startTime: string; endTime: string }) => {
  const abort = new AbortController();
  const response = request({
    method: "GET",
    accept: "json",
    url: Routes.analytics_data_by_customer_path({ start_time: startTime, end_time: endTime }),
    abortSignal: abort.signal,
  }).then((response) => readJson<AnalyticsReturningCustomers>(response));
  return { response, abort };
};
