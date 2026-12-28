import { BaseLineIcon, BaseSolidIcon, type LineIconName, type SolidIconName } from "@/components/icon";
import { MiniAudioPlayer } from "@/components/mini-audio-player";
import { hasTabBarAccessory } from "@/lib/liquid-glass";
import { saveLastTab } from "@/lib/tab-preference";
import { usePathname } from "expo-router";
import { NativeTabs } from "expo-router/native-tabs";
import { useEffect } from "react";
import { Platform } from "react-native";
import { useActiveTrack } from "react-native-track-player";
import { useCSSVariable } from "uniwind";

const androidIcon = (name: LineIconName & SolidIconName) => ({
  default: <NativeTabs.Trigger.VectorIcon family={BaseLineIcon} name={name} />,
  selected: <NativeTabs.Trigger.VectorIcon family={BaseSolidIcon} name={name} />,
});

const TabBarAudioPlayer = () => <MiniAudioPlayer placement={NativeTabs.BottomAccessory.usePlacement()} />;

export default function TabsLayout() {
  const pathname = usePathname();
  const activeTrack = useActiveTrack();
  const [background, bodyBg, foreground, muted] = useCSSVariable([
    "--color-background",
    "--color-body-bg",
    "--color-foreground",
    "--color-muted",
  ]) as string[];

  const restingTabColor = Platform.OS === "android" ? muted : foreground;

  useEffect(() => {
    const tab = pathname.split("/").filter(Boolean)[0];
    if (tab) saveLastTab(tab);
  }, [pathname]);

  return (
    <NativeTabs
      minimizeBehavior="onScrollDown"
      backgroundColor={Platform.OS === "android" ? background : undefined}
      indicatorColor={bodyBg}
      rippleColor={bodyBg}
      labelVisibilityMode="labeled"
      tintColor={foreground}
      iconColor={restingTabColor}
      labelStyle={{ color: restingTabColor }}
    >
      <NativeTabs.Trigger name="dashboard">
        <NativeTabs.Trigger.Icon sf={{ default: "house", selected: "house.fill" }} src={androidIcon("home-alt-2")} />
        <NativeTabs.Trigger.Label>Dashboard</NativeTabs.Trigger.Label>
      </NativeTabs.Trigger>
      <NativeTabs.Trigger name="products">
        <NativeTabs.Trigger.Icon
          sf={{ default: "shippingbox", selected: "shippingbox.fill" }}
          src={androidIcon("package")}
        />
        <NativeTabs.Trigger.Label>Products</NativeTabs.Trigger.Label>
      </NativeTabs.Trigger>
      <NativeTabs.Trigger name="analytics">
        <NativeTabs.Trigger.Icon
          sf={{ default: "chart.bar", selected: "chart.bar.fill" }}
          src={androidIcon("bar-chart-big")}
        />
        <NativeTabs.Trigger.Label>Analytics</NativeTabs.Trigger.Label>
      </NativeTabs.Trigger>
      <NativeTabs.Trigger name="library">
        <NativeTabs.Trigger.Icon
          sf={{ default: "books.vertical", selected: "books.vertical.fill" }}
          src={androidIcon("book-library")}
        />
        <NativeTabs.Trigger.Label>Library</NativeTabs.Trigger.Label>
      </NativeTabs.Trigger>
      <NativeTabs.Trigger name="search" role="search">
        <NativeTabs.Trigger.Icon sf="magnifyingglass" src={androidIcon("search")} />
        <NativeTabs.Trigger.Label>Search</NativeTabs.Trigger.Label>
      </NativeTabs.Trigger>
      {hasTabBarAccessory && activeTrack ? (
        <NativeTabs.BottomAccessory>
          <TabBarAudioPlayer />
        </NativeTabs.BottomAccessory>
      ) : null}
    </NativeTabs>
  );
}
