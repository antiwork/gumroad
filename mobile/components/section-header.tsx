import { Button } from "@/components/ui/button";
import { Text } from "@/components/ui/text";
import { cn } from "@/lib/utils";
import { View } from "react-native";

export const SectionHeader = ({
  title,
  action,
  className,
}: {
  title: string;
  action?: { label: string; onPress: () => void };
  className?: string;
}) => (
  <View className={cn("flex-row items-center justify-between px-4 pt-4 pb-2", className)}>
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
