import { SegmentedControl as NativeSegmentedControl } from "@expo/ui/community/segmented-control";
import { Platform } from "react-native";
import { useCSSVariable, useUniwind } from "uniwind";

export const SegmentedControl = <Value extends string>({
  options,
  value,
  onChange,
  testID,
}: {
  options: { label: string; value: Value }[];
  value: Value;
  onChange: (value: Value) => void;
  testID?: string;
}) => {
  const { theme } = useUniwind();
  const selectedBackground = useCSSVariable("--color-secondary") as string;

  return (
    <NativeSegmentedControl
      testID={testID}
      appearance={theme === "dark" ? "dark" : "light"}
      tintColor={Platform.OS === "android" ? selectedBackground : undefined}
      values={options.map((option) => option.label)}
      selectedIndex={options.findIndex((option) => option.value === value)}
      onChange={({ nativeEvent }) => {
        const option = options[nativeEvent.selectedSegmentIndex];
        if (option) onChange(option.value);
      }}
    />
  );
};
