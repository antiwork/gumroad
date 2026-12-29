import { LineIcon } from "@/components/icon";
import { type Purchase, useOwnedPurchase } from "@/components/library/use-purchases";
import type { PurchasePageId } from "@/lib/web-pages";
import { MenuView, type MenuComponentRef } from "@expo/ui/community/menu";
import { Stack, useRouter } from "expo-router";
import { useRef } from "react";
import { Platform, TouchableOpacity } from "react-native";
import { useUniwind } from "uniwind";

const MENU_LABEL = "Purchase options";

export const PurchaseMenu = ({ purchase }: { purchase: Purchase }) => {
  const { theme } = useUniwind();
  const router = useRouter();
  const androidMenuRef = useRef<MenuComponentRef>(null);
  const {
    purchase_id: purchaseId,
    purchase_email: email,
    subscription_data: subscription,
  } = useOwnedPurchase(purchase);

  if (!purchaseId) return null;

  const openPurchasePage = (page: PurchasePageId, id: string) =>
    router.push({ pathname: "/web/[page]", params: { page, id, email } });

  const options = [
    { id: "receipt", label: "View receipt", onPress: () => openPurchasePage("receipt", purchaseId) },
    { id: "invoice", label: "Generate invoice", onPress: () => openPurchasePage("invoice", purchaseId) },
    ...(subscription
      ? [
          {
            id: "membership",
            label: "Manage membership",
            onPress: () => openPurchasePage("membership", subscription.id),
          },
        ]
      : []),
    {
      id: "reviews",
      label: "Write a review",
      onPress: () => router.push({ pathname: "/web/[page]", params: { page: "reviews" } }),
    },
  ];

  if (Platform.OS === "android") {
    return (
      <Stack.Toolbar placement="right" asChild>
        <MenuView
          ref={androidMenuRef}
          colorScheme={theme}
          actions={options.map(({ id, label }) => ({ id, title: label }))}
          onPressAction={({ nativeEvent }) => options.find(({ id }) => id === nativeEvent.event)?.onPress()}
        >
          <TouchableOpacity
            accessibilityRole="button"
            accessibilityLabel={MENU_LABEL}
            hitSlop={8}
            onPress={() => androidMenuRef.current?.show()}
          >
            <LineIcon name="dots-vertical-rounded" size={24} className="text-foreground" />
          </TouchableOpacity>
        </MenuView>
      </Stack.Toolbar>
    );
  }

  return (
    <Stack.Toolbar placement="right">
      <Stack.Toolbar.Menu icon="ellipsis" accessibilityLabel={MENU_LABEL}>
        {options.map(({ id, label, onPress }) => (
          <Stack.Toolbar.MenuAction key={id} onPress={onPress}>
            {label}
          </Stack.Toolbar.MenuAction>
        ))}
      </Stack.Toolbar.Menu>
    </Stack.Toolbar>
  );
};
