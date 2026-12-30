import { ListRow, ListSeparator } from "@/components/list-row";
import { NEW_PRODUCT_BUTTON_CLEARANCE } from "@/components/new-product-button";
import { type SearchSectionId, searchSectionsFor } from "@/components/search/search-sections";
import { Text } from "@/components/ui/text";
import { useAuth } from "@/lib/auth-context";
import { Fragment } from "react";
import { ScrollView } from "react-native";

export const SearchSuggestions = ({ onSelect }: { onSelect: (section: SearchSectionId) => void }) => {
  const { isCreator } = useAuth();

  return (
    <ScrollView
      contentInsetAdjustmentBehavior="automatic"
      contentContainerStyle={{ paddingBottom: NEW_PRODUCT_BUTTON_CLEARANCE }}
      keyboardShouldPersistTaps="handled"
      keyboardDismissMode="on-drag"
    >
      {searchSectionsFor(isCreator).map((section, index) => (
        <Fragment key={section.id}>
          {index > 0 ? <ListSeparator /> : null}
          <ListRow
            icon={section.icon}
            title={section.title}
            subtitle={<Text className="text-sm text-muted">{section.description}</Text>}
            accessibilityLabel={section.title}
            accessibilityHint={section.description}
            onPress={() => onSelect(section.id)}
          />
        </Fragment>
      ))}
    </ScrollView>
  );
};
