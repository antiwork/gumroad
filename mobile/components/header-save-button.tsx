import { Text } from "@/components/ui/text";
import { TouchableOpacity } from "react-native";

export const HeaderSaveButton = ({ disabled, onPress }: { disabled: boolean; onPress: () => void }) => (
  <TouchableOpacity
    accessibilityRole="button"
    accessibilityState={{ disabled }}
    hitSlop={8}
    onPress={onPress}
    disabled={disabled}
    className="px-3 py-1.5"
  >
    <Text className={disabled ? "text-muted" : "font-bold"}>Save</Text>
  </TouchableOpacity>
);
