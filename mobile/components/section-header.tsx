import { Text } from "@/components/ui/text";
import { TouchableOpacity, View } from "react-native";

export const SectionHeader = ({
  title,
  action,
}: {
  title: string;
  action?: { label: string; onPress: () => void };
}) => (
  <View className="flex-row items-baseline justify-between bg-background px-4 pt-5 pb-2">
    <Text accessibilityRole="header" className="text-xl font-bold">
      {title}
    </Text>
    {action ? (
      <TouchableOpacity accessibilityRole="button" hitSlop={8} onPress={action.onPress}>
        <Text className="text-sm text-muted">{action.label}</Text>
      </TouchableOpacity>
    ) : null}
  </View>
);
