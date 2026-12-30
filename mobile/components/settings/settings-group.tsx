import { Text } from "@/components/ui/text";
import { Children, Fragment, ReactNode } from "react";
import { StyleSheet, View } from "react-native";

export const SettingsGroup = ({
  title,
  footnote,
  testID,
  children,
}: {
  title?: string;
  footnote?: string;
  testID?: string;
  children: ReactNode;
}) => (
  <View testID={testID} className="gap-2">
    {title ? <Text className="px-4 text-sm font-bold text-muted">{title}</Text> : null}
    <View className="overflow-hidden rounded-3xl bg-background dark:bg-body-bg">
      {Children.toArray(children).map((child, index) => (
        <Fragment key={index}>
          {index > 0 ? <View className="mx-4 bg-separator" style={{ height: StyleSheet.hairlineWidth }} /> : null}
          {child}
        </Fragment>
      ))}
    </View>
    {footnote ? <Text className="px-4 text-sm text-muted">{footnote}</Text> : null}
  </View>
);
