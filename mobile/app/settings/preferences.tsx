import { SettingsGroup } from "@/components/settings/settings-group";
import { SettingsRow } from "@/components/settings/settings-row";
import { SettingsScrollView } from "@/components/settings/settings-scroll-view";
import { WebPageRow } from "@/components/settings/web-page-row";
import { useAuth } from "@/lib/auth-context";
import { isWebPageShown } from "@/lib/web-pages";
import { useRouter } from "expo-router";

export default function Preferences() {
  const router = useRouter();
  const { isCreator } = useAuth();

  return (
    <SettingsScrollView>
      <SettingsGroup>
        <WebPageRow id="account-settings" />
        <SettingsRow
          icon="user-circle"
          label="Edit profile"
          opens="screen"
          onPress={() => router.push("/settings/profile")}
        />
        <WebPageRow id="team" />
      </SettingsGroup>

      <SettingsGroup>
        <WebPageRow id="password" />
        <WebPageRow id="social-accounts" />
        <WebPageRow id="applications" />
      </SettingsGroup>

      <SettingsGroup>
        <SettingsRow
          icon="dollar-circle"
          label="Payout settings"
          opens="screen"
          onPress={() => router.push("/settings/payments")}
        />
        <WebPageRow id="billing" />
        {isWebPageShown("third-party-analytics", isCreator) ? <WebPageRow id="third-party-analytics" /> : null}
        <WebPageRow id="advanced" />
      </SettingsGroup>

      <SettingsGroup
        title="Danger zone"
        footnote="Deleting your account will delete all of your products and product files, as well as any credit card and payout information."
      >
        <SettingsRow
          icon="trash"
          label="Go to account deletion page"
          opens="screen"
          destructive
          onPress={() => router.push({ pathname: "/web/[page]", params: { page: "advanced" } })}
        />
      </SettingsGroup>
    </SettingsScrollView>
  );
}
