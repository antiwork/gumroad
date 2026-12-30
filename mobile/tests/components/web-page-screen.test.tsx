import { WebPageScreen } from "@/components/web-page-screen";
import { act, fireEvent, render, screen } from "@testing-library/react-native";
import { Alert, Platform } from "react-native";

const mockSafeOpenURL = jest.fn();
const mockPush = jest.fn();
const mockDispatch = jest.fn();
const mockDismissTo = jest.fn();
const mockGetState = jest.fn();
const mockGoBack = jest.fn();
const mockInjectJavaScript = jest.fn();
const mockReload = jest.fn();
const mockFocusCallbacks = new Set<() => void>();
const mockUsePreventRemove = jest.fn();
const mockWrite = jest.fn();
const mockShareFile = jest.fn();

jest.mock("@/lib/auth-context", () => ({
  useAuth: () => ({ isLoading: false, accessToken: "test-access-token" }),
}));
jest.mock("@/lib/open-url", () => ({ safeOpenURL: (url: string) => mockSafeOpenURL(url) }));
jest.mock("@/lib/share", () => ({ shareFile: (uri: string) => mockShareFile(uri) }));
jest.mock("@/lib/file-utils", () => ({
  cacheFileDestination: (folder: string, name: string) => ({ uri: `file:///${folder}/${name}`, write: mockWrite }),
}));
jest.mock("@sentry/react-native", () => ({ captureException: jest.fn() }));
jest.mock("expo-router", () => ({
  Stack: {
    Screen: ({ options }: { options?: { headerRight?: () => React.ReactNode } }) => options?.headerRight?.() ?? null,
  },
  useFocusEffect: (callback: () => void) => void mockFocusCallbacks.add(callback),
  useNavigation: () => ({ dispatch: mockDispatch, getState: mockGetState }),
  usePreventRemove: (...args: unknown[]) => mockUsePreventRemove(...args),
  useRouter: () => ({ push: mockPush, dismissTo: mockDismissTo }),
}));
jest.mock("react-native-webview", () => {
  const React = jest.requireActual("react");
  const { View } = jest.requireActual("react-native");
  return {
    WebView: React.forwardRef(function MockWebView(props: Record<string, unknown>, ref: unknown) {
      React.useImperativeHandle(ref, () => ({
        goBack: mockGoBack,
        injectJavaScript: mockInjectJavaScript,
        reload: mockReload,
      }));
      return React.createElement(View, { testID: "webview", ...props });
    }),
  };
});

const webView = () => screen.getByTestId("webview");
const shouldStart = (url: string) => webView().props.onShouldStartLoadWithRequest({ url }) as boolean;
const openWindow = (targetUrl: string) => webView().props.onOpenWindow({ nativeEvent: { targetUrl } });
const lastPreventRemove = () =>
  mockUsePreventRemove.mock.lastCall as [boolean, (event: { data: { action: { type: string } } }) => void];

describe("WebPageScreen", () => {
  beforeEach(() => {
    jest.clearAllMocks();
    mockFocusCallbacks.clear();
    render(<WebPageScreen title="Discounts" path="/checkout/discounts" />);
  });

  it("opens the page signed in", () => {
    const { uri } = webView().props.source as { uri: string };
    expect(uri).toContain("https://example.com/checkout/discounts?display=mobile_app&access_token=test-access-token");
  });

  it("has no Save button on a page without a form of its own", () => {
    expect(screen.queryByRole("button", { name: "Save" })).toBeNull();
  });

  it("keeps signed-in pages inside and sends pages that sell to the browser", () => {
    expect(shouldStart("https://example.com/checkout/upsells")).toBe(true);
    expect(mockSafeOpenURL).not.toHaveBeenCalled();

    for (const url of [
      "https://example.com/l/brushes",
      "https://example.com/discover",
      "https://example.com/settings/social_connections",
      "https://example.com/checkout",
      "https://example.com/subscriptions/abc/manage",
    ]) {
      expect(shouldStart(url)).toBe(false);
      expect(mockSafeOpenURL).toHaveBeenLastCalledWith(url);
    }
  });

  it("opens the native screen when the page links to one", () => {
    expect(shouldStart("https://example.com/settings/payments")).toBe(false);
    expect(mockPush).toHaveBeenCalledWith("/settings/payments");
  });

  it("reloads the page after a visit to the native screen it opened", () => {
    const focus = () => act(() => mockFocusCallbacks.forEach((callback) => callback()));
    focus();
    expect(mockReload).not.toHaveBeenCalled();

    shouldStart("https://example.com/settings/payments");
    focus();
    focus();
    expect(mockReload).toHaveBeenCalledTimes(1);
  });

  it("keeps changes that are not saved yet after a visit to the native screen", () => {
    act(() =>
      webView().props.onMessage({
        nativeEvent: { data: JSON.stringify({ type: "settingsCanUpdate", canUpdate: true }) },
      }),
    );
    shouldStart("https://example.com/settings/payments");
    act(() => mockFocusCallbacks.forEach((callback) => callback()));
    expect(mockReload).not.toHaveBeenCalled();
  });

  it("shows the content of a purchase on its own screen", () => {
    expect(shouldStart("https://example.com/d/abc")).toBe(false);
    expect(mockPush).toHaveBeenCalledWith({ pathname: "/purchase/[token]", params: { token: "abc" } });
  });

  it("returns to the purchase the page was opened from", () => {
    const params = { token: "abc", urlRedirectExternalId: "xyz" };
    mockGetState.mockReturnValue({
      index: 1,
      routes: [{ name: "purchase/[token]", params }, { name: "web/[page]" }],
    });
    openWindow("https://example.com/d/abc");
    expect(mockDismissTo).toHaveBeenCalledWith({ pathname: "/purchase/[token]", params });
    expect(mockPush).not.toHaveBeenCalled();
  });

  it("opens a new window in place when it needs the session", () => {
    openWindow("https://example.com/purchases/abc/invoice/new");
    expect(mockInjectJavaScript).toHaveBeenCalledWith(expect.stringContaining("/purchases/abc/invoice/new"));

    openWindow("https://example.com/help/article/1");
    expect(mockSafeOpenURL).toHaveBeenCalledWith("https://example.com/help/article/1");
  });

  it("goes back inside the page before it leaves the screen", () => {
    expect(lastPreventRemove()[0]).toBe(false);

    act(() => webView().props.onNavigationStateChange({ url: "https://example.com/emails/new", canGoBack: true }));
    const [isPrevented, onPrevented] = lastPreventRemove();
    expect(isPrevented).toBe(true);

    onPrevented({ data: { action: { type: "GO_BACK" } } });
    expect(mockGoBack).toHaveBeenCalledTimes(1);
    expect(mockDispatch).not.toHaveBeenCalled();

    act(() => onPrevented({ data: { action: { type: "NAVIGATE" } } }));
    expect(lastPreventRemove()[0]).toBe(false);
    expect(mockDispatch).toHaveBeenCalledTimes(1);
    expect(mockDispatch).toHaveBeenCalledWith({ type: "NAVIGATE" });
  });

  const download = (downloadUrl: string) => webView().props.onFileDownload({ nativeEvent: { downloadUrl } });
  const postFile = (file: { name: string; data: string | null }) =>
    act(async () => {
      webView().props.onMessage({ nativeEvent: { data: JSON.stringify({ type: "fileDownloaded", ...file }) } });
    });

  it("has the signed-in page fetch a file of Gumroad, then shares it", async () => {
    download("https://example.com/affiliates/export");
    expect(mockInjectJavaScript).toHaveBeenCalledWith(
      expect.stringContaining('fetch("https://example.com/affiliates/export"'),
    );

    await postFile({ name: "affiliates.csv", data: "YSxi" });
    expect(mockWrite).toHaveBeenCalledWith("YSxi", { encoding: "base64" });
    expect(mockShareFile).toHaveBeenCalledWith("file:///web-downloads/affiliates.csv");
  });

  it("does not start the same download again while it runs", async () => {
    const url = "https://example.com/affiliates/export";
    expect(shouldStart(url)).toBe(true);
    download(url);
    expect(shouldStart(url)).toBe(false);
    expect(mockSafeOpenURL).not.toHaveBeenCalled();

    await postFile({ name: "affiliates.csv", data: "YSxi" });
    expect(shouldStart(url)).toBe(true);
  });

  it("says so when the page cannot fetch the file", async () => {
    const alert = jest.spyOn(Alert, "alert").mockImplementation(() => {});
    download("https://example.com/affiliates/export");
    await postFile({ name: "", data: null });
    expect(alert).toHaveBeenCalledWith("Download failed", expect.any(String));
    expect(mockShareFile).not.toHaveBeenCalled();
  });

  it("ignores a file that nobody asked for", async () => {
    await postFile({ name: "surprise.csv", data: "YSxi" });
    expect(mockWrite).not.toHaveBeenCalled();
  });

  it("opens a file of another site in the browser", () => {
    download("https://files.example.net/a.csv");
    expect(mockInjectJavaScript).not.toHaveBeenCalled();
    expect(mockSafeOpenURL).toHaveBeenCalledWith("https://files.example.net/a.csv");
  });

  it("offers a retry when the page does not load", () => {
    const { uri } = webView().props.source as { uri: string };
    act(() => webView().props.onError({ nativeEvent: { url: uri, description: "offline" } }));
    expect(screen.getByText("This page didn't load")).toBeTruthy();

    fireEvent.press(screen.getByText("Try again"));
    expect(screen.queryByText("This page didn't load")).toBeNull();
  });

  it("offers a retry on iOS, which reports the address of the page before", () => {
    act(() => webView().props.onError({ nativeEvent: { url: "", description: "offline" } }));
    expect(screen.getByText("This page didn't load")).toBeTruthy();
  });

  it("ignores an error of another address on Android", () => {
    const platform = jest.replaceProperty(Platform, "OS", "android");
    act(() => webView().props.onError({ nativeEvent: { url: "https://example.com/frame", description: "offline" } }));
    expect(screen.queryByText("This page didn't load")).toBeNull();
    platform.restore();
  });
});
