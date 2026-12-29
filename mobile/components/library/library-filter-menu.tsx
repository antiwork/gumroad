import { LineIcon } from "@/components/icon";
import { type UseLibraryFiltersReturn } from "@/components/library/use-library-filters";
import { type Seller } from "@/components/library/use-purchases";
import { MenuView, type MenuComponentRef } from "@expo/ui/community/menu";
import { Stack } from "expo-router";
import { useRef } from "react";
import { Platform, TouchableOpacity, View } from "react-native";
import { useUniwind } from "uniwind";

interface FilterOption {
  id: string;
  label: string;
  isOn?: boolean;
  onPress: () => void;
}

const MENU_LABEL = "Filter library";
const CREATORS_LABEL = "Filter by creator";

export const LibraryFilterMenu = ({ filters, sellers }: { filters: UseLibraryFiltersReturn; sellers: Seller[] }) => {
  const { theme } = useUniwind();
  const androidMenuRef = useRef<MenuComponentRef>(null);

  const sortOptions: FilterOption[] = [
    {
      id: "newest-first",
      label: "Newest first",
      isOn: filters.sortBy === "date-desc",
      onPress: () => filters.setSortBy("date-desc"),
    },
    {
      id: "oldest-first",
      label: "Oldest first",
      isOn: filters.sortBy === "date-asc",
      onPress: () => filters.setSortBy("date-asc"),
    },
  ];
  const creatorOptions: FilterOption[] = [
    {
      id: "all-creators",
      label: "All creators",
      isOn: filters.selectedCreators.size === 0,
      onPress: filters.handleSelectAllCreators,
    },
    ...sellers.map((seller) => ({
      id: `creator-${seller.id}`,
      label: `${seller.name} (${seller.purchases_count})`,
      isOn: filters.selectedCreators.has(seller.id),
      onPress: () => filters.handleCreatorToggle(seller.id),
    })),
  ];
  const archivedOption: FilterOption = {
    id: "archived-only",
    label: "Show archived only",
    isOn: filters.showArchivedOnly,
    onPress: filters.handleToggleArchived,
  };
  const clearOption: FilterOption = {
    id: "clear-filters",
    label: "Clear filters",
    onPress: filters.handleClearFilters,
  };

  if (Platform.OS === "android") {
    const options = [...sortOptions, ...creatorOptions, archivedOption, clearOption];
    const toMenuAction = ({ id, label, isOn }: FilterOption) => ({
      id,
      title: label,
      state: isOn ? ("on" as const) : ("off" as const),
    });

    return (
      <Stack.Toolbar placement="right" asChild>
        <MenuView
          ref={androidMenuRef}
          colorScheme={theme}
          actions={[
            ...sortOptions.map(toMenuAction),
            {
              title: MENU_LABEL,
              displayInline: true,
              subactions: [
                { title: CREATORS_LABEL, subactions: creatorOptions.map(toMenuAction) },
                toMenuAction(archivedOption),
              ],
            },
            { ...toMenuAction(clearOption), attributes: { disabled: !filters.hasActiveFilters } },
          ]}
          onPressAction={({ nativeEvent }) => options.find(({ id }) => id === nativeEvent.event)?.onPress()}
        >
          <TouchableOpacity
            accessibilityRole="button"
            accessibilityLabel={MENU_LABEL}
            hitSlop={8}
            onPress={() => androidMenuRef.current?.show()}
          >
            <LineIcon name="menu-filter" size={24} className="text-foreground" />
            {filters.hasActiveFilters ? (
              <View className="absolute top-0 right-0 size-2.5 rounded-full border-2 border-background bg-accent" />
            ) : null}
          </TouchableOpacity>
        </MenuView>
      </Stack.Toolbar>
    );
  }

  const activeFilterCount = filters.selectedCreators.size + (filters.showArchivedOnly ? 1 : 0);

  return (
    <Stack.Toolbar placement="right">
      <Stack.Toolbar.Menu icon="line.3.horizontal.decrease" accessibilityLabel={MENU_LABEL}>
        {activeFilterCount > 0 ? <Stack.Toolbar.Badge>{String(activeFilterCount)}</Stack.Toolbar.Badge> : null}
        {sortOptions.map(({ id, label, isOn, onPress }) => (
          <Stack.Toolbar.MenuAction key={id} isOn={isOn} onPress={onPress}>
            {label}
          </Stack.Toolbar.MenuAction>
        ))}
        <Stack.Toolbar.Menu inline>
          <Stack.Toolbar.Menu title={CREATORS_LABEL}>
            {creatorOptions.map(({ id, label, isOn, onPress }) => (
              <Stack.Toolbar.MenuAction key={id} isOn={isOn} onPress={onPress}>
                {label}
              </Stack.Toolbar.MenuAction>
            ))}
          </Stack.Toolbar.Menu>
          <Stack.Toolbar.MenuAction isOn={archivedOption.isOn} onPress={archivedOption.onPress}>
            {archivedOption.label}
          </Stack.Toolbar.MenuAction>
        </Stack.Toolbar.Menu>
        <Stack.Toolbar.Menu inline>
          <Stack.Toolbar.MenuAction disabled={!filters.hasActiveFilters} onPress={clearOption.onPress}>
            {clearOption.label}
          </Stack.Toolbar.MenuAction>
        </Stack.Toolbar.Menu>
      </Stack.Toolbar.Menu>
    </Stack.Toolbar>
  );
};
