import { Deferred, usePage } from "@inertiajs/react";
import React from "react";

import { ProductsLayout } from "$app/components/ProductsLayout";
import ProductsPage from "$app/components/ProductsPage";
import { ActiveTag } from "$app/components/ProductsPage/ActiveTag";
import { ProductsContentLoading } from "$app/components/ProductsPage/ContentLoading";
import { HeaderButtons } from "$app/components/ProductsPage/HeaderButtons";
import { NoMatches } from "$app/components/ProductsPage/NoMatches";
import { type ProductsPageProps } from "$app/components/ProductsPage/ProductsPageProps";
import { buildTagFilter, type TagFilter } from "$app/components/ProductsPage/tagFilter";
import { useProductsSearch } from "$app/components/ProductsPage/useProductsSearch";

const ProductsContent = ({
  query,
  tagFilter,
  onClearFilters,
}: {
  query: string;
  tagFilter: TagFilter | undefined;
  onClearFilters: () => void;
}) => {
  const { memberships_data, products_data, tag } = usePage<ProductsPageProps>().props;
  const { memberships, pagination: membershipsPagination, sort: membershipsSort } = memberships_data;
  const { products, pagination: productsPagination, sort: productsSort } = products_data;

  return (
    <section className="p-4 md:p-8">
      {memberships.length === 0 && products.length === 0 && tag ? (
        <NoMatches kind="archived" tag={tag} query={query} onClear={onClearFilters} />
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
          type="archived"
        />
      )}
    </section>
  );
};

const ArchivedProductsIndexPage = () => {
  const { piracy_reports_tab_visible: piracyReportsTabVisible, tag_filter_enabled: tagFilterEnabled } = usePage<
    ProductsPageProps & { piracy_reports_tab_visible: boolean }
  >().props;
  const { query, setQuery, tag, setTag, clearFilters } = useProductsSearch();
  const tagFilter = buildTagFilter(tagFilterEnabled, tag, setTag);

  return (
    <ProductsLayout
      selectedTab="archived"
      title="Products"
      archivedTabVisible
      piracyReportsTabVisible={piracyReportsTabVisible}
      ctaButton={<HeaderButtons query={query} setQuery={setQuery} />}
    >
      <ActiveTag filter={tagFilter} />
      <Deferred data={["products_data", "memberships_data"]} fallback={<ProductsContentLoading />}>
        <ProductsContent query={query} tagFilter={tagFilter} onClearFilters={clearFilters} />
      </Deferred>
    </ProductsLayout>
  );
};

export default ArchivedProductsIndexPage;
