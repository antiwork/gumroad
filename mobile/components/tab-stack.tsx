import { AccountButton } from "@/components/account-button";
import { LineIcon, type LineIconName } from "@/components/icon";
import { headerOptions, largeTitleHeaderOptions } from "@/lib/header-options";
import { Stack } from "expo-router";
import { ComponentProps } from "react";
import { Platform, TouchableOpacity } from "react-native";
import { useCSSVariable } from "uniwind";

export interface HeaderAction {
  label: string;
  icon: LineIconName;
  systemIcon: ComponentProps<typeof Stack.Toolbar.Button>["icon"];
  onPress: () => void;
}

export const TabStack = ({
  title,
  largeTitle = true,
  action,
}: {
  title: string;
  largeTitle?: boolean;
  action?: HeaderAction;
}) => {
  const background = useCSSVariable("--color-background") as string;
  const isAndroid = Platform.OS === "android";

  return (
    <Stack
      screenOptions={{
        ...headerOptions,
        ...(largeTitle ? largeTitleHeaderOptions : {}),
        headerStyle: isAndroid ? { backgroundColor: background } : undefined,
      }}
    >
      <Stack.Screen name="index" options={{ title }}>
        <Stack.Toolbar placement="left" asChild={isAndroid}>
          {isAndroid ? (
            <AccountButton />
          ) : (
            <Stack.Toolbar.View hidesSharedBackground>
              <AccountButton />
            </Stack.Toolbar.View>
          )}
        </Stack.Toolbar>
        {action ? (
          <Stack.Toolbar placement="right" asChild={isAndroid}>
            {isAndroid ? (
              <TouchableOpacity
                accessibilityRole="button"
                accessibilityLabel={action.label}
                hitSlop={8}
                onPress={action.onPress}
              >
                <LineIcon name={action.icon} size={24} className="text-foreground" />
              </TouchableOpacity>
            ) : (
              <Stack.Toolbar.Button
                icon={action.systemIcon}
                accessibilityLabel={action.label}
                onPress={action.onPress}
              />
            )}
          </Stack.Toolbar>
        ) : null}
      </Stack.Screen>
    </Stack>
  );
};
