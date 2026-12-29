import { LineIcon } from "@/components/icon";
import { useRouter } from "expo-router";
import { Platform, TouchableOpacity } from "react-native";

export const HeaderCloseButton = () => {
  const router = useRouter();
  return (
    <TouchableOpacity
      accessibilityRole="button"
      accessibilityLabel="Close"
      hitSlop={8}
      onPress={() => router.back()}
      className={Platform.OS === "android" ? "mr-6" : "size-9 items-center justify-center"}
    >
      <LineIcon name="x" size={26} className="text-foreground" />
    </TouchableOpacity>
  );
};
