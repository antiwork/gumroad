import * as React from "react";

import { Button } from "$app/components/Button";
import { type StatusFilter } from "$app/components/ProductsPage/useProductsSearch";
import { Placeholder } from "$app/components/ui/Placeholder";

export const NoMatches = ({
  kind,
  tag,
  query,
  onClear,
}: {
  kind?: StatusFilter | "archived" | null;
  tag: string | null;
  query: string;
  onClear: () => void;
}) => (
  <Placeholder>
    <h2>
      {kind ? `No ${kind} products` : "No products"}
      {tag ? (
        <>
          {" "}
          tagged “<span dir="auto">{tag}</span>”
        </>
      ) : null}
      {query ? ` match “${query}”` : null}
    </h2>
    <div>
      <Button onClick={onClear}>
        {query
          ? tag && kind && kind !== "archived"
            ? "Clear search and filters"
            : "Clear search and filter"
          : kind === "archived"
            ? "Show all archived products"
            : "Show all products"}
      </Button>
    </div>
  </Placeholder>
);
