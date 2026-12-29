import { Avatar } from "@/components/avatar";
import { SettingsGroup } from "@/components/settings/settings-group";
import { SettingsRow } from "@/components/settings/settings-row";
import { SwitchAccountSection } from "@/components/switch-account-section";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { Screen } from "@/components/ui/screen";
import { Text } from "@/components/ui/text";
import { useUser } from "@/components/use-user";
import { useAuth } from "@/lib/auth-context";
import { env } from "@/lib/env";
import { safeOpenURL } from "@/lib/open-url";
import * as Application from "expo-application";
import Constants from "expo-constants";
import { useRouter } from "expo-router";
import { ScrollView, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

const version = `Version ${Constants.expoConfig?.version ?? "unknown"} (${Application.nativeBuildVersion ?? "dev"})`;

export default function Settings() {
  const router = useRouter();
  const insets = useSafeAreaInsets();
  const { logout } = useAuth();
  const { data: user, isLoading: isUserLoading } = useUser();

  return (
    <Screen className="bg-body-bg dark:bg-background">
      <ScrollView
        testID="settings-scroll-view"
        contentInsetAdjustmentBehavior="automatic"
        contentContainerStyle={{ padding: 16, paddingBottom: insets.bottom + 24, gap: 24 }}
      >
        {user || isUserLoading ? (
          <SettingsGroup>
            <View className="min-h-22 flex-row items-center gap-4 p-4">
              {user ? (
                <>
                  <Avatar name={user.name} url={user.profile_picture_url} className="size-14" />
                  <View className="min-w-0 flex-1">
                    <Text className="text-lg font-bold" numberOfLines={1}>
                      {user.name}
                    </Text>
                    <Text className="text-muted" numberOfLines={1}>
                      {user.email}
                    </Text>
                  </View>
                </>
              ) : (
                <LoadingSpinner size="small" />
              )}
            </View>
          </SettingsGroup>
        ) : null}

        <SettingsGroup>
          <SettingsRow
            icon="package"
            label="Create a product"
            opens="screen"
            onPress={() => router.push("/create-product")}
          />
          <SettingsRow
            icon="user-circle"
            label="Edit profile"
            opens="screen"
            onPress={() => router.push("/settings/profile")}
          />
          <SettingsRow
            icon="dollar-circle"
            label="Payout settings"
            opens="screen"
            onPress={() => router.push("/settings/payments")}
          />
        </SettingsGroup>

        <SwitchAccountSection />

        <SettingsGroup>
          <SettingsRow
            icon="plug-connect"
            label="Connect Claude or ChatGPT"
            opens="browser"
            onPress={() => safeOpenURL(`${env.EXPO_PUBLIC_GUMROAD_URL}/mcp`)}
          />
          <SettingsRow
            icon="message-bubble-dots"
            label="Send feedback"
            opens="browser"
            onPress={() => safeOpenURL(`${env.EXPO_PUBLIC_GUMROAD_URL}/help?new_ticket=1`)}
          />
          <SettingsRow icon="arrow-out-right-square-half" label="Log out" onPress={() => void logout()} />
        </SettingsGroup>

        <SettingsGroup
          title="Danger zone"
          footnote="Deleting your account will delete all of your products and product files, as well as any credit card and payout information."
        >
          <SettingsRow
            icon="trash"
            label="Go to account deletion page"
            opens="browser"
            destructive
            onPress={() => safeOpenURL(`${env.EXPO_PUBLIC_GUMROAD_URL}/settings/advanced`)}
          />
        </SettingsGroup>

        <Text className="text-center text-sm text-muted">{version}</Text>
      </ScrollView>
    </Screen>
  );
}
