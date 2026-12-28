import { Screen } from "@/components/ui/screen";
import type { ReactNode } from "react";
import { ScrollView } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

export const SettingsScrollView = ({ testID, children }: { testID?: string; children: ReactNode }) => {
  const insets = useSafeAreaInsets();

  return (
    <Screen className="bg-body-bg dark:bg-background">
      <ScrollView
        testID={testID}
        contentInsetAdjustmentBehavior="automatic"
        contentContainerStyle={{ padding: 16, paddingBottom: insets.bottom + 24, gap: 24 }}
      >
        {children}
      </ScrollView>
    </Screen>
  );
};
