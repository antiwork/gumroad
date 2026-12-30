import { HeaderButton } from "@/components/header-button";
import { Text } from "@/components/ui/text";
import { Platform } from "react-native";

export const HeaderSaveButton = ({ disabled, onPress }: { disabled: boolean; onPress: () => void }) => (
  <HeaderButton
    edge="end"
    accessibilityState={{ disabled }}
    onPress={onPress}
    disabled={disabled}
    className={Platform.OS === "android" ? "pl-3" : "px-3 py-1.5"}
  >
    <Text className={disabled ? "text-muted" : "font-bold"}>Save</Text>
  </HeaderButton>
);
