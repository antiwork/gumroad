import { type LineIconName } from "@/components/icon";
import { Thumbnail } from "@/components/thumbnail";
import { PressableRow } from "@/components/ui/pressable-row";
import { Text } from "@/components/ui/text";
import { useLargeText } from "@/lib/text-size";
import { cn } from "@/lib/utils";
import { ReactNode } from "react";
import { PressableProps, View } from "react-native";

// As in a system list, the line starts where the text of the rows starts: after the padding, the thumbnail and the gap.
export const ListSeparator = () => <View className="mr-4 ml-21 h-px bg-separator" />;

export const ListRow = ({
  thumbnailUrl,
  icon,
  title,
  badge,
  value,
  subtitle,
  detail,
  className,
  ...props
}: Omit<PressableProps, "children"> & {
  thumbnailUrl?: string | null;
  icon?: LineIconName;
  title: string;
  badge?: ReactNode;
  value?: string;
  subtitle?: ReactNode;
  detail?: string;
}) => {
  const isLargeText = useLargeText();

  return (
    <PressableRow className={cn("gap-3 px-4", className)} {...props}>
      <Thumbnail url={thumbnailUrl} icon={icon} />
      {isLargeText ? (
        <View className="min-h-20 min-w-0 flex-1 justify-center gap-0.5 py-3">
          <View className="flex-row flex-wrap items-center gap-x-2 gap-y-0.5">
            <Text className="shrink font-bold" numberOfLines={2}>
              {title}
            </Text>
            {badge}
          </View>
          {subtitle}
          <View className="flex-row flex-wrap items-center gap-x-3">
            {value ? <Text className="font-bold">{value}</Text> : null}
            {detail ? <Text className="text-sm text-muted">{detail}</Text> : null}
          </View>
        </View>
      ) : (
        <View className="min-h-20 min-w-0 flex-1 justify-center gap-0.5 py-3">
          <View className="flex-row items-center gap-3">
            <View className="min-w-0 flex-1 flex-row items-center gap-2">
              <Text className="shrink font-bold" numberOfLines={1}>
                {title}
              </Text>
              {badge}
            </View>
            {value ? <Text className="font-bold">{value}</Text> : null}
          </View>
          <View className="flex-row items-center gap-3">
            <View className="min-w-0 flex-1">{subtitle}</View>
            {detail ? <Text className="text-sm text-muted">{detail}</Text> : null}
          </View>
        </View>
      )}
    </PressableRow>
  );
};
