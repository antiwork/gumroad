import { Avatar } from "@/components/avatar";
import { Group } from "@/components/ui/group";
import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { PressableRow } from "@/components/ui/pressable-row";
import { Text } from "@/components/ui/text";
import { useAuth } from "@/lib/auth-context";
import { View } from "react-native";

export const SwitchAccountSection = () => {
  const { accounts, activeAccountId, isSwitchingAccount, switchAccount } = useAuth();
  const otherAccounts = accounts.filter((account) => account.accountId !== activeAccountId);

  if (accounts.length < 2 || otherAccounts.length === 0) return null;

  return (
    <Group testID="switch-account-section" title="Switch account" leading="avatar">
      {otherAccounts.map((account) => (
        <PressableRow
          key={account.accountId}
          testID={`switch-account-${account.accountId}`}
          accessibilityLabel={`Switch to ${account.name}`}
          disabled={isSwitchingAccount}
          className="min-h-14 gap-3 px-4 py-4"
          onPress={() => void switchAccount(account.accountId)}
        >
          <Avatar name={account.name} url={account.avatarUrl} />
          <View className="min-w-0 flex-1 gap-0.5">
            <Text numberOfLines={1}>{account.name}</Text>
            {account.username ? (
              <Text numberOfLines={1} className="text-sm text-muted">
                @{account.username}
              </Text>
            ) : null}
          </View>
        </PressableRow>
      ))}
      {isSwitchingAccount ? (
        <View className="items-center py-4">
          <LoadingSpinner testID="switch-account-progress" size="small" />
        </View>
      ) : null}
    </Group>
  );
};
