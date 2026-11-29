import * as React from "react";

import { type AnalyticsCheckoutFunnel } from "$app/data/analytics";

import { Table, TableBody, TableCaption, TableCell, TableHead, TableHeader, TableRow } from "$app/components/ui/Table";
import { useClientSortingTableDriver } from "$app/components/useSortingTableDriver";

// `funnel` is null when the counts could not be loaded for this range.
export const CheckoutFunnelTable = ({
  funnel,
  selectedProducts,
  csvUrl,
}: {
  funnel: AnalyticsCheckoutFunnel | null;
  selectedProducts: string[];
  csvUrl: string;
}) => {
  const { tableData, provisional } = React.useMemo(() => {
    const totals = new Map<string, { name: string; visitors: number; abandoned: number }>();
    let hasProvisional = false;
    for (const row of funnel?.rows ?? []) {
      if (!selectedProducts.includes(row.product_permalink)) continue;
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
        abandoned,
        rate: visitors > 0 ? abandoned / visitors : 0,
      })),
      provisional: hasProvisional,
    };
  }, [funnel, selectedProducts]);

  const { items, thProps } = useClientSortingTableDriver(tableData, { key: "visitors", direction: "desc" });

  return (
    <section>
      <Table>
        <TableCaption>
          Checkout funnel
          {funnel?.since ? <small className="ml-2 font-normal">since {funnel.since} (UTC)</small> : null}
          {funnel ? (
            <a href={csvUrl} className="ml-2 font-normal">
              Download CSV
            </a>
          ) : null}
        </TableCaption>
        <TableHeader>
          <TableRow>
            <TableHead {...thProps("name")}>Product</TableHead>
            <TableHead {...thProps("visitors")}>Checkout visitors</TableHead>
            <TableHead {...thProps("abandoned")}>Abandoned</TableHead>
            <TableHead {...thProps("rate")}>Abandonment rate</TableHead>
          </TableRow>
        </TableHeader>
        <TableBody>
          {items.length ? (
            items.map(({ permalink, name, visitors, abandoned, rate }) => (
              <TableRow key={permalink}>
                <TableCell>{name}</TableCell>
                <TableCell>{visitors}</TableCell>
                <TableCell>{abandoned}</TableCell>
                <TableCell>{`${(rate * 100).toFixed(1).replace(".0", "")}%`}</TableCell>
              </TableRow>
            ))
          ) : (
            <TableRow>
              <TableCell colSpan={4}>
                {funnel ? "Nothing yet" : "We couldn't load the checkout funnel for this range."}
              </TableCell>
            </TableRow>
          )}
        </TableBody>
      </Table>
      {provisional ? (
        <p className="mt-2 text-sm text-muted">
          Checkout visitors are people who opened checkout. The last two days are provisional: a visitor counts as
          abandoned if they did not buy within 24 hours of their last visit.
        </p>
      ) : null}
    </section>
  );
};
