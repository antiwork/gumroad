/* eslint-disable import/first -- jest.mock must precede imports */
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { router } from "expo-router";
import { act, renderRouter, screen, waitFor } from "expo-router/testing-library";
import { ReactNode } from "react";

const mockRefreshCreatorStatus = jest.fn();
const mockAuth = { accessToken: "token" as string | null, listeners: new Set<() => void>() };

jest.mock("react-native-safe-area-context", () => jest.requireActual("react-native-safe-area-context"));
jest.mock("react-native-track-player", () => ({ useActiveTrack: () => undefined }));
jest.mock("react-native-context-menu-view", () => "ContextMenu");
jest.mock("react-native-gifted-charts", () => ({ BarChart: () => null }));
jest.mock("react-native-webview", () => ({ WebView: () => null }));
jest.mock("expo-secure-store", () => ({
  getItemAsync: jest.fn(async (key: string) => (key === "recent_purchase_ids" ? '["recent"]' : null)),
  setItemAsync: jest.fn(async () => {}),
}));
jest.mock("uniwind", () => ({
  ...jest.requireActual("uniwind"),
  useCSSVariable: (names: string | string[]) => (Array.isArray(names) ? names.map(() => "#000000") : "#000000"),
}));
jest.mock("@/components/mini-audio-player", () => ({ MiniAudioPlayer: () => null }));
jest.mock("@/components/ui/loading-spinner", () => ({ LoadingSpinner: () => null }));
jest.mock("@/components/use-user", () => ({ useUser: () => ({ data: { name: "Member" }, isLoading: false }) }));
jest.mock("@/lib/auth-context", () => ({
  useAuth: () => {
    const accessToken = jest.requireActual("react").useSyncExternalStore(
      (listener: () => void) => {
        mockAuth.listeners.add(listener);
        return () => mockAuth.listeners.delete(listener);
      },
      () => mockAuth.accessToken,
    );
    return {
      accessToken,
      accounts: [],
      activeAccountId: "member",
      getActiveAccountId: () => "member",
      isCreator: null,
      isLoading: !accessToken,
      refreshCreatorStatus: mockRefreshCreatorStatus,
    };
  },
}));

import TabsLayout from "@/app/(tabs)/_layout";
import Analytics from "@/app/(tabs)/analytics";
import AnalyticsLayout from "@/app/(tabs)/analytics/_layout";
import Dashboard from "@/app/(tabs)/dashboard";
import DashboardLayout from "@/app/(tabs)/dashboard/_layout";
import Library from "@/app/(tabs)/library";
import LibraryLayout from "@/app/(tabs)/library/_layout";
import Products from "@/app/(tabs)/products";
import ProductsLayout from "@/app/(tabs)/products/_layout";
import Search from "@/app/(tabs)/search";
import SearchLayout from "@/app/(tabs)/search/_layout";

const mockFetch = jest.fn();

const requestedPaths = () => mockFetch.mock.calls.map(([url]) => new URL(url as string).pathname);

const openAppAt = (initialUrl: string) => {
  const queryClient = new QueryClient();
  return renderRouter(
    {
      "(tabs)/_layout": TabsLayout,
      "(tabs)/dashboard/_layout": DashboardLayout,
      "(tabs)/dashboard/index": Dashboard,
      "(tabs)/products/_layout": ProductsLayout,
      "(tabs)/products/index": Products,
      "(tabs)/analytics/_layout": AnalyticsLayout,
      "(tabs)/analytics/index": Analytics,
      "(tabs)/library/_layout": LibraryLayout,
      "(tabs)/library/index": Library,
      "(tabs)/search/_layout": SearchLayout,
      "(tabs)/search/index": Search,
    },
    {
      initialUrl,
      wrapper: ({ children }: { children: ReactNode }) => (
        <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
      ),
    },
  );
};

const SALES = "/mobile/analytics/data_by_date.json";
const PRODUCTS = "/mobile/products.json";
const ANALYTICS = "/mobile/analytics/by_date.json";
const LIBRARY = "/mobile/purchases/search";

describe("opening a tab for the first time", () => {
  beforeEach(() => {
    jest.clearAllMocks();
    mockAuth.accessToken = "token";
    mockFetch.mockReturnValue(new Promise(() => {}));
    jest.spyOn(global, "fetch").mockImplementation(mockFetch);
  });

  it("loads only the tab the app starts on", async () => {
    await openAppAt("/library");

    await waitFor(() => expect(requestedPaths()).toContain(LIBRARY));
    expect(new Set(requestedPaths())).toEqual(new Set([LIBRARY]));
    expect(mockRefreshCreatorStatus).not.toHaveBeenCalled();
  });

  it("leaves the other tabs blank instead of telling a seller that there is nothing in them", async () => {
    await openAppAt("/library");

    const emptyMessages = screen.queryAllByText(/No sales found|will show up here/, { includeHiddenElements: true });
    expect(emptyMessages).toHaveLength(0);
  });

  it.each([
    { tab: "/dashboard", path: SALES, start: "/library" },
    { tab: "/products", path: PRODUCTS, start: "/library" },
    { tab: "/analytics", path: ANALYTICS, start: "/library" },
    { tab: "/library", path: LIBRARY, start: "/dashboard" },
  ] as const)("loads $tab when it is opened and not before", async ({ tab, path, start }) => {
    await openAppAt(start);
    await waitFor(() => expect(requestedPaths()).not.toHaveLength(0));
    expect(requestedPaths()).not.toContain(path);

    act(() => router.navigate(tab));

    await waitFor(() => expect(requestedPaths()).toContain(path));
  });

  it.each([
    { tab: "/products", request: PRODUCTS },
    { tab: "/library", request: "purchase_ids" },
  ])("loads $tab as soon as the sign-in is read when the app starts there", async ({ tab, request }) => {
    mockAuth.accessToken = null;
    await openAppAt(tab);
    expect(mockFetch).not.toHaveBeenCalled();

    await act(async () => {
      mockAuth.accessToken = "token";
      mockAuth.listeners.forEach((listener) => listener());
    });

    expect(mockFetch).toHaveBeenCalledWith(expect.stringContaining(request), expect.anything());
  });
});
