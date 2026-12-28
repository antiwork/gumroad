import { SearchField, type SearchFieldHandle } from "@/components/search/search-field";
import { SearchResults } from "@/components/search/search-results";
import { searchPlaceholder, type SearchScope, type SearchSectionId } from "@/components/search/search-sections";
import { SearchSuggestions } from "@/components/search/search-suggestions";
import { useDebouncedValue } from "@/components/search/use-debounced-value";
import { TabScreen } from "@/components/tab-screen";
import { useCallback, useRef, useState } from "react";

export default function Search() {
  const field = useRef<SearchFieldHandle>(null);
  const [text, setText] = useState("");
  const [scope, setScope] = useState<SearchScope>("all");
  const query = useDebouncedValue(text.trim());

  const searchIn = (section: SearchSectionId) => {
    setScope(section);
    field.current?.focus();
  };

  const cancel = useCallback(() => {
    setText("");
    setScope("all");
  }, []);

  return (
    <TabScreen showNewProductButton={false}>
      <SearchField
        ref={field}
        value={text}
        placeholder={searchPlaceholder(scope)}
        onChangeText={setText}
        onCancel={cancel}
      />
      {query ? (
        <SearchResults query={query} scope={scope} onScopeChange={setScope} />
      ) : (
        <SearchSuggestions onSelect={searchIn} />
      )}
    </TabScreen>
  );
}
