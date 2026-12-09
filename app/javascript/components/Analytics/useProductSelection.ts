import { router } from "@inertiajs/react";
import * as React from "react";

import { type Product } from "$app/components/Analytics";
import { type ProductOption } from "$app/components/Analytics/ProductsPopover";
import { useOnChange } from "$app/components/useOnChange";
import { useOriginalLocation } from "$app/components/useOriginalLocation";

const PARAM = "products";

// Product filter state that a reload or a bookmark restores. Without the param, live products are selected.
export const useProductSelection = (initialProducts: Product[]) => {
  const originalLocation = useOriginalLocation();
  const state = React.useState<ProductOption[]>(() => {
    const param = new URL(originalLocation).searchParams.get(PARAM);
    const fromUrl = param == null ? null : new Set(param.split(","));
    return initialProducts.map((product) => ({
      ...product,
      selected: fromUrl ? fromUrl.has(product.unique_permalink) : product.alive,
    }));
  });
  const [products] = state;

  const value = products.every((product) => product.selected === product.alive)
    ? null
    : products
        .filter((product) => product.selected)
        .map((product) => product.unique_permalink)
        .join(",");

  // Not on mount: a write there races useAnalyticsDateRange's mount-time replace, and each drops the other's params.
  useOnChange(() => {
    const url = new URL(window.location.href);
    if (value == null) url.searchParams.delete(PARAM);
    else url.searchParams.set(PARAM, value);
    router.replace({ url: url.toString(), preserveState: true, preserveScroll: true });
  }, [value]);

  return state;
};
