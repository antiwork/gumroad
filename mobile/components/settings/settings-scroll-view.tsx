import { groupedContentStyle } from "@/components/ui/group";
import { Screen } from "@/components/ui/screen";
import type { ReactNode } from "react";
import { ScrollView } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

export const SettingsScrollView = ({ testID, children }: { testID?: string; children: ReactNode }) => {
  const insets = useSafeAreaInsets();

  return (
    <Screen className="bg-grouped">
      <ScrollView
        testID={testID}
        contentInsetAdjustmentBehavior="automatic"
        contentContainerStyle={groupedContentStyle(insets.bottom)}
      >
        {children}
      </ScrollView>
    </Screen>
  );
};
