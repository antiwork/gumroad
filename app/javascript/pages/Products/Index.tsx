import { Deferred, usePage } from "@inertiajs/react";
import React from "react";

import { NavigationButtonInertia } from "$app/components/NavigationButton";
import { ProductsLayout } from "$app/components/ProductsLayout";
import ProductsPage from "$app/components/ProductsPage";
import { ActiveTag } from "$app/components/ProductsPage/ActiveTag";
import { ProductsContentLoading } from "$app/components/ProductsPage/ContentLoading";
import { HeaderButtons } from "$app/components/ProductsPage/HeaderButtons";
import { NoMatches } from "$app/components/ProductsPage/NoMatches";
import { type ProductsPageProps } from "$app/components/ProductsPage/ProductsPageProps";
import { buildTagFilter, type TagFilter } from "$app/components/ProductsPage/tagFilter";
import { type StatusFilter, useProductsSearch } from "$app/components/ProductsPage/useProductsSearch";
import { Placeholder, PlaceholderImage } from "$app/components/ui/Placeholder";

import placeholder from "$assets/images/product_nudge.svg";

type ProductsIndexPageProps = ProductsPageProps & {
  archived_products_count: number;
  piracy_reports_tab_visible: boolean;
  status_filter_enabled: boolean;
  status: StatusFilter | null;
};

const ProductsContent = ({
  query,
  tagFilter,
  onClearFilters,
  setEnableArchiveTab,
}: {
  query: string;
  tagFilter: TagFilter | undefined;
  onClearFilters: () => void;
  setEnableArchiveTab: (enable: boolean) => void;
}) => {
  const {
    memberships_data,
    products_data,
    can_create_product: canCreateProduct,
    status,
    tag,
  } = usePage<ProductsIndexPageProps>().props;
  const { memberships, pagination: membershipsPagination, sort: membershipsSort } = memberships_data;
  const { products, pagination: productsPagination, sort: productsSort } = products_data;

  return (
    <section className="p-4 md:p-8">
      {memberships.length === 0 && products.length === 0 && (status || tag) ? (
        <NoMatches kind={status} tag={tag} query={query} onClear={onClearFilters} />
      ) : memberships.length === 0 && products.length === 0 ? (
        <Placeholder>
          <PlaceholderImage src={placeholder} />
          <h2>We've never met an idea we didn't like.</h2>
          <p>Your first product doesn't need to be perfect. Just put it out there, and see if it sticks.</p>
          <div>
            <NavigationButtonInertia href={Routes.new_product_path()} disabled={!canCreateProduct} color="accent">
              New product
            </NavigationButtonInertia>
          </div>
          <span>
            or{" "}
            <a href="/help/article/304-products-dashboard" target="_blank" rel="noreferrer">
              learn more about the products dashboard
            </a>
          </span>
        </Placeholder>
      ) : (
        <ProductsPage
          memberships={memberships}
          membershipsPagination={membershipsPagination}
          membershipsSort={membershipsSort}
          products={products}
          productsPagination={productsPagination}
          productsSort={productsSort}
          query={query}
          tagFilter={tagFilter}
          setEnableArchiveTab={setEnableArchiveTab}
        />
      )}
    </section>
  );
};

const ProductsIndexPage = () => {
  const {
    archived_products_count: archivedProductsCount,
    piracy_reports_tab_visible: piracyReportsTabVisible,
    has_products: hasProducts,
    status_filter_enabled: statusFilterEnabled,
    tag_filter_enabled: tagFilterEnabled,
  } = usePage<ProductsIndexPageProps>().props;
  const [enableArchiveTab, setEnableArchiveTab] = React.useState(archivedProductsCount > 0);

  const { query, setQuery, status, setStatus, tag, setTag, clearFilters } = useProductsSearch();
  const tagFilter = buildTagFilter(tagFilterEnabled, tag, setTag);

  return (
    <ProductsLayout
      selectedTab="products"
      title="Products"
      archivedTabVisible={enableArchiveTab}
      piracyReportsTabVisible={piracyReportsTabVisible}
      ctaButton={
        <HeaderButtons
          showPdfStamping
          query={query}
          setQuery={setQuery}
          statusFilter={statusFilterEnabled ? { value: status, onChange: setStatus } : undefined}
        />
      }
      empty={!hasProducts}
    >
      <ActiveTag filter={tagFilter} />
      <Deferred data={["memberships_data", "products_data"]} fallback={<ProductsContentLoading />}>
        <ProductsContent
          query={query}
          tagFilter={tagFilter}
          onClearFilters={clearFilters}
          setEnableArchiveTab={setEnableArchiveTab}
        />
      </Deferred>
    </ProductsLayout>
  );
};

export default ProductsIndexPage;
