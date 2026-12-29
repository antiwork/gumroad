import { SearchField, type SearchFieldHandle } from "@/components/search/search-field";
import { SearchResults } from "@/components/search/search-results";
import { searchPlaceholder, type SearchScope, type SearchSectionId } from "@/components/search/search-sections";
import { SearchSuggestions } from "@/components/search/search-suggestions";
import { useDebouncedValue } from "@/components/search/use-debounced-value";
import { TabScreen } from "@/components/tab-screen";
import { useNavigation } from "expo-router";
import { useCallback, useEffect, useRef, useState } from "react";

export default function Search() {
  const field = useRef<SearchFieldHandle>(null);
  const [text, setText] = useState("");
  const [scope, setScope] = useState<SearchScope>("all");
  const searchText = text.trim();
  const query = useDebouncedValue(searchText);
  const navigation = useNavigation();

  // A second tap on the Search tab goes to the field.
  useEffect(
    () =>
      navigation.getParent()?.addListener("tabPress" as never, () => {
        if (navigation.isFocused()) field.current?.focus();
      }),
    [navigation],
  );

  const searchIn = (section: SearchSectionId) => {
    setScope(section);
    field.current?.focus();
  };

  const cancel = useCallback(() => {
    setText("");
    setScope("all");
  }, []);

  return (
    <TabScreen>
      <SearchField
        ref={field}
        value={text}
        placeholder={searchPlaceholder(scope)}
        onChangeText={setText}
        onCancel={cancel}
      />
      {searchText && query ? (
        <SearchResults query={query} isDebouncing={searchText !== query} scope={scope} onScopeChange={setScope} />
      ) : (
        <SearchSuggestions onSelect={searchIn} />
      )}
    </TabScreen>
  );
}
