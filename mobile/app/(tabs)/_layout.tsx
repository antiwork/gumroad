import { BaseLineIcon, BaseSolidIcon, type LineIconName, type SolidIconName } from "@/components/icon";
import { MiniAudioPlayer } from "@/components/mini-audio-player";
import { hasLiquidGlass, hasTabBarAccessory } from "@/lib/liquid-glass";
import { saveLastTab } from "@/lib/tab-preference";
import { usePathname } from "expo-router";
import { NativeTabs } from "expo-router/native-tabs";
import { useEffect } from "react";
import { DynamicColorIOS, Platform } from "react-native";
import { useActiveTrack } from "react-native-track-player";
import { useCSSVariable } from "uniwind";

// Before Liquid Glass, iOS places a system icon too high in a tab without a label. An icon from a font is centered.
const fontIcon = (name: LineIconName & SolidIconName) => ({
  default: <NativeTabs.Trigger.VectorIcon family={BaseLineIcon} name={name} />,
  selected: <NativeTabs.Trigger.VectorIcon family={BaseSolidIcon} name={name} />,
});

const TABS = [
  {
    name: "dashboard",
    label: "Dashboard",
    systemIcon: { default: "house", selected: "house.fill" },
    icon: "home-alt-2",
  },
  {
    name: "products",
    label: "Products",
    systemIcon: { default: "shippingbox", selected: "shippingbox.fill" },
    icon: "package",
  },
  {
    name: "analytics",
    label: "Analytics",
    systemIcon: { default: "chart.bar", selected: "chart.bar.fill" },
    icon: "bar-chart-big",
  },
  {
    name: "library",
    label: "Library",
    systemIcon: { default: "books.vertical", selected: "books.vertical.fill" },
    icon: "book",
  },
  { name: "search", label: "Search", systemIcon: "magnifyingglass", icon: "search" },
] as const;

// The iPad tab bar shows only labels.
const isPad = Platform.OS === "ios" && Platform.isPad;

const iosTabColor = Platform.OS === "ios" ? DynamicColorIOS({ light: "black", dark: "white" }) : undefined;

export default function TabsLayout() {
  const pathname = usePathname();
  const activeTrack = useActiveTrack();
  const [background, bodyBg, foreground] = useCSSVariable([
    "--color-background",
    "--color-body-bg",
    "--color-foreground",
  ]) as string[];

  const tabColor = iosTabColor ?? foreground;

  useEffect(() => {
    const tab = pathname.split("/").filter(Boolean)[0];
    if (tab) saveLastTab(tab);
  }, [pathname]);

  return (
    <NativeTabs
      minimizeBehavior="never"
      backgroundColor={Platform.OS === "android" ? background : undefined}
      indicatorColor={bodyBg}
      rippleColor={bodyBg}
      labelVisibilityMode="unlabeled"
      tintColor={tabColor}
      iconColor={tabColor}
    >
      {TABS.map(({ name, label, systemIcon, icon }) => (
        <NativeTabs.Trigger key={name} name={name} accessibilityLabel={label}>
          <NativeTabs.Trigger.Icon sf={hasLiquidGlass ? systemIcon : undefined} src={fontIcon(icon)} />
          <NativeTabs.Trigger.Label hidden={!isPad}>{label}</NativeTabs.Trigger.Label>
        </NativeTabs.Trigger>
      ))}
      {hasTabBarAccessory && activeTrack ? (
        <NativeTabs.BottomAccessory>
          <MiniAudioPlayer placement="tab-bar" />
        </NativeTabs.BottomAccessory>
      ) : null}
    </NativeTabs>
  );
}
