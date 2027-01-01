import { Avatar } from "@/components/avatar";
import { HeaderButton } from "@/components/header-button";
import { useUser } from "@/components/use-user";
import { useRouter } from "expo-router";
import { Platform } from "react-native";

export const AccountButton = () => {
  const router = useRouter();
  const { data: user } = useUser();

  return (
    <HeaderButton
      edge="start"
      testID="settings-button"
      accessibilityLabel="Account"
      className={Platform.OS === "android" ? "pr-4" : undefined}
      onPress={() => router.navigate("/settings")}
    >
      <Avatar name={user?.name} url={user?.profile_picture_url} />
    </HeaderButton>
  );
};
