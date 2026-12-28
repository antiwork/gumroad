import { Thumbnail } from "@/components/thumbnail";
import { Text } from "@/components/ui/text";
import { cn } from "@/lib/utils";
import { ReactNode } from "react";
import { Pressable, PressableProps, StyleSheet, View } from "react-native";

export const ListRow = ({
  thumbnailUrl,
  title,
  badge,
  value,
  subtitle,
  detail,
  className,
  ...props
}: Omit<PressableProps, "children"> & {
  thumbnailUrl?: string | null;
  title: string;
  badge?: ReactNode;
  value?: string;
  subtitle?: ReactNode;
  detail?: string;
}) => (
  <Pressable
    accessibilityRole="button"
    className={cn("flex-row items-center gap-3 bg-background pl-4 active:bg-body-bg", className)}
    {...props}
  >
    <Thumbnail url={thumbnailUrl} />
    <View
      className="min-h-20 min-w-0 flex-1 justify-center gap-0.5 border-separator py-3 pr-4"
      style={{ borderBottomWidth: StyleSheet.hairlineWidth }}
    >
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
  </Pressable>
);
