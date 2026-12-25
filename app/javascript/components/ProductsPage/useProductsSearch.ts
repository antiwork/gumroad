import { router } from "@inertiajs/react";
import React from "react";

import { useDebouncedCallback } from "$app/components/useDebouncedCallback";
import { useOnChange } from "$app/components/useOnChange";

export type StatusFilter = "published" | "unpublished";

export const parseStatusFilter = (value: string | null): StatusFilter | null =>
  value === "published" || value === "unpublished" ? value : null;

export const useProductsSearch = () => {
  const urlParams = new URLSearchParams(window.location.search);
  const initialQuery = urlParams.get("query") || "";
  const [query, setQuery] = React.useState(initialQuery);
  const [status, setStatusState] = React.useState(() => parseStatusFilter(urlParams.get("status")));

  const reload = (searchQuery: string, statusFilter: StatusFilter | null) => {
    router.reload({
      data: {
        query: searchQuery || undefined,
        status: statusFilter ?? undefined,
        products_page: undefined,
        memberships_page: undefined,
      },
      only: ["products_data", "memberships_data", "has_products", "status"],
      reset: ["products_data", "memberships_data"],
    });
  };

  const debouncedSearch = useDebouncedCallback((searchQuery: string) => reload(searchQuery, status), 300);

  React.useEffect(() => () => debouncedSearch.cancel(), [debouncedSearch]);

  useOnChange(() => debouncedSearch(query), [query]);

  // A choice from the menu applies at once. It takes any search still waiting on the debounce with it,
  // so the two can't answer out of order and drop each other.
  const setStatus = (statusFilter: StatusFilter | null) => {
    debouncedSearch.cancel();
    setStatusState(statusFilter);
    reload(query, statusFilter);
  };

  const clearSearchAndStatus = () => {
    debouncedSearch.cancel();
    setQuery("");
    setStatusState(null);
    reload("", null);
  };

  return { query, setQuery, status, setStatus, clearSearchAndStatus };
};
