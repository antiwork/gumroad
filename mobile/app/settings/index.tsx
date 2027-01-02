import { Avatar } from "@/components/avatar";
import { SettingsRow } from "@/components/settings/settings-row";
import { SettingsScrollView } from "@/components/settings/settings-scroll-view";
import { WebPageRow } from "@/components/settings/web-page-row";
import { SwitchAccountSection } from "@/components/switch-account-section";
import { Group } from "@/components/ui/group";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { Text } from "@/components/ui/text";
import { useUser } from "@/components/use-user";
import { useAuth } from "@/lib/auth-context";
import { env } from "@/lib/env";
import { safeOpenURL } from "@/lib/open-url";
import { ACCOUNT_PAGE_GROUPS, isWebPageShown } from "@/lib/web-pages";
import * as Application from "expo-application";
import Constants from "expo-constants";
import { useRouter } from "expo-router";
import { View } from "react-native";

const version = `Version ${Constants.expoConfig?.version ?? "unknown"} (${Application.nativeBuildVersion ?? "dev"})`;

export default function Settings() {
  const router = useRouter();
  const { isCreator, logout } = useAuth();
  const { data: user, isLoading: isUserLoading } = useUser();

  const groups = ACCOUNT_PAGE_GROUPS.map(({ title, pages }) => ({
    title,
    pages: pages.filter((id) => isWebPageShown(id, isCreator)),
  }));

  return (
    <SettingsScrollView testID="settings-scroll-view">
      {user || isUserLoading ? (
        <Group>
          <View className="min-h-22 flex-row items-center gap-4 p-4">
            {user ? (
              <>
                <Avatar name={user.name} url={user.profile_picture_url} className="size-14" />
                <View className="min-w-0 flex-1 gap-0.5">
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
        </Group>
      ) : null}

      <Group leading="icon">
        <WebPageRow id="payouts" />
        <SettingsRow icon="cog" label="Settings" opens="screen" onPress={() => router.push("/settings/preferences")} />
      </Group>

      {groups.map(({ title, pages }) => (
        <Group key={title} title={title} leading="icon">
          {title === "Products" ? (
            <SettingsRow
              icon="plus"
              label="Create a product"
              opens="screen"
              onPress={() => router.push("/create-product")}
            />
          ) : null}
          {pages.map((id) => (
            <WebPageRow key={id} id={id} />
          ))}
        </Group>
      ))}

      <SwitchAccountSection />

      <Group leading="icon">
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
        <SettingsRow
          icon="arrow-out-right-square-half"
          label="Log out"
          onPress={() => void logout({ userInitiated: true })}
        />
      </Group>

      <Text className="text-center text-sm text-muted">{version}</Text>
    </SettingsScrollView>
  );
}
