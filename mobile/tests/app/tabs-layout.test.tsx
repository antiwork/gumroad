/* eslint-disable import/first -- jest.mock must precede imports */
import { router } from "expo-router";
import { act, fireEvent, renderRouter, screen, waitFor } from "expo-router/testing-library";
import * as SecureStore from "expo-secure-store";
import { ComponentType } from "react";
import { Text } from "react-native";

const mockUseActiveTrack = jest.fn();

jest.mock("react-native/Libraries/Utilities/NativePlatformConstantsIOS", () => ({
  __esModule: true,
  default: { getConstants: () => ({ osVersion: "26.0", interfaceIdiom: "phone" }) },
}));
jest.mock("react-native-safe-area-context", () => jest.requireActual("react-native-safe-area-context"));
jest.mock("react-native-track-player", () => ({ useActiveTrack: () => mockUseActiveTrack() }));
jest.mock("react-native-webview", () => ({ WebView: () => null }));
jest.mock("expo-secure-store", () => ({ setItemAsync: jest.fn(async () => {}) }));
jest.mock("uniwind", () => ({
  ...jest.requireActual("uniwind"),
  useCSSVariable: (names: string | string[]) => (Array.isArray(names) ? names.map(() => "#000000") : "#000000"),
}));
jest.mock("@/components/use-user", () => ({ useUser: () => ({ data: { name: "Member" }, isLoading: false }) }));
jest.mock("@/components/mini-audio-player", () => {
  const { Text } = jest.requireActual("react-native");
  return { MiniAudioPlayer: ({ placement }: { placement: string }) => <Text>{`${placement} audio player`}</Text> };
});
jest.mock("@/lib/auth-context", () => ({
  useAuth: () => ({ accounts: [], activeAccountId: "member", isCreator: true }),
}));

import TabsLayout from "@/app/(tabs)/_layout";
import AnalyticsLayout from "@/app/(tabs)/analytics/_layout";
import DashboardLayout from "@/app/(tabs)/dashboard/_layout";
import LibraryLayout from "@/app/(tabs)/library/_layout";
import ProductsLayout from "@/app/(tabs)/products/_layout";
import SearchLayout from "@/app/(tabs)/search/_layout";

const TAB_BAR_ITEM = "RNSTabsScreenIOS" as unknown as ComponentType<{ title: string; systemItem?: string }>;
const LAST_TAB_KEY = "gumroad_last_tab";

const Stub = () => <Text>stub</Text>;

const renderTabs = (initialUrl = "/dashboard") =>
  renderRouter(
    {
      "(tabs)/_layout": TabsLayout,
      "(tabs)/dashboard/_layout": DashboardLayout,
      "(tabs)/dashboard/index": Stub,
      "(tabs)/products/_layout": ProductsLayout,
      "(tabs)/products/index": Stub,
      "(tabs)/analytics/_layout": AnalyticsLayout,
      "(tabs)/analytics/index": Stub,
      "(tabs)/library/_layout": LibraryLayout,
      "(tabs)/library/index": Stub,
      "(tabs)/search/_layout": SearchLayout,
      "(tabs)/search/index": Stub,
      "settings/index": () => <Text>settings screen</Text>,
    },
    { initialUrl },
  );

describe("TabsLayout", () => {
  beforeEach(() => {
    jest.clearAllMocks();
    mockUseActiveTrack.mockReturnValue(undefined);
  });

  it("shows four tabs and hands search to the system's own search tab", async () => {
    await renderTabs();

    const items = screen.UNSAFE_getAllByType(TAB_BAR_ITEM).map(({ props }) => [props.title, props.systemItem]);
    expect(items).toEqual([
      ["Dashboard", undefined],
      ["Products", undefined],
      ["Analytics", undefined],
      ["Library", undefined],
      ["Search", "search"],
    ]);
  });

  it("remembers the last tab for the next launch, except search", async () => {
    await renderTabs();

    act(() => router.navigate("/library"));
    await waitFor(() => expect(SecureStore.setItemAsync).toHaveBeenLastCalledWith(LAST_TAB_KEY, "library"));

    act(() => router.navigate("/search"));
    await waitFor(() => expect(screen).toHavePathname("/search"));
    expect(SecureStore.setItemAsync).toHaveBeenLastCalledWith(LAST_TAB_KEY, "library");
  });

  it("opens settings from the account button in the header", async () => {
    await renderTabs();

    fireEvent.press(screen.getAllByTestId("settings-button")[0]!);

    await waitFor(() => expect(screen).toHavePathname("/settings"));
    expect(screen.getByText("settings screen")).toBeTruthy();
  });

  it("puts the audio player into the tab bar only while a track is loaded", async () => {
    await renderTabs();
    expect(screen.queryByText("regular audio player")).toBeNull();

    mockUseActiveTrack.mockReturnValue({ url: "https://example.com/track.mp3" });
    act(() => router.navigate("/library"));

    await waitFor(() => expect(screen.getByText("regular audio player")).toBeTruthy());
    expect(screen.getByText("inline audio player")).toBeTruthy();
  });
});
