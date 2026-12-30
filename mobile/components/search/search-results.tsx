import { SaleDetailModal } from "@/components/dashboard/sale-detail-modal";
import { SaleItem } from "@/components/dashboard/sale-item";
import { LibraryItem } from "@/components/library/library-item";
import { useOpenPurchase } from "@/components/library/use-open-purchase";
import { ListLoading, ListLoadingMore, ListMessage, ListRetry } from "@/components/list-message";
import { ListRow, ListSeparator } from "@/components/list-row";
import { NEW_PRODUCT_BUTTON_CLEARANCE } from "@/components/new-product-button";
import { ProductItem } from "@/components/products/product-item";
import { useEditProduct } from "@/components/products/use-edit-product";
import { type AppPage, findPages } from "@/components/search/find-pages";
import { type SearchScope, type SearchSectionId, searchSectionsFor } from "@/components/search/search-sections";
import { type SearchResult, useSearchResults } from "@/components/search/use-search-results";
import { SectionHeader } from "@/components/section-header";
import { Tabs } from "@/components/ui/tabs";
import { useAuth } from "@/lib/auth-context";
import { safeOpenURL } from "@/lib/open-url";
import { useRouter } from "expo-router";
import { useState } from "react";
import { SectionList } from "react-native";

type ListedResult = SearchResult | { kind: "page"; page: AppPage };

const resultKey = (result: ListedResult, index: number) => {
  if (result.kind === "page") return `page-${result.page.title}`;
  if (result.kind === "product") return `product-${result.product.id}`;
  if (result.kind === "sale") return `sale-${result.sale.id}`;
  return `purchase-${result.purchase.purchase_id ?? index}`;
};

export const SearchResults = ({
  query,
  isDebouncing,
  scope,
  onScopeChange,
}: {
  query: string;
  isDebouncing?: boolean;
  scope: SearchScope;
  onScopeChange: (scope: SearchScope) => void;
}) => {
  const { isCreator } = useAuth();
  const { sections, isPreview, isSearching, isFetchingNextPage, hasFailed, fetchNextPage, retry } = useSearchResults(
    query,
    scope,
    isDebouncing,
  );
  const editProduct = useEditProduct();
  const openPurchase = useOpenPurchase();
  const [selectedSaleId, setSelectedSaleId] = useState<string | null>(null);
  const router = useRouter();
  const searchableSections = searchSectionsFor(isCreator);
  const pages = scope === "all" ? findPages(query, isCreator) : [];
  const listedSections: { id: SearchSectionId | "pages"; title: string; totalCount: number; data: ListedResult[] }[] = [
    ...(pages.length > 0
      ? [
          {
            id: "pages" as const,
            title: "Go to",
            totalCount: pages.length,
            data: pages.map((page) => ({ kind: "page" as const, page })),
          },
        ]
      : []),
    ...sections,
  ];

  const openPage = (page: AppPage) => {
    if ("browserUrl" in page) void safeOpenURL(page.browserUrl);
    else router.push(page.href);
  };

  const renderResult = (result: ListedResult) => {
    if (result.kind === "page")
      return (
        <ListRow
          icon={result.page.icon}
          title={result.page.title}
          accessibilityLabel={result.page.title}
          onPress={() => openPage(result.page)}
        />
      );
    if (result.kind === "product")
      return <ProductItem product={result.product} onPress={() => editProduct(result.product)} />;
    if (result.kind === "sale")
      return <SaleItem sale={result.sale} onPress={() => setSelectedSaleId(result.sale.id)} />;
    return <LibraryItem purchase={result.purchase} onPress={() => openPurchase(result.purchase)} />;
  };

  return (
    <>
      <SectionList
        sections={listedSections}
        keyExtractor={resultKey}
        renderItem={({ item }) => renderResult(item)}
        ItemSeparatorComponent={ListSeparator}
        renderSectionHeader={({ section }) =>
          isPreview || pages.length > 0 ? (
            <SectionHeader
              className={section.id === listedSections[0]?.id ? "pb-0" : "pt-0 pb-0"}
              title={section.title}
              action={
                section.id !== "pages" && section.totalCount > section.data.length
                  ? {
                      label: `See all ${section.totalCount.toLocaleString()}`,
                      onPress: () => section.id !== "pages" && onScopeChange(section.id),
                    }
                  : undefined
              }
            />
          ) : null
        }
        stickySectionHeadersEnabled={false}
        contentInsetAdjustmentBehavior="automatic"
        contentContainerStyle={{ paddingBottom: NEW_PRODUCT_BUTTON_CLEARANCE }}
        keyboardShouldPersistTaps="handled"
        keyboardDismissMode="on-drag"
        onEndReached={fetchNextPage}
        onEndReachedThreshold={0.5}
        ListHeaderComponent={
          searchableSections.length > 1 ? (
            <Tabs<SearchScope>
              options={[
                { label: "All", value: "all" },
                ...searchableSections.map(({ id, title }) => ({ label: title, value: id })),
              ]}
              value={scope}
              onChange={onScopeChange}
            />
          ) : undefined
        }
        ListEmptyComponent={
          isSearching ? (
            <ListLoading />
          ) : hasFailed ? (
            <ListMessage
              title="Couldn't load results. Please check your connection."
              action={{ label: "Retry", onPress: retry }}
            />
          ) : (
            <ListMessage
              title={`No results for “${query}”`}
              description="Check the spelling or try a different search."
            />
          )
        }
        ListFooterComponent={
          isFetchingNextPage ? (
            <ListLoadingMore />
          ) : hasFailed && listedSections.length > 0 ? (
            <ListRetry message="Some results couldn't be loaded." onRetry={retry} />
          ) : undefined
        }
      />

      <SaleDetailModal saleId={selectedSaleId} onClose={() => setSelectedSaleId(null)} />
    </>
  );
};
