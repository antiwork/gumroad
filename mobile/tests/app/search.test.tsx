import Search from "@/app/(tabs)/search/index";
import { SearchResults } from "@/components/search/search-results";
import { act, fireEvent, render, screen } from "@testing-library/react-native";

const mockSearchBar = jest.fn();
const mockFocus = jest.fn();
const mockIsFocused = jest.fn();
const mockTabListeners: Record<string, () => void> = {};
const mockNavigation = {
  isFocused: mockIsFocused,
  getParent: () => ({
    addListener: (event: string, listener: () => void) => {
      mockTabListeners[event] = listener;
      return jest.fn();
    },
  }),
};

jest.mock("expo-router", () => {
  const { useImperativeHandle } = jest.requireActual("react");
  const SearchBar = ({ ref, ...props }: { ref: React.Ref<unknown> }) => {
    useImperativeHandle(ref, () => ({ focus: mockFocus }));
    mockSearchBar(props);
    return null;
  };
  return { Stack: { SearchBar }, useNavigation: () => mockNavigation };
});
jest.mock("@/components/tab-screen", () => ({ TabScreen: ({ children }: { children: React.ReactNode }) => children }));
jest.mock("@/components/account-button", () => ({ AccountButton: () => null }));
jest.mock("@/components/styled", () => ({ StyledImage: () => null }));
jest.mock("@/components/search/search-results", () => ({ SearchResults: jest.fn(() => null) }));
jest.mock("@/lib/auth-context", () => ({ useAuth: () => ({ isCreator: true }) }));

const searchBar = () => mockSearchBar.mock.lastCall[0];
const type = (text: string) => act(() => searchBar().onChangeText({ nativeEvent: { text } }));
const waitForPause = () => act(() => jest.advanceTimersByTime(300));
const lastSearch = () => jest.mocked(SearchResults).mock.lastCall?.[0];

beforeEach(() => {
  jest.useFakeTimers();
  jest.clearAllMocks();
  mockIsFocused.mockReturnValue(true);
});
afterEach(() => jest.useRealTimers());

describe("Search", () => {
  it("searches everything once the typing pauses", () => {
    render(<Search />);
    expect(searchBar().placeholder).toBe("Search");

    type("zi");
    type("zine ");
    expect(SearchResults).not.toHaveBeenCalled();

    waitForPause();
    expect(lastSearch()).toMatchObject({ query: "zine", scope: "all" });
  });

  it("hides previous results immediately when the search text changes", () => {
    render(<Search />);
    type("ada");
    waitForPause();

    type("ben");
    expect(lastSearch()).toMatchObject({ isDebouncing: true });

    waitForPause();
    expect(lastSearch()).toMatchObject({ query: "ben", isDebouncing: false });
  });

  it("narrows the search to the section that was picked and puts the cursor in the field", () => {
    render(<Search />);

    fireEvent.press(screen.getByRole("button", { name: "Sales" }));
    expect(searchBar().placeholder).toBe("Search sales");
    expect(mockFocus).toHaveBeenCalledTimes(1);

    type("ada");
    waitForPause();
    expect(lastSearch()).toMatchObject({ query: "ada", scope: "sales" });
  });

  it("keeps the picked section when iPadOS closes the empty field on the same tap", () => {
    render(<Search />);
    fireEvent.press(screen.getByRole("button", { name: "Sales" }));

    act(() => searchBar().onCancelButtonPress());

    expect(searchBar().placeholder).toBe("Search sales");
    expect(mockFocus).toHaveBeenCalledTimes(2);
  });

  it("puts the cursor in the field on a second tap on the Search tab, not on the tap that opens it", () => {
    render(<Search />);

    mockIsFocused.mockReturnValue(false);
    act(() => mockTabListeners.tabPress!());
    expect(mockFocus).not.toHaveBeenCalled();

    mockIsFocused.mockReturnValue(true);
    act(() => mockTabListeners.tabPress!());
    expect(mockFocus).toHaveBeenCalledTimes(1);
  });

  it("goes back to searching everything after Cancel", () => {
    render(<Search />);
    fireEvent.press(screen.getByRole("button", { name: "Sales" }));
    type("ada");
    waitForPause();

    act(() => searchBar().onCancelButtonPress());
    waitForPause();

    expect(searchBar().placeholder).toBe("Search");
    expect(screen.getByRole("button", { name: "Sales" })).toBeTruthy();
  });
});
