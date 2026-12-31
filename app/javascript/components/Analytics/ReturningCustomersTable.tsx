import * as React from "react";

import { type AnalyticsReturnCounts, type AnalyticsReturningCustomers } from "$app/data/analytics";
import { formatPriceCentsWithCurrencySymbol } from "$app/utils/currency";

import { referrerLabel } from "$app/components/Analytics/referrerLabel";
import { Button } from "$app/components/Button";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "$app/components/ui/Table";
import { useClientSortingTableDriver } from "$app/components/useSortingTableDriver";

const ROWS_PER_PAGE = 10;

const share = (part: number, whole: number) => (whole > 0 ? part / whole : 0);

const formatUsd = (cents: number) =>
  formatPriceCentsWithCurrencySymbol("usd", cents, { symbolFormat: "short", noCentsIfWhole: true });

const formatPercent = (rate: number, locale: string) =>
  rate.toLocaleString(locale, { style: "percent", maximumFractionDigits: 1 });

type ReturnRow = { id: string; name: string; counts: AnalyticsReturnCounts };

const ReturnRatesTable = ({
  sectionTitleId,
  title,
  description,
  nameHeader,
  customersHeader,
  rows,
  emptyMessage,
  showMoreLabel,
  locale,
}: {
  sectionTitleId: string;
  title: string;
  description: string;
  nameHeader: string;
  customersHeader: string;
  rows: ReturnRow[];
  emptyMessage: string;
  showMoreLabel: string;
  locale: string;
}) => {
  const titleId = React.useId();
  const tableData = React.useMemo(
    () =>
      rows.map(({ id, name, counts }) => ({
        id,
        name,
        customers: counts.customers,
        returned30: counts.returned_within_30_days,
        returned60: counts.returned_within_60_days,
        returned90: counts.returned_within_90_days,
        rate30: share(counts.returned_within_30_days, counts.customers),
        rate60: share(counts.returned_within_60_days, counts.customers),
        rate90: share(counts.returned_within_90_days, counts.customers),
      })),
    [rows],
  );
  const { items, thProps } = useClientSortingTableDriver(tableData, { key: "customers", direction: "desc" });
  const [maxRowsShown, setMaxRowsShown] = React.useState(ROWS_PER_PAGE);
  React.useEffect(() => setMaxRowsShown(ROWS_PER_PAGE), [tableData]);

  const rateWithCount = (rate: number, count: number) =>
    `${formatPercent(rate, locale)} (${count.toLocaleString(locale)})`;

  return (
    <div className="mt-4 grid gap-4">
      <div className="grid gap-1">
        <h3 id={titleId} className="font-bold">
          {title}
        </h3>
        <p className="max-w-prose">{description}</p>
      </div>
      {items.length > 0 ? (
        <Table aria-labelledby={`${sectionTitleId} ${titleId}`} className="tabular-nums">
          <TableHeader className="[&_button:focus-visible]:outline-current">
            <TableRow>
              <TableHead {...thProps("name")}>{nameHeader}</TableHead>
              <TableHead {...thProps("customers")} className="text-right">
                {customersHeader}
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
              <TableRow key={item.id}>
                <TableCell className="wrap-anywhere">{item.name}</TableCell>
                <TableCell className="lg:text-right">{item.customers.toLocaleString(locale)}</TableCell>
                <TableCell className="lg:text-right">{rateWithCount(item.rate30, item.returned30)}</TableCell>
                <TableCell className="lg:text-right">{rateWithCount(item.rate60, item.returned60)}</TableCell>
                <TableCell className="lg:text-right">{rateWithCount(item.rate90, item.returned90)}</TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      ) : (
        <p className="rounded-sm border border-border bg-background p-4">{emptyMessage}</p>
      )}
      {items.length > maxRowsShown ? (
        <Button onClick={() => setMaxRowsShown(maxRowsShown + ROWS_PER_PAGE)} className="justify-self-start">
          {showMoreLabel}
        </Button>
      ) : null}
    </div>
  );
};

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
  const referrerRows = React.useMemo(
    () => (data?.referrers ?? []).map((row) => ({ id: row.referrer, name: referrerLabel(row.referrer), counts: row })),
    [data],
  );
  const productRows = React.useMemo(() => {
    const selected = new Set(selectedProducts);
    return (data?.products ?? [])
      .filter((product) => selected.has(product.product_permalink))
      .map((product) => ({ id: product.product_permalink, name: product.product_name, counts: product }));
  }, [data, selectedProducts]);
  const summary = data && data.summary.customers > 0 ? data.summary : null;

  return (
    <section aria-labelledby={titleId} className="grid gap-4">
      <h2 id={titleId} className="text-xl">
        <a href="/help/article/74-the-analytics-dashboard#returning-customers" target="_blank" rel="noreferrer">
          Returning customers
        </a>
      </h2>
      <p className="max-w-prose">
        A customer is one email address. They come back when they pay for another order on a later day. A membership or
        installment plan counts once, on the day of its first payment. Free orders and fully refunded orders don't
        count. That's why revenue here can differ from your total above.
      </p>
      {summary ? (
        <>
          <div className="grid gap-4 rounded-sm border border-border bg-background p-4">
            <p className="text-sm">Across all your products, not just the ones you selected</p>
            <dl className="grid gap-4 tabular-nums sm:grid-cols-2">
              <div className="grid gap-1">
                <dt>Customers who had bought on an earlier day</dt>
                <dd className="text-xl">
                  {summary.returning_customers.toLocaleString(locale)} of {summary.customers.toLocaleString(locale)} (
                  {formatPercent(share(summary.returning_customers, summary.customers), locale)})
                </dd>
              </div>
              <div className="grid gap-1">
                <dt>Revenue from their repeat orders</dt>
                <dd className="text-xl">
                  {formatUsd(summary.returning_revenue_cents)} of {formatUsd(summary.revenue_cents)} (
                  {formatPercent(share(summary.returning_revenue_cents, summary.revenue_cents), locale)})
                </dd>
              </div>
            </dl>
          </div>
          <p className="max-w-prose">
            The tables below show how many customers bought anything from you again within 30, 60, and 90 days. The
            number of customers is in parentheses.
            {mayStillGrow
              ? " Some of these customers bought less than 90 days ago, so the percentages can still go up."
              : null}
          </p>
          <ReturnRatesTable
            sectionTitleId={titleId}
            title="By referrer"
            description="See which referrers bring customers who buy again. Each customer whose first paid order from you was in this date range counts once, under the referrer of that order, whichever product it was for."
            nameHeader="Referrer"
            customersHeader="New customers"
            rows={referrerRows}
            emptyMessage="No new customers in this date range."
            showMoreLabel="Show more referrers"
            locale={locale}
          />
          <ReturnRatesTable
            sectionTitleId={titleId}
            title="By product"
            description="See which products customers come back after. This covers only the products you selected, but customers can come back for any of your products."
            nameHeader="Product"
            customersHeader="Customers"
            rows={productRows}
            emptyMessage={
              selectedProducts.length === 0
                ? "Select a product to see how many of its customers come back."
                : "No paid orders for these products in this date range."
            }
            showMoreLabel="Show more products"
            locale={locale}
          />
        </>
      ) : (
        <p className="rounded-sm border border-border bg-background p-4">
          {data === null
            ? "We couldn't load returning customers for this date range. Try a shorter one."
            : "No paid orders in this date range."}
        </p>
      )}
    </section>
  );
};
