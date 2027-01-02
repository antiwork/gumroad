import { SolidIcon } from "@/components/icon";
import { TABS } from "@/lib/tabs";
import { Tabs } from "expo-router";
import { useWindowDimensions } from "react-native";
import { useCSSVariable } from "uniwind";

// Both as in the menu of gumroad.com.
const SIDEBAR_MIN_WINDOW_WIDTH = 1024;
const SIDEBAR_WIDTH = 208;

export default function TabsLayout() {
  const hasSidebar = useWindowDimensions().width >= SIDEBAR_MIN_WINDOW_WIDTH;
  const [foreground, muted, secondary] = useCSSVariable([
    "--color-foreground",
    "--color-muted",
    "--color-secondary",
  ]) as string[];

  return (
    <Tabs
      screenOptions={{
        headerShown: false,
        tabBarActiveTintColor: foreground,
        tabBarInactiveTintColor: muted,
        ...(hasSidebar
          ? {
              tabBarPosition: "left",
              tabBarLabelPosition: "beside-icon",
              tabBarLabelStyle: { fontFamily: "ABC Favorit", fontWeight: "700", fontSize: 16 },
              tabBarActiveBackgroundColor: secondary,
              tabBarStyle: { minWidth: SIDEBAR_WIDTH },
            }
          : {
              tabBarPosition: "bottom",
              tabBarLabelPosition: "below-icon",
              tabBarLabelStyle: { fontFamily: "ABC Favorit", fontWeight: "700", flexShrink: 0 },
            }),
      }}
    >
      {TABS.map(({ name, label, icon }) => (
        <Tabs.Screen
          key={name}
          name={name}
          options={{
            title: label,
            tabBarIcon: ({ focused, size }) => (
              <SolidIcon name={icon} size={size} className={focused ? "text-foreground" : "text-muted"} />
            ),
          }}
        />
      ))}
    </Tabs>
  );
}
