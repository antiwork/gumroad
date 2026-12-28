import { LineIcon } from "@/components/icon";
import { type SearchSectionId, searchSectionsFor } from "@/components/search/search-sections";
import { Text } from "@/components/ui/text";
import { useAuth } from "@/lib/auth-context";
import { Pressable, ScrollView, View } from "react-native";

export const SearchSuggestions = ({ onSelect }: { onSelect: (section: SearchSectionId) => void }) => {
  const { isCreator } = useAuth();

  return (
    <ScrollView
      contentInsetAdjustmentBehavior="automatic"
      keyboardShouldPersistTaps="handled"
      keyboardDismissMode="on-drag"
    >
      {searchSectionsFor(isCreator).map((section) => (
        <Pressable
          key={section.id}
          accessibilityRole="button"
          accessibilityLabel={section.title}
          accessibilityHint={section.description}
          className="flex-row items-center gap-3 px-4 py-3 active:bg-body-bg"
          onPress={() => onSelect(section.id)}
        >
          <View className="size-14 items-center justify-center rounded-xl bg-body-bg">
            <LineIcon name={section.icon} size={24} className="text-foreground" />
          </View>
          <View className="flex-1 gap-0.5">
            <Text className="font-bold">{section.title}</Text>
            <Text className="text-sm text-muted">{section.description}</Text>
          </View>
        </Pressable>
      ))}
    </ScrollView>
  );
};
