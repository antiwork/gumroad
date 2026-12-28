import { SaleDetailModal } from "@/components/dashboard/sale-detail-modal";
import { SaleItem } from "@/components/dashboard/sale-item";
import { LineIcon } from "@/components/icon";
import { LibraryItem } from "@/components/library/library-item";
import { useOpenPurchase } from "@/components/library/use-open-purchase";
import { ListLoading, ListLoadingMore, ListMessage, ListRetry } from "@/components/list-message";
import { NEW_PRODUCT_BUTTON_CLEARANCE } from "@/components/new-product-button";
import { ProductItem } from "@/components/products/product-item";
import { useEditProduct } from "@/components/products/use-edit-product";
import { type AppPage, findPages } from "@/components/search/find-pages";
import { type SearchScope, type SearchSectionId, searchSectionsFor } from "@/components/search/search-sections";
import { type SearchResult, useSearchResults } from "@/components/search/use-search-results";
import { SectionHeader } from "@/components/section-header";
import { Text } from "@/components/ui/text";
import { UnderlineTabs } from "@/components/ui/underline-tabs";
import { useAuth } from "@/lib/auth-context";
import { useRouter } from "expo-router";
import { useState } from "react";
import { Pressable, SectionList, View } from "react-native";

type ListedResult = SearchResult | { kind: "page"; page: AppPage };

const resultKey = (result: ListedResult, index: number) => {
  if (result.kind === "page") return `page-${result.page.title}`;
  if (result.kind === "product") return `product-${result.product.id}`;
  if (result.kind === "sale") return `sale-${result.sale.id}`;
  return `purchase-${result.purchase.purchase_id ?? index}`;
};

const PageItem = ({ page, onPress }: { page: AppPage; onPress: () => void }) => (
  <Pressable
    accessibilityRole="button"
    accessibilityLabel={page.title}
    className="flex-row items-center gap-3 px-4 py-3 active:bg-body-bg"
    onPress={onPress}
  >
    <View className="size-14 items-center justify-center rounded-xl bg-body-bg">
      <LineIcon name={page.icon} size={24} className="text-foreground" />
    </View>
    <Text className="flex-1 font-bold">{page.title}</Text>
    <LineIcon name="chevron-right" size={20} className="text-muted" />
  </Pressable>
);

export const SearchResults = ({
  query,
  scope,
  onScopeChange,
}: {
  query: string;
  scope: SearchScope;
  onScopeChange: (scope: SearchScope) => void;
}) => {
  const { isCreator } = useAuth();
  const { sections, isPreview, isSearching, isFetchingNextPage, hasFailed, fetchNextPage, retry } = useSearchResults(
    query,
    scope,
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

  const renderResult = (result: ListedResult) => {
    if (result.kind === "page") return <PageItem page={result.page} onPress={() => router.push(result.page.href)} />;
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
        renderSectionHeader={({ section }) =>
          isPreview || pages.length > 0 ? (
            <SectionHeader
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
          ) : hasFailed && listedSections.length > 0 ? (
            <ListRetry message="Some results couldn't be loaded." onRetry={retry} />
          ) : undefined
        }
      />

      <SaleDetailModal saleId={selectedSaleId} onClose={() => setSelectedSaleId(null)} />
    </>
  );
};
