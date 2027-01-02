import { AccountButton } from "@/components/account-button";
import { HeaderButton } from "@/components/header-button";
import { LineIcon, type LineIconName } from "@/components/icon";
import { headerOptions } from "@/lib/header-options";
import { Stack } from "expo-router";
import { ComponentProps } from "react";
import { Platform } from "react-native";
import { useCSSVariable } from "uniwind";

export interface HeaderAction {
  label: string;
  icon: LineIconName;
  systemIcon: ComponentProps<typeof Stack.Toolbar.Button>["icon"];
  onPress: () => void;
}

export const TabStack = ({
  title,
  action,
  grouped = false,
}: {
  title: string;
  action?: HeaderAction;
  grouped?: boolean;
}) => {
  const background = useCSSVariable(grouped ? "--color-grouped" : "--color-background") as string;
  const isIOS = Platform.OS === "ios";

  return (
    <Stack
      screenOptions={{
        ...headerOptions,
        headerTitleAlign: "center",
        headerStyle: isIOS ? undefined : { backgroundColor: background },
      }}
    >
      <Stack.Screen name="index" options={{ title }}>
        <Stack.Toolbar placement="left" asChild={!isIOS}>
          {isIOS ? (
            <Stack.Toolbar.View hidesSharedBackground>
              <AccountButton />
            </Stack.Toolbar.View>
          ) : (
            <AccountButton />
          )}
        </Stack.Toolbar>
        {action ? (
          <Stack.Toolbar placement="right" asChild={!isIOS}>
            {isIOS ? (
              <Stack.Toolbar.Button
                icon={action.systemIcon}
                accessibilityLabel={action.label}
                onPress={action.onPress}
              />
            ) : (
              <HeaderButton edge="end" accessibilityLabel={action.label} onPress={action.onPress}>
                <LineIcon name={action.icon} size={24} className="text-foreground" />
              </HeaderButton>
            )}
          </Stack.Toolbar>
        ) : null}
      </Stack.Screen>
    </Stack>
  );
};
