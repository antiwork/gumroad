import { LoadingSpinner } from "@/components/ui/loading-spinner";
import { PressableRow } from "@/components/ui/pressable-row";
import { Text } from "@/components/ui/text";
import { cn } from "@/lib/utils";
import { Children, Fragment, isValidElement, type ReactElement, type ReactNode } from "react";
import { View, type ViewProps } from "react-native";

const PAGE_PADDING = 16;
const GROUP_GAP = 32;
export const GROUP_ROW_HEIGHT = "ios:min-h-13 android:min-h-14";
// As in a system list, a line between two rows starts where the text of the rows starts.
const SEPARATOR_INSET = { edge: "mx-4", icon: "mr-4 ml-13", avatar: "mr-4 ml-16" };

export const groupedContentStyle = (bottomInset: number) => ({
  padding: PAGE_PADDING,
  paddingBottom: bottomInset + GROUP_GAP,
  gap: GROUP_GAP,
});

const rowsOf = (children: ReactNode, keyPrefix = ""): { key: string; row: ReactElement }[] =>
  Children.toArray(children).flatMap((child) => {
    if (!isValidElement<{ children?: ReactNode }>(child)) return [];
    const key = `${keyPrefix}${child.key}`;
    return child.type === Fragment ? rowsOf(child.props.children, key) : [{ key, row: child }];
  });

export const Group = ({
  title,
  accessory,
  footnote,
  leading = "edge",
  testID,
  children,
}: {
  title?: string;
  accessory?: ReactNode;
  footnote?: ReactNode;
  leading?: keyof typeof SEPARATOR_INSET;
  testID?: string;
  children: ReactNode;
}) => (
  <View testID={testID} className="gap-1.5">
    {title ? (
      <View className="flex-row items-center justify-between gap-3 px-4">
        <Text
          accessibilityRole="header"
          className="shrink leading-5 font-bold text-muted ios:text-base android:text-sm"
        >
          {title}
        </Text>
        {accessory}
      </View>
    ) : null}
    <View className="overflow-hidden rounded-surface bg-card">
      {rowsOf(children).map(({ key, row }, index) => (
        <Fragment key={key}>
          {index > 0 ? <View className={cn("h-px bg-separator", SEPARATOR_INSET[leading])} /> : null}
          {row}
        </Fragment>
      ))}
    </View>
    {footnote ? <Text className="px-4 text-sm text-muted">{footnote}</Text> : null}
  </View>
);

export const GroupRow = ({ className, ...props }: ViewProps) => (
  <View
    className={cn(GROUP_ROW_HEIGHT, "flex-row items-center justify-between gap-3 px-4 py-3", className)}
    {...props}
  />
);

export const GroupAction = ({
  label,
  destructive = false,
  isBusy = false,
  disabled,
  onPress,
}: {
  label: string;
  destructive?: boolean;
  isBusy?: boolean;
  disabled?: boolean;
  onPress: () => void;
}) => (
  <PressableRow
    className={cn(GROUP_ROW_HEIGHT, "justify-center px-4 py-3")}
    disabled={disabled || isBusy}
    onPress={onPress}
  >
    {isBusy ? (
      <LoadingSpinner size="small" />
    ) : (
      <Text className={cn("text-center font-bold", destructive && "text-destructive")}>{label}</Text>
    )}
  </PressableRow>
);
