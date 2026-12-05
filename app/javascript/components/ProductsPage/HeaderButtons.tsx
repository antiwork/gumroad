import { usePage } from "@inertiajs/react";
import React from "react";

import { cast } from "$app/utils/cast";

import { NavigationButtonInertia } from "$app/components/NavigationButton";
import { useHasPageSearchHost } from "$app/components/PageSearch";
import { Search } from "$app/components/Search";

type Props = {
  query: string;
  setQuery: (query: string) => void;
};

type PageProps = {
  has_products: boolean;
  can_create_product: boolean;
};

export const HeaderButtons = ({ query, setQuery }: Props) => {
  const { can_create_product: canCreateProduct, has_products: hasProducts } = cast<PageProps>(usePage().props);
  // The top bar's + menu creates products from every page.
  const createInTopBar = useHasPageSearchHost();

  return (
    <>
      {hasProducts ? <Search value={query} onSearch={setQuery} placeholder="Search products" /> : null}
      {createInTopBar ? null : (
        <NavigationButtonInertia href={Routes.new_product_path()} disabled={!canCreateProduct} color="accent">
          New product
        </NavigationButtonInertia>
      )}
    </>
  );
};
