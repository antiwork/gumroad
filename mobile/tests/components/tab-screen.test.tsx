import { TabScreen } from "@/components/tab-screen";
import { render, screen } from "@testing-library/react-native";
import { Platform, StyleSheet, Text } from "react-native";

const mockTabBarHeight = 83;
let mockHasTabBarAccessory: boolean;
let mockActiveTrack: { title: string } | undefined;

jest.mock("expo-router", () => ({ useRouter: () => ({ navigate: jest.fn() }) }));
jest.mock("react-native-safe-area-context", () => ({
  useSafeAreaInsets: () => ({ top: 0, right: 0, bottom: mockTabBarHeight, left: 0 }),
}));
jest.mock("react-native-track-player", () => ({ useActiveTrack: () => mockActiveTrack }));
jest.mock("@/lib/liquid-glass", () => ({
  hasLiquidGlass: false,
  get hasTabBarAccessory() {
    return mockHasTabBarAccessory;
  },
}));
jest.mock("@/components/ui/screen", () => ({ Screen: ({ children }: { children: React.ReactNode }) => children }));
jest.mock("@/components/mini-audio-player", () => {
  const { Text } = jest.requireActual("react-native");
  return {
    MiniAudioPlayer: ({ bottomInset }: { bottomInset: number }) => <Text>{`player inset ${bottomInset}`}</Text>,
  };
});

const renderTab = () =>
  render(
    <TabScreen>
      <Text>content</Text>
    </TabScreen>,
  );
const buttonBottom = () => StyleSheet.flatten(screen.getByTestId("new-product-button").props.style).bottom;

beforeEach(() => {
  mockHasTabBarAccessory = false;
  mockActiveTrack = undefined;
});
afterEach(() => jest.restoreAllMocks());

describe("TabScreen", () => {
  it("floats the add button just above the tab bar", () => {
    renderTab();

    expect(buttonBottom()).toBe(mockTabBarHeight + 12);
  });

  it("docks the audio player above the tab bar and floats the add button just above the player", () => {
    mockActiveTrack = { title: "Warm pads" };
    renderTab();

    expect(screen.getByText(`player inset ${mockTabBarHeight}`)).toBeTruthy();
    expect(buttonBottom()).toBe(12);
  });

  it("leaves the audio player to the tab bar where the system has a place for it", () => {
    mockHasTabBarAccessory = true;
    mockActiveTrack = { title: "Warm pads" };
    renderTab();

    expect(screen.queryByText(/player inset/)).toBeNull();
    expect(buttonBottom()).toBe(mockTabBarHeight + 12);
  });

  it("adds no space for the tab bar on Android, where the screen already ends above it", () => {
    jest.replaceProperty(Platform, "OS", "android");
    renderTab();

    expect(screen.getByText("player inset 0")).toBeTruthy();
    expect(buttonBottom()).toBeLessThan(mockTabBarHeight);
  });
});
