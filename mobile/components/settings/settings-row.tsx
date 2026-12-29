import { LineIcon, type LineIconName } from "@/components/icon";
import { Text } from "@/components/ui/text";
import { cn } from "@/lib/utils";
import { Pressable } from "react-native";

export const SettingsRow = ({
  icon,
  label,
  onPress,
  opens,
  destructive = false,
}: {
  icon: LineIconName;
  label: string;
  onPress: () => void;
  opens?: "screen" | "browser";
  destructive?: boolean;
}) => {
  const color = destructive ? "text-destructive" : "text-foreground";

  return (
    <Pressable
      accessibilityRole={opens === "browser" ? "link" : "button"}
      accessibilityLabel={label}
      onPress={onPress}
      className="min-h-14 flex-row items-center gap-3 px-4 py-3 active:bg-separator"
    >
      <LineIcon name={icon} size={24} className={color} />
      <Text className={cn("flex-1", color)}>{label}</Text>
      {opens ? (
        <LineIcon name={opens === "browser" ? "arrow-up-right" : "chevron-right"} size={20} className="text-muted" />
      ) : null}
    </Pressable>
  );
};
