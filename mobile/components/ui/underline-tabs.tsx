import { Text } from "@/components/ui/text";
import { Pressable, StyleSheet, View } from "react-native";

export const UnderlineTabs = <Value extends string>({
  options,
  value,
  onChange,
}: {
  options: { label: string; value: Value }[];
  value: Value;
  onChange: (value: Value) => void;
}) => (
  <View
    accessibilityRole="tablist"
    className="flex-row border-separator"
    style={{ borderBottomWidth: StyleSheet.hairlineWidth }}
  >
    {options.map((option) => {
      const isSelected = option.value === value;
      return (
        <Pressable
          key={option.value}
          accessibilityRole="tab"
          accessibilityState={{ selected: isSelected }}
          className="flex-1 items-center active:bg-body-bg"
          onPress={() => onChange(option.value)}
        >
          <View className="py-3">
            <Text className={isSelected ? "font-bold" : "text-muted"}>{option.label}</Text>
            {isSelected ? <View className="absolute inset-x-0 bottom-0 h-1 rounded-full bg-accent" /> : null}
          </View>
        </Pressable>
      );
    })}
  </View>
);
