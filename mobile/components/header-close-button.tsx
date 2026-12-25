import { Text } from "@/components/ui/text";
import { useRouter } from "expo-router";
import { Platform, TouchableOpacity } from "react-native";

export const HeaderCloseButton = () => {
  const router = useRouter();
  return (
    <TouchableOpacity
      accessibilityRole="button"
      accessibilityLabel="Close"
      onPress={() => router.back()}
      className={Platform.OS === "android" ? "mr-4 ml-3" : "ml-3"}
    >
      <Text className="font-sans text-white">Close</Text>
    </TouchableOpacity>
  );
};
