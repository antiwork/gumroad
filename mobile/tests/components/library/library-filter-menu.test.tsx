import { LibraryFilterMenu } from "@/components/library/library-filter-menu";
import { useLibraryFilters } from "@/components/library/use-library-filters";
import { act, fireEvent, render, screen } from "@testing-library/react-native";
import { Platform } from "react-native";

const mockMenuView = jest.fn();

jest.mock("expo-router", () => {
  const { Pressable, Text } = jest.requireActual("react-native");
  const Children = ({ children }: { children?: React.ReactNode }) => children;
  const Badge = ({ children }: { children: string }) => <Text testID="badge">{children}</Text>;
  const MenuAction = ({
    children,
    isOn,
    disabled,
    onPress,
  }: {
    children: string;
    isOn?: boolean;
    disabled?: boolean;
    onPress: () => void;
  }) => (
    <Pressable
      accessibilityRole="button"
      accessibilityState={{ selected: isOn, disabled }}
      disabled={disabled}
      onPress={onPress}
    >
      <Text>{children}</Text>
    </Pressable>
  );
  return { Stack: { Toolbar: Object.assign(Children, { Menu: Children, MenuAction, Badge }) } };
});
jest.mock("@expo/ui/community/menu", () => ({
  MenuView: (props: { children: React.ReactNode }) => {
    mockMenuView(props);
    return props.children;
  },
}));

const sellers = [
  { id: "paper", name: "Paper Shop", purchases_count: 2 },
  { id: "synth", name: "Synth Lab", purchases_count: 1 },
];

const renderMenu = () => {
  const filters: { current: ReturnType<typeof useLibraryFilters> | null } = { current: null };
  const Library = () => {
    const libraryFilters = useLibraryFilters();
    filters.current = libraryFilters;
    return <LibraryFilterMenu filters={libraryFilters} sellers={sellers} />;
  };
  render(<Library />);
  return () => filters.current!.apiFilters;
};

describe("LibraryFilterMenu on iOS", () => {
  const option = (name: string) => screen.getByRole("button", { name });

  it("sorts and filters the library", () => {
    const apiFilters = renderMenu();
    expect(option("Newest first")).toBeSelected();

    fireEvent.press(option("Oldest first"));
    fireEvent.press(option("Paper Shop (2)"));
    fireEvent.press(option("Show archived only"));

    expect(option("Oldest first")).toBeSelected();
    expect(option("Paper Shop (2)")).toBeSelected();
    expect(option("All creators")).not.toBeSelected();
    expect(apiFilters()).toEqual({ order: "date-asc", seller: ["paper"], archived: true });
  });

  it("counts the filters that are on and clears them together", () => {
    const apiFilters = renderMenu();
    expect(option("Clear filters")).toBeDisabled();
    expect(screen.queryByTestId("badge")).toBeNull();

    fireEvent.press(option("Paper Shop (2)"));
    fireEvent.press(option("Synth Lab (1)"));
    fireEvent.press(option("Show archived only"));
    expect(screen.getByTestId("badge")).toHaveTextContent("3");

    fireEvent.press(option("Clear filters"));
    expect(screen.queryByTestId("badge")).toBeNull();
    expect(apiFilters()).toEqual({ order: "date-desc", archived: false });
  });
});

describe("LibraryFilterMenu on Android", () => {
  const originalPlatform = Platform.OS;
  beforeAll(() => {
    Platform.OS = "android";
  });
  afterAll(() => {
    Platform.OS = originalPlatform;
  });

  interface MenuAction {
    id?: string;
    title: string;
    state?: "on" | "off";
    attributes?: { disabled?: boolean };
    subactions?: MenuAction[];
  }
  const flatten = (actions: MenuAction[]): MenuAction[] =>
    actions.flatMap((action) => [action, ...flatten(action.subactions ?? [])]);
  const option = (title: string) =>
    flatten(mockMenuView.mock.lastCall[0].actions).find((action) => action.title === title)!;
  const choose = (title: string) =>
    act(() => mockMenuView.mock.lastCall[0].onPressAction({ nativeEvent: { event: option(title).id } }));

  it("sorts and filters the library", () => {
    const apiFilters = renderMenu();
    expect(option("Newest first").state).toBe("on");

    choose("Oldest first");
    choose("Paper Shop (2)");
    choose("Show archived only");

    expect(option("Oldest first").state).toBe("on");
    expect(option("Paper Shop (2)").state).toBe("on");
    expect(option("All creators").state).toBe("off");
    expect(apiFilters()).toEqual({ order: "date-asc", seller: ["paper"], archived: true });
  });

  it("clears the filters together", () => {
    const apiFilters = renderMenu();
    expect(option("Clear filters").attributes).toEqual({ disabled: true });

    choose("Paper Shop (2)");
    choose("Show archived only");
    expect(option("Clear filters").attributes).toEqual({ disabled: false });

    choose("Clear filters");
    expect(apiFilters()).toEqual({ order: "date-desc", archived: false });
  });
});
