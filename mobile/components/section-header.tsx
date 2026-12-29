import { Button } from "@/components/ui/button";
import { Text } from "@/components/ui/text";
import { View } from "react-native";

export const SectionHeader = ({
  title,
  action,
}: {
  title: string;
  action?: { label: string; onPress: () => void };
}) => (
  <View className="flex-row items-center justify-between px-4 pt-5 pb-2">
    <Text accessibilityRole="header" className="text-xl font-bold">
      {title}
    </Text>
    {action ? (
      <Button variant="plain" size="sm" className="-my-1 -mr-3.5" onPress={action.onPress}>
        <Text>{action.label}</Text>
      </Button>
    ) : null}
  </View>
);
