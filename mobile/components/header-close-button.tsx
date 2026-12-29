import { HeaderButton } from "@/components/header-button";
import { LineIcon } from "@/components/icon";
import { useRouter } from "expo-router";
import { Platform } from "react-native";

export const HeaderCloseButton = () => {
  const router = useRouter();
  return (
    <HeaderButton
      edge="start"
      accessibilityLabel="Close"
      onPress={() => router.back()}
      className={Platform.OS === "android" ? "pr-6" : "size-9 items-center justify-center"}
    >
      <LineIcon name="x" size={26} className="text-foreground" />
    </HeaderButton>
  );
};
