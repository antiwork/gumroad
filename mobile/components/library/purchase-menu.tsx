import { HeaderButton } from "@/components/header-button";
import { LineIcon } from "@/components/icon";
import { type Purchase, useOwnedPurchase } from "@/components/library/use-purchases";
import { safeOpenURL } from "@/lib/open-url";
import { membershipUrl, type PurchasePageId } from "@/lib/web-pages";
import { MenuView, type MenuComponentRef } from "@expo/ui/community/menu";
import { Stack, useRouter } from "expo-router";
import { useRef } from "react";
import { Platform } from "react-native";
import { useUniwind } from "uniwind";

const MENU_LABEL = "Purchase options";

export const PurchaseMenu = ({ purchase }: { purchase: Purchase }) => {
  const { theme } = useUniwind();
  const router = useRouter();
  const androidMenuRef = useRef<MenuComponentRef>(null);
  const {
    purchase: { purchase_id: purchaseId, purchase_email: email, subscription_data: subscription },
    isWaitingForEmail,
  } = useOwnedPurchase(purchase);

  if (!purchaseId) return null;

  const openPurchasePage = (page: PurchasePageId, id: string) =>
    router.push({ pathname: "/web/[page]", params: { page, id, email } });

  const options = [
    {
      id: "receipt",
      label: "View receipt",
      onPress: isWaitingForEmail ? undefined : () => openPurchasePage("receipt", purchaseId),
    },
    {
      id: "invoice",
      label: "Generate invoice",
      onPress: isWaitingForEmail ? undefined : () => openPurchasePage("invoice", purchaseId),
    },
    ...(subscription
      ? [
          {
            id: "membership",
            label: "Manage membership",
            onPress: () => safeOpenURL(membershipUrl(subscription.id)),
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
          actions={options.map(({ id, label, onPress }) => ({ id, title: label, attributes: { disabled: !onPress } }))}
          onPressAction={({ nativeEvent }) => options.find(({ id }) => id === nativeEvent.event)?.onPress?.()}
        >
          <HeaderButton edge="end" accessibilityLabel={MENU_LABEL} onPress={() => androidMenuRef.current?.show()}>
            <LineIcon name="dots-vertical-rounded" size={24} className="text-foreground" />
          </HeaderButton>
        </MenuView>
      </Stack.Toolbar>
    );
  }

  return (
    <Stack.Toolbar placement="right">
      <Stack.Toolbar.Menu icon="ellipsis" accessibilityLabel={MENU_LABEL}>
        {options.map(({ id, label, onPress }) => (
          <Stack.Toolbar.MenuAction key={id} disabled={!onPress} onPress={onPress}>
            {label}
          </Stack.Toolbar.MenuAction>
        ))}
      </Stack.Toolbar.Menu>
    </Stack.Toolbar>
  );
};
