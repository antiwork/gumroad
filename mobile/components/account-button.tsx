import { Avatar } from "@/components/avatar";
import { useUser } from "@/components/use-user";
import { useRouter } from "expo-router";
import { Platform, TouchableOpacity } from "react-native";

export const AccountButton = () => {
  const router = useRouter();
  const { data: user } = useUser();

  return (
    <TouchableOpacity
      testID="settings-button"
      accessibilityRole="button"
      accessibilityLabel="Settings"
      hitSlop={8}
      className={Platform.OS === "android" ? "mr-4" : undefined}
      onPress={() => router.navigate("/settings")}
    >
      <Avatar name={user?.name} url={user?.profile_picture_url} />
    </TouchableOpacity>
  );
};
