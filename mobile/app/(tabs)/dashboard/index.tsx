import { SaleDetailModal } from "@/components/dashboard/sale-detail-modal";
import { SaleItem } from "@/components/dashboard/sale-item";
import { SalePurchase, TimeRange, useSalesAnalytics } from "@/components/dashboard/use-sales-analytics";
import { GettingStartedPlaceholder } from "@/components/getting-started-placeholder";
import { ListLoading, ListLoadingMore, ListMessage, ListRetry } from "@/components/list-message";
import { ListSeparator } from "@/components/list-row";
import { NEW_PRODUCT_BUTTON_CLEARANCE } from "@/components/new-product-button";
import { useSales } from "@/components/sales/use-sales";
import { TabScreen } from "@/components/tab-screen";
import { Button } from "@/components/ui/button";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { Tabs } from "@/components/ui/tabs";
import { Text } from "@/components/ui/text";
import { useHasBeenOpened } from "@/components/use-has-been-opened";
import { usePullToRefresh } from "@/components/use-pull-to-refresh";
import { useAuth } from "@/lib/auth-context";
import { useEffect, useState } from "react";
import { FlatList, RefreshControl, View } from "react-native";
import { useCSSVariable } from "uniwind";

const TIME_RANGES: { label: string; value: TimeRange }[] = [
  { label: "Today", value: "day" },
  { label: "Month", value: "month" },
  { label: "Year", value: "year" },
  { label: "All", value: "all" },
];

const HeaderRetry = ({ message, onRetry }: { message: string; onRetry: () => void }) => (
  <View className="flex-row items-center gap-2">
    <Text className="text-muted">{message}</Text>
    <Button size="sm" onPress={onRetry}>
      <Text>Retry</Text>
    </Button>
  </View>
);

export default function Dashboard() {
  const { isLoading: isAuthLoading, isCreator, refreshCreatorStatus } = useAuth();
  const hasBeenOpened = useHasBeenOpened();
  const totals = useSalesAnalytics({ enabled: hasBeenOpened && isCreator !== false });
  const isAllRange = totals.timeRange === "all";
  const allSales = useSales("", isCreator !== false && isAllRange);
  const accentColor = useCSSVariable("--color-accent") as string;
  const [selectedSaleId, setSelectedSaleId] = useState<string | null>(null);

  useEffect(() => {
    if (hasBeenOpened && isCreator === null) void refreshCreatorStatus();
  }, [hasBeenOpened, isCreator, refreshCreatorStatus]);

  const refetch = () => Promise.all([totals.refetch(), isAllRange ? allSales.refetch() : null]);
  const { refreshing, onRefresh } = usePullToRefresh(refetch);

  const salesCount = totals.data?.sales_count ?? 0;
  const sales = isAllRange ? allSales.sales : (totals.data?.purchases ?? []);
  const isLoading = isAllRange ? allSales.isLoading : totals.isLoading;
  const hasFailedToLoad = isAllRange ? allSales.isLoadingError : totals.isLoadingError;
  const hasFailedToRefresh = totals.isRefetchError || (isAllRange && allSales.isRefetchError);

  return (
    <TabScreen>
      <FlatList<SalePurchase>
        data={isCreator === false ? [] : sales}
        keyExtractor={(item) => item.id}
        renderItem={({ item }) => <SaleItem sale={item} onPress={() => setSelectedSaleId(item.id)} />}
        ItemSeparatorComponent={ListSeparator}
        contentInsetAdjustmentBehavior="automatic"
        contentContainerStyle={{ paddingBottom: NEW_PRODUCT_BUTTON_CLEARANCE }}
        refreshControl={<RefreshControl refreshing={refreshing} onRefresh={onRefresh} tintColor={accentColor} />}
        onEndReached={() => {
          if (isAllRange && allSales.hasNextPage && !allSales.isFetchingNextPage && !allSales.isFetchNextPageError)
            void allSales.fetchNextPage();
        }}
        onEndReachedThreshold={0.5}
        ListHeaderComponent={
          !hasBeenOpened || isAuthLoading || isCreator === false ? undefined : (
            <>
              <Tabs options={TIME_RANGES} value={totals.timeRange} onChange={totals.setTimeRange} />
              <View className="min-h-28 justify-center px-4 pt-5 pb-3">
                {totals.isLoading ? (
                  <LoadingSpinner size="small" />
                ) : totals.isLoadingError ? (
                  hasFailedToLoad ? null : (
                    <HeaderRetry message="Couldn't load totals." onRetry={() => void totals.refetch()} />
                  )
                ) : (
                  <>
                    <Text className="text-5xl leading-14 font-bold">{totals.data?.formatted_revenue ?? "$0"}</Text>
                    <Text className="text-muted">
                      from {salesCount.toLocaleString()} sale{salesCount !== 1 ? "s" : ""}
                    </Text>
                    {hasFailedToRefresh ? (
                      <HeaderRetry message="Couldn't refresh." onRetry={() => void onRefresh()} />
                    ) : null}
                  </>
                )}
              </View>
            </>
          )
        }
        ListEmptyComponent={
          !hasBeenOpened ? undefined : isCreator === false ? (
            <GettingStartedPlaceholder message="Create your first product and your sales will show up here." />
          ) : isAuthLoading || isLoading ? (
            <ListLoading />
          ) : hasFailedToLoad ? (
            <ListMessage title="Couldn't load sales." action={{ label: "Try again", onPress: () => void refetch() }} />
          ) : (
            <ListMessage title="No sales found" />
          )
        }
        ListFooterComponent={
          !isAllRange ? undefined : allSales.isFetchingNextPage ? (
            <ListLoadingMore />
          ) : allSales.isFetchNextPageError ? (
            <ListRetry message="Couldn't load more sales." onRetry={() => void allSales.fetchNextPage()} />
          ) : undefined
        }
      />

      <SaleDetailModal saleId={selectedSaleId} onClose={() => setSelectedSaleId(null)} />
    </TabScreen>
  );
}
