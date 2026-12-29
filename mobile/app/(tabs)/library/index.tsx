import { EmailUnconfirmedState } from "@/components/library/email-unconfirmed-state";
import { LibraryFilterMenu } from "@/components/library/library-filter-menu";
import { LibraryItem } from "@/components/library/library-item";
import { useLibraryFilters } from "@/components/library/use-library-filters";
import { useOpenPurchase } from "@/components/library/use-open-purchase";
import {
  Purchase,
  useArchivePurchase,
  useDeletePurchase,
  usePurchases,
  useSellers,
} from "@/components/library/use-purchases";
import { MAX_RECENT, useRecentPurchases } from "@/components/library/use-recent-products";
import { ListLoading, ListLoadingMore, ListMessage, ListRetry } from "@/components/list-message";
import { ListSeparator } from "@/components/list-row";
import { NEW_PRODUCT_BUTTON_CLEARANCE } from "@/components/new-product-button";
import { SectionHeader } from "@/components/section-header";
import { TabScreen } from "@/components/tab-screen";
import { Thumbnail } from "@/components/thumbnail";
import { Text } from "@/components/ui/text";
import { useHasBeenOpened } from "@/components/use-has-been-opened";
import { usePullToRefresh } from "@/components/use-pull-to-refresh";
import { useAuth } from "@/lib/auth-context";
import { isEmailUnconfirmedError } from "@/lib/email-confirmation";
import * as Sentry from "@sentry/react-native";
import { useFocusEffect } from "expo-router";
import { useCallback, useMemo } from "react";
import {
  Alert,
  FlatList,
  NativeScrollEvent,
  NativeSyntheticEvent,
  RefreshControl,
  ScrollView,
  TouchableOpacity,
  View,
} from "react-native";
import ContextMenu from "react-native-context-menu-view";
import { useCSSVariable } from "uniwind";

const RecentPurchase = ({ purchase, onPress }: { purchase: Purchase; onPress: () => void }) => (
  <TouchableOpacity accessibilityRole="button" onPress={onPress} className="w-36 gap-2">
    <Thumbnail url={purchase.thumbnail_url} className="size-36" />
    <View>
      <Text className="text-sm font-bold" numberOfLines={1}>
        {purchase.name}
      </Text>
      <Text className="text-sm text-muted" numberOfLines={1}>
        {purchase.creator_name}
      </Text>
    </View>
  </TouchableOpacity>
);

export default function Library() {
  const { isLoading: isAuthLoading } = useAuth();
  const openPurchase = useOpenPurchase();
  const accentColor = useCSSVariable("--color-accent") as string;

  const hasBeenOpened = useHasBeenOpened();
  const filters = useLibraryFilters();
  const query = usePurchases(filters.apiFilters, { enabled: hasBeenOpened });
  const { purchases, totalCount } = query;
  const sellers = useSellers(filters.apiFilters, { enabled: hasBeenOpened });

  const archivePurchase = useArchivePurchase();
  const deletePurchase = useDeletePurchase();

  const handleArchive = useCallback(
    async (item: Purchase) => {
      if (!item.purchase_id) return;
      try {
        await archivePurchase(item.purchase_id, !item.is_archived);
      } catch (e) {
        Sentry.captureException(e);
        Alert.alert("Error", `Failed to ${item.is_archived ? "unarchive" : "archive"} product`);
      }
    },
    [archivePurchase],
  );

  const handleDelete = useCallback(
    (item: Purchase) => {
      if (!item.purchase_id) return;
      Alert.alert("Delete permanently?", `"${item.name}" will be removed from your library. This cannot be undone.`, [
        { text: "Cancel", style: "cancel" },
        {
          text: "Delete",
          style: "destructive",
          onPress: async () => {
            try {
              await deletePurchase(item.purchase_id!);
            } catch {
              Alert.alert("Error", "Failed to delete product");
            }
          },
        },
      ]);
    },
    [deletePurchase],
  );

  const isEmailUnconfirmed = isEmailUnconfirmedError(query.error);
  const recentPurchases = useRecentPurchases({ enabled: hasBeenOpened });
  useFocusEffect(
    useCallback(() => {
      if (!isAuthLoading && !isEmailUnconfirmed) recentPurchases.refresh();
      // eslint-disable-next-line react-hooks/exhaustive-deps
    }, [isAuthLoading, recentPurchases.refresh, isEmailUnconfirmed]),
  );

  const recentItems = useMemo(() => {
    const items = recentPurchases.purchases;
    const isRecent = (purchase: Purchase) =>
      items.some(({ unique_permalink }) => purchase.unique_permalink === unique_permalink);

    return [...items, ...purchases.filter((purchase) => !isRecent(purchase))].slice(0, MAX_RECENT);
  }, [recentPurchases.purchases, purchases]);

  const refetch = () => Promise.all([query.refetch(), recentPurchases.refetch()]);
  const { refreshing, onRefresh } = usePullToRefresh(refetch);

  // onEndReachedThreshold is unreliable because of the layouts FlatList is inside; just loading on scroll works better
  const onScroll = (e: NativeSyntheticEvent<NativeScrollEvent>) => {
    const { contentOffset, contentSize, layoutMeasurement } = e.nativeEvent;
    const distanceFromEnd = contentSize.height - layoutMeasurement.height - contentOffset.y;
    if (distanceFromEnd < layoutMeasurement.height * 3 && query.hasNextPage && !query.isFetchingNextPage) {
      query.fetchNextPage();
    }
  };

  const isLoading = isAuthLoading || (query.isFetching && !query.isFetchingNextPage) || recentPurchases.isLoading;
  const isUpdating = isLoading && !refreshing;

  return (
    <TabScreen>
      <LibraryFilterMenu filters={filters} sellers={sellers} />
      <FlatList<Purchase>
        data={isEmailUnconfirmed ? [] : purchases}
        keyExtractor={(item, index) => item.purchase_id ?? index.toString()}
        contentInsetAdjustmentBehavior="automatic"
        contentContainerStyle={{ paddingBottom: NEW_PRODUCT_BUTTON_CLEARANCE }}
        refreshControl={<RefreshControl refreshing={refreshing} onRefresh={onRefresh} tintColor={accentColor} />}
        onScroll={onScroll}
        scrollEventThrottle={200}
        ListHeaderComponent={
          purchases.length === 0 || isEmailUnconfirmed ? undefined : (
            <>
              {filters.hasActiveFilters ? null : (
                <>
                  <SectionHeader title="Recent" />
                  <ScrollView
                    horizontal
                    showsHorizontalScrollIndicator={false}
                    contentContainerStyle={{ paddingHorizontal: 16, gap: 12 }}
                  >
                    {recentItems.map((purchase) => (
                      <RecentPurchase
                        key={purchase.purchase_id ?? purchase.url_redirect_token}
                        purchase={purchase}
                        onPress={() => openPurchase(purchase)}
                      />
                    ))}
                  </ScrollView>
                </>
              )}
              <SectionHeader title={totalCount === 1 ? "1 product" : `${totalCount} products`} />
            </>
          )
        }
        renderItem={({ item }) => (
          <ContextMenu
            actions={[
              {
                title: item.is_archived ? "Unarchive" : "Archive",
                systemIcon: item.is_archived ? "tray.and.arrow.up" : "archivebox",
              },
              { title: "Delete permanently", destructive: true, systemIcon: "trash" },
            ]}
            onPress={(e) => {
              if (e.nativeEvent.index === 0) handleArchive(item);
              else if (e.nativeEvent.index === 1) handleDelete(item);
            }}
          >
            <LibraryItem
              purchase={item}
              onPress={() => openPurchase(item)}
              onLongPress={() => {}}
              className={isUpdating ? "opacity-50" : undefined}
            />
          </ContextMenu>
        )}
        ItemSeparatorComponent={ListSeparator}
        ListEmptyComponent={
          !hasBeenOpened ? undefined : isEmailUnconfirmed ? (
            <EmailUnconfirmedState isRefreshing={query.isFetching} onRefresh={() => void refetch()} />
          ) : query.error ? (
            <ListMessage
              title="Couldn't load your library. Please check your connection."
              action={{ label: "Retry", onPress: () => void refetch(), disabled: query.isFetching }}
            />
          ) : isLoading ? (
            <ListLoading />
          ) : (
            <ListMessage title={filters.hasActiveFilters ? "No matching products" : "No purchases yet"} />
          )
        }
        ListFooterComponent={
          query.isFetchingNextPage ? (
            <ListLoadingMore />
          ) : query.isFetchNextPageError ? (
            <ListRetry message="Couldn't load more purchases." onRetry={() => void query.fetchNextPage()} />
          ) : undefined
        }
      />
    </TabScreen>
  );
}
