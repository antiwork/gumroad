import * as React from "react";

import { type AnalyticsReturningCustomers } from "$app/data/analytics";
import { formatPriceCentsWithCurrencySymbol } from "$app/utils/currency";

import { Button } from "$app/components/Button";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "$app/components/ui/Table";
import { useClientSortingTableDriver } from "$app/components/useSortingTableDriver";

const ROWS_PER_PAGE = 10;

const share = (part: number, whole: number) => (whole > 0 ? part / whole : 0);

const formatUsd = (cents: number) =>
  formatPriceCentsWithCurrencySymbol("usd", cents, { symbolFormat: "short", noCentsIfWhole: true });

export const ReturningCustomersTable = ({
  data,
  selectedProducts,
  locale,
  mayStillGrow,
}: {
  data: AnalyticsReturningCustomers | null;
  selectedProducts: string[];
  locale: string;
  mayStillGrow: boolean;
}) => {
  const titleId = React.useId();
  const tableData = React.useMemo(() => {
    const selected = new Set(selectedProducts);
    return (data?.products ?? [])
      .filter((product) => selected.has(product.product_permalink))
      .map((product) => ({
        permalink: product.product_permalink,
        name: product.product_name,
        customers: product.customers,
        returned30: product.returned_within_30_days,
        returned60: product.returned_within_60_days,
        returned90: product.returned_within_90_days,
        rate30: share(product.returned_within_30_days, product.customers),
        rate60: share(product.returned_within_60_days, product.customers),
        rate90: share(product.returned_within_90_days, product.customers),
      }));
  }, [data, selectedProducts]);

  const { items, thProps } = useClientSortingTableDriver(tableData, { key: "customers", direction: "desc" });
  const [maxRowsShown, setMaxRowsShown] = React.useState(ROWS_PER_PAGE);
  React.useEffect(() => setMaxRowsShown(ROWS_PER_PAGE), [tableData]);

  const percent = new Intl.NumberFormat(locale, { style: "percent", maximumFractionDigits: 1 });
  const rateWithCount = (rate: number, count: number) => `${percent.format(rate)} (${count.toLocaleString(locale)})`;
  const summary = data && data.summary.customers > 0 ? data.summary : null;

  return (
    <section aria-labelledby={titleId} className="grid gap-4">
      <h2 id={titleId} className="text-xl">
        <a href="/help/article/74-the-analytics-dashboard#returning-customers" target="_blank" rel="noreferrer">
          Returning customers
        </a>
      </h2>
      <p className="max-w-prose">
        A customer is one email address. They come back when they pay for another order on a later day. We don't count
        membership renewals, installments, free orders, or fully refunded orders, so revenue here can differ from your
        total above.
      </p>
      {summary ? (
        <div className="grid gap-4 rounded-sm border border-border bg-background p-4">
          <p className="text-sm">Across all your products, not just the ones you selected</p>
          <dl className="grid gap-4 tabular-nums sm:grid-cols-2">
            <div className="grid gap-1">
              <dt>Customers who had bought on an earlier day</dt>
              <dd className="text-xl">
                {summary.returning_customers.toLocaleString(locale)} of {summary.customers.toLocaleString(locale)} (
                {percent.format(share(summary.returning_customers, summary.customers))})
              </dd>
            </div>
            <div className="grid gap-1">
              <dt>Revenue from their repeat orders</dt>
              <dd className="text-xl">
                {formatUsd(summary.returning_revenue_cents)} of {formatUsd(summary.revenue_cents)} (
                {percent.format(share(summary.returning_revenue_cents, summary.revenue_cents))})
              </dd>
            </div>
          </dl>
        </div>
      ) : null}
      {items.length > 0 ? (
        <>
          <p className="max-w-prose">
            For each selected product, see how many of its customers bought anything from you again within 30, 60, and
            90 days. The number of customers is in parentheses.
          </p>
          <Table aria-labelledby={titleId} className="tabular-nums">
            <TableHeader className="[&_button:focus-visible]:outline-current">
              <TableRow>
                <TableHead {...thProps("name")}>Product</TableHead>
                <TableHead {...thProps("customers")} className="text-right">
                  Customers
                </TableHead>
                <TableHead {...thProps("rate30")} className="text-right">
                  Back in 30 days
                </TableHead>
                <TableHead {...thProps("rate60")} className="text-right">
                  Back in 60 days
                </TableHead>
                <TableHead {...thProps("rate90")} className="text-right">
                  Back in 90 days
                </TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {items.slice(0, maxRowsShown).map((item) => (
                <TableRow key={item.permalink}>
                  <TableCell className="wrap-anywhere">{item.name}</TableCell>
                  <TableCell className="lg:text-right">{item.customers.toLocaleString(locale)}</TableCell>
                  <TableCell className="lg:text-right">{rateWithCount(item.rate30, item.returned30)}</TableCell>
                  <TableCell className="lg:text-right">{rateWithCount(item.rate60, item.returned60)}</TableCell>
                  <TableCell className="lg:text-right">{rateWithCount(item.rate90, item.returned90)}</TableCell>
                </TableRow>
              ))}
            </TableBody>
          </Table>
        </>
      ) : (
        <p className="rounded-sm border border-border bg-background p-4">
          {data === null
            ? "We couldn't load returning customers for this date range. Try a shorter one."
            : selectedProducts.length === 0
              ? "Select a product to see how many of its customers come back."
              : summary
                ? "No paid orders for these products in this date range."
                : "No paid orders in this date range."}
        </p>
      )}
      {items.length > maxRowsShown ? (
        <Button onClick={() => setMaxRowsShown(maxRowsShown + ROWS_PER_PAGE)} className="justify-self-start">
          Show more products
        </Button>
      ) : null}
      {items.length > 0 && mayStillGrow ? (
        <p className="text-sm">
          Some of these customers bought less than 90 days ago, so the percentages can still go up.
        </p>
      ) : null}
    </section>
  );
};
