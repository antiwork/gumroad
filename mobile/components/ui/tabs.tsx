import { SegmentedControl } from "@/components/ui/segmented-control";
import { Text } from "@/components/ui/text";
import { BAR_MAX_FONT_SCALE } from "@/lib/text-size";
import { Platform, Pressable, View } from "react-native";

type TabsProps<Value extends string> = {
  options: { label: string; value: Value }[];
  value: Value;
  onChange: (value: Value) => void;
};

// No colour: Android then draws the ripple of the system theme.
const SYSTEM_RIPPLE = { borderless: false };

const MaterialTabs = <Value extends string>({ options, value, onChange }: TabsProps<Value>) => (
  <View accessibilityRole="tablist" className="flex-row border-b border-separator">
    {options.map((option) => {
      const isSelected = option.value === value;
      return (
        <Pressable
          key={option.value}
          accessibilityRole="tab"
          accessibilityState={{ selected: isSelected }}
          android_ripple={SYSTEM_RIPPLE}
          className="min-h-12 flex-auto items-center justify-center"
          onPress={() => onChange(option.value)}
        >
          <View className="px-3 py-3">
            <Text
              numberOfLines={1}
              maxFontSizeMultiplier={BAR_MAX_FONT_SCALE}
              className={isSelected ? "font-bold" : "text-muted"}
            >
              {option.label}
            </Text>
            {isSelected ? <View className="absolute inset-x-0 bottom-0 h-0.5 rounded-full bg-foreground" /> : null}
          </View>
        </Pressable>
      );
    })}
  </View>
);

// Which view of a screen is shown: iOS has the segmented control for that, Android has tabs.
export const Tabs = <Value extends string>(props: TabsProps<Value>) =>
  Platform.OS === "ios" ? (
    <View className="px-4 pt-4">
      <SegmentedControl {...props} />
    </View>
  ) : (
    <MaterialTabs {...props} />
  );
