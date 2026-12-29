import { isGlassEffectAPIAvailable, isLiquidGlassAvailable } from "expo-glass-effect";
import { Platform } from "react-native";

const TAB_BAR_ACCESSORY_IOS_VERSION = 26;

export const hasLiquidGlass = isLiquidGlassAvailable() && isGlassEffectAPIAvailable();

export const hasTabBarAccessory =
  Platform.OS === "ios" && parseInt(String(Platform.Version), 10) >= TAB_BAR_ACCESSORY_IOS_VERSION;
