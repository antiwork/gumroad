import { type SalePurchase } from "@/components/dashboard/use-sales-analytics";
import { type Purchase, usePurchases } from "@/components/library/use-purchases";
import { type SellerProduct, useProducts } from "@/components/products/use-products";
import { useSales } from "@/components/sales/use-sales";
import { type SearchScope, type SearchSectionId, searchSectionsFor } from "@/components/search/search-sections";
import { useAuth } from "@/lib/auth-context";

const PREVIEW_COUNT = 3;

export type SearchResult =
  | { kind: "product"; product: SellerProduct }
  | { kind: "sale"; sale: SalePurchase }
  | { kind: "purchase"; purchase: Purchase };

export const useSearchResults = (query: string, scope: SearchScope, isDebouncing = false) => {
  const { isCreator } = useAuth();
  const sectionsInScope = searchSectionsFor(isCreator).filter(
    ({ id }) => !isDebouncing && (scope === "all" || scope === id),
  );
  const isInScope = (id: SearchSectionId) => sectionsInScope.some((section) => section.id === id);

  const products = useProducts(query, isInScope("products"));
  const sales = useSales(query, isInScope("sales"));
  const library = usePurchases({ q: query }, { enabled: isInScope("library"), reportLoadFailure: false });

  const queries = { products, sales, library };
  const results: Record<SearchSectionId, SearchResult[]> = {
    products: products.products.map((product) => ({ kind: "product", product })),
    sales: sales.sales.map((sale) => ({ kind: "sale", sale })),
    library: library.purchases.map((purchase) => ({ kind: "purchase", purchase })),
  };

  const isPreview = sectionsInScope.length > 1;
  const queriesInScope = sectionsInScope.map(({ id }) => queries[id]);
  const failedQueries = queriesInScope.filter(({ error }) => error);

  const fetchNextPage = () => {
    if (isPreview) return;
    queriesInScope.forEach((sectionQuery) => {
      if (sectionQuery.hasNextPage && !sectionQuery.isFetching && !sectionQuery.isFetchNextPageError)
        void sectionQuery.fetchNextPage();
    });
  };

  const retry = () =>
    failedQueries.forEach(
      (sectionQuery) =>
        void (sectionQuery.isFetchNextPageError ? sectionQuery.fetchNextPage() : sectionQuery.refetch()),
    );

  return {
    sections: sectionsInScope
      .filter(({ id }) => !queries[id].isPlaceholderData && results[id].length > 0)
      .map(({ id, title }) => ({
        id,
        title,
        totalCount: queries[id].totalCount,
        data: isPreview ? results[id].slice(0, PREVIEW_COUNT) : results[id],
      })),
    isPreview,
    isSearching:
      isDebouncing || queriesInScope.some(({ isFetching, isFetchingNextPage }) => isFetching && !isFetchingNextPage),
    isFetchingNextPage: queriesInScope.some(({ isFetchingNextPage }) => isFetchingNextPage),
    hasFailed: failedQueries.length > 0,
    fetchNextPage,
    retry,
  };
};
