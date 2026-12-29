/* eslint-disable import/first -- jest.mock must precede imports */
import { router } from "expo-router";
import { act, renderRouter, screen, waitFor } from "expo-router/testing-library";
import { Text } from "react-native";

jest.mock("react-native-safe-area-context", () => jest.requireActual("react-native-safe-area-context"));
jest.mock("react-native-track-player", () => ({ useActiveTrack: () => undefined }));
jest.mock("react-native-webview", () => ({ WebView: () => null }));
jest.mock("uniwind", () => ({
  ...jest.requireActual("uniwind"),
  useCSSVariable: (names: string | string[]) => (Array.isArray(names) ? names.map(() => "#000000") : "#000000"),
}));
jest.mock("@/components/mini-audio-player", () => ({ MiniAudioPlayer: () => null }));
jest.mock("@/components/use-user", () => ({ useUser: () => ({ data: undefined, isLoading: false }) }));
jest.mock("@/lib/tab-preference", () => ({ saveLastTab: jest.fn() }));

import TabsLayout from "@/app/(tabs)/_layout";
import { TabScreen } from "@/components/tab-screen";
import { useHasBeenOpened } from "@/components/use-has-been-opened";

const stubTab = (name: string) => {
  const StubTab = () => {
    const hasBeenOpened = useHasBeenOpened();
    return <TabScreen>{hasBeenOpened ? <Text>{`${name} opened`}</Text> : null}</TabScreen>;
  };
  return StubTab;
};

describe("(tabs) layout", () => {
  it("renders tab screens inside the navigator's own context", async () => {
    await renderRouter(
      {
        "(tabs)/_layout": TabsLayout,
        "(tabs)/dashboard": stubTab("dashboard"),
        "(tabs)/products": stubTab("products"),
        "(tabs)/analytics": stubTab("analytics"),
        "(tabs)/library": stubTab("library"),
        "(tabs)/search": stubTab("search"),
      },
      { initialUrl: "/dashboard" },
    );

    // Reaching the text proves the screen read focus from the navigator's own context: a hook from the
    // installed @react-navigation/native throws "Couldn't find a navigation object" here.
    expect(screen.getByText("dashboard opened")).toBeTruthy();
    expect(screen.queryByText("library opened", { includeHiddenElements: true })).toBeNull();

    act(() => router.navigate("/library"));

    await waitFor(() => expect(screen.getByText("library opened")).toBeTruthy());
  });
});
