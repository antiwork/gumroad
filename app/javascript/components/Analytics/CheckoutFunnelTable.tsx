import * as React from "react";

import { type AnalyticsCheckoutFunnel } from "$app/data/analytics";

import { Button } from "$app/components/Button";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "$app/components/ui/Table";
import { useClientSortingTableDriver } from "$app/components/useSortingTableDriver";

const ROWS_PER_PAGE = 10;

export const CheckoutFunnelTable = ({
  funnel,
  selectedProducts,
  startTime,
  endTime,
  locale,
  download,
}: {
  funnel: AnalyticsCheckoutFunnel | null;
  selectedProducts: string[];
  startTime: string;
  endTime: string;
  locale: string;
  download: React.ReactNode;
}) => {
  const titleId = React.useId();
  const { tableData, provisional } = React.useMemo(() => {
    const selected = new Set(selectedProducts);
    const totals = new Map<string, { name: string; visitors: number; abandoned: number }>();
    let hasProvisional = false;
    for (const row of funnel?.rows ?? []) {
      if (!selected.has(row.product_permalink)) continue;
      hasProvisional ||= row.provisional;
      const total = totals.get(row.product_permalink) ?? { name: row.product_name, visitors: 0, abandoned: 0 };
      total.visitors += row.visitors;
      total.abandoned += row.abandoned;
      totals.set(row.product_permalink, total);
    }
    return {
      tableData: [...totals.entries()].map(([permalink, { name, visitors, abandoned }]) => ({
        permalink,
        name,
        visitors,
        bought: visitors - abandoned,
        abandoned,
        rate: visitors > 0 ? abandoned / visitors : 0,
      })),
      provisional: hasProvisional,
    };
  }, [funnel, selectedProducts]);

  const { items, thProps } = useClientSortingTableDriver(tableData, { key: "visitors", direction: "desc" });
  const [maxRowsShown, setMaxRowsShown] = React.useState(ROWS_PER_PAGE);
  React.useEffect(() => setMaxRowsShown(ROWS_PER_PAGE), [tableData]);

  const dates = new Intl.DateTimeFormat(locale, { dateStyle: "medium", timeZone: "UTC" });
  const percent = new Intl.NumberFormat(locale, { style: "percent", maximumFractionDigits: 1 });
  const firstCheckout = funnel?.since && startTime < funnel.since ? dates.format(new Date(funnel.since)) : null;

  return (
    <section aria-labelledby={titleId} className="grid gap-4">
      <div className="flex flex-wrap items-center justify-between gap-x-4 gap-y-2">
        <div className="grid gap-1">
          <h2 id={titleId} className="text-xl">
            <a href="/help/article/74-the-analytics-dashboard#checkout-funnel" target="_blank" rel="noreferrer">
              Checkout funnel
            </a>
          </h2>
          <p className="text-sm">{dates.formatRange(new Date(startTime), new Date(endTime))} (UTC)</p>
        </div>
        {items.length > 0 ? download : null}
      </div>
      <p className="max-w-prose">
        We count each browser once per UTC day for each product in its checkout cart. We match purchases of that product
        from the first checkout visit that day through 24 hours after the last.
      </p>
      {items.length > 0 ? (
        <Table aria-labelledby={titleId} className="tabular-nums">
          <TableHeader className="[&_button:focus-visible]:outline-current">
            <TableRow>
              <TableHead {...thProps("name")}>Product</TableHead>
              <TableHead {...thProps("visitors")} className="text-right">
                Opened checkout
              </TableHead>
              <TableHead {...thProps("bought")} className="text-right">
                Bought
              </TableHead>
              <TableHead {...thProps("abandoned")} className="text-right">
                Didn't buy
              </TableHead>
              <TableHead {...thProps("rate")} className="text-right">
                Drop-off rate
              </TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {items.slice(0, maxRowsShown).map(({ permalink, name, visitors, bought, abandoned, rate }) => (
              <TableRow key={permalink}>
                <TableCell className="wrap-anywhere">{name}</TableCell>
                <TableCell className="lg:text-right">{visitors.toLocaleString(locale)}</TableCell>
                <TableCell className="lg:text-right">{bought.toLocaleString(locale)}</TableCell>
                <TableCell className="lg:text-right">{abandoned.toLocaleString(locale)}</TableCell>
                <TableCell className="lg:text-right">{percent.format(rate)}</TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      ) : (
        <p className="rounded-sm border border-border bg-background p-4">
          {funnel === null
            ? "We couldn't load checkout data for this date range."
            : selectedProducts.length === 0
              ? "Select a product to see its checkout activity."
              : "No checkout data for these products in this date range. We update counts daily."}
        </p>
      )}
      {items.length > maxRowsShown ? (
        <Button onClick={() => setMaxRowsShown(maxRowsShown + ROWS_PER_PAGE)} className="justify-self-start">
          Show more products
        </Button>
      ) : null}
      {firstCheckout || provisional ? (
        <p className="text-sm">
          {firstCheckout ? `Your first recorded checkout visit was on ${firstCheckout}. ` : null}
          {provisional ? "We update counts daily. Counts for today and yesterday can still change." : null}
        </p>
      ) : null}
    </section>
  );
};
