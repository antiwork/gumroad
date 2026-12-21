import { usePage } from "@inertiajs/react";
import React from "react";

import { cast } from "$app/utils/cast";

import { NavigationButtonInertia } from "$app/components/NavigationButton";
import { AccountPdfStamping } from "$app/components/ProductsPage/AccountPdfStamping";
import { Search } from "$app/components/Search";
import { InHeaderNav } from "$app/components/ui/PageHeader";

type Props = {
  query: string;
  showPdfStamping?: boolean;
  setQuery: (query: string) => void;
};

type PageProps = {
  has_products: boolean;
  can_create_product: boolean;
};

export const HeaderButtons = ({ query, setQuery, showPdfStamping = false }: Props) => {
  const { can_create_product: canCreateProduct, has_products: hasProducts } = cast<PageProps>(usePage().props);

  return (
    <div className="col-span-full flex flex-wrap items-center gap-2 sm:contents">
      {hasProducts ? <Search value={query} onSearch={setQuery} placeholder="Search products" /> : null}
      {showPdfStamping && hasProducts && canCreateProduct ? <AccountPdfStamping /> : null}
      <InHeaderNav>
        <NavigationButtonInertia
          href={Routes.new_product_path()}
          disabled={!canCreateProduct}
          color="accent"
          className="max-sm:grow"
        >
          New product
        </NavigationButtonInertia>
      </InHeaderNav>
    </div>
  );
};
