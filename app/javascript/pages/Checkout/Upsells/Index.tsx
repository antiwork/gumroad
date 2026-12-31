import { usePage } from "@inertiajs/react";
import React from "react";

import { default as UpsellsPage, UpsellsPageProps } from "$app/components/CheckoutDashboard/UpsellsPage";

function Upsells() {
  const { pages, upsells, products, pagination, can_offer_other_sellers_products, can_reorder } =
    usePage<UpsellsPageProps>().props;

  return (
    <UpsellsPage
      pages={pages}
      upsells={upsells}
      products={products}
      pagination={pagination}
      can_offer_other_sellers_products={can_offer_other_sellers_products}
      can_reorder={can_reorder}
    />
  );
}

export default Upsells;
