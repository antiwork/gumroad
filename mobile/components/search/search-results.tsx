import { SaleDetailModal } from "@/components/dashboard/sale-detail-modal";
import { SaleItem } from "@/components/dashboard/sale-item";
import { LibraryItem } from "@/components/library/library-item";
import { useOpenPurchase } from "@/components/library/use-open-purchase";
import { ListLoading, ListLoadingMore, ListMessage, ListRetry } from "@/components/list-message";
import { NEW_PRODUCT_BUTTON_CLEARANCE } from "@/components/new-product-button";
import { ProductItem } from "@/components/products/product-item";
import { useEditProduct } from "@/components/products/use-edit-product";
import { type SearchScope, searchSectionsFor } from "@/components/search/search-sections";
import { type SearchResult, useSearchResults } from "@/components/search/use-search-results";
import { SectionHeader } from "@/components/section-header";
import { UnderlineTabs } from "@/components/ui/underline-tabs";
import { useAuth } from "@/lib/auth-context";
import { useState } from "react";
import { SectionList } from "react-native";

const resultKey = (result: SearchResult, index: number) => {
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
  const searchableSections = searchSectionsFor(isCreator);

  const renderResult = (result: SearchResult) => {
    if (result.kind === "product")
      return <ProductItem product={result.product} onPress={() => editProduct(result.product)} />;
    if (result.kind === "sale")
      return <SaleItem sale={result.sale} onPress={() => setSelectedSaleId(result.sale.id)} />;
    return <LibraryItem purchase={result.purchase} onPress={() => openPurchase(result.purchase)} />;
  };

  return (
    <>
      <SectionList
        sections={sections}
        keyExtractor={resultKey}
        renderItem={({ item }) => renderResult(item)}
        renderSectionHeader={({ section }) =>
          isPreview ? (
            <SectionHeader
              title={section.title}
              action={
                section.totalCount > section.data.length
                  ? {
                      label: `See all ${section.totalCount.toLocaleString()}`,
                      onPress: () => onScopeChange(section.id),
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
            <UnderlineTabs<SearchScope>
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
          ) : hasFailed && sections.length > 0 ? (
            <ListRetry message="Some results couldn't be loaded." onRetry={retry} />
          ) : undefined
        }
      />

      <SaleDetailModal saleId={selectedSaleId} onClose={() => setSelectedSaleId(null)} />
    </>
  );
};
