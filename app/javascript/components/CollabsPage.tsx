import * as React from "react";

import { Membership, Product } from "$app/data/collabs";
import { formatPriceCentsWithCurrencySymbol } from "$app/utils/currency";

import { NavigationButtonInertia } from "$app/components/NavigationButton";
import { PaginationProps } from "$app/components/Pagination";
import { ProductsLayout } from "$app/components/ProductsLayout";
import { CollabsMembershipsTable } from "$app/components/ProductsPage/Collabs/MembershipsTable";
import { CollabsProductsTable } from "$app/components/ProductsPage/Collabs/ProductsTable";
import { Stats as StatsComponent } from "$app/components/Stats";
import { Placeholder, PlaceholderImage } from "$app/components/ui/Placeholder";
import { useUserAgentInfo } from "$app/components/UserAgent";
import { WithTooltip } from "$app/components/WithTooltip";

import placeholder from "$assets/images/placeholders/affiliated.png";

export type CollabsPageProps = {
  products_data: {
    products: Product[];
    pagination: PaginationProps;
  };
  memberships_data: {
    memberships: Membership[];
    pagination: PaginationProps;
  };
  stats: {
    total_revenue: number;
    total_customers: number;
    total_members: number;
    total_collaborations: number;
  };
  archived_tab_visible: boolean;
  piracy_reports_tab_visible: boolean;
  collaborators_disabled_reason: string | null;
};

const CollabsPage = ({
  products_data: { products, pagination: productsPagination },
  memberships_data: { memberships, pagination: membershipsPagination },
  stats,
  archived_tab_visible: archivedTabVisible,
  piracy_reports_tab_visible: piracyReportsTabVisible,
  collaborators_disabled_reason: collaboratorsDisabledReason,
}: CollabsPageProps) => {
  const userAgentInfo = useUserAgentInfo();

  return (
    <ProductsLayout
      selectedTab="collabs"
      title="Products"
      archivedTabVisible={archivedTabVisible}
      piracyReportsTabVisible={piracyReportsTabVisible}
    >
      <section className="p-4 md:p-8">
        {memberships.length === 0 && products.length === 0 ? (
          <Placeholder>
            <PlaceholderImage src={placeholder} className="dashboard-omnibar:aspect-[2024/560]" />
            <h2>Create your first collab!</h2>
            Offer a product in collaboration with another Gumroad creator to grow your audience.
            <WithTooltip position="top" tip={collaboratorsDisabledReason}>
              <NavigationButtonInertia
                disabled={collaboratorsDisabledReason !== null}
                href="/collaborators/new"
                color="accent"
              >
                Add a collab
              </NavigationButtonInertia>
            </WithTooltip>
            <p>
              or{" "}
              <a href="/help/article/341-collaborations" target="_blank" rel="noreferrer">
                learn more to get started
              </a>
            </p>
          </Placeholder>
        ) : (
          <div style={{ display: "grid", gap: "var(--spacer-7)" }}>
            <div className="grid grid-cols-1 gap-4 sm:grid-cols-2 lg:grid-cols-4" aria-label="Stats">
              <StatsComponent
                title="Total revenue"
                description="Gross sales from all your product collabs."
                value={formatPriceCentsWithCurrencySymbol("usd", stats.total_revenue, { symbolFormat: "short" })}
              />
              <StatsComponent
                title="Customers"
                description="Unique customers across all your product collabs."
                value={stats.total_customers.toLocaleString(userAgentInfo.locale)}
              />
              <StatsComponent
                title="Active members"
                description="Members with an active subscription from your product collabs."
                value={stats.total_members.toLocaleString(userAgentInfo.locale)}
              />
              <StatsComponent
                title="Collaborations"
                description="Total number of product collabs."
                value={stats.total_collaborations.toLocaleString(userAgentInfo.locale)}
              />
            </div>
            <div style={{ display: "grid", gap: "var(--spacer-7)" }}>
              {memberships.length ? (
                <CollabsMembershipsTable entries={memberships} pagination={membershipsPagination} />
              ) : null}

              {products.length ? <CollabsProductsTable entries={products} pagination={productsPagination} /> : null}
            </div>
          </div>
        )}
      </section>
    </ProductsLayout>
  );
};

export default CollabsPage;
