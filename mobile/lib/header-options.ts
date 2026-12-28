import { hasLiquidGlass } from "@/lib/liquid-glass";
import { Platform } from "react-native";

const headerTitleStyle = { fontFamily: "ABC Favorit", fontWeight: "700" } as const;

export const headerOptions = { headerTitleStyle, headerShadowVisible: false } as const;

// Without Liquid Glass a large-title header has no background, so rows would show through the title while scrolling.
const scrolledHeaderBackground =
  Platform.OS === "ios" && !hasLiquidGlass
    ? ({ headerBlurEffect: "systemChromeMaterial", headerLargeStyle: { backgroundColor: "transparent" } } as const)
    : {};

export const largeTitleHeaderOptions = {
  headerLargeTitleEnabled: true,
  headerLargeTitleStyle: headerTitleStyle,
  ...scrolledHeaderBackground,
} as const;
