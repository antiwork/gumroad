import { Avatar } from "@/components/avatar";
import { SettingsGroup } from "@/components/settings/settings-group";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { Text } from "@/components/ui/text";
import { useAuth } from "@/lib/auth-context";
import { cn } from "@/lib/utils";
import { Pressable, View } from "react-native";

export const SwitchAccountSection = () => {
  const { accounts, activeAccountId, isSwitchingAccount, switchAccount } = useAuth();
  const otherAccounts = accounts.filter((account) => account.accountId !== activeAccountId);

  if (accounts.length < 2 || otherAccounts.length === 0) return null;

  return (
    <SettingsGroup testID="switch-account-section" title="Switch account">
      {otherAccounts.map((account) => (
        <Pressable
          key={account.accountId}
          testID={`switch-account-${account.accountId}`}
          accessibilityRole="button"
          accessibilityLabel={`Switch to ${account.name}`}
          disabled={isSwitchingAccount}
          className={cn(
            "min-h-14 flex-row items-center gap-3 px-4 py-2.5 active:bg-separator",
            isSwitchingAccount && "opacity-50",
          )}
          onPress={() => void switchAccount(account.accountId)}
        >
          <Avatar name={account.name} url={account.avatarUrl} />
          <View className="min-w-0 flex-1">
            <Text numberOfLines={1}>{account.name}</Text>
            {account.username ? (
              <Text numberOfLines={1} className="text-sm text-muted">
                @{account.username}
              </Text>
            ) : null}
          </View>
        </Pressable>
      ))}
      {isSwitchingAccount ? (
        <View className="items-center py-3">
          <LoadingSpinner testID="switch-account-progress" size="small" />
        </View>
      ) : null}
    </SettingsGroup>
  );
};
