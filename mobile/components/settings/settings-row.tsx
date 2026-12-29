import { LineIcon, type LineIconName } from "@/components/icon";
import { GROUP_ROW_HEIGHT } from "@/components/ui/group";
import { PressableRow } from "@/components/ui/pressable-row";
import { Text } from "@/components/ui/text";
import { cn } from "@/lib/utils";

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
    <PressableRow
      accessibilityRole={opens === "browser" ? "link" : "button"}
      accessibilityLabel={label}
      onPress={onPress}
      className={cn(GROUP_ROW_HEIGHT, "gap-3 px-4 py-4")}
    >
      <LineIcon name={icon} size={24} className={color} />
      <Text className={cn("flex-1", color)}>{label}</Text>
      {opens ? (
        <LineIcon name={opens === "browser" ? "arrow-up-right" : "chevron-right"} size={20} className="text-muted" />
      ) : null}
    </PressableRow>
  );
};
