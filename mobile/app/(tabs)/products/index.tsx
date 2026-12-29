import { GettingStartedPlaceholder } from "@/components/getting-started-placeholder";
import { ListLoading, ListLoadingMore, ListMessage, ListRetry } from "@/components/list-message";
import { ListSeparator } from "@/components/list-row";
import { NEW_PRODUCT_BUTTON_CLEARANCE } from "@/components/new-product-button";
import { ProductItem } from "@/components/products/product-item";
import { useEditProduct } from "@/components/products/use-edit-product";
import { SellerProduct, useDeleteProduct, useProducts } from "@/components/products/use-products";
import { TabScreen } from "@/components/tab-screen";
import { useHasBeenOpened } from "@/components/use-has-been-opened";
import { usePullToRefresh } from "@/components/use-pull-to-refresh";
import { useAuth } from "@/lib/auth-context";
import { useFocusEffect } from "expo-router";
import { useCallback } from "react";
import { Alert, FlatList, RefreshControl } from "react-native";
import { useCSSVariable } from "uniwind";

export default function Products() {
  const { isLoading: isAuthLoading } = useAuth();
  const hasBeenOpened = useHasBeenOpened();
  const { products, isLoading, error, refetch, fetchNextPage, hasNextPage, isFetchingNextPage, isFetchNextPageError } =
    useProducts("", hasBeenOpened);
  const { refreshing, onRefresh } = usePullToRefresh(refetch);
  const deleteProduct = useDeleteProduct();
  const editProduct = useEditProduct();
  const accentColor = useCSSVariable("--color-accent") as string;

  useFocusEffect(
    useCallback(() => {
      if (!isAuthLoading) void refetch();
    }, [isAuthLoading, refetch]),
  );

  const confirmDelete = (product: SellerProduct) => {
    if (!product.can_destroy) return;
    Alert.alert("Delete product?", `"${product.name}" will be deleted. This cannot be undone.`, [
      { text: "Cancel", style: "cancel" },
      {
        text: "Delete",
        style: "destructive",
        onPress: () => {
          deleteProduct.mutate(product.id, {
            onError: () => Alert.alert("Couldn't delete product", "Please try again."),
          });
        },
      },
    ]);
  };

  return (
    <TabScreen>
      <FlatList
        data={products}
        keyExtractor={(item) => item.id}
        renderItem={({ item }) => (
          <ProductItem product={item} onPress={() => editProduct(item)} onLongPress={() => confirmDelete(item)} />
        )}
        ItemSeparatorComponent={ListSeparator}
        contentInsetAdjustmentBehavior="automatic"
        contentContainerStyle={{ paddingBottom: NEW_PRODUCT_BUTTON_CLEARANCE }}
        refreshControl={<RefreshControl refreshing={refreshing} onRefresh={onRefresh} tintColor={accentColor} />}
        onEndReached={() => {
          if (hasNextPage && !isFetchingNextPage && !isFetchNextPageError) void fetchNextPage();
        }}
        onEndReachedThreshold={0.4}
        ListEmptyComponent={
          !hasBeenOpened ? undefined : isAuthLoading || isLoading ? (
            <ListLoading />
          ) : error ? (
            <ListMessage
              title="Couldn't load your products."
              action={{ label: "Retry", onPress: () => void refetch() }}
            />
          ) : (
            <GettingStartedPlaceholder message="Products you create will show up here." />
          )
        }
        ListFooterComponent={
          isFetchingNextPage ? (
            <ListLoadingMore />
          ) : isFetchNextPageError ? (
            <ListRetry message="Couldn't load more products." onRetry={() => void fetchNextPage()} />
          ) : undefined
        }
      />
    </TabScreen>
  );
}
